# 设计：PSS 用户信息与统一登录（OAuth2）迁移到 Kestra

> 状态：初稿
> 日期：2026-12-29
> 关联：`docs/analyze/01-评估-PSS与Kestra认证现状.md`、`docs/analyze/02-需求-PSS统一登录迁移.md`
> 核心约束：**增量添加、尽量不改已有代码**；必须改的挂载点逐处列出，能不改的不改。

---

## 1. 设计目标与边界

- 在 Kestra OSS 现有 Basic Auth 之上接入一条 OAuth2 统一登录链路，两种方式由同一开关互斥切换。
- 开关 `kestra.sso.enabled` 是认证模式选择器：关闭（默认）= 沿用原有用户管理与登录机制；开启 = 切换到统一登录，隐藏并禁用本地登录与用户管理功能。
- **不开启 `micronaut.security.enabled`**，不引入 `micronaut-security-oauth2` 全局过滤（会触发 `@Requires(notEquals="true")` 使现有过滤器/服务失效）。
- 会话采用 **签名 JWT cookie**（无服务端会话），cookie 名沿用 Kestra CSRF 已识别的 `JWT`。

---

## 2. 总体方案

```
浏览器                Kestra（新增 Sso* 组件）                         IdP（PSS 统一登录）
  |                        |                                            |
  |-- GET /api/v1/oauth2/login?from=/  ---> SsoLoginController           |
  |                        | 生成 state(签名+过期+from) 写临时 cookie    |
  |<-- 302 authorize?response_type=code&client_id&redirect_uri&state --->|
  |-------------------------------------------------------------------->|
  |<-- 302 callback?code=..&state=.. -----------------------------------|
  |-- GET /api/v1/oauth2/callback?code&state ---> SsoCallbackController |
  |                        | 校验 state cookie 与签名                    |
  |                        | POST tokenUrl (clientId/secret+code)       |
  |                        | GET userInfoUrl (Authorization: Bearer)    |
  |                        | 取 loginName，白名单校验                     |
  |                        | 签发 JWT cookie + kestraBasicAuthenticated  |
  |<-- 302 /ui/from --------|                                            |
  |                        |                                            |
  |-- 后续 /api/v1/* 请求 ---> AuthenticationFilter                       |
  |                        | basicAuthService.isAuthenticated(request)  |
  |                        |   || ssoAuthService.isAuthenticated(request)|
```

请求头示例（`Authorization: Bearer`，避免 PSS 的 token 进 URL query 问题）：

```http
GET /idp/oauth2/getUserInfo HTTP/1.1
Host: iam-t.crsc.isc
Authorization: Bearer <access_token>
```

---

## 3. 新增文件清单（全部新增，不改现有文件）

### 3.1 后端

| 新增文件 | 职责 |
|---|---|
| `webserver/.../configuration/SsoAuthConfiguration.java` | `@ConfigurationProperties("kestra.sso")`：enabled、clientId、clientSecret、authorizationUri、tokenUrl、userInfoUrl、logoutUrl、userNameAttributeName、redirectUri、sessionTimeoutMinutes、allowedLoginNamePattern、scopes |
| `webserver/.../services/SsoAuthService.java` | OAuth2 流程与 JWT 会话：`authorizationUrl(from)`、`handleCallback(code, stateCookie)`、`logoutUrl(request)`、`isAuthenticated(request)`、`isEnabled()` |
| `webserver/.../services/SsoSessionTokenService.java` | JWT 签发/校验（HMAC-SHA256，密钥来自配置或首次生成的持久化 Setting）；cookie 构造 |
| `webserver/.../services/SsoPssUserRepository.java` | 懒加载 PSS 用户库连接（`kestra.sso.pss-db`），只读查询 `sb.user` / `sb.role`，校验登录名存在且 `status=1` |
| `webserver/.../controllers/SsoLoginController.java` | `GET /api/v1/oauth2/login`、`GET /api/v1/oauth2/callback`，`@PreAuthRoute` |
| `webserver/src/test/.../SsoAuthServiceTest.java` | state 校验、用户映射、会话过期、登出 URL |
| `webserver/src/test/.../AuthenticationFilterTest` 新增用例 | 统一登录会话可通过 `AuthenticationFilter` |

### 3.2 前端

| 新增文件 | 职责 |
|---|---|
| `ui/src/components/sso/SsoLoginButton.vue` | 登录页「统一登录」按钮（纯组件） |
| `ui/src/utils/sso.ts` | `ssoLoginUrl(from)` / `ssoLogoutUrl()` 等纯函数 |

---

## 4. 现有文件的最小修改清单（逐处列出）

> 原则：每处只加「一行判断」或「一个可选字段」，不改原有逻辑。

### 4.1 后端修改（共 3 个已有文件）

| 文件 | 位置 | 修改内容 | 不改时的后果 |
|---|---|---|---|
| `webserver/src/main/java/io/kestra/webserver/filter/AuthenticationFilter.java` | `doFilter`（+87~+106） | ①在 `isConfigEndpoint` 路径判断里加入 `/api/v1/oauth2/` 前缀（放行 login/callback）②第 108 行改为 `!basicAuthService.isAuthenticated(request) && !ssoAuthService.isAuthenticated(request)`（注入 `Optional<SsoAuthService>`，关闭时为 `Optional.empty()`） | 登录/回调被 401 拦截；统一登录会话过不了鉴权 |
| `webserver/src/main/java/io/kestra/webserver/controllers/api/MiscController.java` | `getLoginConfiguration()`（+193~+202）与 `LoginConfiguration` record（+434） | 在返回的 `LoginConfiguration` 中追加可选字段 `isSsoEnabled`（默认 false）；`getLoginConfiguration()` 传入 `ssoAuthService.map(SsoAuthService::isEnabled).orElse(false)` | 前端无法知道 SSO 是否开启；关闭时新增字段为 false，行为不变 |
| `webserver/src/main/java/io/kestra/webserver/controllers/api/MiscController.java` | `logout()`（+297~+318） | 仅当 SSO 开启时追加清除 `JWT` cookie（`maxAge=0`，path=/，HttpOnly，SameSite=Lax）；Basic Auth cookie 清除逻辑不动 | 统一登录登出后 `JWT` 残留 |

> 说明：`CsrfTokenFilter` 已识别 `JWT` cookie 名（`CsrfTokenFilter.java` +40、+90），**无需修改**。`BasicAuthService` 完全不动。

> 依赖说明：`webserver/build.gradle` 目前只有测试依赖含 `micronaut-jooq`，未含 PostgreSQL 驱动。PSS 库使用金仓（PostgreSQL 协议），需在 `webserver` 增加 `runtimeOnly("org.postgresql:postgresql")`（该依赖已在 `jdbc-postgres` 中声明），属于新增依赖。

### 4.2 前端修改（共 5 处）

| 文件 | 位置 | 修改内容 |
|---|---|---|
| `ui/src/components/basicauth/BasicAuthLogin.vue` | 模板表单前（`<KsForm` 之前）与 `checkServerInitialization()` 附近 | 当 `isSsoEnabled` 为 true 时渲染 `<SsoLoginButton :from="redirectPath" />` 并隐藏本地用户名/密码表单；关闭时原有表单与逻辑不变 |
| `ui/src/components/basicauth/BasicAuthSetup.vue` | 初始化页守卫 | 当 `isSsoEnabled` 为 true 时不再要求创建管理员用户，直接跳转统一登录入口；关闭时行为不变 |
| `ui/src/utils/basicAuth.ts` | `logout()`（+10~+19） | 登出后若 SSO 开启则跳转 IdP 登出 URL（由 `ssoLogoutUrl()` 提供），否则维持现状回 `/login` |
| `ui/src/override/components/auth/Auth.vue` | `logout()`（+88~+93）与 `canChangePassword` | 登出改为调用扩展后的登出函数（或 `window.location.href` 指向登出接口）；`isSsoEnabled` 为 true 时隐藏「修改密码」入口与 `ChangePasswordDialog` |
| `ui/src/main.ts` | `beforeResolve`（+108~+172） | `kestraBasicAuthenticated=true` 标志 cookie 使现有 `BasicAuth.isLoggedIn()` 判定继续成立；仅需按 D2 放宽 `/setup` 守卫 |

> 守卫说明：SSO 登录成功后同时写 `kestraBasicAuthenticated=true`，`BasicAuth.isLoggedIn()` 与现有路由守卫无需改动；仅当 `isBasicAuthInitialized=false` 且 `isSsoEnabled=true` 时，`beforeResolve` 中「未初始化→/setup」需放宽为允许 `/login`（这是唯一需要额外处理的边界，列入待确认）。

---

## 5. 配置项设计

```yaml
kestra:
  sso:
    enabled: false                     # 默认关闭，关闭时行为不变
    client-id: ${SSO_CLIENT_ID:}
    client-secret: ${SSO_CLIENT_SECRET:}
    authorization-uri: https://iam-t.crsc.isc/idp/oauth2/authorize
    token-url: https://iam-t.crsc.isc/idp/oauth2/getToken
    user-info-url: https://iam-t.crsc.isc/idp/oauth2/getUserInfo
    logout-url: https://iam-t.crsc.isc/idp/profile/OAUTH2/Redirect/GLO
    user-name-attribute-name: loginName
    redirect-uri: http://10.0.67.130:8080/api/v1/oauth2/callback
    session-timeout-minutes: 30
    allowed-login-name-pattern: ".*"    # 可配后缀/正则/白名单
    scopes: []
```

- 配置值全部走环境变量注入，仓库不落真实 secret。
- `logout-url` 的 `redirctToUrl` 参数拼写保持 IdP 侧原样。

### 5.1 模式开关：`kestra.sso.enabled`（已预置参数）

该参数是唯一的认证模式开关，不新增第二个模式参数，避免两个开关组合出歧义状态：

| `kestra.sso.enabled` | 认证模式 | 登录方式 | 用户管理功能 |
|---|---|---|---|
| `false`（默认） | 原有模式 | 本地 Basic Auth（`/setup` 初始化管理员、`/login` 用户名密码登录、修改密码） | 全部保留 |
| `true` | 统一登录模式 | OAuth2 Authorization Code 统一登录 | 全部隐藏并禁用 |

统一登录模式下需要隐藏/禁用的功能（UI 隐藏 + 后端拒绝，不能只藏入口）：

| 功能 | 关闭时 | 开启时 | 落点 |
|---|---|---|---|
| 添加/初始化用户 | 保留 | 隐藏；`/setup` 不再要求创建管理员 | `BasicAuthSetup.vue`、`/api/v1/{tenant}/basicAuth` |
| 用户查询/列表 | 保留（多用户管理若存在） | 隐藏；用户管理页与菜单不展示 | 用户管理路由/菜单（EE IAM 或后续多用户管理） |
| 删除用户/编辑用户/重置密码 | 保留 | 隐藏；相关操作入口不展示 | 用户管理路由/菜单、对应后端接口 |
| 修改密码 | 保留 | 隐藏；`ChangePasswordDialog` 不挂载 | `Auth.vue`、`/api/v1/{tenant}/basicAuth` |
| 本地用户名密码登录表单 | 保留 | 隐藏；登录页只保留「统一登录」按钮 | `BasicAuthLogin.vue`、`/api/v1/login` |
| 用户管理接口（增/查/删/改） | 保留 | 后端直接拒绝（403/404），防止绕过 UI 调用 | 对应用户管理控制器 |

- 前端依据 `/configs/login` 返回的 `isSsoEnabled` 决定隐藏，不读 `localStorage` 等可篡改值。
- 后端依据同一配置在控制器层拒绝写操作与用户管理请求，保证关闭/开启语义在 API 层一致。
- 当前 OSS 仅有单用户 Basic Auth（`/setup`、`/login`、修改密码），不存在「添加/查询/删除用户」多用户管理页；该参数设计同时约束 OSS 现有入口与 EE/后续多用户管理入口，功能是否存在于当前仓库见待确认项。

### 5.2 PSS 数据源：统一登录使用的用户库与表

统一登录的用户身份与角色来源为 PSS 8081 实例使用的金仓（KingbaseES，兼容 PostgreSQL 协议）数据库，Kestra 通过独立数据源只读访问，不改变 Kestra 自身 repository/queue 的库。

| 项 | 取值 | 证据 |
|---|---|---|
| 实例 | PSS 8081（`http://10.13.49.25:8081/pss/`，systemd `pss2`） | PSS `.gitea/workflows/package.yaml` PSS2-8081 任务 |
| 数据库 | `pss_8081` | PSS `.idea/dataSources.xml` 的 `pss_8081(金仓)` |
| 地址 | `jdbc:postgresql://10.13.49.25:54321/pss_8081` | 同上 |
| 驱动 | `org.postgresql.Driver`（金仓兼容 PostgreSQL 协议） | 同上 + Kestra `jdbc-postgres/build.gradle` 已含 `org.postgresql:postgresql` |
| 用户表 | `sb.user`（`name`、`realname`、`company`、`department`、`roles`、`status`、`email`、`phone`、`password`、审计列） | PSS `sql/sb.sql` |
| 角色表 | `sb.role`（`name`、`funcs`、`company`） | PSS `sql/sb.sql` |
| 公司/部门 | `pss.company`、`pss.department` | PSS `sql/common.sql` |

**配置项**（放在 `kestra.sso.pss-db` 下，**不写进 Micronaut 的 `datasources:` 段**）：

```yaml
kestra:
  sso:
    pss-db:
      url: jdbc:postgresql://10.13.49.25:54321/pss_8081
      driver-class-name: org.postgresql.Driver
      username: ${PSS_DB_USERNAME:}
      password: ${PSS_DB_PASSWORD:}
      user-table: sb.user
      role-table: sb.role
      query-timeout-seconds: 5
```

> 为什么不用 `datasources.pss`：Micronaut 的 `DatasourceFactory.dataSource()` 带 `@Context @EachBean(DatasourceConfiguration.class)`，会给每个 `datasources.<name>` 条目**立即建 Hikari 连接池并快速失败**（`Kestra.java` 的 `workerApplicationContextBuilder` 注释原文「Micronaut turns every `datasources.<name>` entry into an eagerly-initialized, fail-fast Hikari pool」）。写成 `datasources.pss` 会导致 PSS 库不可达时 Kestra 启动即失败，且关闭 SSO 时也会建池。因此改用 Kestra 自己的 `kestra.sso.pss-db` 配置，由 `SsoPssUserRepository` 在首次用到时懒建连接。

**使用约束**：

- 仅当 `kestra.sso.enabled=true` 时才访问 PSS 库；关闭时用户信息走原有 Basic Auth，不连 PSS 库，也不创建连接池。
- 账号密码只能走环境变量注入，仓库不落真实值；库账号需具备 `sb.user`、`sb.role` 的只读权限。
- 该库只用于读取用户/角色（登录准入、用户映射），Kestra 自身执行数据仍走 `kestra.repository`/`kestra.queue` 配置。
- 连接按需懒建：首次登录校验时建立 Hikari 数据源，配置 `initialization-fail-timeout=-1` 等不因库不可达阻塞启动；查询失败时登录返回明确错误，不降级为本地登录，也不影响关闭开关时的原有登录。
- 表归属为 PSS 系统所有，Kestra 不做建表/改表/写数据；后续若需自动建用户另立需求（见 D4）。
- 驱动：`org.postgresql:postgresql` 已在 `jdbc-postgres` 中作为 runtimeOnly 依赖，webserver 模块需显式引入该驱动依赖（新增依赖，见 §4.1 说明）。

---

## 6. 会话与 JWT 设计

- 签发：`HS256`，载荷 `{sub: loginName, iat, exp}`；`exp = now + sessionTimeoutMinutes`。
- 存储：cookie `JWT`，`HttpOnly`、`Secure`（按请求派生）、`SameSite=Lax`、`path=/`。
- 校验：验签 + 过期 + `allowed-login-name-pattern`；失败即视为未登录。
- 密钥：`kestra.sso.session-secret`（环境变量注入）；未配置时启动生成并存入 `Setting` 以支持多节点/重启；**不写入日志**。
- 多节点：各节点共享同一 `Setting` 密钥即可校验同一 JWT（无状态），无需粘性会话。

---

## 7. 安全设计

| 风险 | 处置 |
|---|---|
| CSRF | 复用 `CsrfTokenFilter`（已识别 `JWT` cookie）；登录页 meta 提供 CSRF token |
| 授权码截获 | `state` 为签名一次性 token + HttpOnly cookie 绑定 + 短 TTL（5 分钟）；回调校验不一致即 400 |
| token 泄露 | token 不落 URL、不落日志；userinfo 用 `Authorization: Bearer` |
| 开放重定向 | `from` 仅允许站内路径（`/` 开头且非 `//`），复用现有 `redirectPath` 规则 |
| 会话固定 | 登录成功后新建会话 cookie；不复用任何预登录值 |
| 登出 | 清 `JWT` + 标志 cookie，再跳 IdP 登出 URL |

---

## 8. 登录 / 登出时序

```mermaid
sequenceDiagram
    participant U as 浏览器
    participant K as Kestra
    participant I as IdP
    U->>K: GET /api/v1/oauth2/login?from=/
    K-->>U: 302 authorize + state cookie
    U->>I: 授权页
    I-->>U: 302 callback?code&state
    U->>K: GET /api/v1/oauth2/callback
    K->>K: 校验 state cookie
    K->>I: POST tokenUrl
    I-->>K: access_token
    K->>I: GET userInfoUrl (Bearer)
    I-->>K: loginName
    K-->>U: 302 /ui/from + JWT + 标志 cookie
```

---

## 9. 测试计划

| 测试 | 目标 |
|---|---|
| 未启用 SSO 时现有登录/登出/CSRF 回归 | 证明关闭时零变化 |
| `state` 不匹配/过期/伪造 | 拒绝登录 |
| userinfo 缺 `loginName` 或不在允许范围 | 拒绝并提示 |
| JWT 过期/签名错误 | 视为未登录 |
| 登出清 cookie 并跳转 IdP | 登出闭环 |
| `AuthenticationFilter` 接受有效 SSO 会话 | 鉴权链路打通 |
| 开放重定向防护 | `from=//evil` 被拒绝 |

---

## 10. 待确认项（与需求文档 §7 对齐）

| # | 问题 | 影响 | 当前建议 |
|---|---|---|---|
| D1 | `allowed-login-name-pattern` 采用邮箱后缀、正则还是全量白名单？ | 用户校验规则 | 默认正则 `.*`，部署时收紧 |
| D2 | `isBasicAuthInitialized=false` 且开启 SSO 时，是否允许跳过 `/setup`？ | 首次部署体验 | 允许 `/login` 走 SSO |
| D3 | 会话有效期是否对齐 PSS 的 30 分钟？ | 会话策略 | 默认 30 分钟 |
| D4 | 是否要求 SSO 用户自动在 Kestra 建用户/角色？ | 用户模型范围 | 本期不建，仅身份映射 |
| D5 | 开启统一登录后，是否保留 Basic Auth 作为隐藏的接口级回退？ | 交互 | 不保留入口；回退通过关闭 `kestra.sso.enabled` 实现 |
