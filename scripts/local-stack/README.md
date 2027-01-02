# 本地完整栈（local-stack）

beta 阶段演练用：本机同时拉起 qtcloud-auth、qtcloud-course、qtcloud-learn、qtclass provider 与 qtclass lite，前面挂一个本地前缀网关（`gateway.py`，Python 3 标准库），配幂等种子数据，用于在真实浏览器或 HTTP 里走通「注册 → 登录 → 报名 → 交作业」。

## 怎么起 / 怎么停

```bash
# 构建并启动 4 个 provider + 本地网关（轮询 healthz 到 200）
bash scripts/local-stack/stack.sh up

# 幂等种子（admin 登录 → 学年/课程/课时 → 班级/作业 → seed.json）
bash scripts/local-stack/stack.sh seed

# 启动 lite vite dev（127.0.0.1:5173）
bash scripts/local-stack/stack.sh lite

# 查看运行状态 / 日志
bash scripts/local-stack/stack.sh status
bash scripts/local-stack/stack.sh logs [svc] [行数]

# 停止（含 lite）
bash scripts/local-stack/stack.sh down
```

运行期产物全部落在 `$HOME/.quanttide/local-stack/`（不入仓库）：

```
$HOME/.quanttide/local-stack/
├── bin/                    构建出的 auth / course / learn / qtclass 二进制
├── auth.db                 qtcloud-auth 本地 SQLite（DB_SQLITE_DSN）
├── jwt_private_key.b64     本地 RS256 私钥（base64 单行，首次 up 用 openssl 生成）
├── course-data/            qtcloud-course local 文件后端数据（courses.json / lessons.json / levels.json 等）
├── learn/                  qtcloud-learn DATA_DIR 本地 JSON 快照
├── logs/                   各服务与网关日志
├── pids/                   由 stack.sh 记录的进程 pid
└── seed.json               种子输出（课程/课时/班/作业/admin）
```

## 端口与网关路由

本机 `127.0.0.1`：

| 服务 | 端口 | 网关前缀（转发时去掉第一段前缀） |
|---|---|---|
| 本地网关 | 8080 | — |
| qtcloud-auth | 8101 | `/qtcloud-auth/*` |
| qtcloud-course | 8102 | `/qtcloud-course/*` |
| qtcloud-learn | 8103 | `/qtcloud-learn/*` |
| qtclass provider | 8104 | `/qtclass/*` |
| qtclass lite (vite dev) | 5173 | 直连 |

网关转发方法/路径/查询串/头/体，回传状态与响应体。四个服务各自的 `/healthz` 经网关为 200：
`/qtcloud-auth/healthz`、`/qtcloud-course/healthz`、`/qtcloud-learn/healthz`、`/qtclass/healthz`。

lite dev 注入的环境变量：

```
QTCLASS_API_BASE_URL=http://localhost:8080/qtclass
QTCLOUD_AUTH_BASE_URL=http://localhost:8080/qtcloud-auth
QTCLOUD_LEARN_API_BASE_URL=http://localhost:8080/qtcloud-learn
```

## 各服务本地配置（取自各 provider config 源码）

| 服务 | 关键 env | 本地取值 |
|---|---|---|
| auth | `LISTEN_ADDR` / `DB_SQLITE_DSN` / `JWT_PRIVATE_KEY` / `OIDC_ISSUER` / `ADMIN_PASSWORD` / `FEATURE_SMS` / `FEATURE_EMAIL` | `127.0.0.1:8101` / `$STACK/auth.db` / 本机生成的 base64 私钥 / `http://localhost:8080/qtcloud-auth` / `admin-local-123456` / `false` / `false`；不设 `REGISTRATION_DISABLED`（保留免验证注册） |
| course | `LISTEN_ADDR` / `QTCLOUD_COURSE_STORE=local` / `DATA_DIR` / `QTCLOUD_API_BASE_URL` | `127.0.0.1:8102` / `local` 文件后端 / `$STACK/course-data` / `http://localhost:8080`；provider 的 `local` 后端按当前工作目录写 `{table}.json`，因此进程工作目录设为 `course-data/` |
| learn | `PORT` / `DATA_DIR` / `QTCLOUD_LEARN_API_BASE_URL` | `8103` / `$STACK/learn` / `http://localhost:8080`（据此派生身份云基址） |
| qtclass provider | `LISTEN_ADDR` / `QTCLASS_API_BASE_URL` / `QTCLASS_LEARN_API_BASE_URL` | `127.0.0.1:8104` / `http://localhost:8080` / `http://localhost:8080/qtcloud-learn`；JWKS 由 API 基址派生 |

## 种子账号与数据（seed.py 幂等）

- admin 账号：`admin` / `admin-local-123456`（auth 的 `ADMIN_PASSWORD`；仅系统内无管理员时由 provider 初始化）
- 学年字典：确保有可用项（默认初装 `大一` … `研二`）
- 课程：`name=local-demo`、`title=本地演练课`、`online=true`、level 取可用学年档
- 课时：`title=本地演练课时1`、`status=published`、`liteId=local-demo-lesson1`
- 班级：`id=local-demo-class`、`name=本地演练班`、`status=recruiting`
- 作业：`title=本地演练作业1`、`type=练习`、`status=published`
- 输出：`$HOME/.quanttide/local-stack/seed.json`
- 学习者/学籍不预建：注册用户调用 `POST /qtcloud-learn/classes/{class_id}/enrollments`（body `{}`）时由学习云按令牌身份自动建学习者与学籍（`EnsureByUserID`），作业提交前需先完成报名。

重复跑 `seed` 不会重复建对象：按课程 `name`、课时 `liteId`、班级 `id/name`、作业 `title` 命中复用并打印同一批 id。

## 已知限制

- 密码 / 短信 / 邮件真实通道均关闭（`FEATURE_SMS=false`、`FEATURE_EMAIL=false`，console 模式），注册走免验证 `POST /qtcloud-auth/oauth/register`。
- course 的 `local` 文件后端把数据写在进程工作目录（不是 `DATA_DIR`）；stack.sh 已把工作目录固定在 `$STACK/course-data`。快照读缓存 TTL 60s（provider 内建），跨进程并发写同一份快照不在演练范围。
- learn 的报名学籍快照为本地 JSON 文件；`EnrollmentStore` 在启动时加载。
- qtclass provider 默认不接支付云（未配 `QTCLOUD_PAY_API_BASE` 与 auth 服务账号），钱包/订单/支付接口返回 503，不影响课程、身份、报名链路。
- 本地网关只按前缀做透传，不做线上网关的 API 网关参数映射（查询参数与 Authorization 头原样透传）。
- lite 是 vite dev 直连本地网关；缺 `node_modules` 时 `stack.sh lite` 会用 `--registry=https://registry.npmmirror.com` 执行 `npm ci`。
- 不做 prod/预发布环境的任何操作；本目录只服务本机演练。
