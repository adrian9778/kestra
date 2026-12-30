# 需求：PSS 用户信息与统一登录（OAuth2）迁移到 Kestra

> 状态：初稿
> 日期：2026-12-29
> 关联评估：`docs/analyze/01-评估-PSS与Kestra认证现状.md`
> 关联设计：`docs/analyze/03-设计-PSS统一登录迁移方案.md`
> 前置约束（用户 2026-12-29）：**设计以添加为主，尽量不修改已有内容；必须修改时把修改量降到最小。**

---

## 1. 背景与目标

PSS 使用「`sb.user` 用户表 + 角色/公司数据权限 + Spring Security OAuth2（统一登录 IAM）」。Kestra OSS 当前是单用户 Basic Auth。目标是在 Kestra 中新增与 PSS 等价的用户信息与统一登录能力，并保持 Kestra 现有 Basic Auth、CSRF、前端登录壳子、插件与执行链路不受影响。

### 目标

1. 支持通过统一登录（OAuth2 Authorization Code）登录 Kestra UI。
2. 用户身份来自 OAuth2 用户信息接口的 `loginName` 字段。
3. 登录、登出行为可配置，登出时能跳转 IdP 登出。
4. 关闭开关时保留现有 Basic Auth 全部能力，作为回退路径；不与新链路互相破坏。
5. 所有新增能力默认关闭，关闭时系统行为与现在完全一致。
6. 通过统一开关 `kestra.sso.enabled` 在「原有用户管理与登录」与「统一登录」两种模式间切换；切换为统一登录后隐藏并禁用本地登录、修改密码与用户管理（添加/查询/删除用户等）功能。
7. 统一登录的用户与角色来源使用 PSS 8081 实例的数据库（金仓 `pss_8081`，地址 `10.13.49.25:54321`，表 `sb.user`、`sb.role` 等），通过 `kestra.sso.pss-db` 独立配置懒加载读取，不改动 Kestra 自身执行库。

### 非目标（本期不做）

- 不搬 PSS 的角色/功能权限/公司层级数据权限（`User.groovy` 的 `getCompanyIdList` 等）——Kestra OSS 无 RBAC，属 EE 能力范围。
- 不搬 PSS 的密码哈希（ARGON2）、本地表单登录页（`login.hbs`）、验证码。
- 不搬 PSS 的 `jwt.secret`、`clientSecret`、`usernamePasswords` 等敏感配置值。
- 不实现用户管理后台（用户增删改查 UI）。

---

## 2. 用户与场景

| 角色 | 场景 | 期望结果 |
|---|---|---|
| 平台用户 | 从统一登录 IdP 进入 Kestra | 无需输入 Kestra 密码即可进入 UI |
| 平台用户 | 点击登出 | 本地会话清除，并跳转 IdP 登出页 |
| 部署者 | 通过配置开启/关闭统一登录 | 开关生效，无需改代码 |
| 部署者 | 未开启统一登录 | 系统行为与当前 Basic Auth 完全一致 |
| 部署者 | 开启统一登录 | 本地登录与用户管理功能隐藏且不可调用，只能走统一登录 |
| 运维/审计 | 统一登录用户访问 API | 每次请求都被鉴权，日志不泄露 token |

---

## 3. 功能需求

### FR-1 统一登录入口

- FR-1.1 开启统一登录后，登录页提供「统一登录」入口（可配置文案/按钮），点击后发起 OAuth2 Authorization Code 跳转。
- FR-1.2 未开启时，登录页不显示该入口，行为不变。
- FR-1.3 登录成功回跳到 `from` 指定的站内地址（复用现有 `loginRedirectHint` 的站内路径校验规则）。

### FR-2 OAuth2 回调与用户映射

- FR-2.1 回调校验 `state`（防 CSRF），校验失败返回 400 且不建立会话。
- FR-2.2 用授权码换取 access token，再从 userinfo 端点读取用户信息。
- FR-2.3 以配置的 `userNameAttributeName`（PSS 为 `loginName`）取用户标识；缺失或空则拒绝登录。
- FR-2.4 用户标识必须通过白名单/后缀规则校验（可配置），不满足则拒绝并展示「未授权」提示。

### FR-3 会话

- FR-3.1 登录成功后签发 HttpOnly 会话 cookie（JWT），并在 cookie 中记录用户标识与过期时间。
- FR-3.2 同时写入现有 `kestraBasicAuthenticated=true` 标志 cookie，使现有 UI 登录态判断逻辑无需修改。
- FR-3.3 会话过期或签名无效时，按未登录处理（401/跳登录）。
- FR-3.4 支持配置会话有效期（对应 PSS `sessionTimeout: 30` 分钟语义）。

### FR-4 登出

- FR-4.1 登出时清除本地会话 cookie（JWT 与标志 cookie）。
- FR-4.2 若配置了 IdP `logoutUrl`，登出后跳转到该地址（含指回本站的参数），否则回本站登录页。
- FR-4.3 登出接口保留现有 Basic Auth 的清理行为，不破坏原有登出。

### FR-5 登录失败提示

- FR-5.1 OAuth2 回调失败（未授权/用户不存在/换取 token 失败）跳转到登录页并展示统一错误文案。
- FR-5.2 错误文案不包含 token、client secret 等敏感信息。

### FR-6 现有能力兼容

- FR-6.1 未开启统一登录时，`/api/v1/login`、`/api/v1/logout`、`/api/v1/{tenant}/basicAuth`、`/configs/login` 行为不变。
- FR-6.2 现有 CSRF 防护继续对所有写请求生效，统一登录会话同样受保护。
- FR-6.3 现有公开端点（webhook、`/ping` 等）继续免认证。

### FR-7 模式切换与功能隐藏

- FR-7.1 唯一开关 `kestra.sso.enabled`：false=原有用户管理与登录机制，true=统一登录方式。
- FR-7.2 开启统一登录后，隐藏并禁用：添加用户、用户查询/列表、删除用户、修改密码、本地用户名密码登录表单、`/setup` 初始化创建管理员。
- FR-7.3 隐藏以 UI 为准，同时后端拒绝相关接口调用，防止绕过 UI 直接调用。
- FR-7.4 关闭开关后恢复原有功能与登录方式，无需数据迁移。

---

## 4. 非功能需求

| 类别 | 要求 |
|---|---|
| 可配置 | 所有 OAuth2 参数（clientId、authorizationUri、tokenUrl、userInfoUrl、userNameAttributeName、logoutUrl、允许的用户名后缀/白名单、会话有效期）走配置，默认关闭 |
| 安全 | token/clientSecret 不进日志、不进 URL query（userinfo 调用用 Authorization 头）；cookie HttpOnly + Secure（按请求派生）+ SameSite |
| 可观测 | 登录成功/失败/登出有结构化日志（不含凭据） |
| 兼容 | 不启用 `micronaut.security.enabled`，不替换现有过滤器 |
| 可回退 | 关闭开关后行为恢复如初，无需数据迁移 |
| 可切换 | 通过 `kestra.sso.enabled` 在原有机制与统一登录间切换，开启后用户管理功能隐藏且接口拒绝 |
| 测试 | 回调 state 校验、用户映射、会话过期、登出跳转有单元测试；端到端流程在运行实例验证 |
| 数据来源 | 统一登录的用户/角色从 PSS 8081 数据库（`pss_8081` 库 `sb.user`/`sb.role`）读取，配置走 `kestra.sso.pss-db` 懒加载连接，关闭 SSO 时不连接该库 |

---

## 5. 约束

1. **增量添加**：新增独立类/文件优先；对现有文件的修改限定为必要挂载点，并逐处列出。
2. **不破坏现状**：不改 `BasicAuthService` 的凭据存储与校验逻辑。
3. **不引入冲突**：不开启 Micronaut Security 全局过滤，避免 `BasicAuthService`/`AuthenticationFilter` 因 `@Requires` 失效。
4. **无真实密钥入库**：配置值以环境变量/占位符给出。
5. **数据库边界**：Kestra 只读访问 PSS 8081 库的 `sb.user`/`sb.role` 等表，不写数据、不建表、不改表结构。

---

## 6. 验收标准

- [ ] 未配置 OAuth2 时，现有登录/登出/CSRF 行为无变化，相关测试通过。
- [ ] 配置 OAuth2 后，点击「统一登录」能完成授权码流程并进入 UI。
- [ ] 回调 state 不匹配时拒绝登录。
- [ ] userinfo 缺少 `loginName` 或用户不在允许范围时拒绝并给出提示。
- [ ] 统一登录用户可正常调用受保护 API，并受 CSRF 保护。
- [ ] 登出后本地 cookie 清除，且配置了 `logoutUrl` 时跳转 IdP。
- [ ] 会话过期后访问受保护页面回到登录页。
- [ ] 会话 cookie 为 HttpOnly，值不可读于脚本；日志中无 token/secret。

---

## 7. 待确认项

| # | 问题 | 影响 | 当前建议 |
|---|---|---|---|
| Q1 | 统一登录 IdP 的正式环境地址与 clientId/clientSecret 由谁提供？ | 配置值 | 先用占位符，部署时注入 |
| Q2 | 是否要求首次 OAuth2 登录自动在 Kestra 建用户/角色？ | 用户模型范围 | 本期不建，仅做身份映射；如需要另立需求 |
| Q3 | `loginName` 允许范围按邮箱后缀还是全量白名单？ | 校验规则 | 配置化，支持后缀/正则/白名单三种模式 |
| Q4 | 会话有效期是否对齐 PSS 的 30 分钟？ | 会话策略 | 默认 30 分钟，可配 |
| Q5 | 关闭开关时是否仍允许通过接口使用 Basic Auth？ | 交互 | 是；开启统一登录后本地登录与用户管理入口隐藏且接口拒绝，回退靠关闭开关 |
