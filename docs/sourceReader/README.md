# Kestra 源码阅读文档库（sourceReader）

> 状态：**已完成**（00–09 十篇 + README 全部落盘并通过锚点/门禁/结构四关校验）
> 生成日期 / 核实日期：2026-12-28
> 基准提交：`adrian@89227f1aa11ec8b8918e580e0f8a24222e63b98c`
> 工作区：clean
> 源码范围：全仓库 —— Gradle 23 模块（`settings.gradle`）+ `ui/` 前端
> 生成方式：源码、测试、配置与部署资产静态分析（运行验证另列）

本库按「**先生产、再开发**」的四层递进结构组织：第一层画骨架，第二层走通一次真实操作，第三层逐环节拆解，第四层补齐开发实现。每一层都能独立阅读，不必从头读起。

## 快速摘要

### 架构总览（模块与依赖）
Kestra 是一套 **可拆分成多个独立 JVM 进程**的编排平台。每个进程都由同一个 `cli` 模块里的 picocli 命令拉起，用 `kestra.server-type` 这个属性决定自己是哪种角色（`ServerType`：`EXECUTOR` / `SCHEDULER` / `WORKER` / `WEBSERVER` / `CONTROLLER` / `INDEXER` / `STANDALONE`）。角色之间不直接 RPC，而是通过两条**跨进程通道**通信：队列（`queue` / `queue-jdbc`）与持久化存储（`jdbc` / `storage-local`）。因此「模块怎么依赖」和「进程怎么通信」是两件事，本库把这两条线分开讲。

### 核心调用序列（逐步逻辑）
`Kestra.main` → `Kestra.execute`（装 SLF4J Bridge、建 Micronaut `ApplicationContext`）→ picocli 分发到具体 server 命令 → `AbstractServerCommand.call`（注册 JVM shutdown hook）→ 子命令 `call()` 里启动对应服务（如 `DefaultExecutor.run` → `guardedStart`）→ `Await.await().forever()` 阻塞到 `applicationContext.isRunning()` 变 false。

### 易错点与边界条件
- **服务之间不是进程内直调**：Worker 与 Executor 通过队列消息协作，跨进程行为不能用「谁 import 了谁」判断。
- **`standalone` 模式把多个角色塞进一个进程**：`WebServerCommand` 默认内嵌 indexer 与 controller，可用 `--no-indexer` / `--no-controller` 关掉。
- **启动有守卫**：服务启动走 `guardedStart`，停止已请求时会拒绝或推迟启动，避免「停完又被启动线程刷回 RUNNING」。

## 目录与阅读顺序

| 编号 | 篇目 | 层 | 本篇讲什么 |
|---|---|---|---|
| 00 | [术语表与源码查找手册](00-术语表与源码查找手册.md) | 索引 | 同名消歧、术语释义、模块索引、源码查找手册、检索配方五件套 |
| 01 | [阅读指南与文档地图](01-阅读指南与文档地图.md) | 索引 | 记法规范、四层地图、跨篇导航 |
| 02 | [简单框架-系统骨架](02-简单框架-系统骨架.md) | 第一层 | 有哪些进程、各自职责、谁依赖谁、数据从哪进到哪出 |
| 03 | [简单例子-全路径走读](03-简单例子-全路径走读.md) | 第二层 | 一次执行从提交到完成，从入口追到副作用 |
| 04 | [启动与退出全流程](04-启动与退出全流程.md) | 第二层 | 启动侧 S1~S8 + 退出侧 X1~X10 + 横跨 C1~C6 |
| 05 | [详细逐步说明-主链路拆解](05-详细逐步说明-主链路拆解.md) | 第三层 | 执行主链路逐跳：谁调谁、参数怎么传、错误怎么传播 |
| 06 | [核心模块与类关系](06-核心模块与类关系.md) | 第四层 | core / executor / scheduler / worker 的类关系与契约 |
| 07 | [API与接口设计](07-API与接口设计.md) | 第四层 | webserver 的控制器、路由、分页与鉴权 |
| 08 | [配置与数据流](08-配置与数据流.md) | 第四层 | 配置键、队列、存储、字段与状态持久化 |
| 09 | [前端UI概览](09-前端UI概览.md) | 第四层 | Vue 3 + `Ks*` 设计系统的结构、路由与翻译体系 |

## 源码覆盖矩阵

一行一个源码模块或目录，登记它由哪一篇的哪个章节覆盖。**覆盖项是「能力」不是「文件」**：一个入口、一条分支、一种异常、一个配置都各占一项。

| 源码模块 | 主要证据位置 | 目标文档与章节 | 配置 | 异常路径 | 边界条件 | 示例 | 状态 |
|---|---|---|---|---|---|---|---|
| `cli/` | `cli/src/main/java/io/kestra/cli/` | 02 §实现地图、04 全篇 | `kestra.server-type` | 启动失败/退出码 | 无子命令显 help | 启动命令实例 | 02 覆盖 |
| `core/`（server 生命周期） | `core/src/main/java/io/kestra/core/server/` | 02 §服务骨架、04 | `kestra.server.*` | 停止竞争 | 关停期拒绝启动 | 启停实例 | 04 覆盖 |
| `core/`（models/runners） | `core/src/main/java/io/kestra/core/models/`、`.../runners/` | 05、06 | — | 反序列化失败 | 空执行 | 执行输入 | 05 覆盖 |
| `executor/` | `executor/src/main/java/io/kestra/executor/` | 05、06 | 循环周期配置 | 致命异常自关闭 | 维护模式 | 任务结果回流 | 05 覆盖 |
| `scheduler/` | `scheduler/src/main/java/io/kestra/scheduler/` | 05、06 | 触发线程数 | 触发丢失 | 时钟跳跃 | 定时触发 | 05/06 覆盖 |
| `worker/` | `worker/src/main/java/io/kestra/worker/` | 05、06 | 线程数 | 任务超时 | 工作目录 | 命令任务 | 05/06 覆盖 |
| `webserver/` | `webserver/src/main/java/io/kestra/webserver/` | 07 | 端口/管理端点 | 鉴权拒绝 | 分页边界 | 提交执行 | 07 覆盖 |
| `queue/` `queue-jdbc/` | `queue/src/main/java/io/kestra/queue/`、`queue-jdbc/` | 08 | 队列 topic | 消息反序列化失败 | 消费位点 | 跨进程消息 | 08 覆盖 |
| `jdbc/` `jdbc-h2/` `jdbc-mysql/` `jdbc-postgres/` | `jdbc/`、`jdbc-h2/src/main/java/io/kestra/repository/h2/` | 08 | 数据源 | 迁移 | 表约束 | 建表 | 08 覆盖 |
| `repository-memory/` `runner-memory/` | `repository-memory/`、`runner-memory/` | 08 | — | — | 内存态丢失 | 本地模式 | 08 覆盖 |
| `storage-local/` | `storage-local/src/main/java/io/kestra/storage/local/` | 08 | 存储根目录 | 文件缺失 | 权限 | 输入输出文件 | 08 覆盖 |
| `worker-controller/` `indexer/` | 同名模块 | 00（模块索引）、02、06 | — | — | — | — | 00/02 索引覆盖 |
| `processor/` `model/` `script/` | 同名模块 | 00（模块索引）、06 | — | — | — | — | 00 索引覆盖 |
| `ui/`（前端） | `ui/src/` | 09 | 翻译/构建 | 构建失败 | 引擎版本 | 页面 | 09 覆盖 |
| `jmh-benchmarks/` | `jmh-benchmarks/` | 不覆盖 | — | — | — | — | 无需单列：基准测试，无生产能力 |
| `tests/` `platform/` | `tests/`、`platform/` | 08 | — | — | — | — | 无需单列：测试工具与 BOM，无独立能力 |

## 当前进度

| 篇目 | 状态 |
|---|---|
| README.md（本文件） | 已写盘 |
| 00-术语表与源码查找手册.md | 已写盘 |
| 01-阅读指南与文档地图.md | 已写盘 |
| 02-简单框架-系统骨架.md | 已写盘 |
| 03-简单例子-全路径走读.md | 已写盘 |
| 04-启动与退出全流程.md | 已写盘 |
| 05-详细逐步说明-主链路拆解.md | 已写盘 |
| 06-核心模块与类关系.md | 已写盘 |
| 07-API与接口设计.md | 已写盘 |
| 08-配置与数据流.md | 已写盘 |
| 09-前端UI概览.md | 已写盘 |

## 学习路径

```mermaid
flowchart TD
    A[02 简单框架-系统骨架<br/>先认清有哪些进程] --> B[03 简单例子-全路径走读<br/>走通一次执行]
    B --> C[04 启动与退出全流程<br/>进程怎么起怎么停]
    C --> D[05 详细逐步说明-主链路拆解<br/>逐跳看调用]
    D --> E[06 核心模块与类关系<br/>类与契约]
    E --> F[08 配置与数据流<br/>队列与存储]
    E --> G[07 API与接口设计<br/>控制器与鉴权]
    E --> H[09 前端UI概览<br/>Vue 与设计系统]
    I[00 术语表与源码查找手册<br/>随时查] -.-> B
    J[01 阅读指南与文档地图<br/>随时查] -.-> C
```

图下说明：主链路是 02 → 03 → 04 → 05 → 06，之后再按关心的方向分叉进 08（数据与配置）、07（接口）或 09（前端）。00 与 01 是工具篇，任何时候都可回查，不构成阅读顺序。
