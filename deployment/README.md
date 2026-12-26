# 三鼎（Sanding）统一部署

一套 compose 起**五个服务**（驿传平台 + 两个合并 Host + 共享无头浏览器 + 本机统一入口）：

| compose 服务 | 容器名 | 镜像 | 宿主端口 | 作用 |
| --- | --- | --- | --- | --- |
| `echuan` | `echuan` | `echuan:latest`（ACR） | `127.0.0.1:8721` → 8720 | 驿传平台（历史服务；kit 已下线，WorkItem 已内嵌到 dsh-dev-company） |
| `dsh-agent` | `dsh-agent` | `dsh-agent-dev:latest`（ACR） | `0.0.0.0:3443`（TLS，relay） | **合并 Host**：`@casper-mars/dsh-dev-company` 角色包（7 preset）+ 内嵌 WorkItem 链路，对外只经 `dsh-relay` |
| `dsh-agent-2` | `dsh-agent-2` | `dsh-agent-dev:latest`（ACR） | `0.0.0.0:3444`（TLS，relay） | **合并 Host #2**：第二个 worker，与 #1 并行跑不同项目；独立 home / patch，workspace 暂时共用 |
| `browserless` | `browserless` | `ghcr.io/browserless/chromium` | `127.0.0.1:3000` → 3000 | 无头 Chromium：CDP / HTTP 供 agent 调用 |
| `caddy` | `sanding-caddy` | `caddy:2` | `127.0.0.1:8080` / `100.64.0.1:8080` → 8080 | 本机与手机统一入口：按子域反代各 relay |

- compose 项目名：`sanding`；容器间经 `sanding` 网络用服务名互访（如 `echuan:8720`）。
- 启动顺序：`dsh-agent` 等 `echuan` 与 `browserless` healthy。
- **只绑回环或 xedge 网**（echuan、browserless、caddy）；对外入口是各 Host 的 relay（3443 / 3444），本机浏览器走 Caddy（127.0.0.1:8080），手机走 Caddy（100.64.0.1:8080）。
- 旧三台（`cto-agent` / `pm-agent` / `dev-agent`）与控制面（`dsh-control-plane`）**已删除**。
  它们仍会向同一平台声明 kinds，一启动就抢卡（实测 requirement 卡被旧 worker 领走）。
  需要历史实现时看 git 历史（提交 `b497038` 之前）。

## 1. 依赖

宿主机上需要（路径写在 `.env`）：

- 源码（仅本地构建覆盖层需要）：`ECHUAN_SRC`（同级仓库）+ `DSH_DEV_SRC`（本仓库 `agents/dsh-agent-dev`）
- 镜像默认从 **阿里云 ACR** 拉取：`echuan:latest` 与 `dsh-agent-dev:latest`，均由各自 GitHub Actions 在 main 合并后构建推送
- **不需要宿主插件源码**：插件在容器启动时按 `.env` 的 `DSH_MERGED_PLUGIN_SPECS` 从 npm registry 装进 profile
- `browserless` 不构建镜像，只需能拉 `ghcr.io/browserless/chromium`

## 2. 配置

```bash
cp .env.example .env
```

`.env` 关键项：

| 变量 | 说明 |
| --- | --- |
| `ECHUAN_SRC` / `DSH_DEV_SRC` | 两个镜像的构建上下文（仅 `--build` 本地构建用） |
| `ECHUAN_IMAGE` / `DSH_MERGED_IMAGE` | 两个镜像地址（默认指向 ACR 的 latest） |
| `HOST_PROJECT_PATH` | agent 共享工作区（挂 `/workspace`） |
| `ECHUAN_DATA_DIR` | 驿传 SQLite / objects / workspaces 宿主目录（默认 `./echuan/data`） |
| `DSH_MERGED_HOME_DIR` | 合并 Host 的 dsh home（默认 `./data/dsh-home-agent`） |
| `ECHUAN_PORT` | 驿传宿主回环端口，默认 `8721` |
| `DSH_RELAY_PORT` / `DSH_RELAY_BIND` | 对外入口端口 / 绑定地址（默认 `3443` / `0.0.0.0`） |
| `DSH_SECOND_HOME_DIR` | 第二个 Host 的 dsh home（默认 `./data/dsh-home-agent-2`） |
| `DSH_SECOND_RELAY_PORT` | 第二个 Host 的 relay 宿主端口（默认 `3444`） |
| `TZ` | 容器时区，默认 `Asia/Shanghai`。**现状：只注入 `echuan` / `browserless`，`dsh-agent` 未注入 → 容器内为 UTC（待修）** |
| `DSH_MERGED_PLUGIN_SPECS` | 合并 Host 的插件清单（`<name>@<version>`，空格分隔，顺序即安装顺序） |
| `NPM_REGISTRY` | 公共包安装源（默认 npmmirror）。`@casper-mars/*` 固定走 GitHub Packages，用 `GH_TOKEN` 认证 |
| `DOCKER_SOCKET` | 合并 Host 指挥宿主 daemon 的 socket |
| `DOCKER_PROXY` | devcontainer / 插件访问外网的代理；空 = 直连 |
| `GH_TOKEN` | GitHub PAT（classic）。gh 登录与 `@casper-mars/*` 拉包共用，scope 需含 `read:packages`；留空 = 都不可用 |
| `BROWSERLESS_TOKEN` | **必填**，`openssl rand -hex 32` 生成，不要用 `test-token` |
| `DEEPSEEK_API_KEY` | LLM 凭据（环境层优先，Web 设置页无法覆盖） |
| `ECHUAN_IM_APP_ID` / `ECHUAN_IM_APP_SECRET` / `ECHUAN_IM_CHAT_IDS` / `ECHUAN_IM_DOC_FOLDER` | 飞书凭据；dev-company 的审核卡片复用这组配置（`ECHUAN_IM_ENABLED=false` 关闭驿传平台自带飞书，避免与 dev-company 抢同一条长连接） |
| `DEV_COMPANY_IM_ENABLED` | 是否启用 dev-company 的飞书审核卡片 / 回调长连接 / 文档导入（默认 `true`） |
| `DSH_RELAY_PLUGIN` / `DSH_RELAY_PASSWORD` | relay 插件版本 / 登录密码（≥10 字符） |

`.env`、`data/`、`secrets/` 都在 `.gitignore` 里，不会进仓。

## 3. 日常命令

```bash
./scripts/up.sh                # 启动并等到 healthy（缺镜像时自动拉）
./scripts/up.sh --pull         # 先拉 ACR 上的 echuan / dsh-agent-dev:latest 再启动（升级用）
./scripts/up.sh --build        # 用本地源码重建 echuan / dsh-agent-dev 再启动（开发用）
./scripts/restart.sh           # 强制重启 echuan：删本地镜像 → 重拉 → 重建
./scripts/restart.sh dsh-agent # 同上，重启合并 Host（会中断所有角色会话）
./scripts/restart.sh --all     # 同上，echuan + browserless + dsh-agent
./scripts/down.sh              # 停止并移除容器（数据保留）
./scripts/status.sh            # 容器状态 + 端口探活 + dev-company 工单链路
./scripts/smoke-test.sh        # 冒烟：readyz、relay health、browserless、dev-company 配置

docker compose logs -f --tail=100 dsh-agent
docker compose up -d echuan    # 只更新某个服务（不重新拉镜像）
```

`restart.sh` 处理从 registry 拉取的服务（`echuan` / `browserless` / `dsh-agent`），会先停容器、删本地镜像、
再 pull 和重建。

### 3.1 镜像来源（ACR）

默认从 **阿里云 ACR** 拉取（同一命名空间 `sanding`）：

- `registry.cn-hangzhou.aliyuncs.com/sanding/echuan:latest`：由 echuan 仓库的 GitHub Actions 在每次合并进 `main` 后自动构建推送。
- `registry.cn-hangzhou.aliyuncs.com/sanding/dsh-agent-dev:latest`：由本仓库的 GitHub Actions（`.github/workflows/docker-publish.yml`）在 `agents/dsh-agent-dev/**` 合并进 `main` 后自动构建推送。

两者均为 amd64 + arm64 双架构；流水线失败会自动创建 `bug` 标签的 issue。

仓库是私有的，宿主机要先登录一次（凭证存进 Docker keychain，之后不用再输）：

```bash
docker login registry.cn-hangzhou.aliyuncs.com   # 用户名=阿里云账号，密码=Registry 固定密码
```

想在机器上直接跑本地改的代码，用本地构建覆盖层（不依赖 ACR）：

```bash
./scripts/up.sh --build
# 等价于：
docker compose -f docker-compose.yml -f docker-compose.build.yml build echuan dsh-agent
docker compose -f docker-compose.yml -f docker-compose.build.yml up -d echuan dsh-agent
```

本地构建会占用同名 tag（`ECHUAN_IMAGE` / `DSH_MERGED_IMAGE`），下次 `./scripts/up.sh --pull` 拉回仓库版本即还原。

> 如果以前起过旧三台 / 控制面，第一次用新 compose 会报 orphan containers：
> `docker compose up -d --remove-orphans` 清掉即可。它们都是 bind mount，删容器不丢数据。

## 4. 数据与备份

| 数据 | 位置 | 备份 |
| --- | --- | --- |
| 驿传库 / 资料 / 工作区 | `$ECHUAN_DATA_DIR`（默认 `./echuan/data`） | `echuan_v2/scripts/backup.sh` |
| 合并 Host 会话 / profile / relay 证书与配对设备 | `deployment/data/dsh-home-agent` | 目录整体打包即可 |
| 浏览器用户数据 / 下载 | `deployment/data/browserless` | 可删（丢 Cookie / 缓存）；按需备份 |

## 4.1 echuan 配置归属

echuan 的容器配置**归部署侧所有**：`deployment/echuan/echuan.container.toml`，只读挂载到
容器内 `/etc/echuan/echuan.toml`。

- 部署不引用 `echuan_v2/configs/echuan.container.toml`（那是该仓库**独立部署**时用的）
- 改监听 / 租约 / worker TTL / 飞书等参数，改本目录这一份，然后 `docker compose restart echuan`
- 优先级：环境变量（`ECHUAN_*`）> 本文件 > 内置默认值

## 5. 对外入口（`dsh-relay`）

```
手机 / 浏览器 ──TLS──▶ dsh-agent:3443（relay）──HTTP──▶ 127.0.0.1:3080（harness）
                         ├─ /relay/login     密码登录
                         ├─ /relay/password  设密码（只接受本机）
                         ├─ /relay/pair      配对设备（QR / 8 位码）
                         └─ /relay/devices   逐设备吊销
```

- **harness 只绑回环**：`DSH_BIND_HOST=loopback`。relay 发现 webserver 已监听网络地址会拒绝启动，
  所以「relay 挂了」的结果是连不上，而不是裸奔在网络上。
- **设 / 改密码**（relay 只接受「运行 harness 的机器」设密码，容器化后就是容器本身）：

  ```bash
  ./scripts/relay-password.sh                      # 两个 Host 一起设（dsh-agent + dsh-agent-2）
  ```
  不给密码时读 `.env` 的 `DSH_RELAY_PASSWORD`；默认一条命令同时设两个 Host，只想改一个时用 `--container`。

- **配对设备**：本机打开 `https://127.0.0.1:3443/relay/pair`（Host #1）或 `https://127.0.0.1:3444/relay/pair`（Host #2），手机扫码或输 8 位码；两个 relay 的证书与配对设备各自独立。
- 自签证书、已配对设备在 `data/dsh-home-agent/relay/`，重建容器不丢。
- **组网访问（xedge / Tailscale 等）**：relay 只信任 loopback + `publicHostnames` 里列出的地址，
  否则 403 `untrusted-host`。当前两个 patch 都已加入 xedge 的 `100.64.0.1`；
  换网段或绑了域名时把新地址加进去，重建容器即可（证书 SAN 会同步更新）。
- **不要在 relay 前面套「从回环连进来」的代理**（宿主上的 nginx / Tailscale Serve / 共享 netns 的 sidecar）：
  relay 会把回环来源当成本机操作员，等于免密。独立容器经 docker 网络访问是安全的，因为源地址不是回环。

### 5.1 本机统一入口（Caddy）

同一台机器开多个 agent 时，直接用 `https://localhost:3443` 和 `https://localhost:3444` 会互相踢下线：
**Cookie 只按 host 隔离，不区分端口**。两个 relay 都写 `dsh_relay_session`，签名密钥各自独立，
A 写的 cookie 在 B 验签失败 → B 跳登录 → B 登录又覆盖 A 的 cookie，形成拉锯。

Caddy 按**子域**隔离 Cookie，本机与手机走同一个入口：

```
本机浏览器 ──HTTP──▶ sanding-caddy:8080 ──TLS──▶ dsh-agent:3443   (dsh.localhost)
手机(xedge) ──HTTP──▶ 100.64.0.1:8080  ──┬──────▶ dsh-agent-2:3443 (dsh-2.localhost)
                                        └──────▶ dsh-agent:3443 / dsh-agent-2:3443
```

- 本机入口：`http://dsh.localhost:8080`、`http://dsh-2.localhost:8080`（`*.localhost` 由系统解析到 127.0.0.1）。
- 手机入口（xedge 覆盖网）：`http://dsh.100-64-0-1.sslip.io:8080`、`http://dsh-2.100-64-0-1.sslip.io:8080`；
  `nip.io` 同理。公共通配 DNS 把域名解析到 `100.64.0.1`，Cookie 按子域隔离。
  **IP 段必须写成短横形式**（`100-64-0-1`）：`dsh-2.100.64.0.1.sslip.io` 会被解析成 `2.100.64.0`。
  流量在 xedge 的 WireGuard 隧道内。
- 只绑 `127.0.0.1` 与 `100.64.0.1`（`DSH_PORTAL_XEDGE_BIND`）；`*.localhost` / `*.sslip.io` 下
  浏览器都按 secure context 处理。relay 上游仍是 TLS，Caddy 把 `Secure` 属性去掉
  （否则 http 下浏览会丢弃 cookie）。
- 每个 relay 的子域必须写进 `publicHostnames`（不带端口，匹配任意端口），否则 403 `untrusted-host`。
- **`compat.addressGrants` 必须为 `false`**：代理后所有请求的 TCP 源地址都是 Caddy 容器 IP，
  一旦开了地址授权，这个 IP 会被记成 grant，等于任何人过代理都免密。
- 新增 agent：compose 加服务 → `Caddyfile` 加一段子域 → 该 relay 的 `publicHostnames` 加子域。
- 不要把 Caddy 改成绑非回环/非 xedge 地址；要对外必须改成 HTTPS（`tls internal` + 信任 Caddy CA）并保留 Secure。
- 旧的 `https://100.64.0.1:3443` / `:3444` 仍可用（保留给 DSH Mobile 等直连客户端），
  但在浏览器里同时登录两个仍会互踢——浏览器场景请用上面的子域入口。

## 6. 合并 Host 与角色

角色统一由单包 `@casper-mars/dsh-dev-company` 提供（7 个 preset：cto / pm / uiux / dev / dev-developer / dev-tester / dev-reviewer）。
Product / Project / WorkItem / 审核 / 调度的 echuan 能力已内嵌在该包，**不再安装 `@casper-mars/dsh-echuan` kit**（`DSH_MERGED_PLUGIN_SPECS` 里已移除，profile 里的旧 bundle 也已显式 `dsh plugin remove`）。

WorkItem 配置写在 `agents/dsh-agent.patch.yml` 的 `dev-domain` 行：`lease_ttl`、`max_attempts`、`files_dir`、`store_path`、`tick_interval`、`im`。飞书 `im.*` 通过 `!!js process.env.*` 从容器环境变量取值（复用 `.env` 的 `ECHUAN_IM_*` 凭据，开关为 `DEV_COMPANY_IM_ENABLED`）。

- 工单库与文件：`/workspace/.dev-company/dev-company.sqlite`、`/workspace/.dev-company/files/`。
- Web 入口：宿主 UI 左侧「研发公司」面板（产品 / 项目 / 看板 / WorkItem 详情 / 收件箱）。
- 飞书：`im.enabled=true` 时长连接只订阅 `card.action.trigger`；轮询 `in_review` 发审核卡片。
- 注意：飞书域名必须走直连（`NO_PROXY` 已加入 `open.feishu.cn,.feishu.cn,larksuite.com,.larksuite.com`）——axios 走 HTTP 代理访问 HTTPS 会报 `Protocol "https:" not supported`。

### 6.1 第二个 worker（dsh-agent-2）

- 用途：提高并行度，两个 worker 同时接不同项目的卡。`presetByKind` 仍是全部七种 kind。
- 独立项：home 卷、relay 宿主端口、`agents/dsh-agent-2.patch.yml`（身份是 `echuan-2`，
  且**不含** GitHub webhook 三件套；wechat-devtools MCP 保留）。smee 只挂在 #1 上。
- **workspace 暂时共用**：两个 agent 写同一批目录。不要在同一项目上同时跑 dev 卡，
  否则同一份 git 树会被两边切分支 / 构建 / 覆盖。要拆时给第二个 Host 换独立宿主目录，
  并同步它的 `HOST_PROJECT_PATH`（devcontainer 用这个变量定位宿主项目）。
- 升级时两台要一起 recreate，避免工具 schema 漂移。

- **必须**在 `agents/dsh-agent.patch.yml` 覆盖 `agent-preset-registry.default: cto`
  （三个包各带一份 insert，最后一个 bundle 的 default 胜出，实测是 pm）。
- 内嵌调度按 WorkItem 的 `to` + `project_id` 路由，角色名即 preset id，会话 ID 为 `<project_id>--<role>`。
  新增角色只需装好同名 preset。

验收（容器内跑）：

```bash
docker compose exec dsh-agent node /opt/verify-presets.mjs --home /home/node/.dsh --profile web
```

断言：五个 preset（cto / pm / dev / dev-developer / dev-tester）注册、默认 cto、
宿主层只有基础设施技能、每个 preset 的技能清单与预期逐字一致、persona 不串味。

### 6.1 权限矩阵

| 会话 | 权限预设 | 沙箱 / 审批 | 由谁设置 |
| --- | --- | --- | --- |
| cto | `workspace-write` | 工作区内可写，每次变更需确认 | `agents/dsh-agent.patch.yml` 的 `defaultPreset` |
| pm | `workspace-write` | 同上 | 同上 |
| dev / dev-developer / dev-tester | `danger-full-access` | 无沙箱限制，不弹审批 | `dsh-agent-dev` 在 `agent/created` 时按 preset 切换 |

为什么 dev 必须完全访问：编码 / 构建 / 验收都要指挥宿主 Docker 与 devcontainer。

**代价与兜底**：`dsh-agent` 挂了宿主 `docker.sock`，preset 只能收窄工具清单、收窄不了进程能力
——cto/pm 的 bash 理论上也能碰 Docker。三个人设都写入了破坏性操作红线：Docker 破坏性命令、
容器/镜像重建、数据删除、强制推送、发布上线，必须先说明影响面并得到人工确认（ADR-5）。

## 7. 排障

- `orphan containers` 告警：旧三台已从 compose 删除，`docker compose up -d --remove-orphans`。
- dev-company 工单链路未启用：看 `docker compose logs dsh-agent | grep dsh-dev-company/config`；
  多半是 `dev-domain` 配置写错（时长必须带单位、`im.enabled=true` 缺凭据、`app_id` 不是 `cli_`+16 位十六进制）。
- agent 里访问平台 502：代理变量没排除 `host.docker.internal`。compose 已把大小写
  `NO_PROXY` 成对覆盖，自行加变量时保持成对。
- 手机访问 403 `untrusted-host`：把访问用的地址/域名加进 relay 的 `publicHostnames`。
- 两个页面互相踢下线：Cookie 不区分端口，别再用同 host 的不同端口（`localhost:3443` / `localhost:3444`）；
  改用 `http://dsh.localhost:8080` / `http://dsh-2.localhost:8080`。
- 手机只看到 403「Not signed in」：Host 已放行，只是没登录 —— 输入 `DSH_RELAY_PASSWORD`。
- `dsh: skipping profile bundle ...`：profile 里残留了没挂载的插件，删掉
  `data/dsh-home-agent/profiles/web/package.json` 里对应的 bundle 与 dependency 后重启。
- `browserless` 401：`BROWSERLESS_TOKEN` 与客户端 token 不一致（所有端点都鉴权）。
- `browserless` 报 `/data` 无权限：镜像内是 `blessuser`（UID 999），
  `chown -R 999:999 data/browserless` 后重启。
- `browserless` 反复重启 / Chrome 崩溃：确认 `shm_size` 为 `2g`。
- 容器里连 `127.0.0.1:3000` 连不上：容器里的 127.0.0.1 是它自己，必须用 `host.docker.internal:3000`。
- agent 看到的时间比本地少 8 小时 / `docker exec dsh-agent date` 显示 UTC：`dsh-agent`（镜像 `dsh-agent-dev`）没有注入 `TZ`，compose 的 `x-agent-env` 缺少 `TZ: ${TZ:-Asia/Shanghai}`。镜像已含 `tzdata`，补环境变量后重建容器即可生效，不需要重建镜像。当前仅记录，待系统更新。
