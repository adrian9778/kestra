# 07 · API 与接口设计

> **定位**：第四层 · webserver 的控制器、路由、分页与鉴权。与 `02`（骨架）互补：02 说「有哪些模块」，本文说「HTTP 面长什么样、路由怎么组织、分页与鉴权怎么走」。
> **前提**：先读 `02`（骨架）、`05`（逐跳）再进本文。

---

## 快速摘要

### 架构总览（模块与依赖）

```
HTTP 客户端
   │
   ▼
@Controller("/api/v1/{tenant}/...")   ← webserver/controllers/api/*.java（34 个）
   │
   ▼
Controller 方法 ──▶ 仓库接口（ExecutionRepositoryInterface 等）
   │                     │
   │                     ▼
   │              RBAC 在仓库层强制（findById 走 ACL，findByIdWithoutAcl 绕过）
   │
   ▼
响应：PagedResults / CursorOrOffsetPagedResults / 单体 DTO
```

| 层 | 关键类 | 职责 |
|---|---|---|
| 路由基类 | `ApiController` | `/api` 基路径 + rapidoc 文档页 |
| 业务控制器 | `ExecutionController` / `FlowController` … | 34 个控制器，全部挂 `/api/v1/{tenant}/...` |
| 分页 | `PagedResults` / `CursorOrOffsetPagedResults` | offset 分页 vs 游标分页 |
| 鉴权 | 仓库层 `findById` vs `findByIdWithoutAcl` | RBAC 下沉到数据访问，**控制器无 `@Secured`** |

### 核心调用序列（逐步逻辑）

```
POST /api/v1/{tenant}/executions/{namespace}/{id}
  → ExecutionController.createExecution (L1067, @Post consumes=MULTIPART_FORM_DATA)
  → MultipartUtils.guard 包裹
  → doCreateExecution (L1080)
      ├─ tenantService.resolveTenant()           解析路径租户
      ├─ executionCreationService.findExecutableFlow  查 flow（RBAC 在此触发）
      ├─ 捕获 OTel Context.current()             跨线程传播认证
      ├─ flowInputOutput.readExecutionInputs     解析 inputs
      └─ executionCreationService.createCommand  校验+转命令
  → ExecutionService.create (CREATED 落库)
  → executionCommandQueue.emit(Create)          免锁命令
```

### 易错点与边界条件

- **34 个控制器全部走 `/api/v1/{tenant}/`**（多租户路径段），例外：`/api/v1/main/ai`（`AiController`）、`/api/v1/mcp`（`McpPlatformController`）、`/api/v1/plugins/`（`PluginController`）、`/api/v1/notifications`（`NotificationController`）、`/ui`（`UiController`）。
- **控制器上没有 `@Secured`/`@HasAnyPermission` 注解**：RBAC 在仓库层强制。`ExecutionRepositoryInterface.findById` 走 ACL，`findByIdWithoutAcl` 绕过（内部链路用）。
- `PagedResults` 的 `total` **总是必填**（offset 分页的前提是 store 知道总行数）；不知道总行数的 store（如外部日志库）用 `CursorOrOffsetPagedResults`，此时 `total` 可空、分页回退为不透明游标。
- 跨线程传播认证：`doCreateExecution` 在**进入响应式链之前**捕获 `Context.current()`（OTel）与 `PropagatedContext`——`flatMap` 可能切到 `boundedElastic` 线程，那里 `Context.current()` 会返回空根上下文。
- `ExecutionController` 单文件 **3584 行**、22 个 `@Get`，是最大控制器；`FlowController` 1155 行。

---

## 0. 结论速览

### 0.1 本文覆盖的能力面

| 能力 | 覆盖 | 本文位置 |
|---|---|---|
| 路由组织与 34 控制器 | ✅ | §1.1 / §2.6 |
| 分页（offset vs 游标） | ✅ | §1.2 / §2.4 |
| RBAC 强制点 | ✅ | §1.3 / §2.5 |
| 提交执行 HTTP 面 | ✅ | §1.4 / §2.3 |
| 文档（OpenAPI/rapidoc） | ✅ | §1.5 |

### 0.2 关键结论

| 结论 | 依据 |
|---|---|
| 路由统一 `/api/v1/{tenant}/<resource>` | §2.6 |
| RBAC 在仓库层，控制器零安全注解 | §2.5 |
| offset 分页 `total` 必填，游标分页 `total` 可空 | §2.4 |
| 认证上下文必须在响应式链前捕获 | §2.3 B 段 |

---

## 1. 生产视角：真实操作会得到什么

### 1.1 路由组织

34 个控制器（`webserver/src/main/java/io/kestra/webserver/controllers/api/`）。路由前缀分布：

| 前缀 | 控制器 | 说明 |
|---|---|---|
| `/api/v1/{tenant}/executions` | `ExecutionController` | 执行，3584 行，22 个 `@Get` |
| `/api/v1/{tenant}/flows` | `FlowController` | 流程，1155 行 |
| `/api/v1/{tenant}/triggers` | `TriggerController` | 触发器 |
| `/api/v1/{tenant}/namespaces` | `NamespaceController` / `NamespaceFileController` / `NamespaceSecretController` | 命名空间（三控制器共享前缀） |
| `/api/v1/{tenant}/logs` | `LogController` | 日志 |
| `/api/v1/{tenant}/outputs` | `OutputController` | 输出 |
| `/api/v1/{tenant}/kv` | `KVController`（前缀 `/api/v1/{tenant}`，子路径 `kv`） | KV 存储 |
| `/api/v1/{tenant}/secrets` | `SecretController` | 密钥 |
| `/api/v1/{tenant}/metrics` | `MetricController` | 指标 |
| `/api/v1/{tenant}/cluster` | `ClusterController` | 集群 |
| `/api/v1/{tenant}/dashboards` | `DashboardController` | 仪表盘 |
| `/api/v1/{tenant}/searchable_data` | `SearchableDataController` | 可搜索数据 |
| `/api/v1/{tenant}/ai/threads` | `AiAgentController` | AI 会话 |
| `/api/v1/main/ai` | `AiController` | AI（**非多租户**） |
| `/api/v1/{tenant}/ai/usage` | `AiUsageController` | AI 用量 |
| `/api/v1/mcp` | `McpPlatformController` | MCP 平台（非多租户） |
| `/api/v1/{tenant}/mcp-servers` | `McpServerController` | MCP 服务 |
| `/api/v1/{tenant}/mcp` | `McpToolController` | MCP 工具 |
| `/api/v1/{tenant}/concurrency-limit` | `ConcurrencyLimitController` | 并发限制 |
| `/api/v1/{tenant}/expressions` | `ExpressionController` | 表达式 |
| `/api/v1/{tenant}/blueprints/community` | `BlueprintController` | 蓝图 |
| `/api/v1/{tenant}/notifications` | `NotificationController`（`/api/v1/notifications`） | 通知 |
| `/api/v1/plugins/` | `PluginController` | 插件（非多租户） |
| `/api/v1/{tenant}/plugins` | `PluginEndpointController` | 插件端点 |
| `/api/v1` | `MiscController` | 杂项 |
| `/api` | `ApiController` | 基路径 + rapidoc |
| `/ui` | `UiController` | 前端入口 |

### 1.2 分页：offset vs 游标

**`PagedResults<T>`**（`webserver/src/main/java/io/kestra/webserver/responses/PagedResults.java` · `PagedResults` `+0`，L20）：offset 分页响应，`results` + `total` **都 `@NotNull`**。两个工厂：`of(ArrayListTotal<T>)` 与 `of(Page<T>)`（L40）。

**`CursorOrOffsetPagedResults<T>`**（`webserver/.../responses/CursorOrOffsetPagedResults.java` · `CursorOrOffsetPagedResults` `+0`，L23）：`results`（`@NotNull`）+ `total`（**可空**）+ `type`（`OFFSET`/`CURSOR`）+ `nextCursor`。store 不知总行数时走游标，客户端翻页直到拿到空页（**不是**看 `nextCursor` 是否为空）。

### 1.3 RBAC 强制点

**控制器层无安全注解**。`grep @Secured @HasAnyPermission` 在 `ExecutionController` 与 `FlowController` 均为 0 命中。RBAC 在仓库接口层：

| 方法 | 位置 | 语义 |
|---|---|---|
| `findById(tenantId, id)` | `ExecutionRepositoryInterface.findById` `+0`（`core/src/main/java/io/kestra/core/repositories/ExecutionRepositoryInterface.java`，L29） | **走 ACL**，默认 |
| `findByIdWithoutAcl(tenantId, id)` | 同上，L35 | 绕过 ACL（内部链路用，如 executor 消费命令） |

`ExecutionController` L1257 注释点明顺序约束：**「we load the flow here, this will trigger RBAC checks for FLOW permission! This MUST NOT be done before as a user with only execution permission should be able to access flow files.」**——先查执行（execution 权限），后查 flow（flow 权限），顺序反了会让只有 execution 权限的用户读不到 flow 文件。

### 1.4 提交执行的 HTTP 面

**`ExecutionController.createExecution`**（`webserver/src/main/java/io/kestra/webserver/controllers/api/ExecutionController.java` · `ExecutionController.createExecution` `+0`，L1067）：

```java
@Post(uri = "/{namespace}/{id}", consumes = MediaType.MULTIPART_FORM_DATA)
public Publisher<ExecutionResponse> createExecution(
    @PathVariable String namespace,
    @PathVariable String id,
    @Nullable @Body MultipartBody inputs,
    @Nullable @QueryValue @Format("MULTI") List<String> labels,
    @QueryValue(defaultValue = "false") Boolean wait,
    @QueryValue Optional<Integer> revision,
    @QueryValue Optional<ZonedDateTime> scheduleDate,
    @QueryValue Optional<String> breakpoints,
    @QueryValue Optional<ExecutionKind> kind)
```

返回 `Publisher<ExecutionResponse>`——`wait=true` 时是 SSE 流（见 `05` §2.3 A19），`wait=false` 时是单次 `ExecutionResponse`。

### 1.5 文档与基路径

**`ApiController`**（`webserver/.../controllers/api/ApiController.java` · `ApiController` `+0`，L11）：`@Controller("/api")`，提供 rapidoc HTML 页（`@Get @Hidden`），从 `${micronaut.server.context-path:}` 读基路径。Swagger 文件名 `kestra.yml`。

### 1.6 真实示例

```
POST http://localhost:8080/api/v1/main/executions/io.kestra/hello
Content-Type: multipart/form-data
  inputs[who]=world
  wait=false

HTTP/1.1 200 OK
{
  "id": "exec-uuid",
  "namespace": "io.kestra",
  "flowId": "hello",
  "state": { "current": "CREATED" },
  "url": "http://localhost:8080/api/v1/main/executions/io.kestra/hello/exec-uuid"
}
```

列表接口：

```
GET http://localhost:8080/api/v1/main/executions?page=1&size=20

HTTP/1.1 200 OK
{
  "results": [ ... ],
  "total": 42
}
```

---

## 2. 开发视角：代码怎么实现的

### 2.1 实现地图

| 层 | 类 | 文件 |
|---|---|---|
| 路由基类 | `ApiController` | `webserver/src/main/java/io/kestra/webserver/controllers/api/ApiController.java` |
| 执行 | `ExecutionController` | `webserver/src/main/java/io/kestra/webserver/controllers/api/ExecutionController.java` |
| 流程 | `FlowController` | `webserver/src/main/java/io/kestra/webserver/controllers/api/FlowController.java` |
| 分页 | `PagedResults` | `webserver/src/main/java/io/kestra/webserver/responses/PagedResults.java` |
| 分页 | `CursorOrOffsetPagedResults` | `webserver/src/main/java/io/kestra/webserver/responses/CursorOrOffsetPagedResults.java` |
| 仓库契约 | `ExecutionRepositoryInterface` | `core/src/main/java/io/kestra/core/repositories/ExecutionRepositoryInterface.java` |

### 2.2 技术前置条件

- **Micronaut `@Controller`**：路由用 `@Get`/`@Post`/`@Put`/`@Delete`/`@Patch` + `uri`。
- **多租户路径段**：`{tenant}` 由 `tenantService.resolveTenant()` 解析。
- **响应式**：控制器返回 `Mono`/`Publisher`，用 `flatMap` 串联；跨线程须显式传播上下文。
- **OpenAPI 3**：`@Operation`/`@ApiResponse`/`@Parameter` 注解生成 `kestra.yml`。

### 2.3 真实调用链（A 段主流程图 → B 段逐步讲解 → C 段锚点表）

#### A 段：主流程图

```mermaid
flowchart TD
    R1[HTTP 客户端] --> R2[ApiController /api 基路径]
    R2 --> R3[ExecutionController /api/v1/{tenant}/executions]
    R3 --> R4[createExecution L1067 @Post MULTIPART]
    R4 --> R5[MultipartUtils.guard 包裹]
    R5 --> R6[doCreateExecution L1080]
    R6 --> R7[tenantService.resolveTenant 解析租户]
    R7 --> R8[findExecutableFlow RBAC 触发]
    R8 --> R9[捕获 OTel Context + PropagatedContext]
    R9 --> R10[readExecutionInputs 解析 inputs]
    R10 --> R11[createCommand 校验+转命令]
    R11 --> R12[ExecutionService.create 落库]
    R12 --> R13{wait=true?}
    R13 -- 是 --> R14[SSE Flux 流]
    R13 -- 否 --> R15[单次 ExecutionResponse]
    R13 --> R16[列表接口 → PagedResults.of Page]
```

#### B 段：逐步讲解

**R2 基路径**

`ApiController`（L11）持有 `${micronaut.server.context-path:}` 解析后的 `basePath`，`getSwaggerFilename()` 返回 `kestra.yml`。rapidoc 页把 `spec-url` 指向 `getBasePath() + "/swagger/kestra.yml"`。

**R4 入口**

`createExecution`（L1067）用 `@Post(uri = "/{namespace}/{id}", consumes = MULTIPART_FORM_DATA)`。`@Format("MULTI")` 让 `labels` 支持重复 query 参数。`wait` 默认 `false`。

**R5 守卫**

`MultipartUtils.guard(inputs, callable)` 统一处理 multipart 的校验与异常包装。

**R6–R7 租户解析**

`tenantService.resolveTenant()` 从路径 `{tenant}` 段解析租户 id。多租户（EE）下必填，OSS 下单租户默认 `main`。

**R8 RBAC**

`findExecutableFlow` 内部走 `flowRepository.findById`，**这步触发 FLOW 权限检查**。顺序不可换：先 execution 后 flow。

**R9 上下文捕获**

```java
final Context otelContext = Context.current();
final PropagatedContext propagatedContext = PropagatedContext.getOrEmpty();
```

注释说明：`flatMap()` 可能切到 `boundedElastic` 线程，那里 `Context.current()` 返回空根上下文；Micronaut 的 `PropagatedContext` 携带 server request 与认证信息，CREATE 事件监听器要用它给执行归属作者。**必须在进入响应式链前捕获。**

**R11 命令转换**

`executionCreationService.createCommand(executable, executionId, ...)` → 返回 `Create` 命令（见 `05` §2.3 A3）。

**R13 wait 分支**

`wait=true` → 返回 SSE `Publisher<ExecutionResponse>`（`05` §2.3 A19，`ExecutionStreamingService.registerSubscriber`）。

**R16 列表分页**

列表接口返回 `PagedResults<ExecutionResponse>`，由 `of(Page<T>)`（L40）包装 Micronaut `Page`（总是有 `totalSize`）。

**updateTaskRunState 示例**

`ExecutionController.updateTaskRunState`（`@Post(uri = "/{executionId}/actions/state")`，L1679）：先 `executionRepository.findById` 取执行，`executionReplayService.controlFlowLive` + `controlFlowEnabled` 校验，再判 `execution.getState().canChangeStatus()`（= 终态且非 KILLED，见 `06` §2.4），否则抛 `ConflictException`；最后 `executionCommandQueue.emit(ChangeTaskRunState.from(...).withOperationId(...).withActor(...))`。

#### C 段：锚点表

| 符号 | 位置 | 这一步是什么 |
|---|---|---|
| `ApiController` `+0` | `webserver/src/main/java/io/kestra/webserver/controllers/api/ApiController.java` · `ApiController` `+0` | 路由基类 + rapidoc，L11 |
| `ExecutionController` `+0` | `webserver/src/main/java/io/kestra/webserver/controllers/api/ExecutionController.java` · `ExecutionController` `+0` | 执行控制器，3584 行，L181 |
| `ExecutionController.createExecution` `+0` | `webserver/src/main/java/io/kestra/webserver/controllers/api/ExecutionController.java` · `ExecutionController.createExecution` `+0` | 提交执行 HTTP 入口，L1067 |
| `ExecutionController.doCreateExecution` `+0` | `webserver/src/main/java/io/kestra/webserver/controllers/api/ExecutionController.java` · `ExecutionController.doCreateExecution` `+0` | 租户解析 + 命令转换 + SSE 分支，L1080 |
| `ExecutionController.updateTaskRunState` `+0` | `webserver/src/main/java/io/kestra/webserver/controllers/api/ExecutionController.java` · `ExecutionController.updateTaskRunState` `+0` | 改 taskRun 状态，`canChangeStatus` 判定，L1679 |
| `FlowController` `+0` | `webserver/src/main/java/io/kestra/webserver/controllers/api/FlowController.java` · `FlowController` `+0` | 流程控制器，1155 行，L100 |
| `PagedResults` `+0` | `webserver/src/main/java/io/kestra/webserver/responses/PagedResults.java` · `PagedResults` `+0` | offset 分页，`total` 必填，L20（`of(Page)` 工厂在 L40，`of(ArrayListTotal)` 在 L32） |
| `CursorOrOffsetPagedResults` `+0` | `webserver/src/main/java/io/kestra/webserver/responses/CursorOrOffsetPagedResults.java` · `CursorOrOffsetPagedResults` `+0` | 游标/offset 分页，`total` 可空，L23 |
| `ExecutionRepositoryInterface.findById` `+0` | `core/src/main/java/io/kestra/core/repositories/ExecutionRepositoryInterface.java` · `ExecutionRepositoryInterface.findById` `+0` | 走 ACL 的查询，L29 |

### 2.4 字段、状态与持久化

| 响应 | 字段 | 约束 | 持久化 |
|---|---|---|---|
| `PagedResults` | `results` + `total` | 都 `@NotNull` | 由 `ArrayListTotal`/`Page` 包装 |
| `CursorOrOffsetPagedResults` | `results` + `total` + `type` + `nextCursor` | `total` 可空 | store 知总数才填 |
| `ExecutionResponse` | `id`/`state`/`taskRunList`/`url`… | 继承 `ApiExecution` | 不持久化，响应 DTO |

### 2.5 分支、失败与必须保持的规则

**必须保持的规则**：

1. **RBAC 顺序不可换**：先 execution 后 flow，否则只有 execution 权限的用户读不到 flow 文件（L1257 注释）。
2. **上下文在响应式链前捕获**：`Context.current()` 与 `PropagatedContext` 必须在 `flatMap` 前取，否则切线程后丢认证。
3. **`total` 语义分两类**：offset 分页 `total` 必填；游标分页 `total` 可空，客户端靠空页判结束。
4. **`canChangeStatus()` 门控**：改 taskRun 状态要求执行已终态且非 KILLED，否则抛 `ConflictException`（HTTP 409）。
5. **控制器零安全注解**：不要在控制器上加 `@Secured`——RBAC 在仓库层，加了反而会绕过 `findById` 的 ACL 语义。

**失败传播路径**：

```
flow 不存在 ──▶ NoSuchElementException / FlowChecksFailedException ──▶ 404/422
canChangeStatus 为假 ──▶ ConflictException ──▶ 409
multipart 校验失败 ──▶ MultipartUtils.guard 包装 ──▶ 400
租户不匹配 ──▶ tenantService.resolveTenant 失败 ──▶ 404
```

### 2.6 开发图与配置表

| 配置 | 默认 | 作用 |
|---|---|---|
| `micronaut.server.context-path` | 空 | 基路径，`ApiController` 读它 |
| `micronaut.server.port` | `8080` | 监听端口 |
| `kestra.swagger.filename` | `kestra.yml` | OpenAPI 文件名 |

---

## 3. 验证、缺口与后续

### 3.1 代码回核与实测记录

| 验证项 | 方法 | 结果 |
|---|---|---|
| 锚点解析 | sr_tools verify（Java 记法） | 全部有效（见 §3.2） |
| 结构自检 | verify_docs.py | 本文档无结构性错误 |
| 路由前缀枚举 | `grep @Controller` 全量 | 34 个控制器，前缀见 §1.1 |
| 安全注解统计 | `grep @Secured @HasAnyPermission` | `ExecutionController`/`FlowController` 均 0 命中 |

### 3.2 已知缺口

- **OpenAPI 安全 scheme 定义**：本文未在 OSS 源码找到 `SecurityScheme` 注解（可能在 EE 或依赖里），未展开。
- **EE 多租户控制器差异**：`{tenant}` 段在 EE 下有额外路由变体，本文只记 OSS 形态。
- **逐控制器的端点清单**：34 个控制器 × 数百端点，本文只展开 `ExecutionController`/`FlowController` 的路由模式。

### 3.3 修改联动与关联文档

| 文档 | 关系 |
|---|---|
| `02-简单框架-系统骨架.md` | webserver 模块定位 |
| `05-详细逐步说明-主链路拆解.md` | 本文是其 HTTP 入口段的展开 |
| `06-核心模块与类关系.md` | `canChangeStatus` 的状态机依据 |
| `08-配置与数据流.md` | 下一单元：配置键与队列 |

---

## 阅读源码建议顺序

1. `ApiController` → 基路径与文档页
2. `ExecutionController`（路由 + 提交）→ `FlowController`
3. `PagedResults` → `CursorOrOffsetPagedResults`
4. `ExecutionRepositoryInterface`（ACL 边界）

## 重新实现检查清单

- [ ] 路由统一 `/api/v1/{tenant}/<resource>`，例外清单固定
- [ ] 分页两型：offset（`total` 必填）vs 游标（`total` 可空）
- [ ] RBAC 在仓库层（`findById` vs `findByIdWithoutAcl`），控制器零安全注解
- [ ] 提交执行捕获 OTel/Micronaut 上下文于响应式链前
- [ ] RBAC 顺序：先 execution 后 flow
- [ ] `canChangeStatus()` 门控改状态，否则 409
