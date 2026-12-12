#!/bin/sh
# dsh-agent-dev 容器入口：装配运行时（profile / 插件 / gh 凭据），然后启动 dsh。
#
# 装配（幂等，每次启动执行）：
#   1. profile 不存在时初始化（dsh 会写入 hoisted + no-auto-peers 的 pnpm 设置）；
#   2. 按 PLUGIN_SPECS 逐条 `dsh plugin add <name>@<version>` —— 镜像内不含插件；
#   3. 有 GH_TOKEN 时 `gh auth setup-git`，让 git 的 HTTPS 凭据复用它。
#
# 启动：web 模式的绑定地址由 DSH_BIND_HOST 决定（`dsh web --host` 只接受具体地址、
# 拒绝 0.0.0.0）：
#   auto（默认）  = 容器 eth0 IP，宿主端口映射能直接访问 harness；
#   loopback      = 127.0.0.1，harness 不出回环，由 dsh-relay 在 0.0.0.0:3443 上
#                   加 TLS / 密码 / 设备配对对外——relay 发现 webserver 已监听网络
#                   地址时会拒绝启动，所以两者互斥；
#   其他值        = 原样作为 --host。
# 其他模式原样透传。
#
# 以 root 运行 dsh（不降权）：宿主 docker.sock 是 root:root 660，非 root 无法指挥
# daemon；同时免除 /home/node/.dsh 与 /workspace 的写权限问题。
#
# 插件自己的配置（echuan 平台地址、browser-native 的 CDP 地址等）属于 dsh 的 profile
# 配置，直接编辑挂载出去的 $DSH_HOME/profiles/<profile>/cordis.patch.yml。
set -eu

PROFILE="${DSH_PROFILE:-web}"
DSH_HOME="${DSH_HOME:-/home/node/.dsh}"
PROFILE_DIR="$DSH_HOME/profiles/$PROFILE"

log() { echo "[init] $*"; }

mkdir -p "$DSH_HOME"

# ---------------------------------------------------------------------------
# 1. 首次启动：初始化 profile
# ---------------------------------------------------------------------------
if [ ! -f "$PROFILE_DIR/package.json" ]; then
  log "初始化 profile '$PROFILE'"
  dsh plugin --profile "$PROFILE" list >/dev/null
fi

# ---------------------------------------------------------------------------
# 2. 从 registry 装插件（幂等）
#
# PLUGIN_SPECS：空格分隔的 <name>@<exact-version>，顺序即安装顺序。
# `dsh plugin add` 自己会把包装进 profile 并写入 dsh.profile.bundles；
# pnpm 对「同版本再 add」是幂等的，所以不需要版本比对或排序逻辑。
# ---------------------------------------------------------------------------
[ -n "${PLUGIN_SPECS:-}" ] || { echo "[init] 错误: PLUGIN_SPECS 为空" >&2; exit 1; }

# 2a. npm 凭据与 scoped registry
#
# GitHub Packages 的 npm registry 对任何请求都要求认证（public 包也一样），
# 所以 @casper-mars/* 必须带 token；其余包仍走 NPM_REGISTRY（公共镜像）。
# npm/pnpm 的 scoped registry 优先级高于 --registry 参数，因此只加 scoped 两行即可，
# 不需要把 NPM_REGISTRY 改成 GitHub Packages（那样 @deepseek-ai/* 等会全部装不到）。
# 整体重写 /root/.npmrc，保证幂等（镜像里只有 registry 一行）。
DEFAULT_REGISTRY="${NPM_REGISTRY:-https://registry.npmmirror.com}"
if [ -n "${GH_PAT_TOKEN:-}" ]; then
  {
    printf 'registry=%s\n' "$DEFAULT_REGISTRY"
    printf '@casper-mars:registry=https://npm.pkg.github.com\n'
    printf '//npm.pkg.github.com/:_authToken=%s\n' "$GH_PAT_TOKEN"
  } > /root/.npmrc
  log "已写入 /root/.npmrc：@casper-mars → GitHub Packages（token 来自 GH_TOKEN）"
else
  printf 'registry=%s\n' "$DEFAULT_REGISTRY" > /root/.npmrc
  log "提示: 未提供 GH_TOKEN，@casper-mars/* 将无法从 GitHub Packages 安装"
fi

REGISTRY_FLAG="--registry=$DEFAULT_REGISTRY"

# 启动时联网装插件，外网抖动不应让容器起不来：失败重试 3 次（5s 间隔）。
install_spec() {
  attempt=1
  while [ "$attempt" -le 3 ]; do
    # shellcheck disable=SC2086  # REGISTRY_FLAG 不含空格，但保持与旧调用一致
    if dsh plugin --profile "$PROFILE" add "$1" $REGISTRY_FLAG; then
      return 0
    fi
    if [ "$attempt" -eq 3 ]; then
      log "错误: 安装失败（已重试 3 次）：$1"
      return 1
    fi
    attempt=$((attempt + 1))
    log "安装失败，${attempt} 次重试：$1"
    sleep 5
  done
}

for spec in $PLUGIN_SPECS; do
  log "安装 $spec（registry=${DEFAULT_REGISTRY}）"
  install_spec "$spec" || exit 1
done

# ---------------------------------------------------------------------------
# 3. GitHub PAT：GH_PAT_TOKEN 由部署层注入（见 examples/.env.example）
# ---------------------------------------------------------------------------
if [ -n "${GH_PAT_TOKEN:-}" ]; then
  # git 走 HTTPS 时复用同一个 PAT（写入 ~/.gitconfig 的 credential helper）
  printf '%s' "$GH_PAT_TOKEN" | gh auth login --with-token
  gh auth setup-git >/dev/null 2>&1 || log "警告: gh auth setup-git 失败（git 将无法复用该 PAT）"
  git config --global user.name  "$(gh api user --jq .login)"
  git config --global user.email "$(gh api user --jq '.id')+$(gh api user --jq .login)@users.noreply.github.com"
  log "gh 已使用 GitHub PAT：GH_PAT_TOKEN"
else
  log "提示: 未提供 GitHub PAT：GH_PAT_TOKEN 为空），容器内 gh 为未登录态"
fi

# ---------------------------------------------------------------------------
# 4. docker CLI 客户端代理配置（/root/.docker/config.json）：
#   docker CLI 发起 docker build 时，会自动把本机 ~/.docker/config.json 的
#   proxies 作为 build-arg 注入构建容器（官方机制，见 docs.docker.com/network/proxy）。
#   宿主 Docker Desktop 的 Proxies 设置只对【宿主 CLI 发起的构建】生效；
#   本容器内的 docker CLI 读的是容器内 root 的 config.json，必须自备一份，
#   否则 features 安装脚本（curl go.dev / dl.google.com 等）在构建容器内裸连被墙。
#   noProxy 排除本地/国内加速与官方 apt 源：构建容器访问这些地址不走代理
#   （走代理反而慢/404，见历史 apt 教训）。
#   注意：devcontainer CLI 的运行容器创建走 dockerode 直连 daemon、不经 docker
#   CLI，不受本配置影响——开发容器运行期代理仍由 devcontainer.json containerEnv 负责。
# ---------------------------------------------------------------------------
if [ -n "${HTTPS_PROXY:-}" ]; then
  mkdir -p /root/.docker
  cat > /root/.docker/config.json <<EOF
{
  "proxies": {
    "default": {
      "httpProxy": "${HTTPS_PROXY}",
      "httpsProxy": "${HTTPS_PROXY}",
      "noProxy": "localhost,127.0.0.1,::1,host.docker.internal,m.daocloud.io,deb.debian.org,archive.ubuntu.com,security.ubuntu.com"
    }
  }
}
EOF
fi

# ---------------------------------------------------------------------------
# 5. 启动 dsh
# ---------------------------------------------------------------------------
if [ "$1" = "web" ]; then
  shift
  BIND="${DSH_BIND_HOST:-auto}"
  case "$BIND" in
    loopback) BIND="127.0.0.1" ;;
    auto|"")
      BIND="$(hostname -i 2>/dev/null | awk '{print $1}')"
      [ -n "$BIND" ] || exec dsh web --no-open "$@"
      ;;
  esac
  log "web 模式：绑定 $BIND"
  exec dsh web --host "$BIND" --no-open "$@"
fi

exec dsh "$@"
