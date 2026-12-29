# Kestra 运维操作手册（编译 → 产物 → 部署 → 配置）

> 本手册由源码生成，仅覆盖 **Kestra 开源版（OSS）**。所有命令与参数均来自真实构建资产；未实际执行的步骤明确标 `[待运行验证]`，不冒充已完成实测。
> 基准提交：`adrian@89227f1aa11ec8b8918e580e0f8a24222e63b98c` ｜ 生成日期：2026-12-28

## 目录

| 篇 | 文件 | 覆盖 | 规模 |
|---|---|---|---|
| 01 · 代码编译 | [01-代码编译-Gradle.md](01-代码编译-Gradle.md) | Gradle 多模块编译、可执行 jar、前端构建 | 23 模块 |
| 02 · 产物生成 | [02-产物生成-jar-docker-k8s.md](02-产物生成-jar-docker-k8s.md) | jar → Docker 镜像 → k8s(helm) 引用 | 3 形态 |
| 03 · 部署 | [03-部署-standalone-compose-helm.md](03-部署-standalone-compose-helm.md) | standalone / docker-compose / helm | 3 方式 |
| 04 · 配置 | [04-配置-配置文件与环境变量.md](04-配置-配置文件与环境变量.md) | 配置键、环境变量、CLI 参数、校验 | 4 注入路径 |
| 05 · IDE 启动与访问 | [05-IDE-启动与访问.md](05-IDE-启动与访问.md) | IDEA 启动后端 / WebStorm 启动前端、Chrome/curl 直连或 ingress | 2 启动 × 2 访问 |

## 四层归属与阅读建议

```text
┌──────────────────────────────────────────────────────────┐
│ 运维操作层（本手册 01–04 篇）                              │
│   编译 → 产物 → 部署 → 配置：一条"从源码到运行"的链        │
└──────────────────────────────────────────────────────────┘
        ▲                    ▲                     ▲
        │                    │                     │
   ┌────┴─────┐        ┌─────┴─────┐         ┌─────┴─────┐
   │ 生产视角  │        │ 开发视角  │         │ 源码索引  │
   │ 怎么用    │        │ 怎么实现  │         │ 文件:符号 │
   └──────────┘        └───────────┘         └───────────┘
```

**运维双层结构**：每篇都分「生产视角（实际操作、命令、分支、示例）」与「开发视角（实现地图、调用链、源码锚点、规则）」。读第一层就能用；读第二层才能改。

## 覆盖矩阵（23 模块 × 4 篇）

| 模块 | 01 编译 | 02 产物 | 03 部署 | 04 配置 |
|---|---|---|---|---|
| `platform` | ✅ | — | — | — |
| `cli` | ✅ | — | ✅ 入口 | ✅ 命令 |
| `core` | ✅ | — | ✅ 角色枚举 | ✅ 校验/加密 |
| `tests` | ✅ | — | — | — |
| `runner-memory` | ✅ | — | — | — |
| `repository-memory` | ✅ | — | — | — |
| `storage-local` | ✅ | — | — | — |
| `jdbc` | ✅ | — | — | — |
| `jdbc-h2` | ✅ | — | — | — |
| `jdbc-mysql` | ✅ | — | — | — |
| `jdbc-postgres` | ✅ | — | — | — |
| `queue` | ✅ | — | — | — |
| `queue-jdbc` | ✅ | — | — | — |
| `webserver` | ✅ | — | ✅ 服务 | ✅ 端口 |
| `executor` | ✅ | — | ✅ 角色 | — |
| `scheduler` | ✅ | — | ✅ 角色 | — |
| `worker` | ✅ | — | ✅ 角色 | ✅ 线程 |
| `worker-controller` | ✅ | — | ✅ gRPC | — |
| `indexer` | ✅ | — | ✅ 角色 | — |
| `model` | ✅ | — | — | — |
| `processor` | ✅ | — | — | — |
| `script` | ✅ | — | — | — |
| `jmh-benchmarks` | ✅ | — | — | — |
| Docker 资产（`Dockerfile`×2、`docker/`） | — | ✅ | ✅ compose | ✅ 挂载 |
| Helm chart（`charts/kestra`） | — | ✅ | ✅ helm | ✅ values |
| 前端（`ui/`） | ✅ | — | — | — |
| 前端启动（`ui/vite.config*.js`） | — | — | ✅ 05 启动 | — |
| Ingress（`charts/kestra/templates/ingress.yaml`） | — | — | ✅ 05 访问 | — |

## 学习路径（Mermaid）

```mermaid
graph LR
    A[01 代码编译<br/>Gradle 多模块 → 可执行 jar] --> B[02 产物生成<br/>jar → Docker 镜像 → k8s 引用]
    B --> C[03 部署<br/>standalone / compose / helm]
    C --> D[04 配置<br/>application.yml / 环境变量 / CLI]
    D --> E[运行中 Kestra<br/>:8080 UI + :8081 management]
```

## 当前进度

| 篇 | 状态 | 待办 |
|---|---|---|
| 01 · 代码编译 | ✅ 已生成 | ✅ 已实测：`executableJar` 构建成功（阿里云镜像缓解 Maven Central 429） |
| 02 · 产物生成 | ✅ 已生成 | ⚠️ 部分实测：`helm template` 已跑（需 `configurations.application`）；`docker build` 未执行 |
| 03 · 部署 | ✅ 已生成 | ⚠️ 部分实测：`server local` 4 秒就绪；compose/helm install 未执行 |
| 04 · 配置 | ✅ 已生成 | ✅ 已实测：`configs validate` 默认过 / STANDALONE 报 3 缺；密钥生成通过 |
| 05 · IDE 启动与访问 | ✅ 已生成 | ⚠️ 部分实测：后端 `server local` + curl 全端点；IDEA/WebStorm/Chrome 未真开 |

## 验证状态

| 检查 | 结果 |
|---|---|
| 源码回核（每篇 3.1） | ✅ 逐行读毕 |
| 命令参数一致性 | ✅ 全部取自真实构建资产 |
| 真实执行 | ⚠️ 部分实测：本机 **JDK 25.0.2**（满足），`executableJar` / `server local` / `configs validate` / `helm template` / curl 已实跑；`docker build` / `docker compose` / IDEA 内点 Run / 真实浏览器未做 |

> 真实验证已覆盖：**01**（构建成功 + 产物 194/178 MB）、**02**（helm template 渲染 5 资源）、**03**（`server local` 4 秒就绪 + `/ping` 200）、**04**（validate 两态 + 密钥生成）、**05**（`server local` 全端点 + curl 表）。仍未实测：docker 系（build/compose）、helm install 到真实集群、IDEA/WebStorm 点 Run、真实浏览器。要补：安装依赖后按各篇 §3 逐条回填。
