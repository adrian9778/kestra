# 评估：PSS 与 Kestra 的用户、登录、登出机制对比

> 状态：初稿（基于源码静态分析）
> 日期：2026-12-29
> 来源项目：`~/workspace/90_PROJECTS/crsc/pss`（Groovy/YAML 低代码平台，Spring Security，PostgreSQL）
> 目标项目：`~/workspace/16_AI/kestra`（Java 25 / Micronaut，Vue 3，分支 `adrian`）
> 目标：把 PSS 的「用户信息 + OAuth2/统一登录 + 登录/登出」搬到 Kestra，且**以添加为主、尽量少改已有内容**

---

## 1. 结论摘要

| 维度 | PSS | Kestra（当前 OSS） | 能否直接搬 |
|---|---|---|---|
| 用户模型 | 多用户表 `sb.user`，含角色、公司、部门 | 单用户，凭据存于 Setting 的 `kestra.server.basic-auth` | 用户表可搬，但 Kestra 无角色/权限体系，需裁剪 |
| 登录方式 | Spring Security 表单登录 + OAuth2（统一登录 IAM） | 自研 `AuthenticationFilter` + HTTP Basic cookie | OAuth2 客户端逻辑可搬，框架不同需重写 |
| 会话 | 服务端 session（`sessionTimeout: 30`）+ JWT 配置 | 无服务端 session；cookie 内 `base64(user:pass)` 每次重验 | 需改为 JWT 或服务端会话，二者选一 |
| 登出 | 清 session + 跳 IdP 登出 URL | 仅清本地 cookie | 需新增 IdP 登出跳转 |
| 前端登录页 | Handlebars `login.hbs` | Vue `BasicAuthLogin.vue` | 复用 Kestra 页面，仅加 SSO 入口 |
| 密码策略 | ARGON2 + `User.validatePassword` | bcrypt(sha512(salt\|password))，≥8 位含大小写数字 | 保留 Kestra 的，不搬 PSS 的 |
| 数据权限 | 公司层级 `getCompanyIdList()` 等 | 无（OSS 无 RBAC） | 不能直接搬，需先有 RBAC（EE 能力） |

**核心判断**：PSS 的 OAuth2 是「Spring Security OAuth2 Client」配置 + 一个自定义的 userinfo 请求转换器；Kestra OSS 没有 OAuth2/OIDC 服务端代码，也没有 Micronaut Security OAuth2 依赖（`webserver/build.gradle` 只引了 `micronaut-security-csrf`）。因此**不是把 PSS 的文件复制过来**，而是：保留 Kestra 现有 Basic Auth 不动，**新增一条并行的 OAuth2 认证链路**，复用 Kestra 现有的 CSRF、cookie、过滤器与前端登录壳子。PSS 可搬的是「配置项含义 + 登录/登出/用户映射规则」，不是 Groovy 代码。

---

## 2. PSS 现状

### 2.1 用户信息模型

- 用户表 `sb.user`（`sql/sb.sql`）：`name`（登录名）、`realname`、`password`（ARGON2，`config/tables/common/sb.user.yaml`）、`company`、`department`、`roles`（引用 `sb.role`）、`status`、`email`、`phone`、`notes`、`password_modify_date`、`failed` 及审计列。
- 角色表 `sb.role`：`funcs`（引用 `sb.func` 功能权限）、`company`。
- 公司/部门主数据：`pss.company`（含 `_parent`、`level`、`executed_company`）、`pss.department` 等（`sql/common.sql`）。
- 数据权限规则写在 `config/components/User.groovy`：`affiliatedCompany()`（+54）、`getCompanyIdList()`（+119）、`getMaintainCompanyIdList()`（+146）、`executedCompanyCandidates()`（+173），按公司层级 1/2/3 控制可见公司范围。
- 接口级权限规则：`config/instance.yaml` 的 `auth.customRules`（+61~+68），`targets: [sb.user]`、`target: user.manager`，配合 `generateRequestAuthFunc: true`。
- 内置账号：`sb.user` 种子含 `admin` 等 5 条（`sql/sb.sql`）。

### 2.2 登录方式

**本地表单登录**：`config/templates/login.hbs` 的 `#login-form`（+200），隐藏域 `j_username`/`j_password`（+237~+238）；前端登录请求为 `POST auth/login.do`（前端 bundle 内出现 `auth/login.do`、`targetAuths.do`）。

**OAuth2 / 统一登录**（当前在 `sb.yaml` 中整段注释，见 `sb.yaml` +52~+63）：
- `clientId: PSSTEST`、`authorizationUri: https://iam-t.crsc.isc/idp/oauth2/authorize`、`tokenUrl: .../idp/oauth2/getToken`、`tokenAuthorizationMethod: POST`、`userInfoUrl: .../idp/oauth2/getUserInfo`、`userNameAttributeName: loginName`。
- 自定义 userinfo 请求：`config/components/PssOAuth2.groovy` 的 `oAuth2AccessTokenResponseConverter`（+30）把 `access_token`、`client_id`、`uid` 作为 **query 参数** 拼到 userinfo URL 上，用 GET 请求（+34~+41）。
- 登出：`logoutUrl: https://iam-t.crsc.isc/idp/profile/OAUTH2/Redirect/GLO?redirctToUrl=http://10.0.67.130:8080/pss/auth/logout.do&redirectToLogin=true&entityId=PSSTEST`（`sb.yaml` +62）。注意参数名 `redirctToUrl` 是 IdP 侧拼写，不能改。
- 登录失败页：`PssOAuth2.groovy` +44~+56，`UsernameNotFoundException` 或异常为空时提示「未授权当前用户访问系统，请联系管理员授权后访问！」，否则透出 `ex.getMessage()`。

**JWT**：`sb.yaml` +45~+51 有 `jwt.secret`、`jwt.creatingSecret`、`usernamePasswords`（含明文级示例密码）。**这些密钥/密码属于敏感值，严禁复制到 Kestra 仓库**。

**其他**：`captcha` 配置（+64~+67）同样处于注释状态；`sessionTimeout: 30`（+2）。

### 2.3 登出与失败处理

- 登出：清本地会话，并重定向到 IdP 的 `logoutUrl`（带 `redirctToUrl` 指回 PSS 的 `auth/logout.do`）。
- 登录失败：表单登录失败跳 `/public/login_error.html` 或 `/public/login_error.do`（`PssOAuth2.groovy` +44）；OAuth 用户不存在 → 「未授权…联系管理员」。

---

## 3. Kestra 现状（OSS，分支 `adrian`）

### 3.1 用户模型

- 无用户表。单用户凭据存于 Setting key `kestra.server.basic-auth`，模型 `SaltedBasicAuthCredentials(salt, username, password)`，密码为 `bcrypt(sha512(salt|password))`（`webserver/src/main/java/io/kestra/webserver/services/BasicAuthService.java` +38~+50、+116）。
- 用户名必须是邮箱（`EMAIL_PATTERN`，+49），密码 ≥8 位含大小写数字（+50）。
- 配置托管模式 `kestra.server.basic-auth.username/password` 优先，API 改密被拒（+220）。
- UI 侧的 `Me` 类只是空壳：`isAllowed/hasAny/...` 全部返回 `true`（`ui/src/override/stores/auth.ts` +3~+37），`isLogged: true`（+49），`AuthMethods` 已有 `oauths?: string[]`（+43）——这是 EE 多用户/权限的接口预留。

### 3.2 登录 / 登出链路

- 登录：`POST /api/v1/login`（`MiscController.java` +276~+295）→ 校验 → 写 `BASIC_AUTH`（HttpOnly，`base64(username:password)`）与 `kestraBasicAuthenticated=true` 两个 cookie（+320~+334）。
- 登出：`POST /api/v1/logout`（+297~+318）→ 两个 cookie `maxAge=0`，**不通知任何外部系统**。
- 鉴权：`AuthenticationFilter`（+32~+119）对每个 `/api/v1` 请求：先放行登录/初始化前端点（+87~+91）、`@AnonymousAccess` 且命中 `open-urls` 的端点（+95~+99）、管理端点，再调 `basicAuthService.isAuthenticated`（+108），失败返回 401。
- CSRF：`CsrfTokenFilter`（+34~+85）对带 `BASIC_AUTH`、`JWT` cookie 或浏览器 Basic header 的写请求要求 `X-CSRF-TOKEN`；**已识别 `JWT` cookie 名**（+87~+92），但 OSS 从不签发它。
- 安全依赖：`webserver/build.gradle` +21 仅 `micronaut-security-csrf`；`cli/src/main/resources/application.yml` +55~+63 `micronaut.security.filter.enabled: false`，`micronaut.security.enabled` 未设置（即 false，自研过滤器生效）。`BasicAuthService` 与 `AuthenticationFilter` 都带 `@Requires(property = "micronaut.security.enabled", notEquals = "true")`（+39），**一旦开启 Micronaut Security 现有 Basic Auth 会整体失效**。

### 3.3 前端登录 / 登出链路

- 路由：`/:tenant?/login`（`BasicAuthLogin.vue`，`ui/src/routes/routes.ts` +108）、`/:tenant?/setup`（+106），均 `meta.anonymous: true`。
- 守卫：`ui/src/main.ts` 的 `beforeResolve`（+108~+172）：`!isBasicAuthInitialized` → 强制 `/setup`；未登录 → `/login?from=...`；已登录才加载完整配置。
- 登录页：邮箱 + 密码表单，提交 `POST /api/v1/login`（`BasicAuthLogin.vue` +184~+232，`ui/src/utils/basicAuth.ts` +22~+43）。
- 登出：`Auth.vue` 用户菜单 → `BasicAuth.logout()` → 回 `/login`（`ui/src/override/components/auth/Auth.vue` +88~+93）。
- 登录配置：`GET /api/v1/configs/login` 只返回 `{isBasicAuthInitialized}`（`MiscController.java` +193~+202、+432）。

---

## 4. 对比与差距

| 能力 | PSS | Kestra | 差距 / 处置 |
|---|---|---|---|
| 多用户 | 有（`sb.user`） | 无 | 需新增用户存储，但 Kestra OSS 无角色体系，角色/公司权限先不搬 |
| 本地密码登录 | 有 | 有 | 保留，不动 |
| OAuth2 统一登录 | 有（Spring Security） | 无 | 新增，用 Micronaut HTTP Client 重写，或引入 `micronaut-security-oauth2`（会与现有过滤器冲突，见 §5） |
| 用户名字段 | `loginName` | 邮箱 | OAuth 用户按 `loginName` 映射；本地仍校验邮箱，互不干扰 |
| 会话 | 服务端 session 30 分钟 + JWT | 无状态 cookie | 新增 SSO 会话（建议签名 JWT cookie，复用已识别的 `JWT` cookie 名） |
| 登出 | 清本地 + 跳 IdP 登出 | 仅清本地 | 扩展登出：清本地后返回/跳转 IdP 登出 URL |
| CSRF | Spring Security 自带 | 自研过滤器 | 直接复用，`JWT` cookie 已在白名单内 |
| 密码哈希 | ARGON2 | bcrypt | 不搬；Kestra 本地凭据维持现状 |
| 数据权限 | 公司层级 | 无（OSS） | 不搬；属 RBAC/EE 范围 |
| 配置密钥 | 明文写在 `sb.yaml` | 环境变量 | 只搬字段含义，值用占位符，不提交真实 secret |

---

## 5. 可直接搬 / 需改造 / 不能搬

- **可直接搬（配置语义）**：`clientId`、`authorizationUri`、`tokenUrl`、`userInfoUrl`、`userNameAttributeName=loginName`、`logoutUrl` 的结构与含义。
- **需改造（代码）**：OAuth2 客户端流程、会话 cookie、过滤器放行、登出跳转、前端 SSO 按钮与守卫。原因：PSS 依赖 Spring Security 的 `OAuth2UserRequest` / `OAuth2ClientConfigModel`（`PssOAuth2.groovy` +4~+9），Kestra 无对应类。
- **不能搬（会破坏现状或引入风险）**：
  1. 直接启用 `micronaut.security.enabled=true` 或替换 `AuthenticationFilter`——会让 `BasicAuthService`、`AuthenticationFilter` 因 `@Requires` 条件失效（`BasicAuthService.java` +39）。
  2. `PssOAuth2` 把 `access_token` 放在 URL query 里（+34~+41）——token 会进访问日志/Referer，Kestra 实现应改用 `Authorization: Bearer` 请求头。
  3. PSS 的 `jwt.secret`、`clientSecret`、`usernamePasswords`——敏感值，不得入库。
  4. `User.groovy` 的公司层级数据权限——依赖 PSS 的公司/角色/功能权限表，Kestra OSS 没有对应物。

---

## 6. 证据局限

- 全部为静态源码分析，**未启动任何服务实测**；PSS 的 IdP 端（`iam-t.crsc.isc`）为内网测试环境，未验证可达性。
- PSS 的 OAuth2 配置处于注释状态，说明线上是否启用统一登录需向 PSS 维护方确认；本评估按「配置结构」而非「线上现状」采信。
- PSS 前端为压缩后的 bundle，仅按字符串确认了 `auth/login.do`、`targetAuths.do` 等路径，未逐行核对。
