# 用户与 TOKEN

> 状态：待复核生成稿
> 生成日期 / 核实日期：2026-12-29
> 基准提交：`adrian@e2fd093047`
> 工作区：clean
> 源码范围：`webserver/src/main/java/io/kestra/webserver/services/BasicAuthService.java`、`webserver/src/main/java/io/kestra/webserver/controllers/api/MiscController.java`、`webserver/src/main/java/io/kestra/webserver/filter/AuthenticationFilter.java`、`webserver/src/main/java/io/kestra/webserver/filter/CsrfTokenFilter.java`、`core/src/main/java/io/kestra/core/utils/AuthUtils.java`、`webserver/src/main/java/io/kestra/webserver/services/UiIndexService.java`、`cli/src/main/resources/application.yml`、`ui/src/utils/basicAuth.ts`、`ui/src/utils/csrf.ts`、`ui/src/composables/useBaseMisc.ts`
> 生成方式：源码、测试、配置静态分析（运行验证另列）

## 快速摘要

### 架构总览（模块与依赖）

Kestra OSS 的「用户」体系是**单用户模型**：整个实例只有**一组** Basic Auth 凭据（一个用户名 + 一个密码），由所有访问者共享。没有 `User` 实体、用户仓库或用户控制器，没有角色/权限分配（权限在 OSS 中不适用，是 EE 功能），也没有 JWT / refresh token 机制。

| 组件 | 职责 | 源码位置 |
|---|---|---|
| `BasicAuthService` | 凭据读写、校验、token 编码、内存缓存 | `webserver/.../services/BasicAuthService.java` |
| `MiscController` | `/login`、`/logout`、`/{tenant}/basicAuth`、`/configs/login` 端点 | `webserver/.../controllers/api/MiscController.java` |
| `AuthenticationFilter` | 每个请求的鉴权过滤器（放行公开端点） | `webserver/.../filter/AuthenticationFilter.java` |
| `CsrfTokenFilter` | CSRF 防护过滤器（认证写操作须带 token） | `webserver/.../filter/CsrfTokenFilter.java` |
| `AuthUtils` | bcrypt/SHA-512 密码哈希与常量时间比较 | `core/.../utils/AuthUtils.java` |
| `UiIndexService` | 向登录页注入 CSRF meta 标签 | `webserver/.../services/UiIndexService.java` |

### 核心调用序列（逐步逻辑）

**首次创建账号**：`POST /api/v1/{tenant}/basicAuth` → `createBasicAuth()` → `isManagedByConfig()` 检查 → `validateCurrentPassword()`（已初始化时）→ `save()`（校验格式 → bcrypt 哈希 → 写 `kestra.server.basic-auth` setting → 清缓存）→ 设置认证 cookie。

**登录**：`POST /api/v1/login` → `login()` → `validateCredentials()`（bcrypt 校验）→ 设置 `BASIC_AUTH` cookie + `kestraBasicAuthenticated` 标志 cookie。

**登出**：`POST /api/v1/logout` → `logout()` → 两个 cookie 置 `maxAge=0` 清除。

**token 验证**：每个请求 → `AuthenticationFilter.doFilter()` → `isAuthenticated()` → 提取 cookie/header → SHA-256 哈希 → 内存缓存命中则跳过 bcrypt → 未命中则 bcrypt 校验并缓存。

### 易错点与边界条件

- **「token」不是 JWT**：它是 `base64(username:password)` 的 cookie 值，服务端无会话，每个请求都重新验证（有内存缓存）。
- **无 refresh token**：cookie 是 session cookie，不自动过期；「刷新」= 重新登录。
- **改密码即全端登出**：`save()` 清缓存 + 凭据指纹变化 → 旧 token 下一请求即失效（跨节点共享 settings store 也生效）。
- **配置托管模式**：`kestra.server.basic-auth.username/password` 设置后，API 改密被拒绝，`init()` 每次启动重灌。
- **密码强度**：≥8 位，含小写、大写、数字各至少一个；用户名必须是合法邮箱格式。
- **CSRF**：带认证 cookie 的写请求必须带 `X-CSRF-TOKEN`，跨站时由 `Sec-Fetch-Site` 判定。

## 0. 结论速览

### 0.1 这项能力现在能做什么

Kestra OSS（社区版）的认证体系是**单用户、基于 HTTP Basic Auth 的会话模型**。核心事实：

1. **没有「用户表」**——所谓用户就是实例级的一组凭据，存在 SettingRepository 的 `kestra.server.basic-auth` key 下（`SaltedBasicAuthCredentials`：salt + username + bcrypt(password)）。
2. **一个实例只有一个账号**——整个 Kestra 实例（所有 namespace、所有执行、所有访问者）共享同一组用户名/密码。没有注册、没有用户列表、没有用户管理页。
3. **「TOKEN」是 cookie 值，不是 JWT**——登录成功发 `BASIC_AUTH` cookie，值为 `base64(username:password)`。服务端无 session 存储，每个请求靠这个 cookie 重新验证（bcrypt，有内存缓存加速）。
4. **无 refresh token / 无自动过期**——cookie 是 session cookie（无 maxAge），浏览器关闭即失效；「刷新」只能重新登录。
5. **改密即全端登出**——密码修改后所有旧 cookie 在下一请求失效（内存缓存被清 + 凭据指纹变化，跨节点也生效）。
6. **登录/登出由 `AuthenticationFilter` + `CsrfTokenFilter` 两级过滤器控制**，不依赖 Micronaut Security（`micronaut.security.enabled` 必须为 false）。
7. **凭据来源有两种**：API 配置（`POST /basicAuth`，默认）或配置文件（`kestra.server.basic-auth.*`，托管模式，API 拒绝改密）。

### 0.2 关键结论、适用范围与不做什么

**适用范围**：仅 OSS（社区版）单机/单实例。Enterprise Edition（EE）使用不同的多用户 + JWT/OIDC 体系，不在本篇范围。

**不做什么**：

- 不实现多用户、角色、权限分配——那是 EE 的功能。
- 不签发 JWT——`JWT_COOKIE_NAME` 常量存在但仅用于 CSRF 判定，OSS 从不签发。
- 没有「记住我」、token 刷新、token 撤销列表。
- 没有会话管理 API（无 session 存储、无 `GET /session`）。

**关键边界**：配置托管模式（`isManagedByConfig()==true`）下，`POST /basicAuth` 直接抛 `ValidationErrorException`（"managed in the configuration file and cannot be changed from the API"），且 `init()` 每次启动会把配置值重灌进 setting，**API 改密会被静默回滚**。

## 1. 生产视角：实际怎么用、会得到什么

### 1.1 参与者、真实入口与前置条件

| 场景 | 参与者 | 真实入口 | 前置条件 | 可见结果 |
|---|---|---|---|---|
| 首次设置账号 | 部署者（首次启动） | 浏览器访问 Kestra UI → 显示 setup 页面 → 填用户名/密码 | 凭据尚未初始化（`isBasicAuthInitialized()==false`） | 登录成功，进入主界面；凭据写入 setting |
| 修改密码 | 已登录用户 | 右上角用户菜单 → Change Password | 已登录；**非**配置托管模式 | 密码更新；旧 cookie 立即失效（需重新登录） |
| 登录 | 任何用户 | 登录页 → 填用户名/密码 → 提交 | 凭据已初始化；密码强度合法 | 发 `BASIC_AUTH` + `kestraBasicAuthenticated` cookie，进入主界面 |
| 登出 | 已登录用户 | 右上角用户菜单 → Logout | 已登录 | 两个 cookie 清除，跳回登录页 |
| 访问受保护资源 | 任何请求 | 任意页面/API | 请求带有效 `BASIC_AUTH` cookie 或 `Authorization: Basic` header | 200/正常响应 |
| 访问受保护资源失败 | 任何请求 | 同上 | 无 cookie 或无效 | 401，浏览器弹 Basic Auth 提示框（脚本请求则静默 401） |

**前置条件关键细节**：

- **用户名必须是合法邮箱格式**：`EMAIL_PATTERN = ^[a-zA-Z0-9_!#$%&'*+/=?`{|}~^.-]+@[a-zA-Z0-9.-]+$`。
- **密码必须满足**：`PASSWORD_PATTERN = (?=.{8,})(?=.*[a-z])(?=.*[A-Z])(?=.*[0-9]).*`（≥8 位、含小写/大写/数字）。
- **邮箱或密码长度 ≤ 256 字符**（`EMAIL_PASSWORD_MAX_LEN`）。

### 1.2 生产主流程图

```text
┌─────────────────────────────────────────────────────────────────┐
│  浏览器访问 Kestra UI                                             │
│  （首次：无凭据 → setup 页；已有凭据 → 登录页）                      │
└───────────────────────────────┬─────────────────────────────────┘
                                │
                                ▼
                  ① 用户提交用户名/密码
                                │
                                ▼
        ┌───────────────────────────────────────────┐
        │ ② 服务端校验（AuthenticationFilter 之前）      │
        │    • 首次创建：POST /basicAuth               │
        │    • 登录：POST /login                       │
        └───────────────────┬───────────────────────┘
                            │
                ┌───────────┴───────────┐
                │                       │
            验证失败                  验证成功
                │                       │
                ▼                       ▼
    ③ 401（登录页/脚本）         ④ 设置 cookie：
    或 400（创建失败）             • BASIC_AUTH = base64(user:pass) [HttpOnly]
                                • kestraBasicAuthenticated=true [非 HttpOnly]
                                │
                                ▼
                    ⑤ 后续每个请求自动带 cookie
                                │
                                ▼
        ┌───────────────────────────────────────────┐
        │ ⑥ AuthenticationFilter 校验每个请求          │
        │    • cookie/header → SHA-256 → 缓存/ bcrypt │
        │    • 失败 → 401；成功 → 放行                 │
        └───────────────────────────────────────────┘
```

### 1.3 输入、处理环节、输出与接收方

| 生产环节 | 触发者 | 输入资料 | 实际处理 | 可见输出 | 接收方 |
|---|---|---|---|---|---|
| 首次创建账号 | 部署者 | username（邮箱）、password | `save()`：格式校验 → bcrypt 哈希 → 写 setting → 清缓存 | 204 No Content + 认证 cookie | 浏览器 |
| 登录 | 用户 | username、password | `validateCredentials()`：bcrypt 校验 | 204 No Content + 认证 cookie；失败 401 | 浏览器 |
| 登出 | 用户 | —（带认证 cookie） | 两个 cookie 置 `maxAge=0` | 204 No Content | 浏览器 |
| 访问受保护页面 | 浏览器 | cookie `BASIC_AUTH` | `isAuthenticated()` 校验 | 200 页面 / 401 | 浏览器 |
| 访问 API | 调用方 | cookie 或 `Authorization: Basic` header | `isAuthenticated()` 校验 | 200 JSON / 401 | 调用方 |

### 1.4 业务分支、异常表现、重复操作与边界

| 分支 | 触发条件 | 表现 | 代码证据 |
|---|---|---|---|
| 登录密码错误 | 凭据不匹配 | 401 Unauthorized（无 WWW-Authenticate 若来自登录页/脚本） | `login()` 返回 `HttpResponse.unauthorized()` |
| 登录页/脚本 401 | 未认证请求且 Referer 以 `/login` 结尾、或 `Sec-Fetch-Dest: empty`、`X-Requested-With: XMLHttpRequest` | 401 **不带** `WWW-Authenticate`（不弹浏览器 Basic 框） | `isScriptedRequest()` + Referer 检查 |
| 浏览器导航 401 | 未认证请求，非脚本 | 401 **带** `WWW-Authenticate: Basic`（浏览器弹登录框） | `response.header("WWW-Authenticate", "Basic")` |
| 创建账号格式不合法 | 用户名非邮箱/密码弱/超长 | `ValidationErrorException` → 400 + 错误列表 | `save()` 校验块 |
| 创建账号已初始化但无 currentPassword | 凭据已存在且未带 currentPassword | `ValidationErrorException`（"The current password is required and must be correct"） | `createBasicAuth()` |
| 配置托管模式下改密 | `isManagedByConfig()==true` | `ValidationErrorException`（"managed in the configuration file and cannot be changed from the API"） | `createBasicAuth()` |
| 重复设置相同凭据 | 再次提交相同 username/password | 视为未变化（`unchanged==true`），**不重写** setting、**不清**缓存 | `save()` 的 `unchanged` 判定 |
| 改密后旧 cookie | 密码变化 | 内存缓存被清 + 指纹变化 → 下一请求即 401 | `save()` 清 `lastVerifiedToken` + `credentialsFingerprint` 变化 |
| 无 cookie 且未初始化 | 请求 `basicAuth`/`basicAuthValidationErrors` 且未初始化 | 放行（无需认证） | `AuthenticationFilter` `isConfigEndpoint` |
| 无凭据（never set） | 未初始化时任意受保护请求 | 401 | `isAuthenticated()` 返回 false |

### 1.5 一次真实操作示例

**示例 1：首次部署设置账号**

1. 部署者启动 Kestra，浏览器访问 `http://localhost:8080`。
2. UI 检测 `isBasicAuthInitialized()==false`（经 `/configs/login`），显示 **Setup** 页面。
3. 部署者输入 `admin@example.com` / `Str0ngPass!`，提交。
4. `POST /api/v1/{tenant}/basicAuth` → `save()` 校验格式 → bcrypt 哈希 → 写 `kestra.server.basic-auth` setting → 清缓存（此时无缓存）→ 返回 204 + `BASIC_AUTH` cookie + `kestraBasicAuthenticated` cookie。
5. UI 立即认为已登录（`isLoggedIn()` 读 `kestraBasicAuthenticated=true`），加载主界面。
6. 后续请求自动带 cookie，`AuthenticationFilter` 校验放行。

**示例 2：登录**

1. 用户访问 UI，被重定向到登录页。
2. 输入 `admin@example.com` / `Str0ngPass!`，提交。
3. `POST /api/v1/login` → `validateCredentials()`（bcrypt 校验通过）→ 返回 204 + 两个 cookie。
4. UI 进入主界面。

**示例 3：密码错误**

1. 用户输入 `admin@example.com` / `wrongPass`。
2. `POST /api/v1/login` → `validateCredentials()` 返回 false → 401。
3. UI 显示错误提示，留在登录页。

**示例 4：登出**

1. 用户点右上角菜单 → Logout。
2. `POST /api/v1/logout`（带 `X-CSRF-TOKEN`）→ 两个 cookie 置 `maxAge=0`。
3. 浏览器删除 cookie，UI 跳转登录页。

**示例 5：改密后旧会话失效**

1. 用户 A 已登录，cookie 有效。
2. 用户（或另一实例）调用 `POST /basicAuth` 改密码。
3. `save()` 清 `lastVerifiedToken` 缓存 + 凭据指纹变化。
4. 用户 A 的下一请求：cookie 的 `tokenSha256` 匹配缓存，但 `credentialsFingerprint` 不匹配 → 缓存 miss → bcrypt 用新密码哈希校验旧 token → 失败 → 401。
5. 用户 A 被强制登出，需用新密码重新登录。

### 1.6 启动与退出全流程（系统有启停行为时必填）

Kestra webserver 的启动与退出全流程**不属于本专题范围**（用户与 TOKEN），此处仅说明与认证相关的启动行为：

- **启动时**：`BasicAuthService.init()`（`@PostConstruct`）执行——若配置托管（`isManagedByConfig()==true`），每次启动把配置值重灌进 setting，并清除 `BASIC_AUTH_ERROR_CONFIG` 错误标记；若配置非法，写错误标记 `BASIC_AUTH_ERROR_CONFIG`。
- **退出时**：无认证相关清理。内存缓存 `lastVerifiedToken` 随 JVM 消亡，无持久化 session。

完整启停流程见 `docs/runbook/`（运维手册）。

## 2. 开发视角：当前代码怎样实现

### 2.1 实现地图：进程、入口、注册点、核心源码与测试

| 组件 | 文件 | 关键方法 | 注册/激活条件 |
|---|---|---|---|
| `BasicAuthService` | `webserver/src/main/java/io/kestra/webserver/services/BasicAuthService.java` | `init`(+0@95)、`save`(+0@116)、`credentials`(+0@201)、`isBasicAuthInitialized`(+0@208)、`isManagedByConfig`(+0@220)、`validateCredentials`(+0@229)、`validateCurrentPassword`(+0@243)、`encodeToken`(+0@255)、`isAuthenticated`(+0@269)、`matchesConfiguredCredentials`(+0@321)、`credentialsFingerprint`(+0@331) | `@Singleton @Requires(property="kestra.server-type", pattern="(WEBSERVER|STANDALONE)") @Requires(property="micronaut.security.enabled", notEquals="true")` |
| `MiscController` | `webserver/src/main/java/io/kestra/webserver/controllers/api/MiscController.java` | `getLoginConfiguration`(+0@198)、`createBasicAuth`(+0@233)、`getBasicAuthConfigErrors`(+0@266)、`login`(+0@278)、`logout`(+0@295)、`authCookie`(+0@315)、`authFlagCookie`(+0@323) | `@Controller("/api/v1")`；无 `@Secured`（鉴权由 `AuthenticationFilter` 承担） |
| `AuthenticationFilter` | `webserver/src/main/java/io/kestra/webserver/filter/AuthenticationFilter.java` | `doFilter`(+0@57)、`isApiRoute`、`isManagementEndpoint`、`isAnonymousRoute`、`normalizePath`、`isScriptedRequest` | `@Requires(property="kestra.server-type", pattern="(WEBSERVER|STANDALONE)") @Requires(property="micronaut.security.enabled", notEquals="true")` |
| `CsrfTokenFilter` | `webserver/src/main/java/io/kestra/webserver/filter/CsrfTokenFilter.java` | `doFilter`、`hasAmbientCredential`、`resolveCsrfToken`、`isCorsOrigin` | `@Requires(property="micronaut.security.csrf.enabled", defaultValue="true")` |
| `AuthUtils` | `core/src/main/java/io/kestra/core/utils/AuthUtils.java` | `encodePassword`(+0@41)、`generateSalt`(+0@57)、`bcryptDigest`(+0@68)、`hashPassword`(+0@81)、`matches`(+0@94)、`constantTimeEquals`(+0@112) | 工具类（`final`，私有构造） |
| `UiIndexService` | `webserver/src/main/java/io/kestra/webserver/services/UiIndexService.java` | `render`(+0@76)、`withCsrfMeta`(+0@128) | 注入 `CsrfConfiguration` + `CsrfTokenGenerator` 时生效 |

**测试**（用于交叉验证）：
- `webserver/src/test/.../filter/CsrfTokenFilterTest.java`
- `webserver/src/test/.../filter/AuthenticationFilterTest.java`
- `webserver/src/test/.../filter/AuthenticationFilterContextPathTest.java`
- `webserver/src/test/.../filter/CsrfTokenFilterContextPathTest.java`
- `webserver/src/test/.../filter/SecurityHeadersFilterIntegrationTest.java`
- `core/src/test/.../endpoints/BasicAuthEndpointsFilterTest.java`（`basicAuth("foo","bar")` → 200，wrongUser 拒）
- `jdbc/src/test/.../migration/`（V2_0_04 BasicAuthPasswordMigration 旧 SHA-512 → bcrypt）

### 2.2 技术前置条件：配置、依赖、初始化、权限与数据

| 配置键 | 默认值 | 作用 | 锚点 |
|---|---|---|---|
| `kestra.server-type` | （启动时设置） | `WEBSERVER`/`STANDALONE` 才激活 `BasicAuthService`/`AuthenticationFilter` | `@Requires` |
| `micronaut.security.enabled` | `false` | 必须为 false（OSS 不启用 Micronaut Security） | `@Requires` |
| `kestra.server.basic-auth.username` | 空 | 配置托管模式的用户名（设置后 API 改密被拒） | `BasicAuthConfiguration` |
| `kestra.server.basic-auth.password` | 空 | 配置托管模式的密码 | `BasicAuthConfiguration` |
| `kestra.server.basic-auth.realm` | `"Kestra"` | Basic Auth realm（用于 `WWW-Authenticate: Basic realm="Kestra"`） | `BasicAuthConfiguration` |
| `kestra.server.basic-auth.open-urls` | `["/ping", "/api/v1/executions/webhook/", "/api/v1/main/executions/webhook/", "/api/v1/*/executions/webhook/"]` | 免认证的路径前缀 | `application.yml` |
| `micronaut.security.csrf.enabled` | `true` | 启用 CSRF 过滤 | `application.yml` |
| `micronaut.security.csrf.signature-key` | `${kestra.encryption.secret-key:}` | CSRF token 签名密钥 | `application.yml` |
| `micronaut.security.csrf.cookie-name` | `csrfToken` | CSRF cookie 名 | `application.yml` |
| `micronaut.security.csrf.filter.enabled` | `false` | Micronaut 内建 CSRF filter 关闭（用自定义 `CsrfTokenFilter`） | `application.yml` |
| `kestra.webserver.cookies.secure` | `null` | 强制 cookie `Secure` 属性；null 时按请求派生（信任 `X-Forwarded-Proto`） | `CookiesConfiguration` |
| `kestra.encryption.secret-key` | 空 | CSRF 签名密钥来源 | `application.yml` |

**数据存储**：凭据存于 SettingRepository（`kestra.server.basic-auth` key），值为 JSON 序列化的 `SaltedBasicAuthCredentials`。无独立用户表。

### 2.3 真实调用链与关键源码锚点（先画调用主流程图，再逐步讲解）

#### 登录调用链

```text
POST /api/v1/login
   │
   ▼
MiscController.login (+0@278)
   │ ① trim username；basicAuthService.validateCredentials()
   ▼
BasicAuthService.validateCredentials (+0@229)
   │ ② credentials() 读 setting（JSON→SaltedBasicAuthCredentials）
   │ ③ matchesConfiguredCredentials()
   ▼
matchesConfiguredCredentials (+0@321)
   │ ④ usernameMatches = constantTimeEquals(username, stored.username)
   │    passwordMatches = AuthUtils.matches(salt, password, stored.password)
   │ ⑤ return usernameMatches & passwordMatches   ← 不短路（防时序）
   ▼
  成功 → HttpResponse.noContent().cookie(authCookie(...)).cookie(authFlagCookie(...))
```

#### token 验证调用链（每个请求）

```text
HTTP 请求
   │
   ▼
AuthenticationFilter.doFilter (+0@57)
   │ ① stripContextPath → normalizedPath
   │ ② isConfigEndpoint?（/configs/login、/login、未初始化时 basicAuth）→ 放行
   │ ③ isOpenUrl?（openUrls 前缀 + @AnonymousAccess）→ 放行
   │ ④ isManagementEndpoint?（@Endpoint）→ 放行
   │ ⑤ mcpAuthHandled? → 放行
   │ ⑥ isAuthenticated(request)？
   ├─ 否 → 401（带/不带 WWW-Authenticate）
   └─ 是 → chain.proceed(request)
   │
   ▼
BasicAuthService.isAuthenticated (+0@269)
   │ ① credentials() 读 setting
   │ ② extractFromCookie(request) 或 extractFromAuthorizationHeader(request)
   │ ③ tokenSha256 = sha256(token)；credentialsFingerprint = sha256(user:salt:password)
   │ ④ 缓存命中（tokenSha256 && fingerprint 均匹配）→ return true（跳过 bcrypt）
   │ ⑤ 未命中 → base64 解码 → split(':') → matchesConfiguredCredentials()
   │ ⑥ 成功 → 写缓存；失败 → return false（每次失败付全 bcrypt）
```

### 2.4 字段、转换、状态、持久化与响应

**`SaltedBasicAuthCredentials`（存储模型）**：

| 字段 | 类型 | 说明 |
|---|---|---|
| `salt` | String | 32 字符 alnum（`generateSalt()`），仅创建时生成；改密复用旧 salt |
| `username` | String | 邮箱格式 |
| `password` | String | `bcrypt(sha512(salt|password))`，`$2y$` 前缀 |

**凭据指纹（缓存 key）**：`sha256(username + ":" + salt + ":" + password)`——`credentialsFingerprint()`。缓存 token 时同时存 `tokenSha256` 和 `credentialsFingerprint`，两者都必须匹配才命中。任何凭据变化（本节点或共享 settings store 的其他节点）都会使指纹变化 → 缓存失效。

**token 编码**：`encodeToken(username, password) = base64(username + ":" + password)`。**明文可逆**（base64 不是加密）——这就是为什么 cookie 是 HttpOnly 且 token 每次校验。

**响应**：
- 登录/登出/创建：`204 No Content` + cookie(s)。
- 未认证：`401`。
- 创建失败（格式/托管）：`400` + `ValidationErrorException` 错误列表。

### 2.5 分支、失败处理与必须保持的规则

| 规则 | 理由/影响 | 源码 |
|---|---|---|
| **不短路 bcrypt** | 防时序侧信道（GHSA-38rc-2jxj-2h75）：`usernameMatches & passwordMatches` 用位与，不 `&&` | `matchesConfiguredCredentials` |
| **失败付全 bcrypt** | 每次失败都跑完整 bcrypt，只有成功才缓存——防止攻击者用响应时间探测密码 | `isAuthenticated` |
| **缓存只在成功时写** | `lastVerifiedToken` 仅存成功 token；失败不缓存（否则攻击者可探测） | `isAuthenticated` |
| **SHA-512 预哈希** | bcrypt 72 字节截断不可利用（SHA-512 抗预像），使任意长度密码安全 | `AuthUtils.encodePassword` |
| **fail-closed** | `matches()` 对 malformed storedHash 返回 false（如旧 SHA-512 遗留） | `AuthUtils.matches` |
| **constant-time 比较** | 比较 SHA-256 摘要而非原文，避免 `MessageDigest.isEqual` 长度短路泄露 | `AuthUtils.constantTimeEquals` |
| **配置托管优先** | `isManagedByConfig()` 时 API 改密被拒，且 `init()` 每次启动重灌——API 改密会被静默回滚 | `BasicAuthService.init`/`isManagedByConfig` |
| **路径规范化** | `normalizePath` 折叠 `//`，`stripContextPath` 处理 context path，防 `%` 编码分隔符绕过（GHSA-rjhm-qm6w-m7x9） | `AuthenticationFilter.normalizePath` |
| **路由为准** | 路径前缀不是身份，路由必须自己 `@AnonymousAccess`（GHSA-j5cv-8rw9-vv2p） | `AuthenticationFilter.isAnonymousRoute` |

### 2.6 开发图、配置表与异常对照表

**认证流程开发图**（简化）：

```text
[请求] ──→ [AuthenticationFilter] ──→ [CsrfTokenFilter] ──→ [Controller]
              │ 401                      │ 403
              ▼                          ▼
        (未认证响应)                (CSRF 失败响应)

[BasicAuthService.isAuthenticated]
   ├─ 读 setting → credentials
   ├─ 提取 cookie / Authorization header
   ├─ sha256(token) + sha256(fingerprint)
   ├─ 缓存命中 → true（跳过 bcrypt）
   └─ 未命中 → bcrypt 校验 → 成功缓存/失败返 false
```

**CSRF 关键规则**（`CsrfTokenFilter`）：

| 规则 | 说明 |
|---|---|
| SAFE_METHODS | GET/HEAD/OPTIONS/TRACE 放行（不查 CSRF） |
| 有 ambient credential 才查 | 有 `BASIC_AUTH` cookie、`JWT` cookie 或浏览器 Basic header 才需要 CSRF token |
| 缺/错 `X-CSRF-TOKEN` | → 403 |
| CORS Origin | 若为跨源且带 Origin，放行（CORS 已处理） |
| token 注入 | `UiIndexService.render()` 注入 `<meta name="csrf-token">` + `csrfToken` cookie（HttpOnly） |

**异常对照表**：

| 异常 | 触发 | 状态码 | 消息 |
|---|---|---|---|
| `ValidationErrorException` | 创建账号格式不合法 | 400 | "Invalid username for Basic Authentication. Please provide a valid email address." 等 |
| `ValidationErrorException` | 配置托管模式 | 400 | "Basic Authentication credentials are managed in the configuration file and cannot be changed from the API." |
| `ValidationErrorException` | 已初始化无 currentPassword | 400 | "The current password is required and must be correct to change Basic Authentication credentials." |
| `HttpResponse.unauthorized()` | 登录失败 | 401 | （无 body） |
| `HttpResponse.unauthorized()` | 未认证访问 | 401 | 带/不带 `WWW-Authenticate: Basic` |
| 403 | CSRF 失败 | 403 | （Micronaut CSRF 默认错误） |

### 2.7 验证方式与可观察结果

| 验证方式 | 观察点 | 预期 |
|---|---|---|
| 单元测试 `BasicAuthEndpointsFilterTest` | `basicAuth("foo","bar")` 请求 | 200 |
| 单元测试 `AuthenticationFilterTest` | 未认证请求 | 401 |
| 单元测试 `CsrfTokenFilterTest` | 缺 `X-CSRF-TOKEN` | 403 |
| 手工登录 | 浏览器开发者工具 → Cookie | `BASIC_AUTH`（HttpOnly）+ `kestraBasicAuthenticated=true` |
| 手工改密 | 旧 cookie 发请求 | 401（下一请求） |
| 手工登出 | 浏览器开发者工具 → Cookie | cookie 清除（`maxAge=0`） |

### 2.8 后续引用与修改联动清单

- **修改 `BasicAuthService`**：影响 `MiscController`、`AuthenticationFilter`、`CsrfTokenFilter`（`hasAmbientCredential` 读 `BASIC_AUTH` cookie）。
- **修改 `AuthUtils`**：影响 `BasicAuthService`（哈希/比较）、迁移脚本 `V2_0_04BasicAuthPasswordMigration`。
- **修改 `AuthenticationFilter`**：影响所有 `/api/v1/*` 端点（认证策略）。
- **修改 `CsrfTokenFilter`**：影响所有带 cookie 的写请求。
- **修改密码策略**：改 `PASSWORD_PATTERN`/`EMAIL_PATTERN`/`EMAIL_PASSWORD_MAX_LEN`，同步 UI 校验（`ui/`）。

## 3. 验证、缺口与后续修改

### 3.1 代码回核与生产实测记录

- **代码回核**：全部锚点已回当前工作区源码核实（见各节锚点表）。
- **生产实测**：未执行。cookie 行为、401/403 表现基于源码分析 `[推断]`，需在运行实例验证 `[待运行验证]`。

### 3.2 已知缺口和待验证事项

| 项 | 状态 | 说明 |
|---|---|---|
| cookie 实际 `Secure` 属性 | `[待运行验证]` | 依赖 `kestra.webserver.cookies.secure` 与 `RequestUtils.isSecure()` |
| 浏览器实际弹 Basic Auth 框 | `[待运行验证]` | 依赖 `WWW-Authenticate` 条件 |
| CSRF token 生命周期 | `[推断]` | `UiIndexService` 复用既有 cookie token，多 tab/BFCache 共享 |
| EE 对比 | 不在范围 | EE 多用户/JWT 体系不在此篇 |

### 3.3 阅读源码建议顺序

1. `AuthUtils.java`（哈希/比较基础）
2. `BasicAuthService.java`（核心服务）
3. `MiscController.java`（端点）
4. `AuthenticationFilter.java`（鉴权过滤）
5. `CsrfTokenFilter.java`（CSRF）
6. `UiIndexService.java`（CSRF meta 注入）
7. `ui/src/utils/basicAuth.ts`、`ui/src/utils/csrf.ts`（前端消费）

### 3.4 重新实现检查清单

- [ ] 单用户凭据存储（salt + username + bcrypt(sha512(salt|password))）
- [ ] 登录端点：校验 → 发 `BASIC_AUTH` + `kestraBasicAuthenticated` cookie
- [ ] 登出端点：cookie 置 `maxAge=0`
- [ ] 创建/改密端点：格式校验 → 哈希 → 写 setting → 清缓存
- [ ] 配置托管模式：`isManagedByConfig()` 检查 + `init()` 重灌
- [ ] 每个请求过滤器：`isAuthenticated()` + 公开端点放行
- [ ] CSRF：`X-CSRF-TOKEN` + cookie
- [ ] 内存缓存：`tokenSha256` + `credentialsFingerprint` 双 key
- [ ] 不短路 bcrypt、失败付全成本、constant-time 比较
