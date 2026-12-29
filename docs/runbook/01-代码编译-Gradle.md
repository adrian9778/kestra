# 01 · 代码编译（Gradle）

> 状态：待复核生成稿
> 生成日期 / 核实日期：2026-12-28
> 基准提交：`adrian@89227f1aa11ec8b8918e580e0f8a24222e63b98c`
> 工作区：dirty（`docs/sourceReader/` 未跟踪，与本篇无关）
> 源码范围：`build.gradle`、`settings.gradle`、`gradle.properties`、`gradle/wrapper/gradle-wrapper.properties`、`Makefile`、`cli/build.gradle`、`ui/package.json`
> 生成方式：构建脚本静态分析（本机 `java 25.0.2` / `node v26.13.1`，均满足仓库要求；编译耗时与产物见 §3.1，已实跑）

## 快速摘要

### 架构总览（模块与依赖）

Kestra 是一个 **Gradle 多模块工程**（`settings.gradle` 里 `include` 了 23 个模块，`rootProject.name = "kestra"`）。编译入口只有一个：`./gradlew`（wrapper 固定 Gradle 9.9.3）。最终要交付的是一个**自解压可执行 fat jar**（`build/executable/kestra-2.2.0-SNAPSHOT`），它把后端（Java 25 + Micronaut）与前端（Vue 3 + Vite 构建产物）打进同一个 jar。

### 核心调用序列（逐步逻辑）

1. 前置条件：JDK **25**、Node **≥24**、npm **≥11.7**（`ui/package.json` engines）。本机当前是 java 24 / node 26——**JDK 不满足 25 会编译失败**，见下。
2. `make build-frontend`：`cd ui && npm ci && npm run build` → 前端产物进 `ui/build`。
3. `./gradlew executableJar`：编译所有模块 → `shadowJar`（打 fat jar）→ `writeExecutableJar`（把 `selfrun.sh/.bat` 前缀贴到 jar 前面）→ `executableJar`（zip 包）。
4. 产物：`build/executable/kestra-2.2.0-SNAPSHOT`（可执行）与 `build/archives/kestra-2.2.0-SNAPSHOT.zip`。

### 易错点与边界条件

- **JDK 必须是 25**（`build.gradle:53` toolchain 钉死）。本机 java 24 会直接构建失败，不是警告。
- `./gradlew build` 全量跑**所有测试**（含 flaky 与 integration），很慢；只想出产物用 `executableJar`（它不跑测试）。
- 前端依赖用 `npm ci`（严格按 lockfile），`SKIP_NPM_CI=true` 可跳过已装好的 `node_modules`。
- 测试堆内存按模块分级（`build.gradle:178-190`：core 2560m、cli 1280m、webserver 1280m……），不是全局一个值。

---

## 0. 结论速览

### 0.1 这项能力现在能做什么

Kestra 源码仓库**只做一件事**：把 23 个 Gradle 模块编译打包成一个可执行 jar，供后续本地部署或打成 Docker 镜像使用。编译产物是唯一交付物；它包含后端字节码、所有依赖、前端 UI 静态资源，以及一段自启动脚本前缀（`gradle/jar/selfrun.sh`），因此产物是一个**既能 `java -jar` 也能直接 `./kestra-...` 执行**的单一文件。

### 0.2 关键结论、适用范围与不做什么

| 结论 | 说明 |
|---|---|
| 编译入口 | 只用 `./gradlew`（Gradle 9.9.3，wrapper 钉死），不用系统 gradle |
| 主类 | `io.kestra.cli.Kestra`（`build.gradle:45`） |
| 语言 | Java **25** + Micronaut（后端）、Vue 3 + Vite（前端） |
| 产物 | `build/executable/kestra-2.2.0-SNAPSHOT` + `build/archives/kestra-2.2.0-SNAPSHOT.zip` |
| 不做什么 | 不安装插件、不配置数据库、不启动服务——那些是 03 部署篇的事 |

---

## 1. 生产视角：实际怎么用、会得到什么

### 1.1 参与者、真实入口与前置条件

| 项 | 内容 |
|---|---|
| 操作者 | 想从源码构建 Kestra 的开发者 / CI |
| 入口命令 | `make build` / `make build-exec` / `./gradlew executableJar` |
| 前置条件 | JDK **25**（`build.gradle:53,79,200` 三处 toolchain 都钉 25）、Node ≥24、npm ≥11.7、能访问 Maven Central / npm registry |
| 不满足的后果 | JDK 非 25 → Gradle toolchain 解析失败直接报错；npm 老 → `EBADENGINE` |

### 1.2 生产主流程图

```text
① 前置检查：java -version == 25? npm -v >= 11.7?
   │
   ▼
② 前端构建（仅 build-exec/build-docker 路径需要）
   cd ui && npm ci && npm run build   ──npm 失败──▸ 报错退出
   │
   ▼
③ 后端编译打包
   ./gradlew executableJar
   ├─ 编译错误──▸ 报错退出（不产 jar）
   ├─ 测试失败──▸ 报错退出（仅 build 路径）
   └─ 成功──▸ build/executable/kestra-2.2.0-SNAPSHOT
   │
   ▼
④ 产物：可执行 jar + zip 包
```

### 1.3 输入、处理环节、输出与接收方

| 环节 | 输入 | 处理 | 输出 | 接收方 |
|---|---|---|---|---|
| 前端构建 | `ui/` 源码 + lockfile | `npm ci` 装依赖 → `vite build` | `ui/dist/`（进 jar） | 后端打包 |
| 后端编译 | 23 模块 Java 源码 | Gradle 增量编译 | 各模块 `build/classes/` | shadowJar |
| fat jar | 各模块 class + 依赖 + `ui/dist` | `shadowJar` 合并（`mergeServiceFiles`，`zip64`） | `build/libs/kestra-2.2.0-SNAPSHOT.jar` | writeExecutableJar |
| 可执行 jar | fat jar + `selfrun.sh/.bat` 前缀 | `ZipPrefixer` 贴前缀、设可执行位 | `build/executable/kestra-2.2.0-SNAPSHOT` | 部署 |
| zip 包 | 可执行 jar | `executableJar`（Zip） | `build/archives/kestra-2.2.0-SNAPSHOT.zip` | 分发 |

### 1.4 业务分支、异常表现、重复操作与边界

| 分支 | 表现 |
|---|---|
| JDK < 25 | `./gradlew` 报 toolchain 找不到 25，**不是编译错误而是环境错误** |
| npm 依赖装不上 | `npm ci` 报 `EBADENGINE`（npm <11.7）或网络错误 |
| 编译错误 | Gradle 输出编译失败模块与行号，无 jar 产物 |
| 测试失败（build 路径） | `./gradlew build` 停在该模块测试，报 `FAILED`；`executableJar` 不跑测试 |
| 重复构建 | Gradle 增量 + 缓存（`org.gradle.caching=true`），未变部分不重编；`make clean` 可强制全量 |

### 1.5 一次真实操作示例

```bash
# 目标：从源码构建可执行 jar（不跑测试，最快）
cd /path/to/kestra
make build-exec          # = build-frontend + ./gradlew -q executableJar
# 产物：
ls -la build/executable/
# kestra-2.2.0-SNAPSHOT   （约数百 MB，fat jar）
```

> 注：本机已装 **JDK 25.0.2 LTS**（`JAVA_HOME=/Library/Java/JavaVirtualMachines/jdk-25.jdk/Contents/Home`），满足 25 要求。真跑结果见 §3.1。**注意 `build-exec` 是 Makefile 目标（`Makefile:52`），不是 Gradle 任务**——`./gradlew build-exec` 会报 `Task 'build-exec' not found`；正确命令是 `make build-exec`（含前端）或 `./gradlew executableJar`（跳过前端，若 `ui/dist` 已存在）。

### 1.6 边界、非目标与验收表现

- 本机需要 **JDK 25**；`make install` 还会把可执行 jar 复制到 `~/.kestra/current/bin/kestra`（`Makefile:55` 起）。
- `make build` 会先 `clean` 再全量 build（含测试）——**最慢路径**，CI 才用。
- 本篇不覆盖：插件构建（`Makefile` 的 `clone-plugins`/`build-plugins` 是外部插件仓库流程）、Maven 发布（`build.gradle:762` 的 `mavenPublishing`）。

---

## 2. 开发视角：当前代码怎样实现

### 2.1 实现地图：进程、入口、注册点、核心源码与测试

| 角色 | 文件 · 符号 |
|---|---|
| 构建入口 | `build.gradle` · `plugins`（`com.gradleup.shadow` 9.6.1、`application`、`jacoco-report-aggregation`、`net.researchgate.release` 3.2.0） |
| 主类 | `build.gradle:45` · `mainClassName = "io.kestra.cli.Kestra"` |
| Java 版本 | `build.gradle:53` · `toolchain { languageVersion = JavaLanguageVersion.of(25) }` |
| 可执行 jar | `build.gradle:589` · `writeExecutableJar` / `build.gradle:616` · `executableJar` |
| 前端构建 | `Makefile:50` · `build-frontend` |
| 自启动前缀 | `gradle/jar/selfrun.sh`（Unix）/ `gradle/jar/selfrun.bat`（Windows） |
| 模块清单 | `settings.gradle` · `include`（23 模块） |

### 2.2 技术前置条件：配置、依赖、初始化、权限与数据

| 项 | 值 | 证据 |
|---|---|---|
| Gradle 版本 | 9.9.3 | `gradle/wrapper/gradle-wrapper.properties` · `distributionUrl` |
| JDK | 25（toolchain 三处） | `build.gradle:53,79,200` |
| JVM 参数 | `-Xmx2g -XX:MaxMetaspaceSize=512m -XX:+ExitOnOutOfMemoryError -XX:+HeapDumpOnOutOfMemoryError` | `gradle.properties` · `org.gradle.jvmargs` |
| 并行/缓存 | `org.gradle.parallel=true`、`org.gradle.caching=true`、`org.gradle.priority=low` | `gradle.properties` |
| Node | ≥24（`.nvmrc` 是 24） | `ui/.nvmrc`、`ui/package.json` engines |
| npm | ≥11.7（`engine-strict=true`） | `ui/package.json` engines |
| 测试超时 | 模块级 30 分钟默认（`GRADLE_TEST_TIMEOUT_MIN` 可覆盖），单方法 5 分钟 | `build.gradle:256-262` |
| 测试堆 | 按模块分级（见 `build.gradle:178-190`） | `testHeapSizes` |

### 2.3 真实调用链与关键源码锚点

```text
./gradlew executableJar
   │
   ▼
executableJar (build.gradle:616) ──dependsOn──▶ writeExecutableJar (build.gradle:589)
   │                                              │
   │                                              ▼
   │                              shadowJar (build.gradle:565) ──dependsOn──▶ jar (build.gradle:553)
   │                                              │
   ▼                                              ▼
   └──▶ Zip 打包 build/archives/          所有模块编译 + UI 资源
```

| 步骤 | 位置（文件 · 符号 +偏移） | 这一步在代码里是什么 |
|---|---|---|
| 入口 | `build.gradle:616` | 注册 Zip 任务，产出 `build/archives/kestra-2.2.0-SNAPSHOT.zip` |
| 写可执行 jar | `build.gradle:589` | 拷贝 shadow jar 字节 + 贴 `selfrun.sh/.bat` 前缀 + 设可执行位 |
| fat jar | `build.gradle:565` | `mergeServiceFiles()`、`zip64=true`、`duplicatesStrategy=INCLUDE` |
| 基础 jar | `build.gradle:553` · `jar` `+0` | manifest 写 `Main-Class` 与 `X-Kestra-*` 属性 |
| 自启动 | `gradle/jar/selfrun.sh:1` · `#!/usr/bin/env sh` `+0` | 设插件/配置路径、校验 Java ≥25、`exec java ... -jar "$0"` |

### 2.4 字段、转换、状态、持久化与响应

可执行 jar 的「自解压前缀」机制值得单独讲清：`writeExecutableJar` 在 fat jar 的**字节前面**贴一段 shell 脚本（`selfrun.sh`），中间用 `END_OF_KESTRA_SELFRUN` 标记分隔（`build.gradle:606-610`）。这样文件同时是**合法的 shell 脚本**（头部脚本直接 `exec java -jar "$0"`，`$0` 指向自身）**和合法的 zip**（`ZipPrefixer.applyPrefixBytesToZip` 把偏移量写进 zip 的 EOCD，让 `java -jar` 能正确找到 zip 起点）。`selfrun.sh` 还做了三件运行时必需的事（`gradle/jar/selfrun.sh:3-12`）：

| 变量 | 默认 | 作用 |
|---|---|---|
| `KESTRA_PLUGINS_PATH` | `$(dirname $0)/plugins` | 插件目录 |
| `KESTRA_CONFIGURATION_PATH` | `$(dirname $0)/confs` | 配置文件目录；`KESTRA_CONFIGURATION` 环境变量非空时把内容写成 `application.yml` |
| `JAVA_ADD_OPENS` / `KESTRA_JAVA_OPTS` | 固定 | `--add-opens java.base/...`（snowflake/Azure/grpc 需要）+ `-XX:MaxRAMPercentage=50.0` |

### 2.5 分支、失败处理与必须保持的规则

| 规则 | 原因 |
|---|---|
| JDK 25 必须 | `build.gradle` toolchain 三处都写死 25，Java 24 会 toolchain 解析失败 |
| 可执行 jar 不用 `java -jar` 也能跑 | 前缀脚本让文件成为 self-executing；`java -jar` 仍可用（zip 偏移正确） |
| 测试堆按模块分 | 单一全局值要么浪费（小模块）要么 OOM（core 2560m）；`testHeapSizes` 映射 |
| `executableJar` 不跑测试 | 想快出产物用 `make build-exec`，想跑测试用 `make build`（但慢） |

### 2.6 开发图、配置表与异常对照表

见 2.1 / 2.2 两表。异常对照：

| 现象 | 根因 | 处理 |
|---|---|---|
| `Could not resolve toolchain: matching 'JavaLanguageVersion.of(25)'` | 本机 JDK 非 25 | 装 JDK 25 并设 `JAVA_HOME` |
| `EBADENGINE` | npm < 11.7 | `npm i -g npm@11.16.0` 或用 `.nvmrc` 对应 Node |
| `Test ... FAILED` | 某模块测试挂了 | 看 `build/reports/tests/` 或 `--tests "类名"` 定位 |

---

## 3. 验证、缺口与后续修改

### 3.1 代码回核与生产实测记录

| 项 | 结果 |
|---|---|
| 构建脚本逐行回核 | ✅ `build.gradle` 909 行、`Makefile`、`selfrun.sh` 全部读毕 |
| 本机 JDK | ✅ `25.0.2 LTS`，`JAVA_HOME` 指向 `jdk-25.jdk`，满足三处 `of(25)` |
| 编译耗时 | ✅ 二次构建 `executableJar` 4m55s（首次 23m44s 因 Maven Central 429 在 `worker-controller:generateProto` 失败） |
| 产物大小 | ✅ `build/executable/kestra-2.2.0-SNAPSHOT` 194 MB（203,638,215 B）；`build/libs/kestra-2.2.0-SNAPSHOT.jar` 194 MB；`build/archives/kestra-2.2.0-SNAPSHOT.zip` 178 MB |
| 可执行 jar 自解压 | ✅ `--help` → `Usage: kestra [-hV] [COMMAND]`，Commands 含 plugins/server/flow |
| 网络依赖 | ⚠️ Maven Central `repo.maven.apache.org` 冷缓存返回 **429**（`com.google.protobuf:protoc:4.36.2` 等）；用阿里云镜像 `maven.aliyun.com/repository/public`（写 `~/.gradle/init.d/aliyun-mirror.gradle`）后构建成功 |

### 3.2 已知缺口和待验证事项

- ✅ 编译全流程已实跑：`./gradlew executableJar` 成功（82 tasks: 46 executed, 36 up-to-date），见 §3.1。
- ✅ 产物字节数与自解压行为已实测（`--help` 可跑）。
- ⚠️ **依赖网络**：Maven Central 冷缓存 429 会卡 `generateProto`；本机已加阿里云镜像 init 脚本缓解，换机或清缓存需注意。

### 3.3 修改联动清单、源码索引与关联文档

- 关联：`02-产物生成`（jar 如何进 Docker/k8s）、`03-部署`（jar 如何启动）、`04-配置`（`KESTRA_CONFIGURATION`/`KESTRA_PLUGINS_PATH` 运行时语义）。
- 改 `build.gradle` 的 toolchain 版本会同时影响 01/02/03 三篇的「前置条件」。
