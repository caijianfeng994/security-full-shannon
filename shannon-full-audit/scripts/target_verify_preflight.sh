#!/usr/bin/env bash
# 靶机验证（Phase D）前置检查。比 Phase A 轻：只要 bash/curl/python3 + 授权门禁。
# 不要求 Docker / Shannon CLI / LLM Key。
# 退出码：0=通过；1=缺失或未授权（Agent 必须停下来通知用户，禁止硬跑 PoC）
set -euo pipefail

ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fail=1; }
hint() { printf '     → %s\n' "$1"; }

fail=0
echo "=== shannon-full-audit target-verify preflight ==="
echo ""

# --- 授权门禁（与 Phase A 同口径）---
if [[ "${SHANNON_I_AUTHORIZE:-}" != "1" ]]; then
  bad "未设置 SHANNON_I_AUTHORIZE=1"
  hint "靶机验证会打活靶机，必须用户本轮明确授权该 URL 后再 export SHANNON_I_AUTHORIZE=1"
  fail=1
else
  ok "SHANNON_I_AUTHORIZE=1（用户已授权）"
fi

# --- bash ---
if command -v bash >/dev/null 2>&1; then
  ok "bash 可用"
else
  bad "未找到 bash（PoC 执行器依赖）"
  hint "macOS/Linux 默认自带；Windows 请用 WSL 或 Git Bash"
  fail=1
fi

# --- curl ---
if command -v curl >/dev/null 2>&1; then
  ok "curl 可用"
else
  bad "未找到 curl（PoC 发 HTTP 请求依赖）"
  hint "macOS: brew install curl  /  Linux: 发行版包管理器  /  Windows: 内置或 WSL"
  fail=1
fi

# --- python3（用于解析流量/生成 JSON/时序图）---
if command -v python3 >/dev/null 2>&1; then
  ok "python3 $(python3 --version 2>&1)"
else
  bad "未找到 python3（结构化产物生成依赖）"
  hint "macOS: brew install python3  /  Linux: 包管理器装 python3  /  Windows: python.org 或 WSL"
  fail=1
fi

echo ""
if [[ "${fail}" -ne 0 ]]; then
  echo "=== target-verify preflight 未通过：请先解决上述项，再重试 Phase D ==="
  exit 1
fi
echo "=== target-verify preflight 通过 ==="
exit 0
