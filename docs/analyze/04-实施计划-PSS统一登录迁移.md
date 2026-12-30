# 实施计划：PSS 用户信息与统一登录（OAuth2）迁移到 Kestra

> 状态：初稿
> 日期：2026-12-29
> 关联：`docs/analyze/01-评估-PSS与Kestra认证现状.md`、`docs/analyze/02-需求-PSS统一登录迁移.md`、`docs/analyze/03-设计-PSS统一登录迁移方案.md`
> 原则：**增量添加**；每个阶段先证明「关闭开关时行为不变」，再开新链路。

---

## 阶段总览

| 阶段 | 目标 | 产物 | 验证 |
|---|---|---|---|
| P0 | 基线确认 | 现有登录/登出/CSRF 测试基线 | 现有测试全绿 |
| P1 | 配置与骨架 | `SsoAuthConfiguration` + 默认关闭 + `isSsoEnabled` 字段 | 关闭时 `/configs/login` 新增 `isSsoEnabled=false`，现有行为不变 |
| P1b | 模式切换与隐藏 | 开启统一登录后隐藏并禁用本地登录与用户管理功能 | 开启后登录页仅统一登录；`/setup`、修改密码、用户增删查入口不可见且接口被拒 |
| P1c | PSS 数据源接入 | 配置 `kestra.sso.pss-db` 指向 PSS 8081 金仓库 `pss_8081` | 连接参数来自环境变量；关闭 SSO 时不访问该库 |
| P2 | OAuth2 流程 | 登录入口、回调、state 校验、token 交换、userinfo | 单元测试：state 校验、用户映射、失败提示 |
| P3 | 会话与鉴权 | JWT 签发/校验、`AuthenticationFilter` 接入 | 有效会话可通过 API 鉴权，过期/无效拒绝 |
| P4 | 登出 | 清 cookie + 跳 IdP 登出 | 登出后无法访问受保护 API |
| P5 | 前端 | 登录页按钮、登出跳转、守卫边界 | 浏览器端到端流程可走通 |
| P6 | 加固与回归 | 开放重定向、CSRF、日志脱敏、安全回归 | 全量相关测试 + 运行实例验证 |

---

## 任务清单

### P0 基线确认

- [ ] 运行现有认证相关测试，记录基线结果。
  - `webserver` 模块 `AuthenticationFilterTest`、`CsrfTokenFilterTest` 等。
- [ ] 确认 `micronaut.security.enabled` 保持未设置（false），自研过滤器生效。
- [ ] 确认 `JWT` cookie 名未被其他模块占用。

### P1 配置与骨架

- [ ] 新增 `SsoAuthConfiguration`（`@ConfigurationProperties("kestra.sso")`），默认 `enabled=false`。
- [ ] `MiscController.LoginConfiguration` 追加 `isSsoEnabled` 字段（关闭时返回 false）。
- [ ] 配置示例写入文档/占位符，不提交真实 secret。

### P1b 模式切换与功能隐藏

- [ ] 前端读取 `isSsoEnabled`，为 true 时隐藏本地用户名密码登录表单、`/setup` 创建管理员、修改密码入口与 `ChangePasswordDialog`。
- [ ] 用户管理相关菜单/路由/入口（添加用户、用户查询、删除用户等）在 `isSsoEnabled=true` 时不展示；当前 OSS 无多用户管理页，需确认目标入口位置（见 D6）。
- [ ] 后端在 `isSsoEnabled=true` 时拒绝 `/api/v1/login`、`/api/v1/{tenant}/basicAuth`（含初始化/改密/用户管理接口），返回 403/404。
- [ ] `kestra.sso.enabled=false` 时上述功能与行为完全不变。

### P1c PSS 数据源接入

- [ ] 配置 `kestra.sso.pss-db`：`jdbc:postgresql://10.13.49.25:54321/pss_8081`，驱动 `org.postgresql.Driver`，账号密码走环境变量；不写入 `datasources:` 段（Micronaut 会立即建池并 fail-fast）。
- [ ] 新增 `SsoPssUserRepository`：仅在 `kestra.sso.enabled=true` 且首次用到时懒建连接，关闭时不连接 PSS 库。
- [ ] 只读访问 `sb.user`（登录名 `name`、状态 `status`、角色 `roles`、公司 `company`、部门 `department`）与 `sb.role`。
- [ ] 连不上 PSS 库时登录失败并提示，不降级本地登录、不影响关闭开关时的原有登录。

### P2 OAuth2 流程

- [ ] `SsoLoginController`：`GET /api/v1/oauth2/login?from=` 生成签名 `state` 并 302 到 `authorizationUri`。
- [ ] `SsoLoginController`：`GET /api/v1/oauth2/callback` 校验 `state`、换取 token、调用 userinfo、映射 `loginName`。
- [ ] 失败路径：state 不匹配 → 400；userinfo 缺字段/不在白名单 → 跳登录页并提示。
- [ ] `from` 仅允许站内路径（`/` 开头且非 `//`）。

### P3 会话与鉴权

- [ ] `SsoSessionTokenService`：HS256 签发/校验 JWT，`exp` 由 `session-timeout-minutes` 控制。
- [ ] `SsoAuthService.isAuthenticated(request)`：验签 + 过期 + 白名单。
- [ ] `AuthenticationFilter` 接入 `ssoAuthService.isAuthenticated(request)`（`Optional` 注入，关闭时不影响）。
- [ ] 登录成功后同时写 `JWT` 与 `kestraBasicAuthenticated=true`。

### P4 登出

- [ ] `MiscController.logout()` 在 SSO 开启时追加清除 `JWT` cookie。
- [ ] 提供 IdP 登出 URL 拼接（保留 IdP 侧 `redirctToUrl` 参数拼写）。
- [ ] 未开启 SSO 时登出行为不变。

### P5 前端

- [ ] 新增 `SsoLoginButton.vue`，在 `isSsoEnabled=true` 时展示于登录页。
- [ ] 开启统一登录时隐藏本地登录表单，只保留统一登录入口。
- [ ] `ui/src/utils/basicAuth.ts` 登出后按配置跳转 IdP 登出。
- [ ] 处理 `isBasicAuthInitialized=false` 且 `isSsoEnabled=true` 时 `/setup` 守卫的边界（待 D2 确认）。
- [ ] 文案走 i18n，不硬编码用户可见字符串。

### P6 加固与回归

- [ ] 日志脱敏：不记录 token、clientSecret、state 值。
- [ ] 安全回归：CSRF 对写请求生效；开放重定向防护；会话固定防护。
- [ ] 运行实例端到端验证（登录、登出、过期、失败提示）。

---

## 验收对照

| 验收项（需求 §6） | 对应任务 |
|---|---|
| 未配置 OAuth2 时行为不变 | P0、P1 |
| 授权码流程可完成登录 | P2、P3 |
| state 不匹配拒绝登录 | P2 |
| userinfo 缺字段/不在范围拒绝 | P2 |
| SSO 用户可访问受保护 API 且受 CSRF 保护 | P3、P6 |
| 登出清 cookie 并跳 IdP | P4 |
| 会话过期回登录页 | P3 |
| cookie HttpOnly、日志无敏感信息 | P3、P6 |

---

## 风险与对策

| 风险 | 影响 | 对策 |
|---|---|---|
| 开启 `micronaut.security.enabled` 导致现有过滤器失效 | Basic Auth 整体不可用 | 绝不开启；沿用自研过滤器 |
| 用户管理仅隐藏入口但后端未拒绝 | 可绕过 UI 调用接口 | 前后端同时按 `isSsoEnabled` 判定；后端控制器层拒绝 |
| `AuthenticationFilter` 改错导致未登录可访问 API | 安全漏洞 | 改前后跑 `AuthenticationFilterTest`；只加「或」判断 |
| state cookie 与多标签页冲突 | 登录偶发失败 | state 绑定一次性 cookie，短 TTL；失败重新发起登录 |
| 会话密钥未配置 | 多节点/重启后会话失效 | 启动生成并持久化到 `Setting`，或要求环境变量注入 |
| IdP 不可达/字段变更 | 登录失败 | 超时与错误提示；配置化字段名；失败不影响 Basic Auth |
| 开放重定向 | 钓鱼 | `from` 站内路径校验 |

---

## 待确认（需产品/运维拍板）

| # | 问题 | 影响 | 建议 |
|---|---|---|---|
| D1 | `loginName` 校验规则：邮箱后缀 / 正则 / 全量白名单？ | 登录准入 | 默认正则 `.*`，部署收紧 |
| D2 | `isBasicAuthInitialized=false` 且开启 SSO 时是否跳过 `/setup`？ | 首次部署 | 允许 `/login` 走 SSO |
| D3 | 会话有效期是否对齐 PSS 的 30 分钟？ | 会话策略 | 默认 30 分钟 |
| D4 | 是否需要自动建用户/角色？ | 范围 | 本期不做，仅身份映射 |
| D5 | 开启统一登录后是否保留 Basic Auth 作为隐藏回退？ | 交互 | 不保留入口；回退靠关闭开关 |
| D6 | 「添加用户/用户查询/删除用户」当前不在 OSS 仓库中，目标入口属于 EE IAM 还是后续自建多用户管理？ | 隐藏落点 | 先按参数设计预留，确认后落到具体页面与接口 |
| D7 | PSS 库连接账号/密码由谁提供、是否只读账号？ | 数据源接入 | 部署时通过环境变量注入，建议只读账号 |
