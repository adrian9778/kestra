# 2026-12-29 crsc-menu（原「DSH 插件」→ 实为 Kestra 中使用的插件）

> ⚠️ 2026-12-30 纠偏：**原记录作废**。需求被误判成「DSH 客户端插件」，实际目标是**能在 Kestra 中使用的插件**，不是 DSH 插件。
> 原代码已删除，下面是纠偏记录 + 重新评估 + 老板澄清后的设计。

## 纠偏记录（2026-12-30）

- 原实现 `plugins/crsc-menu/` 全部建立在 **DSH 宿主 API** 上：`window.__ModuleLoader__.load`、`cordis.patch.yml`、`ctx.slots` 接管 `sidebar.right.tab.guide`、`sidebarRightTabs.guide()`、`openTab(kind, {replaceTab: true})`、`ctx.locale.register`。Kestra 一个都没有。
- 该插件**从未安装进任何 DSH profile**（desktop / web 两个 profile 的 package.json、cordis.patch.yml 都 grep 不到），**从未真实渲染验证**过。
- 2026-12-30 10:01 删除 `plugins/crsc-menu/`；删除前打包备份：`/tmp/crsc-menu-dsh-backup-20261230-100152.tar.gz`（client.js / locale / cordis.patch.yml / icon.svg / docs / package.json）。
- 仓库 `plugins/` 目录只保留 git 跟踪的 `.gitkeep`。

## 原设计（已作废，仅存档）

右侧栏起始页换成「新菜单页」：罗盘 + 单个「原系统菜单」胶囊 → 点它切到「原系统菜单」视图（罗盘 + 各系统页面胶囊 + 末尾「退出」胶囊）→ 点系统页面走 `openTab(kind, {replaceTab: true})` 后 `close()`；「收缩」= 切换。视图状态不持久化。

## 设计定稿（2026-12-30 老板澄清）

| 项 | 结论 |
|---|---|
| 「插件」 | 指 **Kestra 中定义过的插件**（Kestra 插件体系），不是 DSH 插件 |
| 「原系统菜单」 | **Kestra 左侧导航**（`ui/src/components/layout/SideBar.vue`） |
| 新菜单页 | **只有一个「退出」**；点击后切到「原系统菜单」 |
| 原系统菜单 | Kestra 现有左侧导航原样，**末尾多一个「退出」**；点击后切回新菜单页 |
| 默认 | 进页面默认是新菜单页；状态不持久化 |

## 重新评估（Kestra 语境）

### 1. Kestra 插件能不能动左侧导航

- Kestra 插件 = Java 侧 SPI 实现，由 `core/src/main/java/io/kestra/core/plugins/PluginRegistry` 注册 / 扫描外部 plugin jar，提供 task / trigger / storage 等**后端执行能力**。
- 插件 jar 确实可以带 **plugin-ui**：`plugin-ui/manifest.json` + `plugin-ui.js`，前端用 module federation 远程加载（`ui/src/remoteComponents/useFederatedModule.ts`，后端 `PluginScanner` 读清单）。
- 但 **UI 插槽契约是封闭的**，只有两个（`ui/packages/slot-contracts/src/index.ts`）：
  - `asset-card-footer`
  - `execution-artifact`
  且都**按 task type 挂载**，不是全局 UI 钩子。
- **没有左侧导航的插槽**。⇒ 按 Kestra 现有插件定义，「把左侧导航换成新菜单页」**做不成插件**。

### 2. Kestra 的左侧导航在哪

- 菜单树：`ui/src/override/components/useLeftMenu.ts`（`computed` 生成 workspace / tenant admin 等分组与子项）
- 容器：`ui/src/override/components/LeftMenu.vue`（包 `ui/src/components/layout/SideBar.vue`），fork **已覆写**这两个文件
- 渲染：`SideBar.vue` 内联 `MenuLink`，有 `href` 才走 `RouterLink`，**没有 href 的项没有点击处理**（「退出」这类无路由项要补 `onClick` 支持）
- 另有一批**编译期**扩展点：`ui/src/override/**/xxxExtension.ts`（executionTabsExtension、pluginCatalogExtension、globalSearchExtension…），由 EE 构建通过 `override/` 别名替换，不是运行时插件，也做不了整页替换

### 3. 可选路线

| 路线 | 做法 | 评价 |
|---|---|---|
| A. UI override（推荐） | 改 `ui/src/override/components/` 的 useLeftMenu / LeftMenu，加「新菜单页 ↔ 原菜单+退出」切换状态 | 与 fork 现有定制一致、成本最低；属改源码，不是可安装插件 |
| B. 走扩展点 | 仿 `xxxExtension.ts` 注册菜单条目 | 只适合加条目，做不了整页替换；仍要改代码 |
| C. 真·可安装插件 | 自建前端插件加载机制 | 成本高、偏离 Kestra 架构，不建议 |
| D. 新增左侧导航插槽 | 在 `slot-contracts` 加一个 menu 槽 + 前端渲染 + 插件 UI 模块 | 才叫「Kestra 插件」，但要动 Kestra 核心三处，成本高 |

### 4. 阻塞项

「插件」按 Kestra 现有定义**做不到**这个菜单功能（无左侧导航插槽）。
需老板定：接受 **A（改 fork 前端 override）**，还是走 **D（给 Kestra 加左侧导航插槽）**。
