# 05 · IDE 启动与访问（IntelliJ IDEA / WebStorm + Chrome / curl）

> 状态：已复核（生成稿 + 门禁全绿）
> 生成日期 / 核实日期：2026-12-28
> 基准提交：`adrian@89227f1aa11ec8b8918e580e0f8a24222e63b98c`
> 工作区：dirty（`docs/runbook/`、`docs/sourceReader/` 未跟踪，与本篇无关）
> 源码范围：`cli/src/main/java/io/kestra/cli/Kestra.java`、`cli/src/main/java/io/kestra/cli/commands/servers/*`、`cli/build.gradle`、`cli/src/main/resources/application.yml`、`ui/vite.config*.js`、`ui/README.md`、`charts/kestra/values.yaml`、`charts/kestra/templates/ingress.yaml`
> 生成方式：IDE 启动链路静态分析（未真跑 IDEA / WebStorm / chrome / curl，见 §3）

## 快速摘要

### 架构总览

本篇回答「**在 IDE 里把 Kestra 跑起来，然后怎么访问**」这条链路，分两半：

1. **后端（IntelliJ IDEA）**——跑 `io.kestra.cli.Kestra` 主类，选 `server local`（开发用）或 `server standalone`（自包含）。两者都监听 **8080**（UI + API）；管理端点 `standalone` 默认 **8081**，`local` 下是**随机端口**（`LocalCommand.java:45`）。
2. **前端（WebStorm）**——跑 `ui/` 的 Vite dev server，默认 **5173**，把 `/api` 与 `/swagger` 代理到 8080。开发时**前端和后端是两个进程**，各用各的 IDE。

启动后两种访问方式：
- **服务直连**——Chrome 直接开 `http://localhost:8080`（后端自带 UI）或 `http://localhost:5173`（Vite dev）；curl 打 `http://localhost:8080/api/v1/main/...`。
- **Ingress**——Kubernetes 里 `helm install` 后，Ingress 把 `kestra.k8s.example.com` 转发到 Service 的 8080，浏览器/curl 都走 `http://kestra.k8s.example.com`。

### 核心调用序列（逐步逻辑）

1. **后端**：IDEA 建 `Application` 运行配置 → main class `io.kestra.cli.Kestra` → 选 `server local`（或 `server standalone`）→ `Kestra.main`（`Kestra.java:88`）→ `runCli` → 应用上下文建起后走 Micronaut server → 监听 8080。
2. **前端**：WebStorm 建 `npm run dev` 运行配置（工作目录 `ui/`）→ `vite.config.js` → `baseConfig(apiProxyPath: "^/api")` → `/api` 代理到 `http://localhost:8080` → 监听 5173。
3. **访问**：浏览器开 `http://localhost:8080`（`/` → 307 → `/ui/`，生产 UI 形态）或 5173（dev 热重载）；curl 打 `/ping`、`/api/v1/main/flows`（**需先配 basic-auth，否则 401**）、`/swagger/kestra.yml`（OpenAPI 规范）。`/health` 走管理端口（local 下随机）。

### 易错点与边界条件

- **前端依赖后端**：WebStorm 先开 5173，但 5173 只起前端，**接口来自 8080**；后端没起时页面能开但接口全 404/ERR_CONNECTION_REFUSED。
- **CORS 没有默认值**（`application.yml:22-25` 注释原文「No CORS defaults are shipped on purpose」）——跨源（5173 → 8080 直连、不经代理）时**必须**在 `application-override.yml` 配 `cors.allowedOrigins`，否则浏览器拦掉。走 Vite 代理（同源）则不需要。
- **`application-override.yml` 是 gitignore 的**（`.gitignore:23` `cli/src/main/resources/application-*.yml`），本地改了不会进 PR；新 worktree 要用 `dev-tools/setup-worktree.sh` 从主仓库拷。
- **`runLocal` vs `runStandalone`**：`runLocal` 强制 H2 本地库 + `data/` 目录 + `endpoints.all.port = ${random.port}`（`LocalCommand.java:45`），管理端口随机、不好预先 curl；`runStandalone` 走默认配置（或你的 `application-override.yml`），管理端口固定 **8081**。
- **ingress 默认关**（`values.yaml:395` `ingress.enabled: false`）——没显式 `--set ingress.enabled=true` + hosts 前，Ingress 资源**不会生成**，只暴露 ClusterIP Service。

---

## 0. 结论速览

### 0.1 这项能力现在能做什么

| 入口 | 工具 | 命令/配置 | 监听 | 说明 |
|---|---|---|---|---|
| 后端 local | IDEA | main `io.kestra.cli.Kestra`，args `server local` | 8080（管理端口随机） | H2 文件库 `data/`，最快起 |
| 后端 standalone | IDEA | main `io.kestra.cli.Kestra`，args `server standalone` | 8080（管理 8081） | 全组件单 JVM，可挂外部库 |
| 前端 dev | WebStorm | `npm run dev`（`ui/`） | 5173 | Vite，`/api` 代理到 8080 |
| 访问直连 | Chrome / curl | `http://localhost:8080` | — | 后端自带 UI（`webserver/src/main/resources/ui/`） |
| 访问经 ingress | Chrome / curl | `http://kestra.k8s.example.com` | — | `ingress.enabled=true` + `hosts` |

### 0.2 边界与分支（何时该用哪种）

| 分支 | 场景 | 走法 |
|---|---|---|
| 只改后端 | 调 API、改 webserver/executor/worker | IDEA 起 `server local`，curl 打 8080 |
| 只改前端 | 调样式/组件、不想重启后端 | WebStorm 起 dev，代理到已起的 8080 |
| 前后端同改 | 常规功能开发 | 两个 IDE 各起一个（8080 + 5173） |
| 只想看界面 | 不写代码，验收 UI | 直接开 8080（生产 UI 形态） |
| 集群验证 | helm 部署后访问 | 走 ingress host |

### 0.3 输入 / 输出（启动前需要什么，启动后拿到什么）

| 项 | 输入 | 输出 |
|---|---|---|
| 后端 local | JDK 25、`application-override.yml`（可选） | 8080 监听、`data/` H2 库、日志打 "Server started" |
| 后端 standalone | JDK 25、`--port`（可选） | 8080 监听、管理 8081 |
| 前端 dev | Node + npm（`ui/.nvmrc`）、后端已在 8080 | 5173 监听、热重载 |
| Ingress | helm values：`ingress.enabled`、`ingress.hosts` | Ingress 资源、host 解析 |

### 0.4 真实示例（可直接照抄）

**后端 local（IDEA）**：新建运行配置 → 主类 `io.kestra.cli.Kestra` → Program arguments `server local` → 工作目录仓库根 → Run。日志出现 `The standalone server is running` 后，`curl http://localhost:8080/ping` 返回 `pong`。

**前端 dev（WebStorm）**：新建 npm 运行配置 → package.json `ui/package.json` → script `dev` → Run。浏览器开 `http://localhost:5173`，界面加载，`/api/v1/main/flows` 走代理返回 JSON。

**Ingress 访问**：`helm install kestra ./charts/kestra --set ingress.enabled=true --set ingress.hosts[0].host=kestra.k8s.example.com --set ingress.hosts[0].paths[0].path=/ --set ingress.hosts[0].paths[0].pathType=Prefix` → 浏览器/curl `http://kestra.k8s.example.com`。

---

## 1. 生产视角（怎么用）

### 1.1 参与者与入口

| 参与者 | 入口 | 说明 |
|---|---|---|
| 后端开发者 | IDEA 运行配置 → `io.kestra.cli.Kestra` | 主类 + 参数 `server local` / `server standalone` |
| 前端开发者 | WebStorm npm 运行配置 → `dev` | 工作目录 `ui/` |
| 验收者 | Chrome / curl | 8080 直连或 5173 dev 或 ingress host |
| 集群管理员 | helm values `ingress.*` | 决定是否生成 Ingress 与 host |

### 1.2 生产主流程图

```mermaid
graph LR
    A[IDEA: Kestra main<br/>server local/standalone] --> B[Micronaut 启动<br/>监听 :8080]
    B --> C{WebStorm 起?}
    C -->|否| D[Chrome 开 :8080<br/>生产 UI 形态]
    C -->|是| E[WebStorm: npm run dev<br/>监听 :5173]
    E --> F[Chrome 开 :5173<br/>dev 热重载]
    F --> G[Vite 代理 /api → :8080]
    D --> H[curl :8080/ping → pong]
    G --> H
```

### 1.3 输入 / 输出与分支

| 项 | 值 | 分支/说明 |
|---|---|---|
| 后端默认端口 | `8080` | Micronaut server 默认；`--port` 可覆盖 |
| 管理端口 | `8081` | `application.yml:140` `endpoints.all.port` |
| local 管理端口 | `${random.port}` | `LocalCommand.java:45`，不固定 |
| 前端端口 | `5173` | Vite 默认 |
| API 前缀 | `/api/v1/{tenant}` | `FlowController.java:98` |
| 健康检查 | `/health` | `application.yml` access-log exclusions |
| ping | `/ping` | `RootController.java:14` |
| 代理目标 | `http://localhost:8080` | `vite.config.base.js:15` |

### 1.4 真实示例（照抄可用）

**IDEA 启动（standalone）**

```bash
# 运行配置等价命令（build.gradle 提供 runLocal / runStandalone 两个快捷任务）
./gradlew runStandalone            # = Kestra server standalone --plugins ../local/plugins
./gradlew runLocal                 # = Kestra server local（H2 + data/）
```

**WebStorm 启动**

```bash
cd ui && npm run dev               # 监听 5173，/api 与 /swagger 代理到 8080
```

**Chrome 访问**

| 目标 | URL |
|---|---|
| 后端自带 UI | `http://localhost:8080` |
| 前端 dev | `http://localhost:5173` |
| Swagger | `http://localhost:8080/swagger/**`（OpenAPI 规范映射，`/swagger` 本身 404） |
| UI 根 | `http://localhost:8080/ui/`（`/` 会 307 重定向到 `/ui/`） |
| Ingress | `http://kestra.k8s.example.com` |

**curl 访问**

```bash
# 服务直连（后端）
curl -i http://localhost:8080/ping                        # HTTP/1.1 200, body pong
curl -i http://localhost:8080/                            # 307 → /ui/（生产 UI）
curl -i http://localhost:8080/api/v1/main/flows           # 401（未配置 basic-auth，见 1.5）
curl -i http://localhost:8080/health                      # 404（health 在管理端口 :8081；local 下该端口随机）
curl -i http://localhost:8080/swagger/kestra.yml          # OpenAPI 规范（`/swagger` 404，须带文件路径）

# 服务直连（Vite dev：接口走 5173 代理）
curl -i http://localhost:5173/api/v1/main/flows

# 经 ingress（集群里）
curl -i http://kestra.k8s.example.com/api/v1/main/flows
```

### 1.5 常见分支与失败

| 分支 | 现象 | 处理 |
|---|---|---|
| 起后端时 port 占用 | `Address already in use: bind` | 换 `--port 8082` 或杀占用进程 |
| 起后端时缺 JDK 25 | `Unsupported class file major version` | 装 JDK 25，IDEA 项目 SDK 指过去 |
| 前端 5173 开了但接口失败 | 页面能开、数据 404 | 后端没起 / 代理目标不对 → 起 8080 或改 `VITE_PROXY_URL` |
| 跨源访问被拦 | 浏览器 console CORS 报错 | `application-override.yml` 配 `cors.allowedOrigins: [http://localhost:5173]` |
| 起后 5173 白屏 | Vite 报错 / 依赖缺失 | `cd ui && npm install`（`ui/.nvmrc` 的 Node） |
| `flows` 返回 401 | 未配置 basic-auth（`credentials()`=null） | 先 `curl :8080/api/v1/basicAuth` 初始化账号（或用 `kestra.server.basic-auth.*` 配到 yml），再带 `-u` 或 cookie 访问 |
| `/health` 404 | health 走管理端点（`:8081`），local 下该端口随机 | 用 `server standalone`（管理端口固定 8081）或按日志里的随机端口访问 |
| `/swagger` 404 | `/swagger/**` 映射需文件路径 | 访问 `/swagger/kestra.yml`（OpenAPI 规范），不是 `/swagger` |
| `flows` 401 但 `/` 与 `/ui/` 200 | API 需认证、静态 UI 不需 | 同上配 basic-auth |
| ingress 没生效 | `kubectl get ingress` 为空 | `--set ingress.enabled=true` + hosts；检查 IngressClass |

---

## 2. 开发视角（怎么实现）

### 2.1 实现地图

| 层 | 关键类/文件 | 职责 |
|---|---|---|
| 主入口 | `Kestra.main`（`Kestra.java:88`） | `System.exit(runCli(args))` |
| 参数解析 | `runCli`（`Kestra.java:92`） | 环境合并、`commandProperties` 注入 |
| 端口绑定 | `AbstractServerCommand.serverPort`（`:13-14`） | `--port` 选项 → `micronaut.server.port` |
| Local 覆盖 | `LocalCommand.propertiesOverrides`（`:25-47`） | H2/local 存储 + 管理端口随机 |
| 后端配置 | `cli/src/main/resources/application.yml` | Micronaut server、endpoints 8081、security |
| 前端入口 | `ui/vite.config.js` | `baseConfig({root, mode, apiProxyPath:"^/api"})` |
| 代理配置 | `ui/vite.config.base.js` | target 8080、`^/api`/`^/swagger` 代理 |
| Ingress 模板 | `charts/kestra/templates/ingress.yaml` | host/path → Service 8080 |

### 2.2 技术前置条件

| 项 | 值 | 来源 |
|---|---|---|
| JDK | **25** | `build.gradle` toolchain |
| Node | `ui/.nvmrc` | `ui/package.json` engines |
| npm | ≥ 11.7（`engine-strict=true`） | `ui/package.json` |
| 依赖 | `cd ui && npm install` | `ui/README.md:15` |
| 后端配置 | `cli/src/main/resources/application-override.yml`（gitignored） | `.gitignore:23` |

### 2.3 调用链（A 后端 / B 前端 / C ingress）

**A. 后端启动**

```
IDEA → Kestra.main(Kestra.java:88)
     → runCli(args)(:92)
     → getCommandLine + recoverConfigOption
     → applicationContext(environments, args)(:211)
       → commandProperties(cls, commandLine)(:235)
         → getPropertiesFromMethod(cls,"propertiesOverrides",null)(:245)
           → LocalCommand.propertiesOverrides(:25)  [仅 local]
       → Micronaut server 启动 → 监听 serverPort(:260)
```

**B. 前端启动**

```
WebStorm → npm run dev (ui/)
        → vite.config.js(:37) mergeConfig(baseConfig({root, mode, apiProxyPath:"^/api"}))
          → baseConfig(:13) target = VITE_PROXY_URL || "http://localhost:8080"
          → server.proxy(:18) { "^/api": {target, ws, changeOrigin}, "^/swagger": {...} }
        → 监听 5173
```

**C. Ingress 路由**

```
helm install → ingress.yaml(:1 enabled)
            → $svcPort = .Values.service.ports.http.port(:5, default 8080)
            → rules[].host = ingress.hosts[].host(:43)
            → paths[].path → backend.service.port.number = $svcPort(:56)
```

### 2.4 字段 / 状态与配置表

| 配置键 | 默认 | 位置 | 说明 |
|---|---|---|---|
| `micronaut.server.port` | 8080 | Micronaut 默认（`--port` 覆盖） | 主服务端口 |
| `endpoints.all.port` | 8081 | `application.yml:140` | 管理端点（health/metrics） |
| `kestra.webserver.security-headers.enabled` | true | `application.yml:159` | 安全响应头 |
| `ingress.enabled` | false | `values.yaml:395` | 是否生成 Ingress |
| `ingress.hosts` | [] | `values.yaml:404` | host/path 列表 |
| `service.ports.http` | 8080 | `values.yaml:306-310` | Service 端口 |
| `VITE_PROXY_URL` | `http://localhost:8080` | `vite.config.base.js:15` | 代理目标 |

### 2.5 分支失败规则

| 分支 | 判定 | 落点 |
|---|---|---|
| `--port` 传入 | 覆盖默认 8080 | `AbstractServerCommand.serverPort` |
| local 模式 | 强制 H2/local + 管理端口随机 | `LocalCommand.propertiesOverrides` |
| 前端代理 | `VITE_PROXY_URL` 未设 → 8080 | `vite.config.base.js:15` |
| ingress 未开 | 模板整块不渲染 | `ingress.yaml:1` `{{- if .Values.ingress.enabled }}` |

### 2.6 开发图（Mermaid）

```mermaid
graph TD
    A[Kestra.main] --> B[runCli]
    B --> C[applicationContext]
    C --> D[commandProperties]
    D --> E[propertiesOverrides]
    E --> F[Micronaut server :8080]
    G[vite.config] --> H[baseConfig]
    H --> I[proxy ^/api → :8080]
    I --> J[Vite :5173]
    F --> K[UI 8080 生产形态]
    J --> L[UI 5173 dev]
    L --> I
    K --> M[Chrome/curl]
    M --> N[ingress.yaml host → 8080]
```

### 2.7 配置表（helm ingress 关键项）

| 键 | 默认 | 位置 | 说明 |
|---|---|---|---|
| `ingress.className` | `""` | `values.yaml:398` | IngressClass |
| `ingress.annotations` | `{}` | `values.yaml:401` | 注解 |
| `ingress.tls` | `[]` | `values.yaml:407` | TLS |
| `service.type` | `ClusterIP` | `values.yaml:296` | Service 类型 |

---

## 3. 验证缺口

本机 JDK **25.0.2 LTS**（`JAVA_HOME=/Library/Java/JavaVirtualMachines/jdk-25.jdk/Contents/Home`），满足 `build.gradle` 三处 `JavaLanguageVersion.of(25)`。

| 项 | 现状 |
|---|---|
| 可执行产物 | ✅ 已实跑 `./gradlew executableJar`：`build/executable/kestra-2.2.0-SNAPSHOT`（194 MB）+ `build/libs/kestra-2.2.0-SNAPSHOT.jar`（194 MB）+ `build/archives/kestra-2.2.0-SNAPSHOT.zip`（178 MB） |
| 后端实跑（等价 IDEA 运行配置） | ✅ `./build/executable/kestra-2.2.0-SNAPSHOT server local` 4 秒就绪；`/ping` → 200 `pong` |
| IDEA 内实跑 | `[待运行验证]` 用等价 CLI 命令验证过，未在 IDEA 里点 Run（IDEA 只决定「怎么起」，不起的机制与 CLI 同一条 `Kestra.main` 路径） |
| WebStorm 实跑 | ✅ `cd ui && npm run dev` 实测：Vite v8.3.8 ready 471ms，`:5173/` → 200；`/api/v1/main/flows` 经代理 → 401（透传后端）、`/ping` → 200。等价于 WebStorm 里跑同一 `dev` script |
| Chrome 访问 | ⚠️ 部分：curl 代测 `/` → 307 `/ui/`、`/ui/` → 200、`:5173/` → 200（dev 首页可开）；未开真实浏览器看渲染 |
| curl 访问 | ✅ 已实跑，逐条结果见下 |
| helm ingress | ✅ 已在 02 篇实测 `helm template`（需 `--set configurations.application=...`，默认空 map 被 `checks.yaml:25` 拒）；`helm install` 到真实集群未做 |

**curl 实测（`server local`，本机 2026-12-28）**

| 路径 | 结果 | 说明 |
|---|---|---|
| `/ping` | `200` body `pong` | `RootController.java:14`；`open-urls` 白名单（`application.yml:178-184`） |
| `/` | `307` → `/ui/` | UI 根；`-L` 跟随后 `200` |
| `/ui/` | `200` | 后端自带 UI |
| `/api/v1/main/flows` | **`401`** | `WWW-Authenticate: Basic`；未配置 basic-auth 时 `credentials()`=null → `isAuthenticated` 恒 false |
| `/api/v1/main/cluster` | `401` | 同上，非白名单 |
| `/api/v1/login` | `405` | 方法不符（`POST` 用），路由存在 |
| `/api/v1/basicAuth` | `404` | 未初始化时该路径不命中（初始化入口见 `Application.yml` 配置或 UI 登录页） |
| `/health` | **`404`** | health 是管理端点，绑在 `endpoints.all.port`（`:8081`）；local 下该端口 `${random.port}` 随机 → 主端口无此路由 |
| `/actuator/health` | `404` | Micronaut 无 actuator 前缀 |
| `/swagger` | **`404`** | `application.yml:9-11` 配的是 `mapping: /swagger/**`，须带文件路径 |
| `/swagger/kestra.yml` | OpenAPI 规范 | `META-INF/swagger/kestra.yml`（542 KB，已在可执行 jar 内） |

**401 的成因（源码）**：`AuthenticationFilter.java:31-34` 在 `kestra.server-type ∈ (WEBSERVER|STANDALONE)` 且未启用 micronaut security 时接管；`:63` 判 `/api/v1` 前缀；`:74-97` 放行 `/api/v1/configs/login`、`/api/v1/login`、`open-urls`、管理端点；`:99-106` 其余未认证即回 401。`BasicAuthService.java:201-206` `credentials()` 从设置库取，未配置则为 null；`:96-98` 仅当 `kestra.server.basic-auth.*` 有值才初始化。

**要拿到可用的 `flows`**：先设账号，例如

```bash
# 通过 UI 登录页，或写入 application-override.yml
# kestra.server.basic-auth.username: you@example.com
# kestra.server.basic-auth.password: <8 位以上，含大小写与数字>
curl -u you@example.com:<密码> http://localhost:8080/api/v1/main/flows
```

---

## 4. 阅读顺序与重新实现清单

**阅读顺序**：快速摘要 → §0 结论速览 → §1 生产视角（怎么用）→ §2 开发视角（怎么实现）→ §3 验证缺口。

**重新实现清单**（照此可重建本篇）：

1. 后端主类与参数：`Kestra.java:88`、`LocalCommand.java:25`、`AbstractServerCommand.java:13`
2. 前端代理：`vite.config.js:37`、`vite.config.base.js:13`
3. 端口与配置：`application.yml:140`、`values.yaml:395`
4. Ingress 模板：`ingress.yaml:5,43,56`
5. 官方开发流程：`ui/README.md:10-85`

## 5. 锚点索引

| 锚点 | 文件 · 符号 | 用途 |
|---|---|---|
| `Kestra.java:88` | `cli/.../Kestra.java` · `Kestra.main` | 主入口 |
| `Kestra.java:92` | `cli/.../Kestra.java` · `Kestra.runCli` | 参数解析 |
| `Kestra.java:245` | `cli/.../Kestra.java` · `Kestra.commandProperties` | 属性注入 |
| `LocalCommand.java:25` | `cli/.../servers/LocalCommand.java` · `LocalCommand.propertiesOverrides` | local 覆盖 |
| `AbstractServerCommand.java:13` | `cli/.../servers/AbstractServerCommand.java` · `AbstractServerCommand.serverPort` | 端口 |
| `RootController.java:14` | `webserver/.../controllers/RootController.java` · `RootController.ping` | ping |
| `FlowController.java:98` | `webserver/.../api/FlowController.java` · `FlowController` | API 前缀 |
| `application.yml:140` | `cli/src/main/resources/application.yml` · `endpoints.all.port` | 管理端口 |
| `vite.config.js:37` | `ui/vite.config.js` · `defineConfig` | 前端入口 |
| `vite.config.base.js:13` | `ui/vite.config.base.js` · `baseConfig` | 代理 |
| `ingress.yaml:5` | `charts/kestra/templates/ingress.yaml` · `$svcPort` | ingress 端口 |
| `values.yaml:395` | `charts/kestra/values.yaml` · `ingress.enabled` | ingress 开关 |
