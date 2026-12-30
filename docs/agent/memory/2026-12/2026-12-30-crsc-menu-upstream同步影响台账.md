# 2026-12-30 左侧导航「新菜单页 / 返回原菜单」实现与 upstream 同步影响台账

## 一句话结论

按 A 方案在 fork 的 `ui/src/override/components/LeftMenu.vue` 内实现「新菜单页只有『返回原菜单』→ 切到 Kestra 原左侧导航 + 末尾『退出』→ 切回」，**未改任何 upstream 源文件**（只额外给两份 i18n 各加了 2 个 key）。

## 需求口径

| 项 | 结论 |
|---|---|
| 新菜单页 | 只有「返回原菜单」；点击后切到原菜单 |
| 原菜单 | Kestra 现有左侧导航原样，末尾多一个「退出」；点击后切回新菜单页 |
| 默认 / 持久化 | 默认新菜单页；视图状态在组件 `ref` 内，不持久化 |

## 改动清单

| 文件 | 改动 | 性质 |
|---|---|---|
| `ui/src/override/components/LeftMenu.vue` | 加 `showOriginal` ref、`KsSideBarItem` 切换按钮，新菜单页下 `:menu="[]"` 且隐藏原有 footer 项 | fork 自有 override |
| `ui/src/override/components/LeftMenu.spec.ts` | 新增单测，覆盖默认 → 返回原菜单 → 退出 三段切换 | 新增测试 |
| `ui/src/translations/en.json`、`zh_CN.json` | 新增 `return to original menu` / `exit menu` 两个 key（紧跟 `toggle menu`） | upstream 文件，最小增量 |

## upstream 同步影响评估（按新铁律）

| 检查点 | 影响方式 | 同步后处置 |
|---|---|---|
| `LeftMenu.vue` | fork 自有 override，upstream 通常不改它；但 upstream 若改 `SideBar.vue` / `LeftMenu.vue` 模板约定或 footer 结构，可能冲突或使按钮失效 | merge 时逐行核对本文件；跑下方回归检查 |
| `SideBar.vue` 的 `#footer` slot 与 `KsSideBarItem` 契约 | 本功能依赖 `#footer` slot 存在、`KsSideBarItem` 接受 `@click`；当前 upstream 两者均具备 | upstream 若移除/改名 `#footer` 或改 `KsSideBarItem` 事件签名，本功能会静默失效，需同步适配 |
| `en.json` / `zh_CN.json` 两行新增 key | 上游改 `toggle menu` 附近会产生文本冲突；上游若删/改名这两个 key 则渲染出原始 key | merge 时保住这两行；其他语言按 en 回退，无需逐语种补 |
| `useLeftMenu.ts` | **未改**。`useLeftMenu()` 仍返回原菜单，upstream 改菜单树不影响切换逻辑 | 无需处理 |

**已知限制（同步时复核）**：upstream `SideBar.vue` 里的「收藏（Favourites）」区块由 `bookmarksStore.pages` 独立控制，新菜单页下若用户有收藏仍会显示。要彻底只留一个入口需改 upstream `SideBar.vue` 或加 CSS，代价与 upstream 冲突风险更高，本次刻意不动；后续同步 upstream 时一并复核该行为是否可接受。

## 同步后回归检查项

1. 打开页面默认只显示「返回原菜单」
2. 点「返回原菜单」→ Kestra 左侧导航正常显示，末尾多一个「退出」，原有 footer（ProductTour / Admin / Environment / Auth）正常
3. 点「退出」→ 回到只显示「返回原菜单」
4. `cd ui && npx vitest run --project=unit src/override/components/LeftMenu.spec.ts`

## 本次验证

- `npx vitest run --project=unit src/override/components/LeftMenu.spec.ts`：1 passed
- `npx oxlint` 改动的两个 vue/ts 文件：0 warnings / 0 errors
- `npx vue-tsc --build tsconfig.app.json` 与 `npx vue-tsc --project tsconfig.test.json`：均通过
- 两份翻译 JSON 解析通过
- 既有 `src/override/components/useLeftMenu.spec.ts` 失败（`getActivePinia()` 未初始化），属改动前既有问题，与本次改动无关（`useLeftMenu.ts` 无 diff）
