# picocli 子命令与配置

> 状态：待复核生成稿
> 生成日期 / 核实日期：2026-12-29
> 基准提交：`adrian@44e2c03e4db2e2130e408766176ebf55691d082e`
> 工作区：dirty（仅新增未跟踪的 `docs/topics/`，不含代码改动）
> 源码范围：`cli/src/main/java/io/kestra/cli/`（Kestra、AbstractCommand、BaseCommand、AbstractApiCommand、StandAloneRunner、VersionProvider、commands/ 下全部子命令、schema/ 下 schema 命令）、`cli/build.gradle`、`platform/build.gradle`、`cli/src/test/java/io/kestra/cli/`
> 生成方式：源码、测试、配置静态分析 + `--help` 运行时对照（运行验证另列）

## 快速摘要

### 架构总览（模块与依赖）

Kestra CLI 是一个**用 picocli 注解声明的多级子命令树**：根命令 `kestra` 只负责「解析参数 + 建 Micronaut 应用上下文 + 派发到叶子命令」；真正的业务逻辑在各叶子命令的 `call()` 里；数据库、插件、HTTP 客户端、日志级别这些横切能力由一条继承链 `BaseCommand → AbstractCommand → AbstractApiCommand / AbstractServerCommand` 提供（根命令 `Kestra` 不在该继承链上，它自己实现 `Callable<Integer>` 与 `NoDatabaseCommandInterface`）。

| 组件 | 职责 | 源码位置 |
|---|---|---|
| `Kestra` | 根命令；`main`/`runCli` 入口；解析参数、建上下文、执行、关闭上下文 | `cli/src/main/java/io/kestra/cli/Kestra.java` |
| `BaseCommand` | 公共选项 `-v/-l/--internal-log` 与日志初始化 | `cli/src/main/java/io/kestra/cli/BaseCommand.java` |
| `AbstractCommand` | 公共选项 `-c/--config`、`-p/--plugins`；`call()` 生命周期钩子（日志→插件→启动钩子→Webserver） | `cli/src/main/java/io/kestra/cli/AbstractCommand.java` |
| `AbstractApiCommand` | 远程 API 调用选项 `--server/--user/--api-token/--tenant/--headers` 与 `apiUri()` 拼接 | `cli/src/main/java/io/kestra/cli/AbstractApiCommand.java` |
| `AbstractServerCommand` | 服务端类命令公共选项 `--port`、JVM 信息日志、关闭钩子 | `cli/src/main/java/io/kestra/cli/commands/servers/AbstractServerCommand.java` |
| `StandAloneRunner` | `server local/standalone` 的嵌入式组件编排（worker/scheduler/indexer/controller/systemWorker） | `cli/src/main/java/io/kestra/cli/StandAloneRunner.java` |
| 9 个一级子命令（7 个命令组 + 2 个 schema 叶子命令） | 见第 1 章命令树 | `cli/src/main/java/io/kestra/cli/commands/**`、`cli/src/main/java/io/kestra/cli/schema/*` |

依赖：`cli/build.gradle` 声明 `info.picocli:picocli` 与 `io.micronaut.picocli:micronaut-picocli`；实测本地缓存为 **picocli 4.7.7**、**micronaut-picocli 6.1.0**（micronaut-picocli 6.1.0 的 pom 依赖 micronaut-core-bom 5.1.1，本仓库 `platform/build.gradle` 用 micronaut-platform 5.2.8）。

### 核心调用序列（逐步逻辑）

**任意命令 `kestra <...> --help` 或 `kestra <叶子命令>`**：`main(args)` → `runCli(args)` → `execute(cls, envs, args)` → `getCommandLine` 解析并 `continueOnParsingErrors` → `recoverConfigOption`（把 `-c/--config` 从解析错误里捞回来）→ `applicationContext(cls, commandLine, environments)`（读配置 → 判断上下文口味）→ `new CommandLine(cls, new MicronautFactory(ctx)).execute(args)` → 叶子 `call()` → 关闭上下文。

**叶子命令的执行顺序**：`AbstractCommand.call()` 固定做 6 件事：设线程名 → `initLogger()` → `sendServerLog()` → `maybeInitPlugins()` → 启动钩子 `startupHook.start(this)` → `maybeStartWebserver()` → 返回 `0`。各子命令都先 `super.call()`，再执行自己的业务。

### 易错点与边界条件

- **只有 2 个选项被声明为必填**：`sys reindex -t/--type` 与 `flow export --namespace`；其余"必填"全部来自 `@Parameters` 位置参数（缺参由 picocli 报错，退出码 2）。
- **`-c/--config` 在子命令名前会被 picocli 丢弃**：`continueOnParsingErrors` 会静默吞掉根级未识别选项，所以 `Kestra.recoverConfigOption` 专门从原始 `args` 里手工找回 `-c/--config`。
- **`--plugins` 环境变量**：`-p` 缺省值来自 `ExternalPluginsPath.fromEnvironment()`，即 `KESTRA_PLUGINS_PATH`；`plugins install --locally` 且既无 `-p` 又无该环境变量时抛 `ParameterException`。
- **`configs validate --server-type` 的候选值提示为空**：该字段声明为 `String` 而非枚举，help 显示 `(values: )`。
- **`plugins doc` 的输出默认路径是 `<cwd>/docs`**，不是仓库根。
- **`migrate` 组运行在最小上下文**（不注册任何 `@Context` bean），因此不需要 `skip-auto-run` 标志。
- **`--no-database` 不是独立开关**：数据库相关 bean 的裁剪由 `NoDatabaseCommandInterface` 标记 + `parsedCleanly` 决定（见 2.4）。

## 0. 结论速览

### 0.1 Kestra CLI 的 picocli 用法一句话

1. **根命令** `Kestra` 用 `@Command(name="kestra", mixinStandardHelpOptions=true, versionProvider=VersionProvider.class, subcommands={9 个})` 声明。
2. **公共选项**放在基类 `BaseCommand`（`-v/-l/--internal-log`）与 `AbstractCommand`（`-c/--config`、`-p/--plugins`）上，子命令继承即自动获得。
3. **命令组**（`plugins`、`server`、`flow`、`sys`、`configs`、`namespace`、`migrate`）各自 `@Command(subcommands={...})`，且 `call()` 被覆写成「无子命令时打印本组 help」。
4. **叶子命令**实现 `Callable<Integer>`，`call()` 返回退出码；业务失败统一返回 `1`，参数用法错误返回 `2`，成功返回 `0`。
5. **上下文口味**由 `Kestra.contextBuilder` 决定：迁移命令 → 迁移上下文；`kestra.server-type=WORKER` → worker 上下文；`NoDatabaseCommandInterface` 且解析干净 → 无数据库上下文；否则标准上下文。

### 0.2 关键结论表

| 结论 | 证据 |
|---|---|
| 根命令有 9 个一级子命令 | `Kestra.java` · `@Command.subcommands` |
| 只有 2 个 `required=true` 选项 | `ReindexCommand` · `-t`、`FlowExportCommand` · `--namespace` |
| 位置参数缺失退出码为 2 | `KestraTest` · `missingRequiredParamsPrintHelpInsteadOfException` |
| 命令组无子命令时打印 help 并返回帮助退出码 | 各 `XxxCommand.call()` |
| 插件在 `call()` 里加载，configs / plugins 组通过覆写 `loadExternalPlugins()` 关闭 | `AbstractCommand.loadExternalPlugins` 及各覆写 |

## 1. 生产视角：实际怎么用

### 1.1 命令树全览

Kestra CLI 共 9 个一级子命令（7 个命令组 + `configuration-schema`、`plugins-schema` 两个叶子命令），`--help` 实测共 **37 个可执行命令**（含组命令本身）。完整树：

```text
kestra
├── plugins                    # 插件管理
│   ├── install                安装插件（Maven 坐标）
│   ├── uninstall              卸载插件
│   ├── list                   列出已安装插件
│   ├── doc                    生成插件文档
│   └── search                 搜索官方插件目录
├── server                     # 服务端
│   ├── executor               执行器
│   ├── indexer                索引器
│   ├── scheduler              调度器
│   ├── standalone             一体化（全部组件）
│   ├── webserver              Web 服务（可嵌 indexer/controller）
│   ├── worker                 Worker
│   ├── controller             Controller
│   └── local                  本地开发服务器（H2 + 本地存储）
├── flow                       # 流程
│   ├── test                   测试单个流程文件
│   ├── dot                    流程转 DOT 图
│   ├── delete                 删除流程（API）
│   ├── export                 导出流程（API）
│   └── syncFromSource         从源码重建流程索引
├── sys                        # 系统
│   ├── reindex                重建索引（仅 flow）
│   └── submit-queued-execution 提交排队执行
├── configs                    # 配置
│   ├── properties             打印当前配置属性（脱敏）
│   └── validate               校验配置
├── configuration-schema       生成配置 JSON Schema
├── plugins-schema             生成插件 schema bundle
├── namespace                  # 命名空间
│   └── kv                     KV 存储
│       └── update             写入 KV（已废弃）
└── migrate                    # 迁移
    ├── run                    执行待迁移
    ├── plan                   列出待迁移
    ├── repair                 修复脚本校验和
    └── unlock                 强制释放迁移锁
```

**命令组 `call()` 的统一行为**：`PluginCommand` / `ServerCommand` / `FlowCommand` / `SysCommand` / `ConfigCommand` / `NamespaceCommand` / `KvCommand` / `MigrationCommand` 的 `call()` 都是先 `super.call()`，再 `Kestra.runCli(new String[]{"<组>", "--help"})` 打印本组帮助并返回其退出码（`KvCommand` 用的是 `{"namespace", "kv", "--help"}`）。因此 `kestra flow` 不会报错，而是打印 flow 组的用法。

### 1.2 入口前置条件与可见结果

| 场景 | 参与者 | 真实入口 | 前置条件 | 可见结果 |
|---|---|---|---|---|
| 查看帮助 | 任意 | `kestra <cmd> --help` | 无 | 打印 usage，退出码 0 |
| 查看版本 | 任意 | `kestra -V` | 无 | 打印 `KestraContext.getContext().getVersion()`，退出码 0 |
| 安装插件 | 部署者 | `kestra plugins install <坐标>` | `--plugins` 或 `KESTRA_PLUGINS_PATH` 或 `--locally=false` | 写入插件目录，退出码 0；参数错退出码 2 |
| 启动本地开发 | 开发者 | `kestra server local` | 无（用 H2 + `<cwd>/data`） | 启动嵌入式全部组件，阻塞运行 |
| 启动生产组件 | 运维 | `kestra server <executor/indexer/scheduler/worker/controller/webserver/standalone>` | 配置文件/环境变量提供数据库与队列 | 启动对应组件，阻塞运行 |
| 校验配置 | 运维 | `kestra configs validate [--server-type X]` | 无 | 合法：`Configuration is valid.` 退出码 0；非法：退出码 1 |
| 打印配置 | 运维 | `kestra configs properties` | 无 | YAML，所有值掩码 `*****`，退出码 0 |
| 生成配置 schema | 开发者 | `kestra configuration-schema -o out.json` | 无 | 写文件，退出码 0 |
| 测试流程 | 开发者 | `kestra flow test <file> [inputs...]` | 流程文件 | 成功输出执行 ID 与状态，退出码 0；无流程/多流程退出码 2 |
| 列出待迁移 | 运维 | `kestra migrate plan [-s]` | 无 | 打印待迁移清单，退出码 0 |
| 执行迁移 | 运维 | `kestra migrate run` | 数据库可用 | 成功日志，退出码 0；锁冲突退出码 1 |

### 1.3 主流程图：一次命令从输入到退出

```text
用户敲下 kestra <组> <子命令> [选项] [位置参数]
   │
   ▼
① picocli 解析：根命令 → 组命令 → 叶子命令
   ├─ 缺必填参数 ────────────▸ 打印 Missing required parameters + usage，退出码 2
   ├─ 未知选项（continueOnParsingErrors）─▸ 静默丢弃，继续
   └─ 解析成功 ──────────────▸ 继续
   │
   ▼
② recoverConfigOption：从原始 args 里找回子命令名前的 -c/--config
   │
   ▼
③ commandProperties：读配置文件 → 叠加各命令的 propertiesOverrides() → 写 server-port/plugins-path
   │
   ▼
④ contextBuilder 选上下文口味：迁移 / worker / 无数据库 / 标准
   │
   ▼
⑤ 执行叶子命令 call()：日志初始化 → 插件加载 → 启动钩子 → 启动 Webserver（仅 ServerCommandInterface）
   │
   ▼
⑥ 执行子命令业务
   ├─ 成功 ──────────────────▸ 返回 0
   └─ 业务失败 ──────────────▸ 返回 1
   │
   ▼
⑦ 关闭应用上下文，退出码交还进程
```

**白话讲解**：第 ① 步是 picocli 的事，用户看到的报错就来自这里；第 ②③ 步是 Kestra 自己的"补丁"——因为根命令的选项在子命令前会被 picocli 当作未识别而丢弃，所以必须手工捞；第 ④ 步决定要建多大的 Spring 式容器（不建数据库能让 `flow dot`、`configs validate` 在没数据库的机器上跑起来）；第 ⑤⑥ 步是命令本身。

### 1.4 常用命令速查

以下为源码中已验证的典型用法，可直接复制执行：

```bash
# 本地开发：H2 + 本地存储 + 随机端口
kestra server local
kestra server local --worker-thread 0 --no-indexer --no-controller

# 生产组件（配置文件在默认路径 ~/.kestra/config.yml）
kestra server standalone --port 8080
kestra server executor -c /etc/kestra/application.yml
kestra server worker -t 16
kestra server webserver --no-indexer --no-controller

# 插件管理
kestra plugins install io.kestra.plugin:plugin-notifications:0.6.0
kestra plugins install --all --concurrency 8 -p /opt/kestra/plugins
kestra plugins list --core
kestra plugins doc /tmp/plugin-docs --icons --schema
kestra plugins search http

# 流程
kestra flow test flow.yaml
kestra flow test flow.yaml input1 value1
kestra flow dot flow.yaml
kestra flow export /tmp/out --namespace company.team --server http://localhost:8080
kestra flow delete company.team my-flow --server http://localhost:8080 --user admin:secret
kestra flow syncFromSource

# 配置与 schema
kestra configs properties
kestra configs validate
kestra configs validate --server-type WEBSERVER
kestra configuration-schema -o /tmp/configuration-schema.json
kestra plugins-schema -o /tmp/plugins-schema.json

# 系统
kestra sys reindex -t flow
kestra sys submit-queued-execution

# 迁移
kestra migrate plan
kestra migrate plan -s
kestra migrate run
kestra migrate repair 2.0.01-schema
kestra migrate unlock
```

### 1.5 真实示例

**示例 1：`kestra server local`**（本地开发）

```text
$ kestra server local
...
✅ Kestra is ready! Open the UI at: http://localhost:8080
```

它用 H2 文件库（`<cwd>/data/database`）、本地存储（`<cwd>/data`）、随机端口，并启动全部嵌入式组件；`--worker-thread 0` 可关掉 worker，`--no-indexer` / `--no-controller` 可关掉对应组件。

**示例 2：`kestra flow test` 失败分支**（流程文件里没有流程）

```text
$ kestra flow test bad.yaml
No valid flow was found in 'bad.yaml'. The validation errors are reported in the logs above.
```

退出码 2（`ParameterException`）；文件里有多个流程时报 `Found N flows in '<file>' but a test runs a single flow. Pass one flow file.`。

**示例 3：`kestra configs validate` 失败分支**

```text
$ kestra configs validate --server-type WEBSERVER
✘ - <失败属性名>
	- <失败原因，换行替换为 " - ">
Configuration is invalid: 1 error(s) found.
```

合法项先以 `✓ - <属性名>` 输出到标准输出，失败项以 `✘ - <属性名>` 输出到标准错误；退出码 1；合法时输出 `Configuration is valid.`，退出码 0。

## 2. 开发视角：实现地图与调用链

### 2.1 类继承与职责

```text
Kestra (Callable<Integer>, NoDatabaseCommandInterface)   # 根命令；不属于下方继承链

BaseCommand (abstract)       # -v/--verbose, -l/--log-level, --internal-log
└── AbstractCommand (abstract, Callable<Integer>)   # -c/--config, -p/--plugins; call() 生命周期
        ├── AbstractApiCommand       # --server/--user/--api-token/--tenant/--headers
        │   ├── FlowDeleteCommand / FlowExportCommand / FlowTestCommand
        │   ├── FlowsSyncFromSourceCommand   # 走 repository，非 HTTP
        │   └── KvUpdateCommand
        ├── AbstractConfigCommand     # configs 组（loadExternalPlugins=false）
        │   └── ConfigPropertiesCommand / ConfigValidateCommand
        ├── AbstractMigrationCommand  # migrate 组（不注册 @Context bean）
        │   └── Run/Plan/Repair/UnlockMigrationCommand
        ├── AbstractServerCommand     # --port；ServerCommandInterface
        │   ├── ExecutorCommand / IndexerCommand / SchedulerCommand
        │   ├── WebServerCommand / WorkerCommand / ControllerCommand
        │   └── StandAloneCommand → LocalCommand
        ├── Plugin*Command / FlowDotCommand
        ├── ReindexCommand / SubmitQueuedCommand
        └── ConfigurationSchemaCommand / PluginsSchemaCommand
```

### 2.2 入口 Kestra：解析与派发

| 步骤 | 位置（文件 · 符号 +偏移） | 做什么 |
|---|---|---|
| 进程入口 | `cli/src/main/java/io/kestra/cli/Kestra.java` · `main` `+0` | `System.exit(runCli(args))` |
| 环境准备 | `cli/src/main/java/io/kestra/cli/Kestra.java` · `Kestra.runCli` `+0` | 用 `ServiceLoader<EnvironmentProvider>` 取 CLI 环境 |
| 执行 | `cli/src/main/java/io/kestra/cli/Kestra.java` · `Kestra.execute` `+0` | 解析、建上下文、执行、关闭 |
| 命令行对象 | `cli/src/main/java/io/kestra/cli/Kestra.java` · `getCommandLine` `+0` | `new CommandLine(cls, defaultFactory())` + `continueOnParsingErrors` |
| 找回配置选项 | `cli/src/main/java/io/kestra/cli/Kestra.java` · `Kestra.recoverConfigOption` `+0` | 从原始 args 手工捞 `-c/--config` |
| 属性合成 | `cli/src/main/java/io/kestra/cli/Kestra.java` · `Kestra.commandProperties` `+0` | 读 YAML 配置 + 各命令 `propertiesOverrides()` |
| 选上下文 | `cli/src/main/java/io/kestra/cli/Kestra.java` · `Kestra.contextBuilder` `+0` | 四种口味之一 |

### 2.3 公共选项：BaseCommand 与 AbstractCommand

| 选项 | 声明位置 | 含义 | 默认值 |
|---|---|---|---|
| `-v, --verbose` | `BaseCommand` · `@Option` | 重复次数越多日志越详细（1 次 DEBUG，2 次 TRACE） | 无 |
| `-l, --log-level` | `BaseCommand` · `@Option` | 日志级别（TRACE/DEBUG/INFO/WARN/ERROR） | `INFO` |
| `--internal-log` | `BaseCommand` · `@Option` | 同时设置 `io.kestra.*` 内部 logger 级别 | `false` |
| `-c, --config` | `AbstractCommand` · `@Option` | 配置文件路径 | `<home>/.kestra/config.yml` |
| `-p, --plugins` | `AbstractCommand` · `@Option` | 插件目录 | `KESTRA_PLUGINS_PATH` 环境变量，或 null |

**日志初始化**（`BaseCommand.initLogger`）：`verbose.length==1 → DEBUG`、`>1 → TRACE`；`internalLog` 为真时把 `io.kestra.*`（排除 `io.kestra.ee.runner.kafka.services`）的 logger 级别设成当前级别。

### 2.4 上下文口味（contextBuilder）

| 条件 | 上下文 | 裁剪了什么 | 为什么 |
|---|---|---|---|
| `AbstractMigrationCommand` 子类 | 迁移上下文 | 所有带 `@Requires` 的 Kestra `@Context` bean，保留 `KestraContext.Initializer` | 迁移要最小容器，不触发仓库/服务启动 |
| 属性 `kestra.server-type=WORKER` | worker 上下文 | Micronaut JDBC 包 `io.micronaut.configuration.jdbc.` | Worker 不应连数据库 |
| `NoDatabaseCommandInterface` 且解析干净 | 无数据库上下文 | JDBC bean + 所有依赖 `kestra.server-type` 的 Kestra bean | 让离线命令在无数据库机器上跑 |
| 其它 | 标准上下文 | 无 | — |

**关键约束**：无数据库上下文要求 `parsedCleanly`（解析零错误）。因此 `flow delete`（缺参、解析失败）会保留 DataSource；而 `flow dot <file> -c <cfg>` 会得到无数据库上下文（`NoDatabaseCommandContextTest` 验证）。

### 2.5 公共选项：AbstractApiCommand 与 AbstractServerCommand

**AbstractApiCommand**（`--server` 默认 `http://localhost:8080`、`--user <user:password>`、`--api-token`、`--tenant`、`--headers <name=value>` 可重复）。`apiUri(path, tenantId)` 要求 `path` 非空且以 `/` 开头，否则抛 `IllegalArgumentException`；返回 `"/api/v1/" + tenantId + path`。

**AbstractServerCommand**（`--port` 绑定端口；`call()` 先打印 CPU/内存/Java 版本日志，再注册 `Runtime` 关闭钩子调用 `KestraContext.shutdown()`，最后 `super.call()`）。

### 2.6 关键调用链：`AbstractCommand.call()`

```text
AbstractCommand.call()
 ├─ 设线程名为 @Command.name
 ├─ initLogger()            # ServerCommandInterface 先记版本/环境/构建信息，再设日志级别
 ├─ sendServerLog()         # 仅 TRACE 开启时打印每个插件
 ├─ maybeInitPlugins()      # loadExternalPlugins() && pluginsPath != null 时注册并启动 PluginManager
 ├─ startupHook.start(this) # 默认启动钩子
 ├─ maybeStartWebserver()   # 仅 ServerCommandInterface：启动嵌入式 Webserver，可选自动加载流程
 └─ return 0
```

### 2.7 各命令组的必填 / 可选参数

> 说明：**必填**=`required=true` 的选项或位置参数；**可选**=其余选项。未列出的通用选项（`-c/-p/-l/-v/--internal-log/-h/-V`）所有命令都有。

#### 2.7.1 plugins

| 子命令 | 必填 | 可选 | 说明 |
|---|---|---|---|
| `install` | 无（但 `--locally` 为真时需 `-p` 或 `KESTRA_PLUGINS_PATH`） | `--locally`（默认 true）、`--all`、`--concurrency`（默认 4）、`--repositories`（可重复 URI） | 位置参数 `[<dependencies>...]` 为 Maven 坐标；非法坐标退出码 2 |
| `uninstall` | 无 | — | 位置参数 `[<dependencies>...]` |
| `list` | 无 | `--core` | 加 `--core` 同时列出 core 任务插件 |
| `doc` | 无 | `--core`、`--icons`、`--schema`、`--skip-deprecated` | 位置参数 `[<output>]`，默认 `<cwd>/docs` |
| `search` | 无 | — | 位置参数 `<searchTerm>`（可选，默认空） |

#### 2.7.2 server

所有 server 子命令都带 `--port`（继承自 `AbstractServerCommand`）。

| 子命令 | 必填 | 可选 | `kestra.server-type` |
|---|---|---|---|
| `executor` | 无 | `-f/--flow-path`、`--tenant`、`--ignore-executions/flows/namespaces/queue-records/tenants` | `EXECUTOR` |
| `indexer` | 无 | `--ignore-indexer-records`、`--ignore-queue-records` | `INDEXER` |
| `scheduler` | 无 | `-t/--max-threads` | `SCHEDULER` |
| `standalone` | 无 | `-f/--flow-path`、`--tenant`、`--worker-thread`（默认 8×CPU）、`--no-tutorials`、`--no-indexer`、`--no-controller`、6 个 `--ignore-*` | `STANDALONE` |
| `webserver` | 无 | `--no-tutorials`、`--no-indexer`、`--no-controller`、`--ignore-indexer-records`、`--ignore-queue-records` | `WEBSERVER` |
| `worker` | 无 | `-t/--thread`（默认 8×CPU） | `WORKER` |
| `controller` | 无 | `--ignore-queue-records` | `CONTROLLER` |
| `local` | 无 | 同 `standalone` | `STANDALONE`（并覆盖为 H2 + 本地存储 + 随机端口） |

#### 2.7.3 flow

| 子命令 | 必填 | 可选 | 继承 API 选项 |
|---|---|---|---|
| `test` | 位置参数 `<file>` | 位置参数 `[<inputs>...]`（key value 成对） | 是 |
| `dot` | 位置参数 `<file>` | — | 否 |
| `delete` | 位置参数 `<namespace> <id>` | — | 是 |
| `export` | **`--namespace`** + 位置参数 `<directory>` | — | 是 |
| `syncFromSource` | 无 | — | 是 |

#### 2.7.4 sys / configs / namespace / migrate / schema

| 子命令 | 必填 | 可选 | 说明 |
|---|---|---|---|
| `sys reindex` | **`-t/--type`** | — | 仅 `flow` 受支持；非法类型退出码 2 |
| `sys submit-queued-execution` | 无 | — | 提交所有排队执行 |
| `configs properties` | 无 | — | 输出脱敏 YAML |
| `configs validate` | 无 | `--server-type` | 值候选提示为空（String 字段） |
| `configuration-schema` | 无 | `-o/--output`（默认 `configuration-schema.json`） | 写 JSON Schema |
| `plugins-schema` | 无 | `-o/--output`（默认 `plugins-schema.json`） | 写插件 bundle |
| `namespace kv update` | 位置参数 `<namespace> <key> <value>` | `-e/--expiration`、`-f/--file-value`、`-t/--type` | 已废弃（`@Deprecated(since 2.1.0, forRemoval=true)`） |
| `migrate run` | 无 | — | 执行待迁移 |
| `migrate plan` | 无 | `-s/--sql` | 列出待迁移；`-s` 打印 SQL |
| `migrate repair` | 位置参数 `<script-id>` | — | 修复校验和 |
| `migrate unlock` | 无 | — | 强制释放锁 |

## 3. 验证与边界

### 3.1 已核实项

- **源码**：所有子命令的 `@Option`/`@Parameters` 声明、`@Command.subcommands`、继承链、退出码分支均逐文件读过。
- **运行时**：37 个命令的 `--help` 输出与源码注解逐一对照，选项名、默认值、必填标记一致。
- **依赖版本**：本地 Gradle 缓存实测 picocli **4.7.7**、micronaut-picocli **6.1.0**。
- **测试**：`KestraTest`、`NoDatabaseCommandContextTest`、`FlowTestCommandTest`、`PluginCommandTest`、`PluginInstallCommandTest`、`NamespaceCommandTest`、`StandAloneCommandTest` 的断言与本文结论一致。

### 3.2 待运行验证

- `--locally=false` 的解析行为（布尔字段默认 true，help 无 Default 标注）。
- `configs validate --server-type` 传入非法值的实际报错文案。
- 各命令在真实数据库/队列配置下的退出码（本文只做了静态分支阅读）。

### 3.3 阅读源码建议顺序

1. `Kestra.java`（入口、解析、上下文口味）
2. `BaseCommand.java` → `AbstractCommand.java`（公共选项与生命周期）
3. 任选一个命令组（如 `commands/plugins/`）读 `@Command(subcommands=...)` 与 `call()`
4. `AbstractApiCommand.java` / `AbstractServerCommand.java`（两类重选项命令）
5. 测试：`KestraTest.java`、`NoDatabaseCommandContextTest.java`

### 3.4 重新实现检查清单

- [ ] 根命令声明 9 个一级子命令，`mixinStandardHelpOptions=true`
- [ ] 公共选项集中在基类，子命令通过继承获得
- [ ] 命令组无子命令时打印本组 help 并返回帮助退出码
- [ ] 叶子命令 `Callable<Integer>`，成功 0 / 业务失败 1 / 用法错误 2
- [ ] 必填项：`reindex -t`、`flow export --namespace` 声明 `required=true`
- [ ] 上下文口味四选一，且无数据库口味要求解析零错误
- [ ] `-c/--config` 支持出现在子命令名前
