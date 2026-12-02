# 靶机验证规范（Phase D）

靶机验证 = 对已授权的靶机（staging/test）运行 PoC 脚本，按结构化阶段复现并判定**单条**漏洞。与 Phase A（Shannon 自动发现+利用）区别：靶机验证是针对已知发现的**定向动态复现**，产出结构化流量、verdict 与解释性说明，直接落 `poc_verify_status`。

## 何时用

- 已有白盒/动态候选发现，需对单条漏洞在靶机上做定向 PoC 复现
- 用户明确要求「靶机验证」「PoC 复现」「验证这条漏洞」
- 需要把漏洞从 `unverified` 推到 `passed`/`failed`

不替代 Phase A 的自动利用，也不替代 Phase B 的静态根因定位。

## 授权门禁（与 Phase A 同口径，前置依赖更轻）

1. 用户本轮明确授权该 URL（自有或书面授权）。
2. URL **不是**生产主站。默认允许：`localhost`、内网、`*-stage*`、`*-test*`、白名单。
3. `SHANNON_I_AUTHORIZE=1`，可选 `SHANNON_ALLOWED_HOSTS=host1,host2`。
4. 前置检查只查 `bash`/`curl`/`python3` + 授权，**不要求** Docker/Shannon/LLM Key：

```bash
bash "$SKILL_DIR/scripts/target_verify_preflight.sh"
```

preflight 退出码非 0 → **禁止**执行 PoC。

## PoC 脚本契约

PoC 脚本由 Agent 在授权范围内生成并自动执行（用户已选 gen_auto）。脚本必须：

- **只操作自建测试数据**（自建场景/分层/订单 ID），禁止触碰真实用户数据
- **必须自清理**：cleanup 阶段软删自建分层/场景
- **禁止破坏性 exploit**：不写真实数据删除/DoS/提权；只做验证所需的软删自建资源
- 经 80 端口 + `X-Forwarded-Proto: https` 绕过强制跳转时须注明

### 机器可读输出行（执行器据此切分流量与判定）

每个 HTTP 请求输出一行流量：

```
##T|<stage>|<method>|<path>|<status>|<time_ms>|<size>|<md5>|<label>
```

每个判定输出一行 verdict：

```
##V|<step_id>|<stage>|<isok:0|1>|<label>|<sub_json>
```

- `stage` ∈ `setup` | `negative` | `warmup` | `exploit` | `cleanup`
- `isok`：`1`=真，`0`=假
- `sub_json`：JSON 数组，如 `[["step014 poc scene", false]]`；无则空数组 `[]`
- 其余行当注释忽略

### 阶段定义

| stage | 含义 | 典型请求 |
|---|---|---|
| `setup` | 登录 + 建场景/分层 | `POST /login`、`scene/upload`、`layerOrder` |
| `negative` | 负对照（白名单外/冷场景） | `getResult?orderID=...ZZZ`、冷场景 C 删后判 |
| `warmup` | 预热缓存 | 删前 `getResult` |
| `exploit` | 利用（删场景后复测） | `PUT scene/del` + 删后 `getResult` |
| `cleanup` | 自清理 | `layerOrder/del`、`scene/del` |

## 判定规则

- **利用步**：删前/删后响应逐字节一致（MD5 相同、size 相同）→ 缓存未失效 → `isok=1`
- **负对照**：白名单外订单 / 从未预热的冷场景 → `isok=0`（证明判定口径本身为真，排除假阳）
- **总体 verdict**：`∃ exploit 步 isok=1` 且 `∀ negative 步 isok=0` → **passed**；否则 **failed**

## 执行

```bash
export SHANNON_I_AUTHORIZE=1
export SHANNON_ALLOWED_HOSTS=stage.example.com
bash "$SKILL_DIR/scripts/run_target_verify.sh" \
  -u 'http://stage.example.com/backend' \
  -p /path/to/poc.sh \
  -v <vuln_id> \
  --auth 'Authorization: Bearer ...'
```

`TARGET_URL` 与 `AUTH_HEADER` 会透传给 PoC 脚本环境变量。

## 输出产物 `<outdir>/target-verify/`

```
target-verify/
├── poc.sh                 # 使用的 PoC 脚本副本（留档）
├── raw.log                # PoC 原始 stdout
├── traffic.json           # 结构化流量，按 stage 分组
├── verdict.json           # 每步 isOK + 总体 verdict + target_url
├── explanatory-note.md    # 解释性说明：结论摘要 / 关键实测证据 / 未验证边界与受限说明
└── sequence.md            # 时序图（Mermaid sequenceDiagram）
```

`explanatory-note.md` 三段式对应平台「解释性说明」：

1. **结论摘要**：复现是否成功 + 根因一句话
2. **关键实测证据**：场景 ID、layerKey、md5、size、isOK、sub
3. **未验证边界与受限说明**：TTL 未等满、端口/头绕过、只操作自建数据

## 与平台入库

- 靶机通过 → `poc_verify_status=passed`，`scan_engine=shannon-full-audit-target-verify`
- 靶机未通过 → `poc_verify_status=failed`
- 产物路径写入漏洞 `factors`，`verdict.json` 作为验证证据

## 明确不做

- 不替用户编写破坏性 exploit（真实数据删除/DoS/提权）
- 不对生产主站做靶机验证
- 不跳过 cleanup；执行器退出前确认自清理完成
- 不把靶机验证未通过写成「已证实」
