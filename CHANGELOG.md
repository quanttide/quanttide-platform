## [Unreleased]

- API 网关补齐 qtcloud-course 改名路由（provider 0.3.1-alpha.4 ~ alpha.6，14 条）：`GET/PUT/DELETE /qtcloud-course/rubrics/{id}`、`GET /qtcloud-course/rubrics`、`GET/POST /qtcloud-course/lessons/{lessonId}/rubrics`、`GET/POST /qtcloud-course/sections/{sectionId}/rubrics`（评分细则，与 `/criteria` 同存储）；`GET /qtcloud-course/courses/{courseId}/cases`、`GET/PUT /qtcloud-course/courses/{courseId}/cases/{version}`（案例，与 `/examples` 同存储）；`GET/POST /qtcloud-course/courses/{courseId}/lesson-plans`（教案，与 `/plans` 同存储）；`GET /qtcloud-course/courses/{courseId}/lesson-plans/preview/{case}/{lessonId}`（备课预览，与 `/prompt` 同存储）
- API 网关补齐 qtcloud-course 改名路由：`GET/PUT /qtcloud-course/courses/{courseId}/outline`（课程大纲，与 `/blueprint` 同存储）、`GET/POST /qtcloud-course/lessons/{lessonId}/sections` 与 `GET/PUT/DELETE /qtcloud-course/sections/{id}`（环节，与 `/scenes` 同存储），回源 qtcloud-course provider
- API 网关补齐 qtcloud-code 提交闸门的云上自查结果路由：`/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}/verification` 的 `GET`/`PUT`/`DELETE` 回源 qtcloud-code provider（provider 0.1.0-alpha.5）
- API 网关补齐 qtcloud-code 系统级契约路由：`/qtcloud-code/contract` 的 `GET`/`PUT`/`DELETE` 回源 qtcloud-code provider `/contract`（代码库作用域契约路由已随 provider 0.1.0-alpha.3 改为系统级，网关同步）
- 移出重复技能 `.agents/skills/devops-{review,commit,release}`（唯一正本在 qtcloud-github 仓，名 `qtcloud-github-{audit,commit,release}`）：AGENTS.md 索引与 `devops-code` 的分工指向同步改
- API 网关 qtcloud-meta 黄金记录列表透传 `limit` 查询参数：`/qtcloud-meta/domains/{domain}/golden/{slug}` 不再丢参，`golden list --limit` 线上生效
- API 网关补齐 qtcloud-work `/chat*` 八条路由（对话、消息历史、工作区变更与写回），透传 `X-Qtcloud-Work-Token` 与 `workspace` 查询参数；Lite 的对话与成果页面恢复可用
- 移除 `apps/qthealth`、`apps/qtdrama` 子模块（两仓移交 quanttide-archive 归档）：健康站 `health.quanttide.com`、`studio.health.quanttide.com` 与影视站 `drama.quanttide.com` 下线，域名/DNS/桶清除；SSL 续期域名清单同步去掉这两个 health 域名
- API 网关补齐服务账号与支付接入路由：qtcloud-auth 客户端停用/轮换 secret 并与既有设备授权路由对齐；qtcloud-pay 钱包、账户、券、订单、支付与对账端点；qtclass 支付代理（钱包、订单、支付、运营发券）；管理员端点透传 `X-Admin-Token`，支付与课堂路由透传 `limit` 查询参数
- API 网关 qtcloud provider 路由透传 `workspace` 查询参数：`/qtcloud/chat/{conversationId}/workspace/changes` 与 `/apply` 在网关不再丢参
- API 网关清单补齐 qtcloud-auth OIDC 路由：发现文档、JWKS、`GET/POST /oauth/authorize`（透传 `Cookie` 与授权查询参数）、`GET/POST /admin/clients`、`DELETE /admin/clients/{id}`
- qtclass provider 新增能力接入系统级 API 网关：`api.quanttide.com/qtclass` 下补 `GET /tasks` 与众包任务、`PUT /admin/cohorts/{id}` 与班级写回，回源 `qtclass-prod` FC
- qtrecurit provider 接入系统级 API 网关：`api.quanttide.com/qtrecurit` 下挂 healthz、policies、criteria、assessments、candidates、me 十三条路由，回源 FC；旧 `/api/v1` 路径下线
- 移除 `apps/qtgrowth`、`apps/qtstrategy`：仓库归档至 quanttide-archive，其 site 改组为 `qtcloud-growth` / `qtcloud-strategy` 的 `src/lite`；README 清单同步
- 移除 `apps/qtgame-2048`、`apps/qtgame-tycoon`、`apps/qtgame-war`：它们不是平台，不该挂在平台范畴仓（归 `domains/quanttide-game` 的 apps 即可）；README 清单同步
### Removed

- 清空过时 `docs/dev-guide/roadmap.md`（qtcloud-knowl-cli v0.2、qtcloud-devops-cli v0.2 两条均已过时，基础设施方向另行成文）；`AGENTS.md` 文档地图与同步清单中的对应条目一并移除
- 移除 `apps/qtcode` 子模块；SSL 续期域名清单去掉 `code.quanttide.com`（站点已下线、仓库归档到 quanttide-archive）

- 注册 `apps/qtgame-2048`（qtgame-2048）：2048 合成游戏（分离自 qtgame-merge，站点 2048.game.quanttide.com）
- 移除子模块 `apps/qtaccount`（量潮账号中心，已下线：仓库移交 quanttide-archive 归档；域名 account.quanttide.com 与 OSS 桶 qtaccount-studio 已清空）
- 移除 404 子模块 `apps/qtbusiness`、`apps/qtfiction`（远端仓库已不存在）
- 组织主页移除已下线的「量潮商务中心」链接（business.quanttide.com 域名与 OSS 桶 qtbusiness-site 已删除，其 deploy-site 流水线随之撤掉）
- 移除子模块 `apps/qtcloud-collab-provider`、`apps/qtcloud-collab-studio`、`apps/qtcloud-comm-provider`（三仓移交 quanttide-archive 组织归档）
- 注册 `apps/qtcloud-create`（qtcloud-create）：创意工作台
- 注册 `apps/qtcloud-crowd`（qtcloud-crowd）：众包云
- 注册 `apps/qtcloud-execute`（qtcloud-execute）：执行云
- 注册 `apps/qtcloud-feishu`（qtcloud-feishu）：飞书适配应用
- 注册 `apps/qtcloud-learn`（qtcloud-learn）：学习云
- 注册 `apps/qtcloud-meta`（qtcloud-meta）：元云
- 注册 `apps/qtcloud-secret`（qtcloud-secret）：机密云
- 注册 `apps/qtcloud-security`（qtcloud-security）：安全云
- 注册 `apps/qtcloud-work`（qtcloud-work）：知识工作云
- 注册 `apps/qtcode`（qtcode）：代码中心
- 注册 `apps/qtcustomer`（qtcustomer）：客户中心
- 注册 `apps/qtdocs`（qtdocs）：文档中心
- 注册 `apps/qtdrama`（qtdrama）：影视业务入口
- 注册 `apps/qtgame`（qtgame）：游戏业务入口
- 注册 `apps/qtgame-love`（qtgame-love）：恋爱游戏
- 注册 `apps/qtgame-merge`（qtgame-merge）：2048 合并游戏
- 注册 `apps/qtgame-tycoon`（qtgame-tycoon）：模拟经营游戏
- 注册 `apps/qtgame-war`（qtgame-war）：战旗兵棋
- 注册 `apps/qtgame-weiqi`（qtgame-weiqi）：围棋对弈
- 注册 `apps/qtgrowth`（qtgrowth）：增长中心
- 注册 `apps/qthealth`（qthealth）：健康中心
- 注册 `apps/qtstore`（qtstore）：门店中心
- 注册 `apps/qtstrategy`（qtstrategy）：战略中心
- 注册 `apps/qtsupport`（qtsupport）：客户支持官网
- 注册 `apps/qttech`（qttech）：科技站
- 注册 `apps/qtcloud-drama`（qtcloud-drama）：影视云，AI 短剧制作与运营的管理平台
- bump `apps/qtcloud-market`（qtcloud-market）：site/v0.1.0 对外展示站上线（market.cloud.quanttide.com）
- bump `apps/qtcloud-market`（qtcloud-market）：lite/v0.1.1——展示层级改为业务 > 画像、内容、渠道、活动
- bump `apps/qtcloud-market`（qtcloud-market）：`src/lite` 案例摊晒站上线（lite/v0.1.0，lite.market.cloud.quanttide.com）
- bump `apps/qtcloud-market`（qtcloud-market）：许可证改为 Apache 2.0（原 CC BY 4.0）
- bump `apps/qtcloud-game`（qtcloud-game）：`src/lite` 只读展示站初始化
- 注册 `apps/qtcloud-game`（qtcloud-game）：游戏云，游戏研发与运营的管理平台
- 注册 `apps/qtcloud-consult`（qtcloud-consult）：咨询云，解决方案清单 lite

### Added

- apps/qtcloud-market — 营销云子模块
- apps/qtmedia — 媒体中心子模块
- apps/qtcrowd — 众包销售子模块
- apps/qtfounder — 创始人项目（创作现场）子模块
- apps/qtfiction — 小说平台子模块
- apps/qtbusiness — 服务黄页子模块

### Changed

- `scripts/ssl/deploy-cert-cdn.py` CDN_DOMAINS 补 `support.quanttide.com` 与 `delib.cloud.quanttide.com`——两者已上线但不在续期重绑列表，证书存在过期缺口
- 计算原则调整：大型系统从"以 k8s 为主"改为"以 FaaS 为主"，k8s 与服务器为辅（docs/dev-guide/iac/index.md、docs/dev-guide/intro/evolution.md、ROADMAP.md）

## [0.8.1] - 2026-08-03

系统级 IaC 输出完善与基础设施文档归位。

### Added

- manifests/terraform — 系统级 IaC output 新增 `resource_group_id`（应用资源归入 quanttide 资源组）
- docs/dev/iac/index.md — 系统级 IaC 开发指南（资源清单、输出引用）

### Docs

- docs/dev/README.md 目录更新，登记 iac/ 与 flutter/
- 移除过时的 docs/dev/infra（本地 Vault/StackAuth 引导文档，已被系统级阿里云 IaC 取代）

## [0.8.0] - 2026-07-11

端到端测试体系建立与基础设施子模块扩展。

### Added

- tests/qtclass/ — qtclass 跨服务端到端测试套件
  - qtcloud-auth 身份认证（密码授权、userinfo、错误处理）
  - qtcloud-course 课程管理（Program→Course→Lesson 三级 CRUD）
  - qtcloud-course Class 班级生命周期（创建/状态流转）
  - qtcloud-pay 支付（支付/查询/退款）
  - 跨服务契约验证
- pyproject.toml — 根项目 Python 配置（uv + pytest）
- uv.lock — Python 依赖锁定文件
- apps/qtcloud-auth — 身份云子模块
- apps/qtcloud-pay — 支付云子模块

### Changed

- .gitignore 新增 Python 缓存忽略规则（__pycache__、.pytest_cache、.ruff_cache）

### Chore

- 同步 qtclound-course 子模块（provider Go 服务端初始化）
- 同步 qtclass 子模块

## [0.7.0] - 2026-05-22

Agent 基础设施统一与工具链体系建立。

### Added

- manifests/github — GitHub 可复用工作流（pypi-publish、myst-deploy）
- packages/quanttide-agent-toolkit — 代理工具包（ToolDef、LLM、ReActAgent）
- packages/quanttide-knowl-toolkit — 知识工具包
- quanttide-base-toolkit — 基础工具包（django-quanttide、flutter-quanttide 迁移）
- quanttide-course-toolkit — 课程工具包（Dart/Python SDK）
- qtcloud-connect Python SDK（三种 Service，99% 覆盖率）
- qtcloud-connect-toolkit Dart SDK（DocumentCubit + DocumentRepository）
- qtcloud-docs-toolkit — 文档工程工具包（Dart/Python/Flutter SDK）
- examples/default — think-agent Flutter 项目初始化

### Changed

- qtcloud-think、qtcloud-write、qtcloud-connect、qtcloud-finance 统一迁移至 quanttide-agent LLM
- qtcloud-devops 升级至 v0.0.2（release CLI 发布流程自动化）
- quanttide-agent 升级至 v0.3.0
- qtcloud-knowl 升级至 v0.0.20（CLI + Python SDK）
- qtclass 升级至 v0.0.2（Lecture model + LectureScreen）
- devops-review SKILL 支持 monorepo scope 版本格式

### Chore

- 同步 qtadmin、qtcloud、qtcloud-agent、qtcloud-asset、examples 等子模块
- 同步 quanttide-agent-toolkit 子模块（多版本演进至 v0.2.0）
- examples/default code-agent/asset-agent 文档体系建立
- manifests/ 工作流重组与过期工作流清理

## [0.6.1] - 2026-05-15

### Added

- examples/default — quanttide-example-of-platform 示例子模块
- packages/quanttide-docs-toolkit — 文档工程工具包，提供 Dart/Python/Flutter SDK
- packages/quanttide-connect-toolkit — 沟通工程工具包（Dart SDK）

## [0.6.0] - 2026-05-15

示例仓库体系建立，新增 examples/ 目录。

### Added

- examples/founder — quanttide-example-of-founder 示例子模块
- examples/company — quanttide-example-of-business-entity 示例子模块

### Chore

- 更新 qtdata 子模块（studio v0.0.4）及多个子模块指针同步
- 更新 quanttide-data-toolkit 子模块（dart v0.3.0）

## [0.5.0] - 2026-05-12

Apache 2.0 许可证覆盖与基础设施声明式管理。

### Added

- Apache 2.0 LICENSE 覆盖主仓库及所有 31 个 apps 子模块
- Terraform 基础设施栈：Vault（mlock 禁用、备份、section 约定）、Stack Auth（Docker + 密钥注入）、PostgreSQL
- Identity Cloud（qtcloud-auth）领域产品与三阶段演进策略文档
- GitOps 架构风格与多云基础设施策略文档
- quanttide-project-toolkit 和 quanttide-data-toolkit 子模块
- Terraform 输出、镜像标签锁定、Docker 健康检查

### Changed

- qtcloud-connect LICENSE 从 AGPL v3 替换为 Apache 2.0
- CONTRIBUTING.md 与 AGENTS.md 重组，packages/ 纳入 README 结构
- manifests/ 边界明确：Terraform 为组装层，docker/k8s 为制品槽
- Stack Auth 部署模型：自构建 Docker 镜像，自托管环境变量，移除对 Docker Compose 的依赖
- Vault 开发文档重组为维护/使用/框架三部分
- ADD 文档与应用文档分离，Vault key 命名约定写入 AGENTS.md

### Fixed

- Terraform 缺陷：锁定文件追踪、死代码移除、Vault 检查、端口变量、tfvars 示例
- Password hash 可移植性作为不可协商迁移约束
- Stack Auth Terraform 配置：仅 SDK 部署，无 Docker 镜像
- 移除过时的 compose version 属性

### Chore

- 更新 qtadmin、qtcloud、qtcloud-asset、qtcloud-devops、qtconsult 等子模块
- 更新 quanttide-project-toolkit 子模块指针

## [0.4.3] - 2026-05-10

### Chore

- 更新 qtadmin 子模块（studio v0.0.6、路由重构、元数据优化）

## [0.4.2] - 2026-05-08

### Chore

- apps/qtcloud-asset: 新增 CI/CD（Provider 镜像构建 + Studio Flutter Web 部署）
- apps/qtcloud-asset: IaC 重构（VPC/OSS/Trigger 模块 → 直接资源管理）
- apps/qtcloud-asset: Dockerfile 简化，Provider FastAPI 应用与 pyproject.toml 完善

## [0.4.1] - 2026-05-06

### Added
- apps/qtconsult — 量潮咨询子模块，含 .gitignore、业务数据目录 data/、README

### Changed
- apps/qtadmin 更新至 v0.0.3（含 studio/v0.0.2）
- apps/qtcloud-write、qtcloud-product、qtcloud-infra 子模块更新

### Docs
- docs-deploy skill 新增 pages-before-push 顺序约束与部署经验记录

## [0.4.0] - 2026-05-04

仓库结构定型为 apps/manifests/docs 三级，确立开发者视角的声明式配置目录哲学。

### Added
- manifests/ 目录骨架（terraform/kubernetes/docker）
- manifests/terraform/vault.tf — Vault 本地部署配置模板

### Changed
- README 重构为 apps/manifests/docs 三级结构，标注 Google 单仓规范
- `infra/` → `manifests/` 重命名（开发者视角，声明式而非运维式）

### Chore
- 更新 qtcloud-write 子模块（config 重构为 env-based，移除 Vault 依赖）

## [0.3.2] - 2026-05-04

Skill 约束强化与 qtcloud-write 子模块功能交付。

### Added
- devops-release SKILL 硬约束：不执行预检查禁止发布
- AGENTS.md 执行规则：调用 Skill 必须逐条执行 SKILL.md 工作流
- qtcloud-write: Provider API（文章叙事分析 + 风格对比）
- qtcloud-write: Studio Flutter Web 客户端（全平台支持）
- qtcloud-write: 端到端集成测试（真实 Provider + Flutter 客户端）
- qtcloud-write: scripts/run-tests.sh 测试脚本
- qtcloud-write: 子模块独立 CHANGELOG（provider/、studio/）

### Changed
- devops-release SKILL 重写 description，强调必须先写 CHANGELOG 再打 tag

### Chore
- 同步 qtcloud-write 子模块（v0.1.0-alpha.1 发布：provider + studio）

## [0.3.1] - 2026-04-30

ADD 文档整合与厂商解绑。

### Added
- 新增 docs-deploy SKILL（MyST + GitHub Pages 部署经验）
- 新增 docs/add/CONTRIBUTING.md（ADD 工作经验总结）
- 新增主仓库 MyST 文档站及 GitHub Pages 部署

### Changed
- ADD 文档整合：cloud_services → infra，applications → layers/apps → apps，topics+general → intro，languages_and_frameworks → packages
- 移除所有占位符和空文档
- 基础设施文档彻底解绑腾讯云，MySQL 替换为 PostgreSQL
- CONTRIBUTING.md 精简，去除干扰性产品示例
- ROADMAP.md 重写为三个范式方向

### Chore
- 同步 qtcloud-data 子模块（接收 ADD 文档）
- 同步 qtadmin 子模块

## [0.3.0] - 2026-04-30

逆向文档化与 MyST 文档站点。

### Added
- 新增逆向文档化流程：代码 → ADD → PRD → BRD
- 新增 qtcloud-hr Salary/Recruitment 完整 BRD→PRD→ADD 文档链
- 新增 qtcloud-hr/qtcloud-asset MyST 文档站配置及 GitHub Pages CI/CD
- 新增 qtcloud-hr AGENTS.md、CONTRIBUTING.md（含经验记录）
- 新增 qtcloud-asset docs/index.md 产品简介
- 新增 CHANGELOG.md Release 格式规范

### Changed
- qtcloud-hr Salary 模块：剥离 FastAPI/ORM/DB 依赖，只留纯领域逻辑
- qtcloud-hr CONTRIBUTING.md 与 README.md 按认知角色重组
- qtcloud-asset scripts → run-cli 目录重命名，README.cli 迁入 src/cli/

### Chore
- 同步 qtcloud-hr 子模块（文档体系建立）
- 同步 qtcloud-asset 子模块（目录重构 + 文档站）
- 同步 qtadmin 子模块（清理遗留代码）

## [0.2.2] - 2026-04-30

文档架构重构与领域归位。

### Added
- 新增 CONTRIBUTING.md 领域归位原则及检查清单
- 新增 AGENTS.md 文档地图（文档认知角色索引）

### Changed
- AGENTS.md 仅保留元认知信息（技能索引、文档地图、子模块指引）
- CONTRIBUTING.md 补充项目约定（版本与发布）
- README.md 作为陈述记忆（仓库结构、产品清单）
- ROADMAP.md 去重，产品清单引用 README.md

### Chore
- 同步 qtadmin 子模块（迁出 asset_contract 到 qtcloud-asset）
- 同步 qtcloud-asset 子模块（接收 asset_contract 模块）

## [0.2.1] - 2026-04-29

子模块与示例文件更新。

### Added
- 新增 qtcloud-devops examples/default/code.md
- 新增 qtdata examples/default/ 目录（asset/cli/data/project 示例）

### Removed
- 移除 qtadmin 过时的 docs/add、docs/prd、docs/user 文件

### Chore
- 同步 qtadmin 子模块（清理过时文档）
- 同步 qtcloud-devops 子模块（新增示例）
- 同步 qtdata 子模块（新增默认示例）

## [0.2.0] - 2026-04-16

仓库层级重构与产品边界定义。

### Added
- 新增 docs/index.md 说明仓库层级关系
- 新增 docs/prd/relations/index.md 说明产品边界
- 新增 CONTRIBUTING.md 产品设计语言
- 新增 qtcloud-sales 子模块（报价与合同管理）
- 新增 qtcloud 产品组合 relations 说明

### Changed
- 精简 AGENTS.md 至核心内容
- 重新定义商务云（报价+合同）与销售云（获客）边界
- qtcloud/docs/prd/ 从 spec 迁移至 add

### Removed
- 删除 docs/prd/qtcloud-write.md（已移至子模块）

### Chore
- 同步 qtcloud-business 子模块
- 同步 qtcloud-sales 子模块
- 同步 qtcloud 子模块

## [0.1.2] - 2026-04-12

数字资产契约体系与 Agent Skills。

### Added
- 新增主仓库数字资产契约 `.quanttide/asset/contract.yaml`
- 新增产品边界契约 `.quanttide/product/contract.yaml`
- 新增 Agent Skills：docs-format、devops-commit、devops-release

### Changed
- 资产契约 operations 改为 skills
- 契约字段 name 统一改为 title
- 产品契约分层：应用层（qtcloud/qtadmin）与领域层（qtcloud-*）

### Chore
- 同步 qtcloud-asset 子模块（新增产品契约、Studio 原型、IaC）
- 同步 qtcloud-agent 子模块（Skill 审查器示例）
- 清理 src 目录，迁移至 apps 子模块架构

## [0.1.1] - 2023-02-09

最小可用版本。

### Features

- 增加云服务选型、语言和框架、应用体系。

## [0.1.0] - 2022-10-23