# 02 · 产物生成（jar 包 / Docker / Kubernetes）

> 状态：待复核生成稿
> 生成日期 / 核实日期：2026-12-28
> 基准提交：`adrian@89227f1aa11ec8b8918e580e0f8a24222e63b98c`
> 工作区：dirty（`docs/sourceReader/` 未跟踪，与本篇无关）
> 源码范围：`Makefile`、`Dockerfile`、`Dockerfile.base`、`docker/usr/local/bin/docker-entrypoint.sh`、`charts/kestra/`（Chart.yaml、values.yaml、templates/deployment.yaml）
> 生成方式：构建与部署资产静态分析（未真跑 docker build / helm，见 §3）

## 快速摘要

### 架构总览

一次 `make build-docker` 会产出**两个不同性质的产物**：①一个**可执行 jar**（`build/executable/kestra-2.2.0-SNAPSHOT`，自解压 fat jar）；②一个**Docker 镜像**（`kestra/kestra:2.2.0`，把那个 jar 拷成镜像里的 `/app/kestra`）。Kubernetes 侧不额外编译——**helm chart `charts/kestra` 只消费 Docker 镜像**，通过 `values.yaml` 的 `image.*` 指向它。

### 核心调用序列（逐步逻辑）

1. `make build-docker` → 依赖 `build-exec`（= `build-frontend` + `./gradlew executableJar`）→ 先有 jar。
2. `build-docker-from-exec`：`cp build/executable/* docker/app/kestra` → `docker build -f ./Dockerfile` → 镜像 `kestra/kestra:2.2.0`。
3. `Dockerfile` 基于 `ghcr.io/kestra-io/kestra-base:latest-slim`（该 base 镜像由 `Dockerfile.base` 单独构建，JRE 25 + Ubuntu 24.04 noble + 用户 UID 1000）。
4. k8s 部署：`helm install` 用 `charts/kestra`，容器 `command` 直接 `exec /app/kestra server <type>`，不跑 docker-entrypoint（见 2.5 易错点）。

### 易错点与边界条件

- **`Dockerfile.base` 故意钉死 Ubuntu 24.04 noble**（`:2-7` 注释）——`eclipse-temurin:25-jre` 不带后缀的 tag 会浮动到 26.04，其 Python 3.14 让 `amazon-ion` 无 cp314 wheel，pip 会退回源码编译而失败。**别把 `noble` 删掉**。
- **`Dockerfile` 的 `CMD ["--help"]` 是故意的**（`:17`）——镜像是"工具镜像"，默认不起服务；真正入口是 helm 的 `command: exec /app/kestra server ...`。
- k8s 侧 `deployments.standalone.enabled: true` 是**默认单进程模式**，`executor/indexer/scheduler/worker/controller` 默认全 `false`（分布式才开）。
- `Dockerfile` 会把**构建上下文里的 `./plugins/` 目录**拷进镜像（`:10`）；上下文里没这个目录就静默跳过（`|| true`）。

---

## 0. 结论速览

### 0.1 这项能力现在能做什么

把源码变成三种可分发形态：

| 形态 | 产物 | 生成命令 | 用途 |
|---|---|---|---|
| 可执行 jar | `build/executable/kestra-2.2.0-SNAPSHOT` | `make build-exec` | 单机直接跑 / helm 镜像基底 |
| 本地安装 | `~/.kestra/current/bin/kestra` | `make install` | 开发者本机调试 |
| Docker 镜像 | `kestra/kestra:2.2.0` | `make build-docker` | compose / k8s |

### 0.2 关键结论、适用范围与不做什么

| 结论 | 说明 |
|---|---|
| jar 是唯一后端产物 | Docker/k8s 都复用同一个 jar，没有第二条打包路径 |
| 镜像不重新编译 Java | `Dockerfile` 只 `COPY docker /`，jar 已在 `docker/app/kestra` |
| helm 不打包 | `charts/kestra` 是纯 manifest，产物是"镜像 + values" |
| 不做的事 | 不发布到 maven registry（`unpublishedModules` 见 `build.gradle`）、不构建 EE、不下载插件镜像层 |

---

## 1. 生产视角：实际怎么用、会得到什么

### 1.1 参与者、真实入口与前置条件

| 项 | 内容 |
|---|---|
| 操作者 | 构建者 / CI（`build-docker` 需要 Docker daemon） |
| 入口命令 | `make build-docker` / `make build-docker-from-exec` / `make install` |
| 前置条件 | JDK 25、Node ≥24/npm ≥11.7（jar 部分）；docker（镜像部分）；能拉 `ghcr.io/kestra-io/kestra-base:latest-slim` |
| 版本来源 | `VERSION` 由 `Makefile:16` 从 `gradle.properties` 的 `version=` 行提取、去掉 `-SNAPSHOT` 与空格 → `2.2.0` |

### 1.2 生产主流程图

```text
源码
 │
 ├─ make build-exec
 │    ├─ build-frontend → ui/build（vite）
 │    └─ ./gradlew executableJar --no-daemon --priority=normal
 │         └─ build/executable/kestra-2.2.0-SNAPSHOT   ◄── jar 产物
 │
 ├─ make install
 │    └─ cp 到 ~/.kestra/current/bin/kestra + mkdir plugins/flows/logs
 │
 └─ make build-docker
      └─ build-docker-from-exec
           ├─ cp build/executable/* docker/app/kestra && chmod +x
           ├─ docker build -f ./Dockerfile
           │    基底: ghcr.io/kestra-io/kestra-base:latest-slim
           │    COPY docker /  →  /app/kestra, /app/confs, /app/plugins, /app/secrets
           │    USER kestra   ENTRYPOINT docker-entrypoint.sh   CMD --help
           └─ 镜像 kestra/kestra:2.2.0   ◄── 镜像产物
                │
                ▼
      helm install kestra ./charts/kestra --set image.repository/tag=...
        → Deployment/Sts 容器 image=kestra/kestra:2.2.0
          command: exec /app/kestra server standalone --worker-thread=N
```

### 1.3 输入、处理环节、输出与接收方

| 环节 | 输入 | 处理 | 输出 | 接收方 |
|---|---|---|---|---|
| jar | 源码 + 依赖 | 见 01 篇 | `build/executable/kestra-2.2.0-SNAPSHOT` | docker 构建上下文 |
| 本地安装 | jar | `cp` + `chmod +x` + 建 4 个目录 | `~/.kestra/current/{bin,plugins,flows,logs}` | 本机 CLI / server |
| 镜像 | jar + `Dockerfile` + `./plugins/` | `docker build` | `kestra/kestra:2.2.0` | registry / helm |
| base 镜像 | `Dockerfile.base` | 单独 `docker build` | `kestra-base:latest-slim` | `Dockerfile` 的 `FROM` |
| helm 渲染 | `charts/kestra` + values | `helm template` | Deployment/StatefulSet/Svc/SA/Ingress | k8s API |

### 1.4 业务分支、异常表现、重复操作与边界

| 分支 | 表现 |
|---|---|
| 已装好 `node_modules` | 设 `SKIP_NPM_CI=true` 跳过 `npm ci`（`Makefile:47-50`），省数分钟 |
| 已有 CI 产物 jar | 直接 `make build-docker-from-exec`，**跳过前端与 Gradle**（`Makefile:98-99` 注释明说） |
| 构建上下文无 `plugins/` 目录 | `Dockerfile:10` 的 `\|\| true` 静默跳过，镜像里 `/app/plugins` 为空目录 |
| 无 `-SNAPSHOT` 版本 | `VERSION` 提取失败 → `make install-plugins` 会 `[ERROR] Kestra version could not be determined`（`Makefile:74-76`） |
| `docker compose -f docker-compose.yml`（非 CI 文件） | 拉**远端发布镜像** `kestra/kestra:latest`，与自建镜像无关 |
| 重复构建 | jar 受 Gradle 缓存保护；docker 靠 layer 缓存（`COPY docker /` 变则重建） |

### 1.5 一次真实操作示例

```bash
# 场景：自建带 Python 插件支持的开发镜像
cp build/executable/kestra-2.2.0-SNAPSHOT docker/app/kestra
chmod +x docker/app/kestra
docker build \
  --compress --rm -f ./Dockerfile \
  --build-arg="APT_PACKAGES=python3 python-is-python3 python3-pip curl jattach" \
  --build-arg="PYTHON_LIBRARIES=kestra" \
  -t kestra/kestra:2.2.0 ./
# 注意：上面两个 --build-arg 由 Dockerfile.base 消费（基座镜像构建时），
# 直接 docker build -f ./Dockerfile 时它们不被读取——因为 Dockerfile 里没有 ARG 声明。
# 要 Python 支持，需在构建 kestra-base 时传入。
```

> 以上命令逐字取自 `Makefile:103-109`。`[待运行验证]`：本机未执行 `docker build`（docker daemon 可用但未拉 `kestra-base` 镜像）；`helm template` 已实测（见 §3.1，需 `--set configurations.application=...`）。

### 1.6 边界、非目标与验收表现

- 本篇不含 **插件 jar**（`make clone-plugins`/`build-plugins` 是外部插件仓库流程，`PLUGIN_JARS_DIR` 默认 `$(pwd)/locals/plugins`）。
- 不含 **EE 镜像**（EE 在独立仓库）。
- 验收信号：`make health`（`Makefile:112-122`）轮询 `http://localhost:8080` 直到返回 200，打印 `Kestra is running (pid=...) 🚀`。

---

## 2. 开发视角：当前代码怎样实现

### 2.1 实现地图

| 角色 | 文件 · 符号 |
|---|---|
| 发布入口 | `Makefile:95` · `build-docker` / `:100` · `build-docker-from-exec` |
| 镜像定义 | `Dockerfile:1-17`（17 行，无 ARG 除 `BASE_IMAGE`） |
| 基座镜像 | `Dockerfile.base:1-39` · `FROM eclipse-temurin:25-jre-noble` |
| 容器入口 | `docker/usr/local/bin/docker-entrypoint.sh:5` · `exec /app/kestra "$@"` |
| k8s 编排 | `charts/kestra/templates/deployment.yaml:186-199` · `command` |
| 镜像引用 | `charts/kestra/values.yaml:12-20` · `image.repository/pullPolicy/tag` |

### 2.2 技术前置条件

| 项 | 值 | 证据 |
|---|---|---|
| 基座 JDK | `eclipse-temurin:25-jre-noble` | `Dockerfile.base:7` |
| 运行用户 | `kestra` UID/GID **1000** | `Dockerfile.base:16-18` |
| uv 版本 | 0.6.17 | `Dockerfile.base:9` |
| `BASE_IMAGE` | `ghcr.io/kestra-io/kestra-base:latest-slim` | `Dockerfile:1` |
| 容器 PATH | `/app/.venv/bin:$PATH` | `Dockerfile:4` |
| helm chart 版本 | `version: "0.0.0"`（发布流程填） | `charts/kestra/Chart.yaml:3` |
| 默认部署形态 | `deployments.standalone.enabled: true` | `values.yaml:218-220` |
| 服务端口 | http 8080 / management 8081 / grpc 50051 | `values.yaml:306-325` |

### 2.3 真实调用链与关键源码锚点

```text
make build-docker (Makefile:95)
   │
   ├─▶ build-exec (Makefile:52)
   │       ├─▶ build-frontend (Makefile:49)   → ui/build
   │       └─▶ ./gradlew -q executableJar --no-daemon --priority=normal
   │              └─▶ build/executable/kestra-2.2.0-SNAPSHOT
   │
   └─▶ build-docker-from-exec (Makefile:100)
           ├─▶ cp build/executable/* docker/app/kestra && chmod +x     (:101)
           └─▶ docker build --compress --rm -f ./Dockerfile ...        (:103-109)
                   └─▶ FROM ghcr.io/kestra-io/kestra-base:latest-slim (Dockerfile:2)
                       ├─▶ COPY --chown=kestra:kestra docker /          (Dockerfile:6)
                       ├─▶ mkdir -p /app/plugins && cp 上下文 plugins  (Dockerfile:8-11)
                       ├─▶ USER kestra                                 (Dockerfile:13)
                       ├─▶ ENTRYPOINT ["docker-entrypoint.sh"]         (Dockerfile:15)
                       └─▶ CMD ["--help"]                              (Dockerfile:17)
```

| 步骤 | 位置 | 代码里是什么 |
|---|---|---|
| jar → 镜像 | `Makefile:101` `+0` | `cp build/executable/* docker/app/kestra && chmod +x docker/app/kestra` |
| 镜像构建参数 | `Makefile:103-109` `+0` | `--compress --rm -f ./Dockerfile --build-arg="APT_PACKAGES=..." --build-arg="PYTHON_LIBRARIES=kestra" -t kestra/kestra:2.2.0 ./` |
| 运行时校验 JDK | `gradle/jar/selfrun.sh:3-12` `+0` | case 语句校验非 25 即 `exit 1`，打印 `[ERROR] Kestra require at least Java 25.` |
| 容器 command | `charts/kestra/templates/deployment.yaml:186-199` `+0` | `exec /app/kestra server {{ $type }} --worker-thread={{ N }}`（standalone 用 `--worker-thread`，其余用 `--thread`） |
| 配置文件挂载 | `charts/kestra/templates/deployment.yaml:247` `+0` | `_default.yml` / configmaps → `/app/confs/<key>` / secrets → `/app/secrets/<key>` |
| 环境变量注入 | `charts/kestra/templates/deployment.yaml:208-209` `+0` | `MICRONAUT_CONFIG_FILES` = `kestra.micronautConfigFiles`；`_JAVA_OPTIONS` = `kestra.jvmOpts` |

### 2.4 字段、转换、状态与持久化

**docker/app 目录 = 容器内的 `/`**（`Dockerfile:6` `COPY docker /`），三个 `.gitkeep` 占位目录在构建后即成为镜像里的固定路径：

| 容器路径 | 来源 | 用途 |
|---|---|---|
| `/app/kestra` | `docker/app/kestra`（Makefile 拷入的 jar） | 可执行 jar |
| `/app/confs/` | `docker/app/confs/.gitkeep` | 配置文件（helm 把 `_default.yml` 挂到这里） |
| `/app/plugins/` | `docker/app/plugins/.gitkeep` + 上下文 `./plugins/` | 插件 jar |
| `/app/secrets/` | `docker/app/secrets/.gitkeep` | 秘密文件 |
| `/app/.venv/bin` | 基座镜像的 uv venv | Python 插件运行时（`Dockerfile:4` 加进 PATH） |

**helm 侧的三种"配置进容器"方式**（`charts/kestra/templates/deployment.yaml:244-262`）：

| values 键 | 挂载点 | 机制 |
|---|---|---|
| `configurations.application` | `/app/confs/_default.yml`（subPath） | ConfigMap 单文件 |
| `configurations.configmaps[]` | `/app/confs/<key>` | 外部 ConfigMap |
| `configurations.secrets[]` | `/app/secrets/<key>` | 外部 Secret |

`MICRONAUT_CONFIG_FILES` 把这些路径拼成 Micronaut 的配置文件列表，容器因此**不用** `KESTRA_CONFIGURATION` 内联字符串——那是 compose 那条路的做法（见 04 篇）。

### 2.5 分支、失败处理与必须保持的规则

| 规则 | 原因（证据） |
|---|---|
| 基座镜像钉死 `noble` | `Dockerfile.base:2-7` 注释：26.04 的 Python 3.14 让 `amazon-ion` 无 cp314 wheel → pip 退回源码编译失败 |
| `kestra` 用户钉 UID 1000 | `Dockerfile.base:12-18` 注释：24.04+ 基座自带 `ubuntu` 在 1000，`useradd` 会落到 1001；删 `ubuntu` 并钉 1000 让 helm rootless dind 的 `--group=1000`、`fsGroup`、PVC 属主继续成立 |
| `COPY --chown=kestra:kestra` | 否则 `USER kestra`（`Dockerfile:13`）读不到 jar |
| `CMD ["--help"]` | 镜像是工具镜像，`helm` 用 `command:` 覆盖 `ENTRYPOINT+CMD` |
| standalone 用 `--worker-thread`、其他用 `--thread` | `deployment.yaml:192-196` 的 `{{- if eq $type "standalone" }}` 分支 |

### 2.6 开发图、配置表与异常对照表

| 现象 | 根因 | 处理 |
|---|---|---|
| `docker build` 报 `executable not found: docker/app/kestra` | 没先跑 `make build-exec` | 先出 jar |
| 容器起来但 `[ERROR] Kestra require at least Java 25.` | 基座镜像不是 JRE 25（自改了 `Dockerfile.base`） | 用 `eclipse-temurin:25-jre-noble` |
| helm 渲染出镜像 tag 是 `0.0.0` | `image.tag` 为空 → 回落 `Chart.AppVersion`（也是 `0.0.0`） | `--set image.tag=<真实版本>` |
| 插件不在镜像里 | 上下文没有 `./plugins/` | 建该目录并把 jar 放进去，或改用 helm 的 `extraVolumes` |

---

## 3. 验证、缺口与后续修改

### 3.1 代码回核与生产实测记录

| 项 | 结果 |
|---|---|
| Makefile 全量回核 | ✅ 275 行逐行读毕 |
| Dockerfile / Dockerfile.base | ✅ 17 行 / 39 行逐行读毕 |
| helm templates/deployment.yaml 容器段 | ✅ `:176-265` 读毕 |
| values.yaml 顶层键与六组 | ✅ image/common/configurations/serviceAccount/deployments/workerGroups/service/dind/ingress/extraManifests |
| `docker build` 实测 | `[待运行验证]` 本机 docker daemon 可用但未执行 `make build-docker`（需拉取 `kestra-base` 基础镜像） |
| `helm template` 实测 | ✅ `helm template kestra charts/kestra` 需先给 `configurations.application`（默认空 map 被 checks.yaml 拒绝，见下）；给 `--set configurations.application=test --set ingress.enabled=true` 后渲染 5 资源（ServiceAccount/ConfigMap/Deployment/Service/Ingress），`helm lint` 0 failed |
| 镜像大小 | `[待运行验证]` |

### 3.2 已知缺口和待验证事项

- `[待运行验证]` `make build-docker` 端到端耗时与镜像层数。
- `[待运行验证]` `ghcr.io/kestra-io/kestra-base:latest-slim` 当前是否有 Python 层（本篇只确认 `WITH_PYTHON` 构建开关存在，未拉镜像验证）。
- ✅ `helm template` 已实测：**默认 `configurations.application={}` 会导致渲染失败**（`checks.yaml:25` 要求 application/configmaps/secrets 至少一个非空），所以纯 `helm template` 不带 `--set configurations.application=...` 会报错；带值后 5 资源可渲染、lint 通过。

### 3.3 修改联动清单、源码索引与关联文档

- 改 `Dockerfile.base` 的用户 UID → 必须同步改 `charts/kestra/values.yaml` 的 `dind.base.rootless.securityContext.runAsUser/runAsGroup` 与 `args: --group=1000`。
- 改 `VERSION` 提取逻辑（`Makefile:16`）→ 镜像 tag、`install-plugins` 的 API 查询版本、helm `appVersion` 三处联动。
- 关联：`01-代码编译`（jar 从哪来）、`03-部署`（镜像怎么跑）、`04-配置`（`/app/confs` 里的文件怎么生效）。
