#!/usr/bin/env bash
# 部署冒烟：各服务连通性 + 本机入口路由 + 合并 Host 已在驿传注册为 worker。
#
#   ./scripts/smoke-test.sh
#
# 退出码 0 = 全部通过；非 0 = 有失败项（逐项打印）。
set -uo pipefail

cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
set -a; . ./.env; set +a

ECHUAN_PORT="${ECHUAN_PORT:-8721}"
ECHUAN_HOST="${ECHUAN_BIND:-127.0.0.1}"
DSH_RELAY_PORT="${DSH_RELAY_PORT:-3443}"
DSH_SECOND_RELAY_PORT="${DSH_SECOND_RELAY_PORT:-3444}"
DSH_PORTAL_PORT="${DSH_PORTAL_PORT:-8080}"
BROWSERLESS_PORT="${BROWSERLESS_PORT:-3000}"

fail=0
ok()   { printf '  ✅ %s\n' "$*"; }
bad()  { printf '  ❌ %s\n' "$*"; fail=$((fail + 1)); }

echo "== 1. 驿传平台 =="
code=$(curl -s -o /dev/null -w '%{http_code}' "http://${ECHUAN_HOST}:${ECHUAN_PORT}/readyz" || echo 000)
[ "$code" = "200" ] && ok "GET /readyz → 200" || bad "GET /readyz → $code"

echo "== 2. dsh-agent（dsh-relay） =="
# relay 健康端点不需要认证；harness 本身只绑容器回环，宿主侧只能经 3443 验。
relay=$(curl -sk -m 10 "https://127.0.0.1:${DSH_RELAY_PORT}/relay/health" || true)
if printf '%s' "$relay" | grep -q '"service":"dsh-relay"'; then
  ok "GET https://127.0.0.1:${DSH_RELAY_PORT}/relay/health → ok"
else
  bad "GET https://127.0.0.1:${DSH_RELAY_PORT}/relay/health 未返回 dsh-relay 健康响应：${relay:0:120}"
fi

echo "== 2b. dsh-agent 插件启动错误 =="
# dsh 对插件加载失败是「记录错误 + 继续启动」：只看容器 healthy 会漏掉
# 某个 tool 的 never started / 子路径不再导出。这里扫当前运行期的启动错误。
startup_errors=$(docker logs --since 10m dsh-agent 2>&1 \
  | grep -E 'never started|ERR_PACKAGE_PATH_NOT_EXPORTED|Cannot find package|does not provide an export' \
  || true)
if [ -n "$startup_errors" ]; then
  bad "dsh-agent 启动期存在插件加载错误"
  printf '%s\n' "$startup_errors" | head -20 | sed 's/^/     /'
else
  ok "dsh-agent 启动期无插件加载错误"
fi

echo "== 2c. dsh-agent-2（dsh-relay） =="
relay2=$(curl -sk -m 10 "https://127.0.0.1:${DSH_SECOND_RELAY_PORT}/relay/health" || true)
if printf '%s' "$relay2" | grep -q '"service":"dsh-relay"'; then
  ok "GET https://127.0.0.1:${DSH_SECOND_RELAY_PORT}/relay/health → ok"
else
  bad "GET https://127.0.0.1:${DSH_SECOND_RELAY_PORT}/relay/health 未返回 dsh-relay 健康响应：${relay2:0:120}"
fi

echo "== 2d. dsh-agent-2 插件启动错误 =="
startup_errors2=$(docker logs --since 10m dsh-agent-2 2>&1 \
  | grep -E 'never started|ERR_PACKAGE_PATH_NOT_EXPORTED|Cannot find package|does not provide an export' \
  || true)
if [ -n "$startup_errors2" ]; then
  bad "dsh-agent-2 启动期存在插件加载错误"
  printf '%s\n' "$startup_errors2" | head -20 | sed 's/^/     /'
else
  ok "dsh-agent-2 启动期无插件加载错误"
fi

echo "== 2e. 本机入口（Caddy 子域） =="
for entry in dsh.localhost dsh-2.localhost; do
  caddy_health=$(curl -s -m 10 "http://${entry}:${DSH_PORTAL_PORT}/relay/health" || true)
  if printf '%s' "$caddy_health" | grep -q '"service":"dsh-relay"'; then
    ok "GET http://${entry}:${DSH_PORTAL_PORT}/relay/health → ok"
  else
    bad "GET http://${entry}:${DSH_PORTAL_PORT}/relay/health 未返回 dsh-relay 健康响应：${caddy_health:0:120}"
  fi
  # relay 要求 Origin 的 host:port 与 Host 头一致；代理必须透传带端口的 Host。
  # 用 /relay/health 验（无需登录，且不带 Origin 的 / 会返回 403 Not signed in）。
  origin_code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 \
    -H "Origin: http://${entry}:${DSH_PORTAL_PORT}" \
    "http://${entry}:${DSH_PORTAL_PORT}/relay/health" || echo 000)
  [ "$origin_code" = "200" ] && ok "GET /relay/health（带 Origin）→ 200" \
    || bad "GET /relay/health（带 Origin）→ ${origin_code}，检查 Caddy 的 header_up Host 是否带端口"
done

echo "== 2f. 本机入口拒绝未知域名 =="
unknown_code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: nope.localhost' "http://127.0.0.1:${DSH_PORTAL_PORT}/relay/health" || echo 000)
[ "$unknown_code" = "404" ] && ok "Host: nope.localhost → 404" || bad "Host: nope.localhost → ${unknown_code}（期望 404）"

echo "== 3. browserless（无头 Chromium） =="
# 所有端点都需要 token；/json/version 是只读的版本探针，能同时验证鉴权与 Chromium 可用。
if [ -z "${BROWSERLESS_TOKEN:-}" ]; then
  bad "BROWSERLESS_TOKEN 未配置（.env 中必须设置，openssl rand -hex 32）"
else
  resp=$(curl -s -m 10 -w '\n%{http_code}' \
    "http://127.0.0.1:${BROWSERLESS_PORT}/json/version?token=${BROWSERLESS_TOKEN}" || true)
  code=${resp##*$'\n'}
  body=${resp%$'\n'*}
  case "$code" in
    200)
      if printf '%s' "$body" | grep -q '"webSocketDebuggerUrl"'; then
        ok "GET /json/version → 200（CDP 可用）"
      else
        bad "GET /json/version → 200，但响应不含 webSocketDebuggerUrl：${body:0:120}"
      fi
      ;;
    401|403)
      bad "GET /json/version → ${code}（token 不匹配：检查 .env 的 BROWSERLESS_TOKEN）"
      ;;
    000)
      bad "GET /json/version → 000（端口 ${BROWSERLESS_PORT} 无响应：容器未启动 / 端口未发布）"
      ;;
    *)
      bad "GET /json/version → ${code}：${body:0:120}"
      ;;
  esac
fi

echo "== 4. dev-company 工单链路 =="
# echuan kit 已下线，WorkItem 调度内嵌在 dsh-dev-company（configured via dev-domain patch 行）。
if docker logs --since 10m dsh-agent 2>&1 | grep -q '\[dsh-dev-company/config\]'; then
  bad "dev-domain 配置有可读错误（见 docker logs dsh-agent | grep dsh-dev-company/config）"
else
  ok "dev-domain 配置无报错"
fi
if docker exec dsh-agent test -f /workspace/.dev-company/dev-company.sqlite; then
  ok "工单库 /workspace/.dev-company/dev-company.sqlite 存在"
else
  bad "工单库 /workspace/.dev-company/dev-company.sqlite 不存在（dev-domain 接线未启用？）"
fi
if docker exec dsh-agent test ! -d /home/node/.dsh/profiles/web/node_modules/@casper-mars/dsh-echuan; then
  ok "echuan kit 已移除"
else
  bad "echuan kit 仍在 profile 中（应执行 dsh plugin remove @casper-mars/dsh-echuan）"
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "冒烟通过。"
  exit 0
fi
echo "冒烟失败项：$fail"
exit 1
