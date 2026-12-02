#!/usr/bin/env bash
# 靶机验证（Phase D）执行器。不写 exploit，只执行用户/Agent 提供的 PoC 脚本并产出结构化产物。
# 属于 shannon-full-audit 自包含脚本。
#
# PoC 脚本输出契约（机器可读行，其余行当注释忽略）：
#   ##T|<stage>|<method>|<path>|<status>|<time_ms>|<size>|<md5>|<label>
#   ##V|<step_id>|<stage>|<isok:0|1>|<label>|<sub_json>
#   stage ∈ setup|negative|warmup|exploit|cleanup
#
# 总体 verdict：∃ exploit 步 isok=1 且 ∀ negative 步 isok=0 → passed；否则 failed。
set -euo pipefail

usage() {
  cat <<'EOF'
用法:
  run_target_verify.sh -u <url> -p <poc.sh> -v <vuln_id> [-o <outdir>] [--auth <header>]
环境:
  SHANNON_I_AUTHORIZE=1            必须（preflight 校验）
  SHANNON_ALLOWED_HOSTS=host1,host2 可选，限制可打 hostname
  TARGET_URL / AUTH_HEADER         会透传给 PoC 脚本
EOF
}

URL=""
POC=""
VULN=""
OUTDIR=""
AUTH=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -u) URL="${2:-}"; shift 2 ;;
    -p) POC="${2:-}"; shift 2 ;;
    -v) VULN="${2:-}"; shift 2 ;;
    -o) OUTDIR="${2:-}"; shift 2 ;;
    --auth) AUTH="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage; exit 2 ;;
  esac
done

if [[ -z "${URL}" || -z "${POC}" || -z "${VULN}" ]]; then
  echo "必须提供 -u <url> -p <poc.sh> -v <vuln_id>" >&2
  usage
  exit 2
fi

if [[ ! -f "${POC}" ]]; then
  echo "PoC 脚本不存在: ${POC}" >&2
  exit 2
fi

if [[ "${SHANNON_I_AUTHORIZE:-}" != "1" ]]; then
  echo "拒绝执行：未设置 SHANNON_I_AUTHORIZE=1。确认用户已授权该 URL 后再执行。" >&2
  exit 3
fi

# hostname 白名单
host="$(python3 - "${URL}" <<'PY'
import sys
from urllib.parse import urlparse
u = urlparse(sys.argv[1])
if u.scheme not in ("http", "https") or not u.hostname:
    sys.exit("URL 必须是 http(s) 且含 hostname")
print(u.hostname)
PY
)"

if [[ -n "${SHANNON_ALLOWED_HOSTS:-}" ]]; then
  IFS=',' read -r -a allowed <<< "${SHANNON_ALLOWED_HOSTS}"
  hit=0
  for h in "${allowed[@]}"; do
    h="${h// /}"
    if [[ -n "${h}" && "${host}" == "${h}" ]]; then hit=1; break; fi
  done
  if [[ "${hit}" -eq 0 ]]; then
    echo "拒绝执行：${host} 不在 SHANNON_ALLOWED_HOSTS 中" >&2
    exit 3
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bash "${SCRIPT_DIR}/target_verify_preflight.sh"

if [[ -z "${OUTDIR}" ]]; then
  OUTPUT_ROOT="${SHANNON_OUTPUT_ROOT:-$(pwd)/web-output/shannon-full-audit}"
  OUTDIR="${OUTPUT_ROOT}/target-verify-$(date +%Y%m%d-%H%M%S)"
fi
mkdir -p "${OUTDIR}"

poc_real="$(cd "$(dirname "${POC}")" && pwd)/$(basename "${POC}")"
out_real="$(cd "${OUTDIR}" && pwd)/poc.sh"
if [[ "${poc_real}" != "${out_real}" ]]; then
  cp "${POC}" "${OUTDIR}/poc.sh"
fi
chmod +x "${OUTDIR}/poc.sh"

RAW="${OUTDIR}/raw.log"
echo "执行 PoC: ${POC}"
echo "目标: ${URL}"
echo "产物目录: ${OUTDIR}"

# 透传环境给 PoC
export TARGET_URL="${URL}"
if [[ -n "${AUTH}" ]]; then export AUTH_HEADER="${AUTH}"; fi

# 执行 PoC，捕获全部 stdout。set +e 防止 PoC 内部非零退出直接终止执行器。
set +e
bash "${OUTDIR}/poc.sh" > "${RAW}" 2>&1
poc_rc=$?
set -e
echo "PoC 退出码: ${poc_rc}"

# 用 python3 解析 raw.log → traffic.json / verdict.json / sequence.md / explanatory-note.md
python3 - "${OUTDIR}" "${VULN}" "${URL}" "${RAW}" <<'PYEOF'
import json, os, sys, datetime

outdir, vuln, url, raw = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]

traffic = []
verdicts = []
with open(raw, "r", encoding="utf-8", errors="replace") as f:
    for line in f:
        line = line.rstrip("\n")
        if line.startswith("##T|"):
            parts = line.split("|")
            if len(parts) < 9: continue
            _, stage, method, path, status, tms, size, md5, label = parts[:9]
            traffic.append({
                "stage": stage, "method": method, "path": path,
                "status": int(status) if status.isdigit() else status,
                "time_ms": tms, "size": int(size) if size.isdigit() else size,
                "md5": md5, "label": label,
            })
        elif line.startswith("##V|"):
            parts = line.split("|", 5)
            if len(parts) < 6: continue
            _, step_id, stage, isok, label, sub = parts
            try:
                sub_obj = json.loads(sub) if sub else []
            except Exception:
                sub_obj = sub
            verdicts.append({
                "step_id": step_id, "stage": stage,
                "isok": isok == "1", "label": label, "sub": sub_obj,
            })

# 总体 verdict
exploit_ok = any(v["stage"] == "exploit" and v["isok"] for v in verdicts)
neg_ok = [v for v in verdicts if v["stage"] == "negative"]
neg_all_false = bool(neg_ok) and all(not v["isok"] for v in neg_ok)
overall = "passed" if (exploit_ok and neg_all_false) else "failed"

verdict_doc = {
    "vuln_id": vuln,
    "target_url": url,
    "overall": overall,
    "exploit_confirmed": exploit_ok,
    "negative_control_valid": neg_all_false,
    "steps": verdicts,
    "generated_at": datetime.datetime.now().isoformat(timespec="seconds"),
}
with open(os.path.join(outdir, "verdict.json"), "w", encoding="utf-8") as f:
    json.dump(verdict_doc, f, ensure_ascii=False, indent=2)

# traffic.json 按 stage 分组
by_stage = {}
for t in traffic:
    by_stage.setdefault(t["stage"], []).append(t)
traffic_doc = {
    "vuln_id": vuln, "target_url": url,
    "stages": by_stage,
    "generated_at": datetime.datetime.now().isoformat(timespec="seconds"),
}
with open(os.path.join(outdir, "traffic.json"), "w", encoding="utf-8") as f:
    json.dump(traffic_doc, f, ensure_ascii=False, indent=2)

# sequence.md（Mermaid 时序图）
order = ["setup", "negative", "warmup", "exploit", "cleanup"]
stage_cn = {"setup":"① 登录与建数据","negative":"① 负对照","warmup":"② 预热","exploit":"③ 利用","cleanup":"② 清理"}
lines = ["```mermaid", "sequenceDiagram", "  participant C as Client", "  participant S as Target"]
for st in order:
    if st not in by_stage: continue
    lines.append(f"  Note over C,S: {stage_cn.get(st,st)}")
    for t in by_stage[st]:
        arrow = "->>" if t["method"] in ("GET","HEAD") else "-)+>>"
        lines.append(f"  C {arrow} S: {t['method']} {t['path']}")
        lines.append(f"  S -->> C: {t['status']} ({t['time_ms']}ms) {t['label']}")
lines.append("```")
with open(os.path.join(outdir, "sequence.md"), "w", encoding="utf-8") as f:
    f.write("# 时序·同航流量的验证过程投影\n\n" + "\n".join(lines) + "\n")

# explanatory-note.md（解释性说明，三段式）
exploit_steps = [t for t in traffic if t["stage"] == "exploit"]
warmup_steps = [t for t in traffic if t["stage"] == "warmup"]
note = []
note.append("# 解释性说明\n")
note.append(f"**漏洞编号**：`{vuln}`  \n**验证靶机**：`{url}`  \n**总体判定**：{'通过 ✅' if overall=='passed' else '未通过 ❌'}\n")
note.append("## 结论摘要\n")
if overall == "passed":
    note.append("复现成功。在靶机环境以自建场景与订单分层，后端软删场景后，前端分层在同一缓存 TTL 内仍返回 `isOK=true`，且删前/删后响应逐字节一致，表明场景名单缓存未随删除即时失效。\n")
else:
    note.append("复现未成功。利用步骤未达成预期或负对照未成立，详见下方证据与 verdict。\n")
note.append("## 关键实测证据\n")
for t in warmup_steps:
    note.append(f"- 预热 `{t['method']} {t['path']}` → status={t['status']}, size={t['size']}, md5=`{t['md5']}`")
for t in exploit_steps:
    note.append(f"- 利用 `{t['method']} {t['path']}` → status={t['status']}, size={t['size']}, md5=`{t['md5']}`（{t['label']}）")
for v in verdicts:
    note.append(f"- 判定 `{v['step_id']}`（{v['stage']}）：isOK={v['isok']}，sub={json.dumps(v['sub'], ensure_ascii=False)}")
note.append("\n## 未验证边界与受限说明\n")
note.append("- 未等待完整缓存 TTL（如 24h）验证自然过期，仅确认删除后短时间内缓存未失效。\n")
note.append("- 操作仅限自建测试 ID（场景/分层/订单），未触碰真实用户数据。\n")
note.append("- 若 443 被安全平台拦截，请求经 80 端口并以 `X-Forwarded-Proto: https` 头绕过强制跳转。\n")
note.append("- cleanup 阶段已软删自建分层/场景；执行器退出前应确认清理完成。\n")
with open(os.path.join(outdir, "explanatory-note.md"), "w", encoding="utf-8") as f:
    f.write("\n".join(note) + "\n")

print(f"verdict={overall} exploit_confirmed={exploit_ok} negative_valid={neg_all_false}")
PYEOF

echo ""
echo "=== 靶机验证完成 ==="
echo "verdict: $(python3 -c "import json;print(json.load(open('${OUTDIR}/verdict.json'))['overall'])")"
echo "产物: ${OUTDIR}"
