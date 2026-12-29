# 03 · 部署（standalone / docker-compose / Kubernetes）

> 状态：待复核生成稿
> 生成日期 / 核实日期：2026-12-28
> 基准提交：`adrian@89227f1aa11ec8b8918e580e0f8a24222e63b98c`
> 工作区：dirty（`docs/sourceReader/` 未跟踪，与本篇无关）
> 源码范围：`docker-compose.yml`、`docker-compose-ci.yml`、`Makefile`、`cli/src/main/java/io/kestra/cli/commands/servers/*`、`core/src/main/java/io/kestra/core/models/ServerType.java`、`charts/kestra/values.yaml`
> 生成方式：部署资产静态分析（未真跑 compose up / helm install，见 §3）

## 快速摘要

### 架构总览

Kestra 有**三种部署形态**，共用同一个可执行 jar / 同一个 Docker 镜像：

1. **standalone（单机单进程）**——`kestra server standalone`，把所有组件（webserver + executor + scheduler + indexer + worker）跑在一个 JVM 里。开发与小流量首选。
2. **docker-compose**——`docker-compose.yml` = `kestra/kestra:latest` + `postgres:18` 两个服务。
3. **Kubernetes / helm**——`charts/kestra`，`standalone.enabled: true` 时就是一个带 dind sidecar 的 Deployment；分布式则按 `ServerType` 拆成多个 Deployment/StatefulSet。

### 核心调用序列（逐步逻辑）

1. 有镜像（`kestra/kestra:2.2.0`，见 02 篇）。
2. compose：`docker compose up` → postgres 先过 healthcheck（`pg_isready`）→ kestra 才启动（`depends_on.condition: service_healthy`）。
3. 容器内 `command: server standalone` → 镜像 `ENTRYPOINT docker-entrypoint.sh` → `exec /app/kestra server standalone` → `selfrun.sh` 校验 JDK 25 → `Kestra` CLI → `ServerCommand` → `standalone` 子命令。
4. helm：`helm install` → Deployment 容器 `command: exec /app/kestra server standalone --worker-thread=N`，并挂一个 dind sidecar（`docker:dind-rootless`，`--group=1000`）。

### 易错点与边界条件

- `docker-compose-ci.yml` **没有 kestra 服务**——它只是给测试起的 mysql/postgres，别拿来"部署"。
- compose 里 `user: "root"` 是**开发专用**（`:28-30` 注释），为了访问 Docker socket；生产应回到基座镜像的 `kestra` 用户。
- `stop_grace_period: 6m`（`:27`）——**Kestra 默认终止宽限期是 5 分钟**，compose 多给 1 分钟确保活跃任务跑完。改小会打断正在执行的 flow。
- standalone 的 `--worker-thread` 默认值是 `Worker.defaultNumThreads()` = **8 × 可用处理器数**（`StandAloneCommand.java:68`）；写 `0` 表示**不起 worker**（`:66` description 原文）。
- helm 里 standalone 用 `--worker-thread=`，其他角色用 `--thread=`（`deployment.yaml:192-196`）。

---

## 0. 结论速览

### 0.1 这项能力现在能做什么

把 02 篇的产物**跑起来**。三档规模、同一套二进制：

| 形态 | 命令 | 组件 | 适用 |
|---|---|---|---|
| standalone | `kestra server standalone` | 全部组件单 JVM | 开发、PoC、小流量 |
| docker-compose | `docker compose -f docker-compose.yml up` | kestra + postgres | 本地完整环境 |
| helm | `helm install kestra ./charts/kestra` | standalone Deployment + dind，或分布式多 Deployment | 生产集群 |

### 0.2 关键结论、适用范围与不做什么

| 结论 | 说明 |
|---|---|
| 7 种服务角色 | `ServerType`：`EXECUTOR/INDEXER/SCHEDULER/STANDALONE/WEBSERVER/WORKER/CONTROLLER` |
| standalone 是"单进程"，不是"单组件" | 它在一个 JVM 里同时起 webserver、executor、scheduler、indexer、worker |
| 数据库 | compose 用 `postgres:18`；`kestra_unit` 库名仅出现在 CI 文件里 |
| 不做什么 | 不建 PV/PVC、不管证书、不管 ingress（`ingress.enabled: false` 默认） |

---

## 1. 生产视角：实际怎么用、会得到什么

### 1.1 参与者、真实入口与前置条件

| 项 | 内容 |
|---|---|
| 操作者 | 运维 / 应用 owner |
| 入口命令 | `docker compose -f docker-compose.yml up -d` / `make start-standalone-local` / `helm install` |
| 前置条件 | Docker 可拉 `kestra/kestra:latest`、`postgres:18`；宿主机有 8080 端口；compose 需要 `/var/run/docker.sock`（docker task 用） |
| 就绪判定 | `http://localhost:8080` 返回 200（`make health`，`Makefile:112-122`） |

### 1.2 生产主流程图

```text
docker compose -f docker-compose.yml up -d
 │
 ├─ postgres:18 启动
 │    ├─ 初始化 kestra/kestra/k3str4
 │    └─ healthcheck: pg_isready -d kestra -U kestra (10s 间隔, 10 次重试)
 │
 └─ depends_on: postgres → service_healthy      ◄── 只有这里健康 kestra 才起
      │
      ▼
 kestra: image kestra/kestra:latest (pull_policy: always)
   command: server standalone
   ├── ENTRYPOINT docker-entrypoint.sh → exec /app/kestra server standalone
   ├── KESTRA_CONFIGURATION（内联 yaml）→ 写出 application.yml → MICRONAUT_CONFIG_FILES
   ├── 挂载 kestra-data:/app/storage（本地存储）
   ├── 挂载 /var/run/docker.sock（docker task）
   └── 端口 8080:8080
        │
        ▼
      就绪：GET http://localhost:8080 → 200
        │
        ├── 停止：docker compose down
        │     └── SIGTERM → 宽限 6m（stop_grace_period）→ 活跃任务跑完再退
        └── 失败：kestra 起不来 → 看 kestra 容器日志（配置/DB 连接问题）
```

### 1.3 输入、处理环节、输出与接收方

| 环节 | 输入 | 处理 | 输出 | 接收方 |
|---|---|---|---|---|
| compose up | `docker-compose.yml` | 拉镜像 + 起 2 服务 | 运行中的容器 | 浏览器 / API |
| 配置注入 | `KESTRA_CONFIGURATION` 环境变量（YAML 字符串） | `selfrun.sh` 写成 `application.yml` 并设 `MICRONAUT_CONFIG_FILES` | 生效的配置 | Micronaut |
| 存储 | `kestra-data` 卷 | 挂到 `/app/storage` | flow 文件、artifact | kestra 本地存储实现 |
| helm 安装 | `charts/kestra` + values | 渲染 Deployment/Service/SA | k8s 资源 | kubelet |

### 1.4 业务分支、异常表现、重复操作与边界

| 分支 | 表现 |
|---|---|
| postgres 未就绪就启动 kestra | **不会发生**——`depends_on.condition: service_healthy` 会阻塞 |
| 换镜像版本 | compose 写死 `kestra/kestra:latest` + `pull_policy: always`，`docker compose pull` 后 up 即更新 |
| 停止不干净 | 默认宽限 5m，compose 给了 6m；`docker compose down` 会等，不会立刻 SIGKILL |
| 想不开 worker（只当 webserver） | `server standalone --worker-thread 0` |
| 本地无 Docker 的裸机跑 | `make start-standalone-local`（H2 内存后端）/ `make start-standalone-postgres`（compose-ci 起 pg + 后台起 jar） |
| helm 分布式 | 依次开 `deployments.webserver/executor/indexer/scheduler/worker/controller.enabled: true`，关掉 `standalone.enabled` |

### 1.5 一次真实操作示例

```bash
# 形态一：compose 一键
docker compose -f docker-compose.yml up -d
docker compose -f docker-compose.yml ps          # 两服务 Up (healthy)
curl -s -o /dev/null -w "%{http_code}\n" http://localhost:8080   # 200 = 就绪

# 形态二：裸机 standalone（先 make install 出 ~/.kestra/current/bin/kestra）
make start-standalone-local
make health                                       # 轮询 8080 到 200
make kill                                         # kill java 进程 + compose-ci down

# 形态三：helm
helm install kestra ./charts/kestra \
  --set image.repository=ghcr.io/kestra-io/kestra \
  --set image.tag=2.2.0 \
  --set 'configurations.application.kestra.repository.type=postgres' \
  --set 'configurations.application.datasources.postgres.url=jdbc:postgresql://...:5432/kestra'
```

> 已实测：`server local`（等价的单 JVM 启动，见 05 篇 §3）4 秒就绪、`/ping` 200。本机 docker daemon 可用但未拉镜像，故 `docker compose up` / `make start-standalone-postgres` 未执行。`curl` 判定逻辑取自 `Makefile:117` 的 `make health`。

### 1.6 边界、非目标与验收表现

- **验收信号**：`GET :8080` = 200；管理端口 8081 **默认不暴露**（`docker-compose.yml:63-66` 注释：该端口无鉴权、含敏感信息）。
- 本篇不覆盖：EE 多租户参数、证书/TLS、PV 持久化规划、`workerGroups`（EE only）。

---

## 2. 开发视角：当前代码怎样实现

### 2.1 实现地图

| 角色 | 文件 · 符号 |
|---|---|
| 服务器命令树 | `cli/src/main/java/io/kestra/cli/commands/servers/ServerCommand.java` · 子命令 7 个 |
| standalone 入口 | `cli/src/main/java/io/kestra/cli/commands/servers/StandAloneCommand.java:42` · `class StandAloneCommand extends AbstractServerCommand` |
| 本地开发入口 | `cli/src/main/java/io/kestra/cli/commands/servers/LocalCommand.java:19` · `extends StandAloneCommand` |
| 角色枚举 | `core/src/main/java/io/kestra/core/models/ServerType.java` · 7 值 |
| compose 单文件 | `docker-compose.yml:22-69` · `services.kestra` |
| 本地启动编排 | `Makefile:178` · `start-standalone-postgres` / `:189` · `start-standalone-local` |
| helm 形态开关 | `charts/kestra/values.yaml:216-280` · `deployments.*` |

### 2.2 技术前置条件

| 项 | 值 | 证据 |
|---|---|---|
| compose Kestra 镜像 | `kestra/kestra:latest` + `pull_policy: always` | `docker-compose.yml:23-24` |
| compose Postgres | `postgres:18`，库 `kestra`，`kestra/k3str4` | `:9-15` |
| 终止宽限 | 容器 `stop_grace_period: 6m`（Kestra 默认 5m） | `:26-27` |
| standalone worker 线程默认 | `Worker.defaultNumThreads()` = 8 × 处理器 | `StandAloneCommand.java:68` |
| helm standalone | `deployments.standalone.enabled: true` | `values.yaml:218-220` |
| helm dind | `dind.enabled: true`、`mode: rootless`、`docker:dind-rootless`、`--group=1000` | `:330-391` |
| helm 端口 | http 8080 / management 8081 / grpc 50051 | `:306-325` |
| 安装目录 | `KESTRA_HOME` 默认 `~/.kestra/current` | `Makefile:14` |

### 2.3 真实调用链与关键源码锚点

```text
kestra server standalone                     （可执行 jar 前缀 selfrun.sh → java -jar）
   │
   ▼
Kestra CLI (picocli) → ServerCommand
   │  @Command(name="server")，子命令：
   │  executor / indexer / scheduler / standalone / webserver / worker / controller / local
   │
   ├─▶ StandAloneCommand (cli/src/main/java/io/kestra/cli/commands/servers/StandAloneCommand.java:42)
   │      @CommandLine.Command(name = "standalone",
   │          description = "Start the standalone all-in-one server")
   │      └─▶ 注入 StandAloneRunner / LocalFlowRepositoryLoader / TenantIdSelectorService
   │
   └─▶ LocalCommand (cli/src/main/java/io/kestra/cli/commands/servers/LocalCommand.java:19)
          extends StandAloneCommand（`server local` 子命令）
```

| 参数 | 位置 | 语义 |
|---|---|---|
| `--flow-path` / `-f` | `StandAloneCommand.java:62-63` `+0` | 从目录加载 flow |
| `--worker-thread` | `StandAloneCommand.java:66-68` `+0` | 默认 `Worker.defaultNumThreads()`；0 = 不起 worker |
| `--ignore-executions` 等 6 个 troubleshooting 开关 | `:70-85` `+0` | `split = ","`，仅排障 |
| `--no-tutorials` | `:87-88` `+0` | 禁用自动加载 tutorial flow |
| `--tenant` | `:65-66` `+0` | EE 多租户加载 flow 用 |

**helm 侧的渲染链路**（`charts/kestra/templates/deployment.yaml:186-209`）：

| 键 | 渲染结果 |
|---|---|
| `deployments.<type>.workerThreads` | `--worker-thread=N`（standalone）或 `--thread=N`（其他） |
| `deployments.<type>.extraArgs` | 逐项追加到 command |
| `configurations.application` | ConfigMap → 挂 `/app/confs/_default.yml` |
| `MICRONAUT_CONFIG_FILES` | `kestra.micronautConfigFiles` 拼出的文件列表 |

### 2.4 字段、转换、状态与持久化

**容器启动后的配置落地顺序**（`selfrun.sh:3-12` + `docker-compose.yml:37-60`）：

```text
KESTRA_CONFIGURATION（YAML 字符串，compose 提供）
   │  非空时：
   ▼
写入 KESTRA_CONFIGURATION_PATH/application.yml     ← 默认 ./confs
   │
   ▼
export MICRONAUT_CONFIG_FILES="$KESTRA_CONFIGURATION_PATH/application.yml"
   │
   ▼
exec java -jar ... server standalone   →  Micronaut 读该文件
```

**卷与状态**（`docker-compose.yml:32-35`）：

| 挂载 | 内容 | 持久化要求 |
|---|---|---|
| `kestra-data:/app/storage` | `kestra.storage.type: local` 的存储根（`base-path: /app/storage`） | **必须持久**，丢了 flow 与 artifact |
| `/var/run/docker.sock:/var/run/docker.sock` | docker task 用宿主 Docker daemon | 宿主机 docker 必须先起 |
| `/tmp/kestra-wd:/tmp/kestra-wd` | `kestra.tasks.tmp-dir.path: /tmp/kestra-wd/tmp` | 可丢 |

### 2.5 分支、失败处理与必须保持的规则

| 规则 | 原因（证据） |
|---|---|
| kestra 必须在 postgres healthy 之后起 | `docker-compose.yml:67-69` 的 `condition: service_healthy` |
| 停止要等满宽限期 | `:26-27` 注释：默认 5m，需要多 1 分钟确保活跃任务跑完 |
| compose 用 root 只为开发 | `:28-30` 注释：基座镜像本身以 `kestra` 用户运行，但 Compose 实现需要 root 访问 docker socket |
| standalone 与分布式不能混 | 同一个库上同时跑 standalone 与 executor/worker 会导致重复调度；helm 默认只开 standalone |
| helm standalone 的 worker 参数名不同 | `deployment.yaml:192-196` 显式分支，standalone 是 `--worker-thread` |

### 2.6 开发图、配置表与异常对照表

| 现象 | 根因 | 处理 |
|---|---|---|
| kestra 容器 `Restarting`，日志报连不上 DB | 绕过了 healthcheck 依赖（改了 `depends_on`） | 恢复 `condition: service_healthy` |
| `command not found: kestra` | 用了非本仓库镜像、或没走 entrypoint | 确认 `ENTRYPOINT ["docker-entrypoint.sh"]` |
| docker task 失败 `Cannot connect to the Docker daemon` | 没挂 `/var/run/docker.sock` | 加回 compose 挂载 / helm 开 dind sidecar |
| 任务没执行，只有 UI | `--worker-thread 0` 被传了 | 去掉或给正数 |
| helm 里 worker 起不来 | standalone 的 `--worker-thread` 传给了 worker | worker 用 `--thread` |

---

## 3. 验证、缺口与后续修改

### 3.1 代码回核与生产实测记录

| 项 | 结果 |
|---|---|
| compose 两文件逐行回核 | ✅ `docker-compose.yml` 69 行、`docker-compose-ci.yml` 39 行 |
| standalone/local 入口类 | ✅ `StandAloneCommand.java` / `LocalCommand.java` 读毕 |
| helm values 全段 | ✅ image/common/configurations/serviceAccount/deployments/workerGroups/service/dind/ingress/extraManifests |
| helm deployment 容器段 | ✅ `:176-265` 读毕 |
| `docker compose up` 实测 | `[待运行验证]` 未执行（本机 docker daemon 可用；compose 需拉取 postgres/kestra 镜像，未做） |
| `helm template` 实测 | ✅ 同 02 篇：需 `--set configurations.application=...`（默认空被拒），给值后渲染通过、lint 0 failed |
| 启动耗时 | ✅ `server local` 4 秒就绪（本机 25.0.2，见 05 篇 §3）；compose 冷启动未实测 |

### 3.2 已知缺口和待验证事项

- `[待运行验证]` compose 冷启动到 8080 返回 200 的实际耗时。
- `[待运行验证]` `make start-standalone-postgres` 在真实 docker 环境下的完整日志（尤其 pg healthcheck 等待）。
- `[待运行验证]` helm chart 在真实集群的 readinessProbe/存活表现（`common.startupProbe/livenessProbe/readinessProbe` 为 values 覆盖项，默认值未在本篇穷举）。
- ✅ `server local` 已在 05 篇实跑（4 秒就绪、`/ping` 200），可作为 standalone 启动耗时的下界参考。

### 3.3 修改联动清单、源码索引与关联文档

- 改 `KESTRA_CONFIGURATION` 的键 → 见 `04-配置`；改 `kestra.storage.type` 会连带改 compose 的卷需求。
- 改 `ServerType` 或加子命令 → 必须同步改 `charts/kestra/templates/deployment.yaml` 的 `$type` 分支与 `--worker-thread/--thread` 映射。
- 关联：`01-代码编译`（jar 从哪来）、`02-产物生成`（镜像从哪来）、`04-配置`（配置键语义）。
