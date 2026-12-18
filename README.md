# 三鼎（Sanding）

人、Agent、平台三层协作的交付系统。系统叫「三鼎」——人、Agent、平台三足鼎立，缺一足则倾；鼎亦是百工所铸的重器。

平台（协调面）仍叫「驿传」。系统原名「百工」，2026-11-04 定名「三鼎」。

架构文档：《百工 交付系统架构设计 v3.5》
https://ecn3asgw8dff.feishu.cn/wiki/H5m4wpOFoiu3Wvk6JAYc7ZMcnsd

## 本仓库是什么

**以部署为主，含合并 Host 的 Agent 镜像源码。** 镜像源码在 `agents/dsh-agent-dev`，其余组件各自独立成仓：

| 服务 | 角色 | 来源 |
| --- | --- | --- |
| `echuan` | 驿传平台（协调面：需求/方案/任务/交付/待办/审计） | `../echuan_v2`（镜像由 ACR 拉取） |
| `dsh-agent` | 合并 Host：cto / pm / dev 三类角色同 profile，经 `dsh-relay` 对外 | `agents/dsh-agent-dev`（本仓库） |
| `dsh-agent-2` | 第二个合并 Host（并行 worker） | 同上 |
| `browserless` | 无头 Chromium（CDP / HTTP） | 官方镜像 |
| `caddy` | 本机统一入口（子域反代各 relay） | 官方镜像 |

部署说明与配置见 [deployment/README.md](deployment/README.md)。

## 目录

```
sanding/
├── agents/
│   └── dsh-agent-dev/   # 合并 Host 镜像（dsh + docker/devcontainer CLI + gh）
└── deployment/          # 统一 docker compose 部署
    ├── docker-compose.yml
    ├── .env.example     # 配置模板（.env 本机私有，已 git 忽略）
    ├── scripts/         # up / down / status / smoke-test
    ├── data/            # 运行期 dsh home（git 忽略）
    └── secrets/         # gh 令牌等（git 忽略）
```

## 快速开始

```bash
cd deployment
cp .env.example .env      # 填源码路径、工作区、数据目录
./scripts/up.sh
./scripts/smoke-test.sh
```

详见 [deployment/README.md](deployment/README.md)。
