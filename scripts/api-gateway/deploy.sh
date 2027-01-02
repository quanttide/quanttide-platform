#!/bin/bash
# 系统级 API 网关部署脚本（幂等）——传统版 Serverless，统一入口 api.quanttide.com
#
# 用法：ALIYUN_ACCESS_KEY_ID / ALIYUN_ACCESS_KEY_SECRET（或本地 aliyun 配置）
#   bash scripts/api-gateway/deploy.sh                # 建缺失、改漂移、发布
#   DRY_RUN=1 bash scripts/api-gateway/deploy.sh      # 只比对，不写（看漂移清单）
#
# 职责：
#   1. 分组 qtcloud（已存在则跳过）
#   2. API 定义（按名称幂等创建 + 发布）：/qtcloud-auth/*、/qtcloud-pay/* 各端点（含 Authorization 头透传）
#   3. 域名绑定 api.quanttide.com（需 DNS CNAME 先生效）
#   4. DNS 记录 api.quanttide.com CNAME（幂等）
#
# 证书：*.quanttide.com 由 acme.sh 签发，CI ssl-cert.yml 负责绑定到网关（SetDomainCertificate）。
# 后续可迁移至 Terraform（manifests/terraform/api-gateway.tf 为迁移目标）。
set -euo pipefail

# 环境变量：默认 prod 值；预发布用 GROUP_NAME=qtcloud-rc DOMAIN=api.quanttidetech.com API_PREFIX=rc- GATEWAY_STAGE=rc
GROUP_NAME="${GROUP_NAME:-qtcloud}"
DOMAIN="${DOMAIN:-api.quanttide.com}"
API_PREFIX="${API_PREFIX:-}"
GATEWAY_STAGE="${GATEWAY_STAGE:-prod}"
DNS_ZONE="${DNS_ZONE:-${DOMAIN#*.}}"
DNS_RR="${DNS_RR:-${DOMAIN%%.*}}"
REGION=cn-hangzhou
PYTHON="${PYTHON:-python}"

# 后端 FC 地址（公网 HTTP 触发器）
AUTH_FC="http://qtclouduth-prod-gnuguyxinh.cn-hangzhou.fcapp.run"
PAY_FC="http://qtcloudpay-prod-bgqlorwtph.cn-hangzhou.fcapp.run"
DELIB_FC="http://qtcloudlib-prod-eqppqgaboh.cn-hangzhou.fcapp.run"
COURSE_FC="http://qtcloudrse-prod-lsqdodhmqh.cn-hangzhou.fcapp.run"
FINANCE_FC="http://qtcloudnce-prod-bobbsmtsfr.cn-hangzhou.fcapp.run"
HUMAN_FC="http://qtcloudman-prod-eqpdghspoh.cn-hangzhou.fcapp.run"
EXECUTE_FC="http://qtcloudute-prod-boyqzkoffr.cn-hangzhou.fcapp.run"
QTFUNDER_FC="https://qtfounder-prod-hwqnwikxtn.cn-hangzhou.fcapp.run"
DRAMA_FC="http://qtcloudprovider-zwmhypnwow.cn-hangzhou.fcapp.run"
CREATE_FC="https://qtcloudate-prod-lsqdrnspqh.cn-hangzhou.fcapp.run"
QTCLASS_FC="http://qtclass-prod-gfsxhjdbjt.cn-hangzhou.fcapp.run"
QTDATA_FC="http://qtdata-prod-qrjvmoikjm.cn-hangzhou.fcapp.run"
LEARN_FC="https://qtcloudarn-prod-eqphqlhpoh.cn-hangzhou.fcapp.run"
# 预发布（rc）FC 地址
AUTH_RC_FC="https://qtcloud-staging-dxherfecfa.cn-hangzhou.fcapp.run"
LEARN_RC_FC="https://qtcloud-staging-yzerpsnobh.cn-hangzhou.fcapp.run"
COURSE_RC_FC="https://qtcloud-staging-xonncbvibl.cn-hangzhou.fcapp.run"
QTCLASS_RC_FC="https://qtclass-staging-vdkiztaadt.cn-hangzhou.fcapp.run"
QTRECURIT_FC="https://qtrecurit-prod-caclwiwhtv.cn-hangzhou.fcapp.run"
QTSTORE_FC="https://qtstore-prod-htsxhjntjh.cn-hangzhou.fcapp.run"
QTCLOUD_FC="https://qtcloud-prod-assxhjdbjh.cn-hangzhou.fcapp.run"
QTCLOUD_WORK_FC="https://qtcloudork-prod-gnuqewuinh.cn-hangzhou.fcapp.run"
QTCLOUD_CODE_FC="https://qtcloudode-prod-gnueeosinh.cn-hangzhou.fcapp.run"
QTCLOUD_META_FC="https://qtcloudeta-prod-gnukkyoinh.cn-hangzhou.fcapp.run"
CONNECT_FC="https://qtcloudect-prod-boevshysfa.cn-hangzhou.fcapp.run"
QTCLOUD_SUPPORT_FC="https://qtcloudort-prod-boofkxsdfa.cn-hangzhou.fcapp.run"
HUMAN_GATEWAY_SHARED_SECRET="${QTCLOUD_HUMAN_GATEWAY_SHARED_SECRET:-}"

# retry：aliyun CLI 偶发 DNS 超时（本地网络），重试 8 次
aliyun_retry() {
  local out
  for i in $(seq 1 8); do
    out=$("$@" 2>&1) && ! echo "$out" | grep -q "i/o timeout\|lookup" && { echo "$out"; return 0; }
    sleep 2
  done
  local command_text="$*"
  if [ -n "$HUMAN_GATEWAY_SHARED_SECRET" ]; then
    command_text="${command_text//$HUMAN_GATEWAY_SHARED_SECRET/***}"
  fi
  echo "FAILED: $command_text" >&2
  return 1
}

# ── 1. 分组 ──
GROUP_ID=$(aliyun_retry aliyun cloudapi DescribeApiGroups --PageNumber 1 --PageSize 100 |
  "$PYTHON" -c "
import json,sys
d=json.load(sys.stdin)
for g in d.get('ApiGroupAttributes',{}).get('ApiGroupAttribute',[]):
    if g['GroupName']=='$GROUP_NAME': print(g['GroupId'])
" || true)
if [ -z "$GROUP_ID" ]; then
  if [ -n "${DRY_RUN:-}" ]; then
    echo "分组 $GROUP_NAME 不存在（DRY_RUN 不创建）" >&2
    exit 1
  fi
  GROUP_ID=$(aliyun_retry aliyun cloudapi CreateApiGroup --GroupName "$GROUP_NAME" --Description "qtcloud" |
    "$PYTHON" -c "import json,sys; print(json.load(sys.stdin)['GroupId'])")
  echo "created group: $GROUP_ID"
else
  echo "group exists: $GROUP_ID"
fi
SUB_DOMAIN=$(aliyun_retry aliyun cloudapi DescribeApiGroup --GroupId "$GROUP_ID" |
  "$PYTHON" -c "import json,sys; print(json.load(sys.stdin)['SubDomain'])" || echo "")

# ── 2. API 定义（名称幂等） ──
# 每行：ApiName|方法|请求路径|后端路径|FC 地址
APIS=(
  "qtcloud-auth-token|POST|/qtcloud-auth/oauth/token|/oauth/token|$AUTH_FC"
  "qtcloud-auth-sms|POST|/qtcloud-auth/oauth/sms/send|/oauth/sms/send|$AUTH_FC"
  "qtcloud-auth-email-send|POST|/qtcloud-auth/oauth/email/send|/oauth/email/send|$AUTH_FC"
  "qtcloud-auth-email-verify|POST|/qtcloud-auth/oauth/email/verify|/oauth/email/verify|$AUTH_FC"
  "qtcloud-auth-email-change|POST|/qtcloud-auth/oauth/email/change|/oauth/email/change|$AUTH_FC"
  "qtcloud-auth-email-change-verify|POST|/qtcloud-auth/oauth/email/change/verify|/oauth/email/change/verify|$AUTH_FC"
  "qtcloud-auth-phone-bind|POST|/qtcloud-auth/oauth/phone/bind|/oauth/phone/bind|$AUTH_FC"
  "qtcloud-auth-register|POST|/qtcloud-auth/oauth/register|/oauth/register|$AUTH_FC"
  "qtcloud-auth-userinfo|GET|/qtcloud-auth/userinfo|/userinfo|$AUTH_FC"
  "qtcloud-auth-userinfo-update|POST|/qtcloud-auth/userinfo|/userinfo|$AUTH_FC"
  "qtcloud-auth-tokens-create|POST|/qtcloud-auth/tokens|/tokens|$AUTH_FC"
  "qtcloud-auth-tokens|GET|/qtcloud-auth/tokens|/tokens|$AUTH_FC"
  "qtcloud-auth-token-revoke|DELETE|/qtcloud-auth/tokens/{id}|/tokens/{id}|$AUTH_FC"
  "qtcloud-auth-password-change|POST|/qtcloud-auth/oauth/password/change|/oauth/password/change|$AUTH_FC"
  "qtcloud-auth-admin-users|GET|/qtcloud-auth/admin/users|/admin/users|$AUTH_FC"
  "qtcloud-auth-oidc-discovery|GET|/qtcloud-auth/.well-known/openid-configuration|/.well-known/openid-configuration|$AUTH_FC"
  "qtcloud-auth-jwks|GET|/qtcloud-auth/jwks|/jwks|$AUTH_FC"
  "qtcloud-auth-authorize|GET|/qtcloud-auth/oauth/authorize|/oauth/authorize|$AUTH_FC"
  "qtcloud-auth-authorize-post|POST|/qtcloud-auth/oauth/authorize|/oauth/authorize|$AUTH_FC"
  "qtcloud-auth-clients|GET|/qtcloud-auth/admin/clients|/admin/clients|$AUTH_FC"
  "qtcloud-auth-clients-create|POST|/qtcloud-auth/admin/clients|/admin/clients|$AUTH_FC"
  "qtcloud-auth-client-delete|DELETE|/qtcloud-auth/admin/clients/{id}|/admin/clients/{id}|$AUTH_FC"
  "qtcloud-auth-client-patch|PATCH|/qtcloud-auth/admin/clients/{id}|/admin/clients/{id}|$AUTH_FC"
  "qtcloud-auth-client-rotate-secret|POST|/qtcloud-auth/admin/clients/{id}/rotate-secret|/admin/clients/{id}/rotate-secret|$AUTH_FC"
  "qtcloud-auth-device-authorization|POST|/qtcloud-auth/oauth/device_authorization|/oauth/device_authorization|$AUTH_FC"
  "qtcloud-auth-device-approve|POST|/qtcloud-auth/oauth/device/approve|/oauth/device/approve|$AUTH_FC"
  # qtcloud provider：产品入口、结构清单、租户、项目、类别、资源与项目凭据
  "qtcloud-healthz|GET|/qtcloud/healthz|/healthz|$QTCLOUD_FC"
  "qtcloud-metadata|GET|/qtcloud/metadata|/metadata|$QTCLOUD_FC"
  "qtcloud-metadata-check|GET|/qtcloud/metadata/check|/metadata/check|$QTCLOUD_FC"
  "qtcloud-metadata-put|PUT|/qtcloud/metadata|/metadata|$QTCLOUD_FC"
  "qtcloud-metadata-apply|POST|/qtcloud/metadata/apply|/metadata/apply|$QTCLOUD_FC"
  "qtcloud-tenants|GET|/qtcloud/tenants|/tenants|$QTCLOUD_FC"
  "qtcloud-chat-list|GET|/qtcloud/chat|/chat|$QTCLOUD_FC"
  "qtcloud-chat-create|POST|/qtcloud/chat|/chat|$QTCLOUD_FC"
  "qtcloud-chat-get|GET|/qtcloud/chat/{conversationId}|/chat/{conversationId}|$QTCLOUD_FC"
  "qtcloud-chat-delete|DELETE|/qtcloud/chat/{conversationId}|/chat/{conversationId}|$QTCLOUD_FC"
  "qtcloud-chat-messages|GET|/qtcloud/chat/{conversationId}/messages|/chat/{conversationId}/messages|$QTCLOUD_FC"
  "qtcloud-chat-messages-post|POST|/qtcloud/chat/{conversationId}/messages|/chat/{conversationId}/messages|$QTCLOUD_FC"
  "qtcloud-chat-workspace-changes|GET|/qtcloud/chat/{conversationId}/workspace/changes|/chat/{conversationId}/workspace/changes|$QTCLOUD_FC"
  "qtcloud-chat-workspace-apply|POST|/qtcloud/chat/{conversationId}/workspace/apply|/chat/{conversationId}/workspace/apply|$QTCLOUD_FC"
  # qtcloud 应用入口（现行路径；旧 /products 保留兼容）
  "qtcloud-apps|GET|/qtcloud/apps|/apps|$QTCLOUD_FC"
  "qtcloud-app|GET|/qtcloud/apps/{app}|/apps/{app}|$QTCLOUD_FC"
  "qtcloud-app-put|PUT|/qtcloud/apps/{app}|/apps/{app}|$QTCLOUD_FC"
  "qtcloud-app-surface-put|PUT|/qtcloud/apps/{app}/surfaces/{surface}|/apps/{app}/surfaces/{surface}|$QTCLOUD_FC"
  "qtcloud-app-surface-delete|DELETE|/qtcloud/apps/{app}/surfaces/{surface}|/apps/{app}/surfaces/{surface}|$QTCLOUD_FC"
  # qtcloud-work provider：工作区、类别与产物（无工作台层级）
  "qtcloud-work-healthz|GET|/qtcloud-work/healthz|/healthz|$QTCLOUD_WORK_FC"
  "qtcloud-work-workspaces|GET|/qtcloud-work/workspaces|/workspaces|$QTCLOUD_WORK_FC"
  "qtcloud-work-workspaces-post|POST|/qtcloud-work/workspaces|/workspaces|$QTCLOUD_WORK_FC"
  "qtcloud-work-workspace|GET|/qtcloud-work/workspaces/{workspace}|/workspaces/{workspace}|$QTCLOUD_WORK_FC"
  "qtcloud-work-workspace-patch|PATCH|/qtcloud-work/workspaces/{workspace}|/workspaces/{workspace}|$QTCLOUD_WORK_FC"
  "qtcloud-work-workspace-delete|DELETE|/qtcloud-work/workspaces/{workspace}|/workspaces/{workspace}|$QTCLOUD_WORK_FC"
  "qtcloud-work-categories|GET|/qtcloud-work/workspaces/{workspace}/categories|/workspaces/{workspace}/categories|$QTCLOUD_WORK_FC"
  "qtcloud-work-artifacts|GET|/qtcloud-work/workspaces/{workspace}/categories/{category}/artifacts|/workspaces/{workspace}/categories/{category}/artifacts|$QTCLOUD_WORK_FC"
  "qtcloud-work-artifact|GET|/qtcloud-work/workspaces/{workspace}/categories/{category}/artifacts/{artifact}|/workspaces/{workspace}/categories/{category}/artifacts/{artifact}|$QTCLOUD_WORK_FC"
  "qtcloud-work-artifact-put|PUT|/qtcloud-work/workspaces/{workspace}/categories/{category}/artifacts/{artifact}|/workspaces/{workspace}/categories/{category}/artifacts/{artifact}|$QTCLOUD_WORK_FC"
  "qtcloud-work-artifact-delete|DELETE|/qtcloud-work/workspaces/{workspace}/categories/{category}/artifacts/{artifact}|/workspaces/{workspace}/categories/{category}/artifacts/{artifact}|$QTCLOUD_WORK_FC"
  # qtcloud-work assistant：工作区对话（消息 SSE、释放会话、变更列出与写回）
  "qtcloud-work-assistant-messages|POST|/qtcloud-work/assistant/sessions/{sessionId}/messages|/assistant/sessions/{sessionId}/messages|$QTCLOUD_WORK_FC"
  "qtcloud-work-assistant-session-delete|DELETE|/qtcloud-work/assistant/sessions/{sessionId}|/assistant/sessions/{sessionId}|$QTCLOUD_WORK_FC"
  "qtcloud-work-assistant-workspace-changes|GET|/qtcloud-work/assistant/sessions/{sessionId}/workspace/changes|/assistant/sessions/{sessionId}/workspace/changes|$QTCLOUD_WORK_FC"
  "qtcloud-work-assistant-workspace-apply|POST|/qtcloud-work/assistant/sessions/{sessionId}/workspace/apply|/assistant/sessions/{sessionId}/workspace/apply|$QTCLOUD_WORK_FC"
  # qtcloud-work chat：对话与消息历史（与 qtcloud provider /chat 同款，落 qtcloud-work 自己的桶）
  "qtcloud-work-chat-list|GET|/qtcloud-work/chat|/chat|$QTCLOUD_WORK_FC"
  "qtcloud-work-chat-create|POST|/qtcloud-work/chat|/chat|$QTCLOUD_WORK_FC"
  "qtcloud-work-chat-get|GET|/qtcloud-work/chat/{conversationId}|/chat/{conversationId}|$QTCLOUD_WORK_FC"
  "qtcloud-work-chat-delete|DELETE|/qtcloud-work/chat/{conversationId}|/chat/{conversationId}|$QTCLOUD_WORK_FC"
  "qtcloud-work-chat-messages|GET|/qtcloud-work/chat/{conversationId}/messages|/chat/{conversationId}/messages|$QTCLOUD_WORK_FC"
  "qtcloud-work-chat-messages-post|POST|/qtcloud-work/chat/{conversationId}/messages|/chat/{conversationId}/messages|$QTCLOUD_WORK_FC"
  "qtcloud-work-chat-workspace-changes|GET|/qtcloud-work/chat/{conversationId}/workspace/changes|/chat/{conversationId}/workspace/changes|$QTCLOUD_WORK_FC"
  "qtcloud-work-chat-workspace-apply|POST|/qtcloud-work/chat/{conversationId}/workspace/apply|/chat/{conversationId}/workspace/apply|$QTCLOUD_WORK_FC"
  # qtcloud-code provider：代码库、交付物、文件与代码对话
  "qtcloud-code-healthz|GET|/qtcloud-code/healthz|/healthz|$QTCLOUD_CODE_FC"
  "qtcloud-code-metadata|GET|/qtcloud-code/metadata|/metadata|$QTCLOUD_CODE_FC"
  "qtcloud-code-codebases|GET|/qtcloud-code/codebases|/codebases|$QTCLOUD_CODE_FC"
  "qtcloud-code-codebases-post|POST|/qtcloud-code/codebases|/codebases|$QTCLOUD_CODE_FC"
  "qtcloud-code-codebase|GET|/qtcloud-code/codebases/{codebase}|/codebases/{codebase}|$QTCLOUD_CODE_FC"
  "qtcloud-code-codebase-patch|PATCH|/qtcloud-code/codebases/{codebase}|/codebases/{codebase}|$QTCLOUD_CODE_FC"
  "qtcloud-code-codebase-delete|DELETE|/qtcloud-code/codebases/{codebase}|/codebases/{codebase}|$QTCLOUD_CODE_FC"
  "qtcloud-code-contract|GET|/qtcloud-code/contract|/contract|$QTCLOUD_CODE_FC"
  "qtcloud-code-contract-put|PUT|/qtcloud-code/contract|/contract|$QTCLOUD_CODE_FC"
  "qtcloud-code-contract-delete|DELETE|/qtcloud-code/contract|/contract|$QTCLOUD_CODE_FC"
  "qtcloud-code-deliverables|GET|/qtcloud-code/codebases/{codebase}/deliverables|/codebases/{codebase}/deliverables|$QTCLOUD_CODE_FC"
  "qtcloud-code-deliverables-post|POST|/qtcloud-code/codebases/{codebase}/deliverables|/codebases/{codebase}/deliverables|$QTCLOUD_CODE_FC"
  "qtcloud-code-deliverable|GET|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}|/codebases/{codebase}/deliverables/{deliverable}|$QTCLOUD_CODE_FC"
  "qtcloud-code-deliverable-patch|PATCH|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}|/codebases/{codebase}/deliverables/{deliverable}|$QTCLOUD_CODE_FC"
  "qtcloud-code-deliverable-delete|DELETE|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}|/codebases/{codebase}/deliverables/{deliverable}|$QTCLOUD_CODE_FC"
  "qtcloud-code-deliverable-submit|POST|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}/submit|/codebases/{codebase}/deliverables/{deliverable}/submit|$QTCLOUD_CODE_FC"
  "qtcloud-code-verification|GET|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}/verification|/codebases/{codebase}/deliverables/{deliverable}/verification|$QTCLOUD_CODE_FC"
  "qtcloud-code-verification-put|PUT|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}/verification|/codebases/{codebase}/deliverables/{deliverable}/verification|$QTCLOUD_CODE_FC"
  "qtcloud-code-verification-delete|DELETE|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}/verification|/codebases/{codebase}/deliverables/{deliverable}/verification|$QTCLOUD_CODE_FC"
  "qtcloud-code-files|GET|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}/files|/codebases/{codebase}/deliverables/{deliverable}/files|$QTCLOUD_CODE_FC"
  "qtcloud-code-file|GET|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}/files/{path}|/codebases/{codebase}/deliverables/{deliverable}/files/{path}|$QTCLOUD_CODE_FC"
  "qtcloud-code-file-put|PUT|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}/files/{path}|/codebases/{codebase}/deliverables/{deliverable}/files/{path}|$QTCLOUD_CODE_FC"
  "qtcloud-code-file-delete|DELETE|/qtcloud-code/codebases/{codebase}/deliverables/{deliverable}/files/{path}|/codebases/{codebase}/deliverables/{deliverable}/files/{path}|$QTCLOUD_CODE_FC"
  "qtcloud-code-assistant-messages|POST|/qtcloud-code/assistant/sessions/{sessionId}/messages|/assistant/sessions/{sessionId}/messages|$QTCLOUD_CODE_FC"
  "qtcloud-code-assistant-session-delete|DELETE|/qtcloud-code/assistant/sessions/{sessionId}|/assistant/sessions/{sessionId}|$QTCLOUD_CODE_FC"
  "qtcloud-code-assistant-deliverable-changes|GET|/qtcloud-code/assistant/sessions/{sessionId}/deliverable/changes|/assistant/sessions/{sessionId}/deliverable/changes|$QTCLOUD_CODE_FC"
  "qtcloud-code-assistant-deliverable-apply|POST|/qtcloud-code/assistant/sessions/{sessionId}/deliverable/apply|/assistant/sessions/{sessionId}/deliverable/apply|$QTCLOUD_CODE_FC"
  # qtcloud-meta provider：元云服务骨架与身份回查（本版只有这三条，默认透传 Authorization）
  "qtcloud-meta-healthz|GET|/qtcloud-meta/healthz|/healthz|$QTCLOUD_META_FC"
  "qtcloud-meta-version|GET|/qtcloud-meta/version|/version|$QTCLOUD_META_FC"
  "qtcloud-meta-me|GET|/qtcloud-meta/me|/me|$QTCLOUD_META_FC"
  "qtcloud-meta-categories|GET|/qtcloud-meta/categories|/categories|$QTCLOUD_META_FC"
  "qtcloud-meta-category|GET|/qtcloud-meta/categories/{name}|/categories/{name}|$QTCLOUD_META_FC"
  # qtcloud-meta 数据面 REST（领域隔离：域 + 实体 slug 两级；本体 {domain}/ontology/{slug}.yaml）
  "qtcloud-meta-domains|GET|/qtcloud-meta/domains|/domains|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-ontology-list|GET|/qtcloud-meta/domains/{domain}/ontology|/domains/{domain}/ontology|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-ontology|GET|/qtcloud-meta/domains/{domain}/ontology/{slug}|/domains/{domain}/ontology/{slug}|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-ontology-put|PUT|/qtcloud-meta/domains/{domain}/ontology/{slug}|/domains/{domain}/ontology/{slug}|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-golden-list|GET|/qtcloud-meta/domains/{domain}/golden/{slug}|/domains/{domain}/golden/{slug}|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-golden-index|GET|/qtcloud-meta/domains/{domain}/golden/{slug}/index|/domains/{domain}/golden/{slug}/index|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-golden-get|GET|/qtcloud-meta/domains/{domain}/golden/{slug}/{mdm_id}|/domains/{domain}/golden/{slug}/{mdm_id}|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-golden-create|POST|/qtcloud-meta/domains/{domain}/golden/{slug}|/domains/{domain}/golden/{slug}|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-mapping-get|GET|/qtcloud-meta/domains/{domain}/mapping/{source_sys}/{source_id}|/domains/{domain}/mapping/{source_sys}/{source_id}|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-quarantine-list|GET|/qtcloud-meta/domains/{domain}/quarantine|/domains/{domain}/quarantine|$QTCLOUD_META_FC"
  "qtcloud-meta-domain-quarantine-get|GET|/qtcloud-meta/domains/{domain}/quarantine/{name}|/domains/{domain}/quarantine/{name}|$QTCLOUD_META_FC"
  "qtcloud-pay-healthz|GET|/qtcloud-pay/healthz|/healthz|$PAY_FC"
  "qtcloud-pay-accounts|POST|/qtcloud-pay/accounts|/accounts|$PAY_FC"
  "qtcloud-pay-account-get|GET|/qtcloud-pay/accounts/{id}|/accounts/{id}|$PAY_FC"
  "qtcloud-pay-recharges|POST|/qtcloud-pay/accounts/{account_id}/recharges|/accounts/{account_id}/recharges|$PAY_FC"
  "qtcloud-pay-refunds|POST|/qtcloud-pay/accounts/{account_id}/refunds|/accounts/{account_id}/refunds|$PAY_FC"
  "qtcloud-pay-account-transactions|GET|/qtcloud-pay/accounts/{id}/transactions|/accounts/{id}/transactions|$PAY_FC"
  "qtcloud-pay-account-statement|GET|/qtcloud-pay/accounts/{id}/statement|/accounts/{id}/statement|$PAY_FC"
  "qtcloud-pay-account-by-customer|GET|/qtcloud-pay/customers/{customer_id}/account|/customers/{customer_id}/account|$PAY_FC"
  "qtcloud-pay-customer-account-ensure|POST|/qtcloud-pay/customers/{customer_id}/account|/customers/{customer_id}/account|$PAY_FC"
  "qtcloud-pay-account-coupons|GET|/qtcloud-pay/accounts/{id}/coupons|/accounts/{id}/coupons|$PAY_FC"
  "qtcloud-pay-account-coupons-issue|POST|/qtcloud-pay/accounts/{id}/coupons|/accounts/{id}/coupons|$PAY_FC"
  "qtcloud-pay-account-vouchers|GET|/qtcloud-pay/accounts/{id}/vouchers|/accounts/{id}/vouchers|$PAY_FC"
  "qtcloud-pay-account-vouchers-issue|POST|/qtcloud-pay/accounts/{id}/vouchers|/accounts/{id}/vouchers|$PAY_FC"
  "qtcloud-pay-orders|POST|/qtcloud-pay/orders|/orders|$PAY_FC"
  "qtcloud-pay-order-get|GET|/qtcloud-pay/orders/{id}|/orders/{id}|$PAY_FC"
  "qtcloud-pay-channel-pay|POST|/qtcloud-pay/pay|/pay|$PAY_FC"
  "qtcloud-pay-channel-query|GET|/qtcloud-pay/query/{order_id}|/query/{order_id}|$PAY_FC"
  "qtcloud-pay-channel-refund|POST|/qtcloud-pay/refund|/refund|$PAY_FC"
  "qtcloud-pay-health|GET|/qtcloud-pay/reconcile/consistency|/reconcile/consistency|$PAY_FC"
  "qtcloud-pay-reconcile-bank|POST|/qtcloud-pay/reconcile/bank|/reconcile/bank|$PAY_FC"
  "qtcloud-delib-resolutions|GET|/qtcloud-delib/resolutions|/resolutions|$DELIB_FC"
  "qtcloud-delib-resolutions-post|POST|/qtcloud-delib/resolutions|/resolutions|$DELIB_FC"
  "qtcloud-delib-resolution-delete|DELETE|/qtcloud-delib/resolutions/{name}|/resolutions/{name}|$DELIB_FC"
  # qtcloud-course：课程树 Course → Lesson → Scene，Criterion 为子资源，方案组装挂课程下；学年字典 /levels 同构（60 条路由全挂）
  "qtcloud-course-health|GET|/qtcloud-course/health|/healthz|$COURSE_FC"
  "qtcloud-course-courses|GET|/qtcloud-course/courses|/courses|$COURSE_FC"
  "qtcloud-course-courses-post|POST|/qtcloud-course/courses|/courses|$COURSE_FC"
  "qtcloud-course-course|GET|/qtcloud-course/courses/{id}|/courses/{id}|$COURSE_FC"
  "qtcloud-course-course-put|PUT|/qtcloud-course/courses/{id}|/courses/{id}|$COURSE_FC"
  "qtcloud-course-course-delete|DELETE|/qtcloud-course/courses/{id}|/courses/{id}|$COURSE_FC"
  "qtcloud-course-course-lessons|GET|/qtcloud-course/courses/{courseId}/lessons|/courses/{courseId}/lessons|$COURSE_FC"
  "qtcloud-course-course-lessons-post|POST|/qtcloud-course/courses/{courseId}/lessons|/courses/{courseId}/lessons|$COURSE_FC"
  "qtcloud-course-lessons|GET|/qtcloud-course/lessons|/lessons|$COURSE_FC"
  "qtcloud-course-lessons-post|POST|/qtcloud-course/lessons|/lessons|$COURSE_FC"
  "qtcloud-course-lesson|GET|/qtcloud-course/lessons/{id}|/lessons/{id}|$COURSE_FC"
  "qtcloud-course-lesson-put|PUT|/qtcloud-course/lessons/{id}|/lessons/{id}|$COURSE_FC"
  "qtcloud-course-lesson-delete|DELETE|/qtcloud-course/lessons/{id}|/lessons/{id}|$COURSE_FC"
  "qtcloud-course-lesson-scenes|GET|/qtcloud-course/lessons/{lessonId}/scenes|/lessons/{lessonId}/scenes|$COURSE_FC"
  "qtcloud-course-lesson-scenes-post|POST|/qtcloud-course/lessons/{lessonId}/scenes|/lessons/{lessonId}/scenes|$COURSE_FC"
  "qtcloud-course-scene|GET|/qtcloud-course/scenes/{id}|/scenes/{id}|$COURSE_FC"
  "qtcloud-course-scene-put|PUT|/qtcloud-course/scenes/{id}|/scenes/{id}|$COURSE_FC"
  "qtcloud-course-scene-delete|DELETE|/qtcloud-course/scenes/{id}|/scenes/{id}|$COURSE_FC"
  "qtcloud-course-criteria|GET|/qtcloud-course/criteria|/criteria|$COURSE_FC"
  "qtcloud-course-criterion|GET|/qtcloud-course/criteria/{id}|/criteria/{id}|$COURSE_FC"
  "qtcloud-course-criterion-put|PUT|/qtcloud-course/criteria/{id}|/criteria/{id}|$COURSE_FC"
  "qtcloud-course-criterion-delete|DELETE|/qtcloud-course/criteria/{id}|/criteria/{id}|$COURSE_FC"
  "qtcloud-course-lesson-criteria|GET|/qtcloud-course/lessons/{lessonId}/criteria|/lessons/{lessonId}/criteria|$COURSE_FC"
  "qtcloud-course-lesson-criteria-post|POST|/qtcloud-course/lessons/{lessonId}/criteria|/lessons/{lessonId}/criteria|$COURSE_FC"
  "qtcloud-course-scene-criteria|GET|/qtcloud-course/scenes/{sceneId}/criteria|/scenes/{sceneId}/criteria|$COURSE_FC"
  "qtcloud-course-scene-criteria-post|POST|/qtcloud-course/scenes/{sceneId}/criteria|/scenes/{sceneId}/criteria|$COURSE_FC"
  "qtcloud-course-rubrics|GET|/qtcloud-course/rubrics|/rubrics|$COURSE_FC"
  "qtcloud-course-rubric|GET|/qtcloud-course/rubrics/{id}|/rubrics/{id}|$COURSE_FC"
  "qtcloud-course-rubric-put|PUT|/qtcloud-course/rubrics/{id}|/rubrics/{id}|$COURSE_FC"
  "qtcloud-course-rubric-delete|DELETE|/qtcloud-course/rubrics/{id}|/rubrics/{id}|$COURSE_FC"
  "qtcloud-course-lesson-rubrics|GET|/qtcloud-course/lessons/{lessonId}/rubrics|/lessons/{lessonId}/rubrics|$COURSE_FC"
  "qtcloud-course-lesson-rubrics-post|POST|/qtcloud-course/lessons/{lessonId}/rubrics|/lessons/{lessonId}/rubrics|$COURSE_FC"
  "qtcloud-course-section-rubrics|GET|/qtcloud-course/sections/{sectionId}/rubrics|/sections/{sectionId}/rubrics|$COURSE_FC"
  "qtcloud-course-section-rubrics-post|POST|/qtcloud-course/sections/{sectionId}/rubrics|/sections/{sectionId}/rubrics|$COURSE_FC"
  "qtcloud-course-course-blueprint|GET|/qtcloud-course/courses/{courseId}/blueprint|/courses/{courseId}/blueprint|$COURSE_FC"
  "qtcloud-course-course-blueprint-put|PUT|/qtcloud-course/courses/{courseId}/blueprint|/courses/{courseId}/blueprint|$COURSE_FC"
  "qtcloud-course-course-outline|GET|/qtcloud-course/courses/{courseId}/outline|/courses/{courseId}/outline|$COURSE_FC"
  "qtcloud-course-course-outline-put|PUT|/qtcloud-course/courses/{courseId}/outline|/courses/{courseId}/outline|$COURSE_FC"
  "qtcloud-course-lesson-sections|GET|/qtcloud-course/lessons/{lessonId}/sections|/lessons/{lessonId}/sections|$COURSE_FC"
  "qtcloud-course-lesson-sections-post|POST|/qtcloud-course/lessons/{lessonId}/sections|/lessons/{lessonId}/sections|$COURSE_FC"
  "qtcloud-course-section|GET|/qtcloud-course/sections/{id}|/sections/{id}|$COURSE_FC"
  "qtcloud-course-section-put|PUT|/qtcloud-course/sections/{id}|/sections/{id}|$COURSE_FC"
  "qtcloud-course-section-delete|DELETE|/qtcloud-course/sections/{id}|/sections/{id}|$COURSE_FC"
  "qtcloud-course-course-examples|GET|/qtcloud-course/courses/{courseId}/examples|/courses/{courseId}/examples|$COURSE_FC"
  "qtcloud-course-course-example|GET|/qtcloud-course/courses/{courseId}/examples/{version}|/courses/{courseId}/examples/{version}|$COURSE_FC"
  "qtcloud-course-course-example-put|PUT|/qtcloud-course/courses/{courseId}/examples/{version}|/courses/{courseId}/examples/{version}|$COURSE_FC"
  "qtcloud-course-course-cases|GET|/qtcloud-course/courses/{courseId}/cases|/courses/{courseId}/cases|$COURSE_FC"
  "qtcloud-course-course-case|GET|/qtcloud-course/courses/{courseId}/cases/{version}|/courses/{courseId}/cases/{version}|$COURSE_FC"
  "qtcloud-course-course-case-put|PUT|/qtcloud-course/courses/{courseId}/cases/{version}|/courses/{courseId}/cases/{version}|$COURSE_FC"
  "qtcloud-course-course-prompt|GET|/qtcloud-course/courses/{courseId}/prompt/{example}/{lessonId}|/courses/{courseId}/prompt/{example}/{lessonId}|$COURSE_FC"
  "qtcloud-course-course-lesson-plans-preview|GET|/qtcloud-course/courses/{courseId}/lesson-plans/preview/{case}/{lessonId}|/courses/{courseId}/lesson-plans/preview/{case}/{lessonId}|$COURSE_FC"
  "qtcloud-course-course-plans|GET|/qtcloud-course/courses/{courseId}/plans|/courses/{courseId}/plans|$COURSE_FC"
  "qtcloud-course-course-plans-post|POST|/qtcloud-course/courses/{courseId}/plans|/courses/{courseId}/plans|$COURSE_FC"
  "qtcloud-course-course-lesson-plans|GET|/qtcloud-course/courses/{courseId}/lesson-plans|/courses/{courseId}/lesson-plans|$COURSE_FC"
  "qtcloud-course-course-lesson-plans-post|POST|/qtcloud-course/courses/{courseId}/lesson-plans|/courses/{courseId}/lesson-plans|$COURSE_FC"
  "qtcloud-course-levels|GET|/qtcloud-course/levels|/levels|$COURSE_FC"
  "qtcloud-course-levels-post|POST|/qtcloud-course/levels|/levels|$COURSE_FC"
  "qtcloud-course-level|GET|/qtcloud-course/levels/{id}|/levels/{id}|$COURSE_FC"
  "qtcloud-course-level-put|PUT|/qtcloud-course/levels/{id}|/levels/{id}|$COURSE_FC"
  "qtcloud-course-level-delete|DELETE|/qtcloud-course/levels/{id}|/levels/{id}|$COURSE_FC"
  "qtcloud-finance-budgets|GET|/qtcloud-finance/budgets|/budgets|$FINANCE_FC"
  "qtcloud-finance-budgets-post|POST|/qtcloud-finance/budgets|/budgets|$FINANCE_FC"
  "qtcloud-finance-budget|GET|/qtcloud-finance/budgets/{id}|/budgets/{id}|$FINANCE_FC"
  "qtcloud-delib-topics|GET|/qtcloud-delib/topics|/topics|$DELIB_FC"
  "qtcloud-delib-topics-post|POST|/qtcloud-delib/topics|/topics|$DELIB_FC"
  "qtcloud-delib-topic|GET|/qtcloud-delib/topics/{id}|/topics/{id}|$DELIB_FC"
  "qtcloud-delib-topic-second|POST|/qtcloud-delib/topics/{id}/second|/topics/{id}/second|$DELIB_FC"
  "qtcloud-delib-topic-debate|POST|/qtcloud-delib/topics/{id}/debate|/topics/{id}/debate|$DELIB_FC"
  "qtcloud-delib-topic-vote|POST|/qtcloud-delib/topics/{id}/vote|/topics/{id}/vote|$DELIB_FC"
  "qtcloud-delib-topic-close|POST|/qtcloud-delib/topics/{id}/close|/topics/{id}/close|$DELIB_FC"
  # qtcloud-learn：班级、报名与学生作品。读公开；写由 provider 校身份云，网关只透传 Authorization 与 class_id
  "qtcloud-learn-healthz|GET|/qtcloud-learn/healthz|/healthz|$LEARN_FC"
  "qtcloud-learn-classes|GET|/qtcloud-learn/classes|/classes|$LEARN_FC"
  "qtcloud-learn-classes-post|POST|/qtcloud-learn/classes|/classes|$LEARN_FC"
  "qtcloud-learn-class|GET|/qtcloud-learn/classes/{id}|/classes/{id}|$LEARN_FC"
  "qtcloud-learn-class-put|PUT|/qtcloud-learn/classes/{id}|/classes/{id}|$LEARN_FC"
  "qtcloud-learn-class-delete|DELETE|/qtcloud-learn/classes/{id}|/classes/{id}|$LEARN_FC"
  "qtcloud-learn-learners-list|GET|/qtcloud-learn/learners|/learners|$LEARN_FC"
  "qtcloud-learn-learners-post|POST|/qtcloud-learn/learners|/learners|$LEARN_FC"
  "qtcloud-learn-learner-get|GET|/qtcloud-learn/learners/{id}|/learners/{id}|$LEARN_FC"
  "qtcloud-learn-portfolio-get|GET|/qtcloud-learn/learners/{learnerSlug}/portfolios/{workSlug}|/learners/{learnerSlug}/portfolios/{workSlug}|$LEARN_FC"
  "qtcloud-learn-learner-put|PUT|/qtcloud-learn/learners/{id}|/learners/{id}|$LEARN_FC"
  "qtcloud-learn-learner-delete|DELETE|/qtcloud-learn/learners/{id}|/learners/{id}|$LEARN_FC"
  "qtcloud-learn-enrollments|GET|/qtcloud-learn/enrollments|/enrollments|$LEARN_FC"
  "qtcloud-learn-admin-enrollments|POST|/qtcloud-learn/admin/enrollments|/admin/enrollments|$LEARN_FC"
  # v0.2.0-beta.4 本人报名（登录即报名入班）。
  "qtcloud-learn-class-enrollments-post|POST|/qtcloud-learn/classes/{id}/enrollments|/classes/{id}/enrollments|$LEARN_FC"
  "qtcloud-learn-artifacts|GET|/qtcloud-learn/artifacts|/artifacts|$LEARN_FC"
  "qtcloud-learn-artifacts-post|POST|/qtcloud-learn/artifacts|/artifacts|$LEARN_FC"
  "qtcloud-learn-artifact-get|GET|/qtcloud-learn/artifacts/{id}|/artifacts/{id}|$LEARN_FC"
  "qtcloud-learn-artifact-put|PUT|/qtcloud-learn/artifacts/{id}|/artifacts/{id}|$LEARN_FC"
  "qtcloud-learn-artifact-delete|DELETE|/qtcloud-learn/artifacts/{id}|/artifacts/{id}|$LEARN_FC"
  # qtcloud-learn 班级管理员授权与作业循环（v0.2.0-alpha.1）：授权 / 补录 / assignment / submission / me。
  "qtcloud-learn-class-shared|GET|/qtcloud-learn/classes/{id}/shared|/classes/{id}/shared|$LEARN_FC"
  "qtcloud-learn-class-admins|GET|/qtcloud-learn/classes/{id}/admins|/classes/{id}/admins|$LEARN_FC"
  "qtcloud-learn-class-admins-post|POST|/qtcloud-learn/classes/{id}/admins|/classes/{id}/admins|$LEARN_FC"
  "qtcloud-learn-admin-revoke|POST|/qtcloud-learn/admins/{id}/revoke|/admins/{id}/revoke|$LEARN_FC"
  "qtcloud-learn-me-admin-classes|GET|/qtcloud-learn/me/admin-classes|/me/admin-classes|$LEARN_FC"
  # FC 平台拦截 PATCH，写操作统一登记 POST 动作别名；路径参数由网关按 {var} 映射，Authorization 透传。
  "qtcloud-learn-assignments-list|GET|/qtcloud-learn/classes/{id}/assignments|/classes/{id}/assignments|$LEARN_FC"
  "qtcloud-learn-assignments-post|POST|/qtcloud-learn/classes/{id}/assignments|/classes/{id}/assignments|$LEARN_FC"
  "qtcloud-learn-assignment-get|GET|/qtcloud-learn/assignments/{id}|/assignments/{id}|$LEARN_FC"
  "qtcloud-learn-assignment-reconcile|GET|/qtcloud-learn/assignments/{id}/reconcile|/assignments/{id}/reconcile|$LEARN_FC"
  "qtcloud-learn-exceptions-list|GET|/qtcloud-learn/assignments/{id}/exceptions|/assignments/{id}/exceptions|$LEARN_FC"
  "qtcloud-learn-exception-handle|POST|/qtcloud-learn/assignments/{id}/exceptions/{learnerId}/handle|/assignments/{id}/exceptions/{learnerId}/handle|$LEARN_FC"
  "qtcloud-learn-submissions-list|GET|/qtcloud-learn/assignments/{id}/submissions|/assignments/{id}/submissions|$LEARN_FC"
  "qtcloud-learn-submissions-post|POST|/qtcloud-learn/assignments/{id}/submissions|/assignments/{id}/submissions|$LEARN_FC"
  "qtcloud-learn-admin-submissions-post|POST|/qtcloud-learn/admin/assignments/{id}/submissions|/admin/assignments/{id}/submissions|$LEARN_FC"
  "qtcloud-learn-me-submissions|GET|/qtcloud-learn/me/submissions|/me/submissions|$LEARN_FC"
  # qtcloud-learn 考试与资格（v0.2.0-beta.5）：读写由 provider 校身份云，网关只透传 Authorization
  "qtcloud-learn-exams-get|GET|/qtcloud-learn/exams|/exams|$LEARN_FC"
  "qtcloud-learn-exams-post|POST|/qtcloud-learn/exams|/exams|$LEARN_FC"
  "qtcloud-learn-exam-get|GET|/qtcloud-learn/exams/{id}|/exams/{id}|$LEARN_FC"
  "qtcloud-learn-exam-put|PUT|/qtcloud-learn/exams/{id}|/exams/{id}|$LEARN_FC"
  "qtcloud-learn-exam-patch|PATCH|/qtcloud-learn/exams/{id}|/exams/{id}|$LEARN_FC"
  "qtcloud-learn-exam-submissions-get|GET|/qtcloud-learn/exams/{id}/submissions|/exams/{id}/submissions|$LEARN_FC"
  "qtcloud-learn-exam-submissions-post|POST|/qtcloud-learn/exams/{id}/submissions|/exams/{id}/submissions|$LEARN_FC"
  "qtcloud-learn-exam-grades-get|GET|/qtcloud-learn/exams/{id}/grades|/exams/{id}/grades|$LEARN_FC"
  "qtcloud-learn-exam-grades-post|POST|/qtcloud-learn/exams/{id}/grades|/exams/{id}/grades|$LEARN_FC"
  "qtcloud-learn-learner-entitlements|GET|/qtcloud-learn/learners/{learnerSlug}/entitlements|/learners/{learnerSlug}/entitlements|$LEARN_FC"
  "qtcloud-learn-learner-entitlements-history|GET|/qtcloud-learn/learners/{learnerSlug}/entitlements/history|/learners/{learnerSlug}/entitlements/history|$LEARN_FC"
  "qtcloud-learn-entitlements|GET|/qtcloud-learn/entitlements|/entitlements|$LEARN_FC"
  "qtcloud-learn-entitlement-revoke|POST|/qtcloud-learn/entitlements/{id}/revoke|/entitlements/{id}/revoke|$LEARN_FC"
  # qtcloud-learn 班级进度与结业：读写由 provider 校身份云，网关只透传 Authorization
  "qtcloud-learn-class-progress|GET|/qtcloud-learn/classes/{id}/progress|/classes/{id}/progress|$LEARN_FC"
  "qtcloud-learn-class-graduations-get|GET|/qtcloud-learn/classes/{id}/graduations|/classes/{id}/graduations|$LEARN_FC"
  "qtcloud-learn-class-graduations-post|POST|/qtcloud-learn/classes/{id}/graduations|/classes/{id}/graduations|$LEARN_FC"
  # qtclass：内容与身份（仓内自持内容 + /me 转发 qtcloud-auth；provider v0.7.0 起内容拆五个只读接口）
  "qtclass-healthz|GET|/qtclass/healthz|/healthz|$QTCLASS_FC"
  "qtclass-courses|GET|/qtclass/courses|/courses|$QTCLASS_FC"
  "qtclass-classes|GET|/qtclass/classes|/classes|$QTCLASS_FC"
  "qtclass-levels|GET|/qtclass/levels|/levels|$QTCLASS_FC"
  "qtclass-examples|GET|/qtclass/examples|/examples|$QTCLASS_FC"
  "qtclass-lessons|GET|/qtclass/lessons|/lessons|$QTCLASS_FC"
  # qtclass 学员作品（provider v0.6.1）：列表与两级档案公开只读，内容由档案里的绝对地址直取
  "qtclass-portfolios|GET|/qtclass/portfolios|/portfolios|$QTCLASS_FC"
  "qtclass-portfolio-get|GET|/qtclass/learners/{learnerSlug}/portfolios/{workSlug}|/learners/{learnerSlug}/portfolios/{workSlug}|$QTCLASS_FC"
  "qtclass-me|GET|/qtclass/me|/me|$QTCLASS_FC"
  # 报名：POST 写一条记录、GET 取自己的名单。身份仍由 provider 转 qtcloud-auth 核对，
  # 网关只做转发；报名记录现阶段落函数本地盘（/tmp），容器回收会丢，见 qtclass provider ROADMAP。
  "qtclass-enroll|POST|/qtclass/enroll|/enroll|$QTCLASS_FC"
  "qtclass-enrollments|GET|/qtclass/enrollments|/enrollments|$QTCLASS_FC"
  # 后台报名视图：管理员角色由 provider 拿身份云 userinfo 的 role 判定，网关只转发
  "qtclass-admin-enrollments|GET|/qtclass/admin/enrollments|/admin/enrollments|$QTCLASS_FC"
  # 支付代理：钱包、订单、支付与运营发券（身份与管理员角色由 provider 校验，网关只转发 Authorization）
  "qtclass-wallet|GET|/qtclass/wallet|/wallet|$QTCLASS_FC"
  "qtclass-wallet-transactions|GET|/qtclass/wallet/transactions|/wallet/transactions|$QTCLASS_FC"
  "qtclass-wallet-coupons|GET|/qtclass/wallet/coupons|/wallet/coupons|$QTCLASS_FC"
  "qtclass-wallet-vouchers|GET|/qtclass/wallet/vouchers|/wallet/vouchers|$QTCLASS_FC"
  "qtclass-orders|POST|/qtclass/orders|/orders|$QTCLASS_FC"
  "qtclass-order-get|GET|/qtclass/orders/{id}|/orders/{id}|$QTCLASS_FC"
  "qtclass-pay|POST|/qtclass/pay|/pay|$QTCLASS_FC"
  "qtclass-pay-query|GET|/qtclass/pay/query/{id}|/pay/query/{id}|$QTCLASS_FC"
  "qtclass-admin-wallet-coupons|POST|/qtclass/admin/wallet/coupons|/admin/wallet/coupons|$QTCLASS_FC"
  "qtclass-admin-wallet-vouchers|POST|/qtclass/admin/wallet/vouchers|/admin/wallet/vouchers|$QTCLASS_FC"
  # qtdata：健康检查、内容下发与配方维护。写入由 provider 做身份云鉴权，网关只透传 Authorization；
  # 领域 CRUD（/datasets、/projects、/tasks）仍不挂网关。健康检查后端随 provider 统一为 /healthz。
  "qtdata-healthz|GET|/qtdata/healthz|/healthz|$QTDATA_FC"
  "qtdata-content|GET|/qtdata/content|/content|$QTDATA_FC"
  "qtdata-content-recipes|GET|/qtdata/content/recipes|/content/recipes|$QTDATA_FC"
  "qtdata-content-recipes-put|PUT|/qtdata/content/recipes|/content/recipes|$QTDATA_FC"
  # qtrecurit：招聘数据面（申请提交、候选人档案与岗位）。申请提交公开，内部读写由 provider 经
  # qtcloud-auth 核对 role=admin，网关只透传 Authorization。
  "qtrecurit-healthz|GET|/qtrecurit/healthz|/healthz|$QTRECURIT_FC"
  "qtrecurit-policies|GET|/qtrecurit/policies|/policies|$QTRECURIT_FC"
  "qtrecurit-policy|GET|/qtrecurit/policies/{id}|/policies/{id}|$QTRECURIT_FC"
  "qtrecurit-criteria|GET|/qtrecurit/criteria|/criteria|$QTRECURIT_FC"
  "qtrecurit-criterion|GET|/qtrecurit/criteria/{id}|/criteria/{id}|$QTRECURIT_FC"
  "qtrecurit-positions|GET|/qtrecurit/positions|/positions|$QTRECURIT_FC"
  "qtrecurit-position|GET|/qtrecurit/positions/{id}|/positions/{id}|$QTRECURIT_FC"
  "qtrecurit-applications-post|POST|/qtrecurit/applications|/applications|$QTRECURIT_FC"
  "qtrecurit-applications|GET|/qtrecurit/applications|/applications|$QTRECURIT_FC"
  "qtrecurit-application|GET|/qtrecurit/applications/{id}|/applications/{id}|$QTRECURIT_FC"
  "qtrecurit-application-put|PUT|/qtrecurit/applications/{id}|/applications/{id}|$QTRECURIT_FC"
  # qtstore：门店中心（门店只读、订单写入、经营汇总）。公开接口，不带认证；
  # 订单与汇总按 storeId 筛，query 参数在下方的参数分支里声明（不声明会被网关丢掉）。
  "qtstore-healthz|GET|/qtstore/healthz|/healthz|$QTSTORE_FC"
  "qtstore-version|GET|/qtstore/version|/version|$QTSTORE_FC"
  "qtstore-stores|GET|/qtstore/stores|/stores|$QTSTORE_FC"
  "qtstore-store|GET|/qtstore/stores/{id}|/stores/{id}|$QTSTORE_FC"
  "qtstore-orders-post|POST|/qtstore/orders|/orders|$QTSTORE_FC"
  "qtstore-orders|GET|/qtstore/orders|/orders|$QTSTORE_FC"
  "qtstore-orders-summary|GET|/qtstore/orders/summary|/orders/summary|$QTSTORE_FC"
  "qtrecurit-application-delete|DELETE|/qtrecurit/applications/{id}|/applications/{id}|$QTRECURIT_FC"
  "qtrecurit-candidates|GET|/qtrecurit/candidates|/candidates|$QTRECURIT_FC"
  "qtrecurit-candidates-post|POST|/qtrecurit/candidates|/candidates|$QTRECURIT_FC"
  "qtrecurit-candidate|GET|/qtrecurit/candidates/{id}|/candidates/{id}|$QTRECURIT_FC"
  "qtrecurit-candidate-put|PUT|/qtrecurit/candidates/{id}|/candidates/{id}|$QTRECURIT_FC"
  "qtrecurit-candidate-delete|DELETE|/qtrecurit/candidates/{id}|/candidates/{id}|$QTRECURIT_FC"
  "qtcloud-human-healthz|GET|/qtcloud-human/healthz|/healthz|$HUMAN_FC"
  "qtcloud-human-timesheets|GET|/qtcloud-human/timesheets|/timesheets|$HUMAN_FC"
  "qtcloud-human-timesheets-post|POST|/qtcloud-human/timesheets|/timesheets|$HUMAN_FC"
  "qtcloud-human-provider-status|GET|/qtcloud-human/api/v1/recruitment/provider/status|/api/v1/recruitment/provider/status|$HUMAN_FC"
  "qtcloud-human-candidates|GET|/qtcloud-human/api/v1/recruitment/candidates|/api/v1/recruitment/candidates|$HUMAN_FC"
  "qtcloud-human-inbox-sync|POST|/qtcloud-human/api/v1/recruitment/inbox/sync|/api/v1/recruitment/inbox/sync|$HUMAN_FC"
  "qtcloud-human-reports|POST|/qtcloud-human/api/v1/recruitment/reports|/api/v1/recruitment/reports|$HUMAN_FC"
  "qtcloud-human-candidate-status|PATCH|/qtcloud-human/api/v1/recruitment/candidates/{candidate_id}|/api/v1/recruitment/candidates/{candidate_id}|$HUMAN_FC"
  "qtcloud-human-candidate-actions|POST|/qtcloud-human/api/v1/recruitment/candidates/{candidate_id}/actions|/api/v1/recruitment/candidates/{candidate_id}/actions|$HUMAN_FC"
  "qtcloud-human-resume-view-create|POST|/qtcloud-human/api/v1/recruitment/candidates/{candidate_id}/resume/{attachment_index}/view|/api/v1/recruitment/candidates/{candidate_id}/resume/{attachment_index}/view|$HUMAN_FC"
  "qtcloud-human-resume-view|GET|/qtcloud-human/api/v1/recruitment/resume-view/{token}|/api/v1/recruitment/resume-view/{token}|$HUMAN_FC"
  # qtcloud-execute：任务清单 API（公开读，网关转发到 FC；应用层无 CORS）
  "qtcloud-execute-health|GET|/qtcloud-execute/health|/health|$EXECUTE_FC"
  "qtcloud-execute-lists|GET|/qtcloud-execute/api/lists|/api/lists|$EXECUTE_FC"
  "qtcloud-execute-list-tasks|GET|/qtcloud-execute/api/lists/{id}/tasks|/api/lists/{id}/tasks|$EXECUTE_FC"
  "qtcloud-execute-task-update|PUT|/qtcloud-execute/api/lists/{id}/tasks/{taskId}|/api/lists/{id}/tasks/{taskId}|$EXECUTE_FC"
  "qtcloud-execute-task-delete|DELETE|/qtcloud-execute/api/lists/{id}/tasks/{taskId}|/api/lists/{id}/tasks/{taskId}|$EXECUTE_FC"
  # qtfounder provider：账号回查身份云 + 家庭记忆（读公开，写靠应用层鉴权）
  "qtfounder-healthz|GET|/qtfounder/healthz|/healthz|$QTFUNDER_FC"
  "qtfounder-version|GET|/qtfounder/version|/version|$QTFUNDER_FC"
  "qtfounder-me|GET|/qtfounder/me|/me|$QTFUNDER_FC"
  "qtfounder-families|GET|/qtfounder/family/families|/family/families|$QTFUNDER_FC"
  "qtfounder-families-create|POST|/qtfounder/family/families|/family/families|$QTFUNDER_FC"
  "qtfounder-family|GET|/qtfounder/family/families/{id}|/family/families/{id}|$QTFUNDER_FC"
  "qtfounder-family-put|PUT|/qtfounder/family/families/{id}|/family/families/{id}|$QTFUNDER_FC"
  "qtfounder-family-delete|DELETE|/qtfounder/family/families/{id}|/family/families/{id}|$QTFUNDER_FC"
  "qtfounder-family-events|GET|/qtfounder/family/families/{id}/events|/family/families/{id}/events|$QTFUNDER_FC"
  "qtfounder-family-events-create|POST|/qtfounder/family/families/{id}/events|/family/families/{id}/events|$QTFUNDER_FC"
  # qtcloud-drama：制作单与视频（影视制作工作台 provider，Go / FC custom runtime）
  "qtcloud-drama-health|GET|/qtcloud-drama/health|/health|$DRAMA_FC"
  # qtcloud-create：租户 → 类别 → 创意（内容服务 provider，Go / FC custom container）
  "qtcloud-create-healthz|GET|/qtcloud-create/healthz|/healthz|$CREATE_FC"
  "qtcloud-create-tenants|GET|/qtcloud-create/tenants|/tenants|$CREATE_FC"
  "qtcloud-create-tenants-post|POST|/qtcloud-create/tenants|/tenants|$CREATE_FC"
  "qtcloud-create-tenant|GET|/qtcloud-create/tenants/{name}|/tenants/{name}|$CREATE_FC"
  "qtcloud-create-tenant-put|PUT|/qtcloud-create/tenants/{name}|/tenants/{name}|$CREATE_FC"
  "qtcloud-create-tenant-delete|DELETE|/qtcloud-create/tenants/{name}|/tenants/{name}|$CREATE_FC"
  "qtcloud-create-categories|GET|/qtcloud-create/categories|/categories|$CREATE_FC"
  "qtcloud-create-categories-post|POST|/qtcloud-create/categories|/categories|$CREATE_FC"
  "qtcloud-create-category|GET|/qtcloud-create/categories/{name}|/categories/{name}|$CREATE_FC"
  "qtcloud-create-category-put|PUT|/qtcloud-create/categories/{name}|/categories/{name}|$CREATE_FC"
  "qtcloud-create-category-delete|DELETE|/qtcloud-create/categories/{name}|/categories/{name}|$CREATE_FC"
  "qtcloud-create-creatives|GET|/qtcloud-create/creatives|/creatives|$CREATE_FC"
  "qtcloud-create-creatives-post|POST|/qtcloud-create/creatives|/creatives|$CREATE_FC"
  "qtcloud-create-creative|GET|/qtcloud-create/creatives/{name}|/creatives/{name}|$CREATE_FC"
  "qtcloud-create-creative-put|PUT|/qtcloud-create/creatives/{name}|/creatives/{name}|$CREATE_FC"
  "qtcloud-create-creative-delete|DELETE|/qtcloud-create/creatives/{name}|/creatives/{name}|$CREATE_FC"
  "qtcloud-drama-productions|GET|/qtcloud-drama/productions|/productions|$DRAMA_FC"
  "qtcloud-drama-production|GET|/qtcloud-drama/productions/{id}|/productions/{id}|$DRAMA_FC"
  "qtcloud-drama-production-put|PUT|/qtcloud-drama/productions/{id}|/productions/{id}|$DRAMA_FC"
  "qtcloud-drama-production-delete|DELETE|/qtcloud-drama/productions/{id}|/productions/{id}|$DRAMA_FC"
  "qtcloud-drama-videos|GET|/qtcloud-drama/videos|/videos|$DRAMA_FC"
  "qtcloud-drama-video|GET|/qtcloud-drama/videos/{name}|/videos/{name}|$DRAMA_FC"
  "qtcloud-drama-video-put|PUT|/qtcloud-drama/videos/{name}|/videos/{name}|$DRAMA_FC"
  "qtcloud-drama-video-delete|DELETE|/qtcloud-drama/videos/{name}|/videos/{name}|$DRAMA_FC"
  # qtcloud-connect：沟通云数据面（消息发送与读取、共识、共识关系、共识图、备忘；消息与写要 Authorization，其余读公开）
  "qtcloud-connect-healthz|GET|/qtcloud-connect/healthz|/healthz|$CONNECT_FC"
  "qtcloud-connect-messages|GET|/qtcloud-connect/messages|/messages|$CONNECT_FC"
  "qtcloud-connect-messages-post|POST|/qtcloud-connect/messages|/messages|$CONNECT_FC"
  "qtcloud-connect-message|GET|/qtcloud-connect/messages/{id}|/messages/{id}|$CONNECT_FC"
  "qtcloud-connect-consensuses|GET|/qtcloud-connect/consensuses|/consensuses|$CONNECT_FC"
  "qtcloud-connect-consensuses-post|POST|/qtcloud-connect/consensuses|/consensuses|$CONNECT_FC"
  "qtcloud-connect-consensus|GET|/qtcloud-connect/consensuses/{id}|/consensuses/{id}|$CONNECT_FC"
  "qtcloud-connect-consensus-put|PUT|/qtcloud-connect/consensuses/{id}|/consensuses/{id}|$CONNECT_FC"
  "qtcloud-connect-consensus-confirm|POST|/qtcloud-connect/consensuses/confirm|/consensuses/confirm|$CONNECT_FC"
  "qtcloud-connect-consensus-deprecate|POST|/qtcloud-connect/consensuses/deprecate|/consensuses/deprecate|$CONNECT_FC"
  "qtcloud-connect-consensus-relations|GET|/qtcloud-connect/consensuses/{id}/relations|/consensuses/{id}/relations|$CONNECT_FC"
  "qtcloud-connect-relation-post|POST|/qtcloud-connect/consensus-relations|/consensus-relations|$CONNECT_FC"
  "qtcloud-connect-relation|GET|/qtcloud-connect/consensus-relations/{id}|/consensus-relations/{id}|$CONNECT_FC"
  "qtcloud-connect-relation-delete|DELETE|/qtcloud-connect/consensus-relations/{id}|/consensus-relations/{id}|$CONNECT_FC"
  "qtcloud-connect-graphs|GET|/qtcloud-connect/consensus-graphs|/consensus-graphs|$CONNECT_FC"
  "qtcloud-connect-graphs-post|POST|/qtcloud-connect/consensus-graphs|/consensus-graphs|$CONNECT_FC"
  "qtcloud-connect-graph|GET|/qtcloud-connect/consensus-graphs/{id}|/consensus-graphs/{id}|$CONNECT_FC"
  "qtcloud-connect-graph-put|PUT|/qtcloud-connect/consensus-graphs/{id}|/consensus-graphs/{id}|$CONNECT_FC"
  "qtcloud-connect-graph-node-post|POST|/qtcloud-connect/consensus-graphs/{id}/nodes|/consensus-graphs/{id}/nodes|$CONNECT_FC"
  "qtcloud-connect-graph-node-delete|DELETE|/qtcloud-connect/consensus-graphs/{id}/nodes/{consensus_id}|/consensus-graphs/{id}/nodes/{consensus_id}|$CONNECT_FC"
  "qtcloud-connect-graph-node-position|PUT|/qtcloud-connect/consensus-graphs/{id}/nodes/{consensus_id}/position|/consensus-graphs/{id}/nodes/{consensus_id}/position|$CONNECT_FC"
  "qtcloud-connect-graph-relations-post|POST|/qtcloud-connect/consensus-graphs/{id}/relations|/consensus-graphs/{id}/relations|$CONNECT_FC"
  "qtcloud-connect-graph-edge-post|POST|/qtcloud-connect/consensus-graphs/{id}/edges|/consensus-graphs/{id}/edges|$CONNECT_FC"
  "qtcloud-connect-graph-edge-delete|DELETE|/qtcloud-connect/consensus-graphs/{id}/edges/{relation_id}|/consensus-graphs/{id}/edges/{relation_id}|$CONNECT_FC"
  "qtcloud-connect-memos|GET|/qtcloud-connect/memos|/memos|$CONNECT_FC"
  "qtcloud-connect-memos-post|POST|/qtcloud-connect/memos|/memos|$CONNECT_FC"
  "qtcloud-connect-memo|GET|/qtcloud-connect/memos/{id}|/memos/{id}|$CONNECT_FC"
  "qtcloud-connect-memo-put|PUT|/qtcloud-connect/memos/{id}|/memos/{id}|$CONNECT_FC"
  "qtcloud-connect-memo-messages|POST|/qtcloud-connect/memos/{id}/messages|/memos/{id}/messages|$CONNECT_FC"
  "qtcloud-connect-memo-settle|POST|/qtcloud-connect/memos/{id}/settle|/memos/{id}/settle|$CONNECT_FC"
  "qtcloud-connect-memo-archive|POST|/qtcloud-connect/memos/{id}/archive|/memos/{id}/archive|$CONNECT_FC"
  "qtcloud-connect-memo-lineage|GET|/qtcloud-connect/memos/{id}/lineage|/memos/{id}/lineage|$CONNECT_FC"
  # qtcloud-support provider：客户支持云服务骨架与身份回查（本版只有这三条，默认透传 Authorization）
  "qtcloud-support-healthz|GET|/qtcloud-support/healthz|/healthz|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-version|GET|/qtcloud-support/version|/version|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-me|GET|/qtcloud-support/me|/me|$QTCLOUD_SUPPORT_FC"
  # qtcloud-support 板块一 工单（读写都要 Authorization；日志只增不改，无 PUT/DELETE 路由）
  "qtcloud-support-tickets-post|POST|/qtcloud-support/tickets|/tickets|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-tickets|GET|/qtcloud-support/tickets|/tickets|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-ticket|GET|/qtcloud-support/tickets/{no}|/tickets/{no}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-ticket-logs-post|POST|/qtcloud-support/tickets/{no}/logs|/tickets/{no}/logs|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-ticket-close-post|POST|/qtcloud-support/tickets/{no}/close|/tickets/{no}/close|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-ticket-confirm-post|POST|/qtcloud-support/tickets/{no}/confirm|/tickets/{no}/confirm|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-ticket-decline-post|POST|/qtcloud-support/tickets/{no}/decline|/tickets/{no}/decline|$QTCLOUD_SUPPORT_FC"
  # qtcloud-support 板块二 FAQ（读公开只出在位已上架；写要 Authorization）
  "qtcloud-support-faqs|GET|/qtcloud-support/faqs|/faqs|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-faqs-post|POST|/qtcloud-support/faqs|/faqs|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-faq|GET|/qtcloud-support/faqs/{slug}|/faqs/{slug}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-faq-put|PUT|/qtcloud-support/faqs/{slug}|/faqs/{slug}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-faq-promote-post|POST|/qtcloud-support/faqs/{slug}/promote|/faqs/{slug}/promote|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-faq-publish-post|POST|/qtcloud-support/faqs/{slug}/publish|/faqs/{slug}/publish|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-faq-unpublish-post|POST|/qtcloud-support/faqs/{slug}/unpublish|/faqs/{slug}/unpublish|$QTCLOUD_SUPPORT_FC"
  # qtcloud-support 板块三 服务蓝图（读公开派生；维护接口要 Authorization）
  "qtcloud-support-blueprint|GET|/qtcloud-support/blueprint|/blueprint|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-missing|GET|/qtcloud-support/blueprint/missing|/blueprint/missing|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-stage|GET|/qtcloud-support/blueprint/stages/{stage}|/blueprint/stages/{stage}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-node|GET|/qtcloud-support/blueprint/nodes/{node}|/blueprint/nodes/{node}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-stages-post|POST|/qtcloud-support/blueprint/stages|/blueprint/stages|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-stage-put|PUT|/qtcloud-support/blueprint/stages/{stage}|/blueprint/stages/{stage}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-stage-move-post|POST|/qtcloud-support/blueprint/stages/{stage}/move|/blueprint/stages/{stage}/move|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-nodes-post|POST|/qtcloud-support/blueprint/nodes|/blueprint/nodes|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-node-put|PUT|/qtcloud-support/blueprint/nodes/{node}|/blueprint/nodes/{node}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-node-delete|DELETE|/qtcloud-support/blueprint/nodes/{node}|/blueprint/nodes/{node}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-relations-post|POST|/qtcloud-support/blueprint/relations|/blueprint/relations|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-relation-delete|DELETE|/qtcloud-support/blueprint/relations/{id}|/blueprint/relations/{id}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-node-link-post|POST|/qtcloud-support/blueprint/nodes/{node}/link|/blueprint/nodes/{node}/link|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-node-link-delete|DELETE|/qtcloud-support/blueprint/nodes/{node}/link/{slug}|/blueprint/nodes/{node}/link/{slug}|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-gaps-post|POST|/qtcloud-support/blueprint/gaps|/blueprint/gaps|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-gap-resolve-post|POST|/qtcloud-support/blueprint/gaps/{id}/resolve|/blueprint/gaps/{id}/resolve|$QTCLOUD_SUPPORT_FC"
  "qtcloud-support-blueprint-gap-reopen-post|POST|/qtcloud-support/blueprint/gaps/{id}/reopen|/blueprint/gaps/{id}/reopen|$QTCLOUD_SUPPORT_FC"
)

# 预发布路由清单（GATEWAY_STAGE=rc）：身份云 + 学习云 + qtclass，指向 staging FC
APIS_RC=(
  "qtcloud-auth-token|POST|/qtcloud-auth/oauth/token|/oauth/token|$AUTH_RC_FC"
  "qtcloud-auth-sms|POST|/qtcloud-auth/oauth/sms/send|/oauth/sms/send|$AUTH_RC_FC"
  "qtcloud-auth-email-send|POST|/qtcloud-auth/oauth/email/send|/oauth/email/send|$AUTH_RC_FC"
  "qtcloud-auth-email-verify|POST|/qtcloud-auth/oauth/email/verify|/oauth/email/verify|$AUTH_RC_FC"
  "qtcloud-auth-email-change|POST|/qtcloud-auth/oauth/email/change|/oauth/email/change|$AUTH_RC_FC"
  "qtcloud-auth-email-change-verify|POST|/qtcloud-auth/oauth/email/change/verify|/oauth/email/change/verify|$AUTH_RC_FC"
  "qtcloud-auth-phone-bind|POST|/qtcloud-auth/oauth/phone/bind|/oauth/phone/bind|$AUTH_RC_FC"
  "qtcloud-auth-register|POST|/qtcloud-auth/oauth/register|/oauth/register|$AUTH_RC_FC"
  "qtcloud-auth-userinfo|GET|/qtcloud-auth/userinfo|/userinfo|$AUTH_RC_FC"
  "qtcloud-auth-userinfo-update|POST|/qtcloud-auth/userinfo|/userinfo|$AUTH_RC_FC"
  "qtcloud-auth-tokens-create|POST|/qtcloud-auth/tokens|/tokens|$AUTH_RC_FC"
  "qtcloud-auth-tokens|GET|/qtcloud-auth/tokens|/tokens|$AUTH_RC_FC"
  "qtcloud-auth-token-revoke|DELETE|/qtcloud-auth/tokens/{id}|/tokens/{id}|$AUTH_RC_FC"
  "qtcloud-auth-password-change|POST|/qtcloud-auth/oauth/password/change|/oauth/password/change|$AUTH_RC_FC"
  "qtcloud-auth-admin-users|GET|/qtcloud-auth/admin/users|/admin/users|$AUTH_RC_FC"
  "qtcloud-auth-oidc-discovery|GET|/qtcloud-auth/.well-known/openid-configuration|/.well-known/openid-configuration|$AUTH_RC_FC"
  "qtcloud-auth-jwks|GET|/qtcloud-auth/jwks|/jwks|$AUTH_RC_FC"
  "qtcloud-auth-authorize|GET|/qtcloud-auth/oauth/authorize|/oauth/authorize|$AUTH_RC_FC"
  "qtcloud-auth-authorize-post|POST|/qtcloud-auth/oauth/authorize|/oauth/authorize|$AUTH_RC_FC"
  "qtcloud-auth-clients|GET|/qtcloud-auth/admin/clients|/admin/clients|$AUTH_RC_FC"
  "qtcloud-auth-clients-create|POST|/qtcloud-auth/admin/clients|/admin/clients|$AUTH_RC_FC"
  "qtcloud-auth-client-delete|DELETE|/qtcloud-auth/admin/clients/{id}|/admin/clients/{id}|$AUTH_RC_FC"
  "qtcloud-auth-client-patch|PATCH|/qtcloud-auth/admin/clients/{id}|/admin/clients/{id}|$AUTH_RC_FC"
  "qtcloud-auth-client-rotate-secret|POST|/qtcloud-auth/admin/clients/{id}/rotate-secret|/admin/clients/{id}/rotate-secret|$AUTH_RC_FC"
  "qtcloud-auth-device-authorization|POST|/qtcloud-auth/oauth/device_authorization|/oauth/device_authorization|$AUTH_RC_FC"
  "qtcloud-auth-device-approve|POST|/qtcloud-auth/oauth/device/approve|/oauth/device/approve|$AUTH_RC_FC"
  "qtcloud-learn-healthz|GET|/qtcloud-learn/healthz|/healthz|$LEARN_RC_FC"
  "qtcloud-learn-classes|GET|/qtcloud-learn/classes|/classes|$LEARN_RC_FC"
  "qtcloud-learn-classes-post|POST|/qtcloud-learn/classes|/classes|$LEARN_RC_FC"
  "qtcloud-learn-class|GET|/qtcloud-learn/classes/{id}|/classes/{id}|$LEARN_RC_FC"
  "qtcloud-learn-class-put|PUT|/qtcloud-learn/classes/{id}|/classes/{id}|$LEARN_RC_FC"
  "qtcloud-learn-class-delete|DELETE|/qtcloud-learn/classes/{id}|/classes/{id}|$LEARN_RC_FC"
  "qtcloud-learn-learners-list|GET|/qtcloud-learn/learners|/learners|$LEARN_RC_FC"
  "qtcloud-learn-learners-post|POST|/qtcloud-learn/learners|/learners|$LEARN_RC_FC"
  "qtcloud-learn-learner-get|GET|/qtcloud-learn/learners/{id}|/learners/{id}|$LEARN_RC_FC"
  "qtcloud-learn-portfolio-get|GET|/qtcloud-learn/learners/{learnerSlug}/portfolios/{workSlug}|/learners/{learnerSlug}/portfolios/{workSlug}|$LEARN_RC_FC"
  "qtcloud-learn-learner-put|PUT|/qtcloud-learn/learners/{id}|/learners/{id}|$LEARN_RC_FC"
  "qtcloud-learn-learner-delete|DELETE|/qtcloud-learn/learners/{id}|/learners/{id}|$LEARN_RC_FC"
  "qtcloud-learn-enrollments|GET|/qtcloud-learn/enrollments|/enrollments|$LEARN_RC_FC"
  "qtcloud-learn-admin-enrollments|POST|/qtcloud-learn/admin/enrollments|/admin/enrollments|$LEARN_RC_FC"
  "qtcloud-learn-class-enrollments-post|POST|/qtcloud-learn/classes/{id}/enrollments|/classes/{id}/enrollments|$LEARN_RC_FC"
  "qtcloud-learn-artifacts|GET|/qtcloud-learn/artifacts|/artifacts|$LEARN_RC_FC"
  "qtcloud-learn-artifacts-post|POST|/qtcloud-learn/artifacts|/artifacts|$LEARN_RC_FC"
  "qtcloud-learn-artifact-get|GET|/qtcloud-learn/artifacts/{id}|/artifacts/{id}|$LEARN_RC_FC"
  "qtcloud-learn-artifact-put|PUT|/qtcloud-learn/artifacts/{id}|/artifacts/{id}|$LEARN_RC_FC"
  "qtcloud-learn-artifact-delete|DELETE|/qtcloud-learn/artifacts/{id}|/artifacts/{id}|$LEARN_RC_FC"
  "qtcloud-learn-class-shared|GET|/qtcloud-learn/classes/{id}/shared|/classes/{id}/shared|$LEARN_RC_FC"
  "qtcloud-learn-class-admins|GET|/qtcloud-learn/classes/{id}/admins|/classes/{id}/admins|$LEARN_RC_FC"
  "qtcloud-learn-class-admins-post|POST|/qtcloud-learn/classes/{id}/admins|/classes/{id}/admins|$LEARN_RC_FC"
  "qtcloud-learn-admin-revoke|POST|/qtcloud-learn/admins/{id}/revoke|/admins/{id}/revoke|$LEARN_RC_FC"
  "qtcloud-learn-me-admin-classes|GET|/qtcloud-learn/me/admin-classes|/me/admin-classes|$LEARN_RC_FC"
  "qtcloud-learn-assignments-list|GET|/qtcloud-learn/classes/{id}/assignments|/classes/{id}/assignments|$LEARN_RC_FC"
  "qtcloud-learn-assignments-post|POST|/qtcloud-learn/classes/{id}/assignments|/classes/{id}/assignments|$LEARN_RC_FC"
  "qtcloud-learn-assignment-get|GET|/qtcloud-learn/assignments/{id}|/assignments/{id}|$LEARN_RC_FC"
  "qtcloud-learn-assignment-reconcile|GET|/qtcloud-learn/assignments/{id}/reconcile|/assignments/{id}/reconcile|$LEARN_RC_FC"
  "qtcloud-learn-exceptions-list|GET|/qtcloud-learn/assignments/{id}/exceptions|/assignments/{id}/exceptions|$LEARN_RC_FC"
  "qtcloud-learn-exception-handle|POST|/qtcloud-learn/assignments/{id}/exceptions/{learnerId}/handle|/assignments/{id}/exceptions/{learnerId}/handle|$LEARN_RC_FC"
  "qtcloud-learn-submissions-list|GET|/qtcloud-learn/assignments/{id}/submissions|/assignments/{id}/submissions|$LEARN_RC_FC"
  "qtcloud-learn-submissions-post|POST|/qtcloud-learn/assignments/{id}/submissions|/assignments/{id}/submissions|$LEARN_RC_FC"
  "qtcloud-learn-admin-submissions-post|POST|/qtcloud-learn/admin/assignments/{id}/submissions|/admin/assignments/{id}/submissions|$LEARN_RC_FC"
  "qtcloud-learn-me-submissions|GET|/qtcloud-learn/me/submissions|/me/submissions|$LEARN_RC_FC"
  "qtcloud-learn-exams-get|GET|/qtcloud-learn/exams|/exams|$LEARN_RC_FC"
  "qtcloud-learn-exams-post|POST|/qtcloud-learn/exams|/exams|$LEARN_RC_FC"
  "qtcloud-learn-exam-get|GET|/qtcloud-learn/exams/{id}|/exams/{id}|$LEARN_RC_FC"
  "qtcloud-learn-exam-put|PUT|/qtcloud-learn/exams/{id}|/exams/{id}|$LEARN_RC_FC"
  "qtcloud-learn-exam-patch|PATCH|/qtcloud-learn/exams/{id}|/exams/{id}|$LEARN_RC_FC"
  "qtcloud-learn-exam-submissions-get|GET|/qtcloud-learn/exams/{id}/submissions|/exams/{id}/submissions|$LEARN_RC_FC"
  "qtcloud-learn-exam-submissions-post|POST|/qtcloud-learn/exams/{id}/submissions|/exams/{id}/submissions|$LEARN_RC_FC"
  "qtcloud-learn-exam-grades-get|GET|/qtcloud-learn/exams/{id}/grades|/exams/{id}/grades|$LEARN_RC_FC"
  "qtcloud-learn-exam-grades-post|POST|/qtcloud-learn/exams/{id}/grades|/exams/{id}/grades|$LEARN_RC_FC"
  "qtcloud-learn-learner-entitlements|GET|/qtcloud-learn/learners/{learnerSlug}/entitlements|/learners/{learnerSlug}/entitlements|$LEARN_RC_FC"
  "qtcloud-learn-learner-entitlements-history|GET|/qtcloud-learn/learners/{learnerSlug}/entitlements/history|/learners/{learnerSlug}/entitlements/history|$LEARN_RC_FC"
  "qtcloud-learn-entitlements|GET|/qtcloud-learn/entitlements|/entitlements|$LEARN_RC_FC"
  "qtcloud-learn-entitlement-revoke|POST|/qtcloud-learn/entitlements/{id}/revoke|/entitlements/{id}/revoke|$LEARN_RC_FC"
  "qtcloud-learn-class-progress|GET|/qtcloud-learn/classes/{id}/progress|/classes/{id}/progress|$LEARN_RC_FC"
  "qtcloud-learn-class-graduations-get|GET|/qtcloud-learn/classes/{id}/graduations|/classes/{id}/graduations|$LEARN_RC_FC"
  "qtcloud-learn-class-graduations-post|POST|/qtcloud-learn/classes/{id}/graduations|/classes/{id}/graduations|$LEARN_RC_FC"
  # qtclass：与 prod 同路由名与路径，目标指向 staging FC
  "qtclass-healthz|GET|/qtclass/healthz|/healthz|$QTCLASS_RC_FC"
  "qtclass-courses|GET|/qtclass/courses|/courses|$QTCLASS_RC_FC"
  "qtclass-classes|GET|/qtclass/classes|/classes|$QTCLASS_RC_FC"
  "qtclass-levels|GET|/qtclass/levels|/levels|$QTCLASS_RC_FC"
  "qtclass-examples|GET|/qtclass/examples|/examples|$QTCLASS_RC_FC"
  "qtclass-lessons|GET|/qtclass/lessons|/lessons|$QTCLASS_RC_FC"
  "qtclass-portfolios|GET|/qtclass/portfolios|/portfolios|$QTCLASS_RC_FC"
  "qtclass-portfolio-get|GET|/qtclass/learners/{learnerSlug}/portfolios/{workSlug}|/learners/{learnerSlug}/portfolios/{workSlug}|$QTCLASS_RC_FC"
  "qtclass-me|GET|/qtclass/me|/me|$QTCLASS_RC_FC"
  "qtclass-enroll|POST|/qtclass/enroll|/enroll|$QTCLASS_RC_FC"
  "qtclass-enrollments|GET|/qtclass/enrollments|/enrollments|$QTCLASS_RC_FC"
  "qtclass-admin-enrollments|GET|/qtclass/admin/enrollments|/admin/enrollments|$QTCLASS_RC_FC"
  "qtclass-wallet|GET|/qtclass/wallet|/wallet|$QTCLASS_RC_FC"
  "qtclass-wallet-transactions|GET|/qtclass/wallet/transactions|/wallet/transactions|$QTCLASS_RC_FC"
  "qtclass-wallet-coupons|GET|/qtclass/wallet/coupons|/wallet/coupons|$QTCLASS_RC_FC"
  "qtclass-wallet-vouchers|GET|/qtclass/wallet/vouchers|/wallet/vouchers|$QTCLASS_RC_FC"
  "qtclass-orders|POST|/qtclass/orders|/orders|$QTCLASS_RC_FC"
  "qtclass-order-get|GET|/qtclass/orders/{id}|/orders/{id}|$QTCLASS_RC_FC"
  "qtclass-pay|POST|/qtclass/pay|/pay|$QTCLASS_RC_FC"
  "qtclass-pay-query|GET|/qtclass/pay/query/{id}|/pay/query/{id}|$QTCLASS_RC_FC"
  "qtclass-admin-wallet-coupons|POST|/qtclass/admin/wallet/coupons|/admin/wallet/coupons|$QTCLASS_RC_FC"
  "qtclass-admin-wallet-vouchers|POST|/qtclass/admin/wallet/vouchers|/admin/wallet/vouchers|$QTCLASS_RC_FC"
  # 课程云：全量路由指向 staging FC（与 prod 同名同路径）
  "qtcloud-course-health|GET|/qtcloud-course/health|/healthz|$COURSE_RC_FC"
  "qtcloud-course-courses|GET|/qtcloud-course/courses|/courses|$COURSE_RC_FC"
  "qtcloud-course-courses-post|POST|/qtcloud-course/courses|/courses|$COURSE_RC_FC"
  "qtcloud-course-course|GET|/qtcloud-course/courses/{id}|/courses/{id}|$COURSE_RC_FC"
  "qtcloud-course-course-put|PUT|/qtcloud-course/courses/{id}|/courses/{id}|$COURSE_RC_FC"
  "qtcloud-course-course-delete|DELETE|/qtcloud-course/courses/{id}|/courses/{id}|$COURSE_RC_FC"
  "qtcloud-course-course-lessons|GET|/qtcloud-course/courses/{courseId}/lessons|/courses/{courseId}/lessons|$COURSE_RC_FC"
  "qtcloud-course-course-lessons-post|POST|/qtcloud-course/courses/{courseId}/lessons|/courses/{courseId}/lessons|$COURSE_RC_FC"
  "qtcloud-course-lessons|GET|/qtcloud-course/lessons|/lessons|$COURSE_RC_FC"
  "qtcloud-course-lessons-post|POST|/qtcloud-course/lessons|/lessons|$COURSE_RC_FC"
  "qtcloud-course-lesson|GET|/qtcloud-course/lessons/{id}|/lessons/{id}|$COURSE_RC_FC"
  "qtcloud-course-lesson-put|PUT|/qtcloud-course/lessons/{id}|/lessons/{id}|$COURSE_RC_FC"
  "qtcloud-course-lesson-delete|DELETE|/qtcloud-course/lessons/{id}|/lessons/{id}|$COURSE_RC_FC"
  "qtcloud-course-lesson-scenes|GET|/qtcloud-course/lessons/{lessonId}/scenes|/lessons/{lessonId}/scenes|$COURSE_RC_FC"
  "qtcloud-course-lesson-scenes-post|POST|/qtcloud-course/lessons/{lessonId}/scenes|/lessons/{lessonId}/scenes|$COURSE_RC_FC"
  "qtcloud-course-scene|GET|/qtcloud-course/scenes/{id}|/scenes/{id}|$COURSE_RC_FC"
  "qtcloud-course-scene-put|PUT|/qtcloud-course/scenes/{id}|/scenes/{id}|$COURSE_RC_FC"
  "qtcloud-course-scene-delete|DELETE|/qtcloud-course/scenes/{id}|/scenes/{id}|$COURSE_RC_FC"
  "qtcloud-course-criteria|GET|/qtcloud-course/criteria|/criteria|$COURSE_RC_FC"
  "qtcloud-course-criterion|GET|/qtcloud-course/criteria/{id}|/criteria/{id}|$COURSE_RC_FC"
  "qtcloud-course-criterion-put|PUT|/qtcloud-course/criteria/{id}|/criteria/{id}|$COURSE_RC_FC"
  "qtcloud-course-criterion-delete|DELETE|/qtcloud-course/criteria/{id}|/criteria/{id}|$COURSE_RC_FC"
  "qtcloud-course-lesson-criteria|GET|/qtcloud-course/lessons/{lessonId}/criteria|/lessons/{lessonId}/criteria|$COURSE_RC_FC"
  "qtcloud-course-lesson-criteria-post|POST|/qtcloud-course/lessons/{lessonId}/criteria|/lessons/{lessonId}/criteria|$COURSE_RC_FC"
  "qtcloud-course-scene-criteria|GET|/qtcloud-course/scenes/{sceneId}/criteria|/scenes/{sceneId}/criteria|$COURSE_RC_FC"
  "qtcloud-course-scene-criteria-post|POST|/qtcloud-course/scenes/{sceneId}/criteria|/scenes/{sceneId}/criteria|$COURSE_RC_FC"
  "qtcloud-course-rubrics|GET|/qtcloud-course/rubrics|/rubrics|$COURSE_RC_FC"
  "qtcloud-course-rubric|GET|/qtcloud-course/rubrics/{id}|/rubrics/{id}|$COURSE_RC_FC"
  "qtcloud-course-rubric-put|PUT|/qtcloud-course/rubrics/{id}|/rubrics/{id}|$COURSE_RC_FC"
  "qtcloud-course-rubric-delete|DELETE|/qtcloud-course/rubrics/{id}|/rubrics/{id}|$COURSE_RC_FC"
  "qtcloud-course-lesson-rubrics|GET|/qtcloud-course/lessons/{lessonId}/rubrics|/lessons/{lessonId}/rubrics|$COURSE_RC_FC"
  "qtcloud-course-lesson-rubrics-post|POST|/qtcloud-course/lessons/{lessonId}/rubrics|/lessons/{lessonId}/rubrics|$COURSE_RC_FC"
  "qtcloud-course-section-rubrics|GET|/qtcloud-course/sections/{sectionId}/rubrics|/sections/{sectionId}/rubrics|$COURSE_RC_FC"
  "qtcloud-course-section-rubrics-post|POST|/qtcloud-course/sections/{sectionId}/rubrics|/sections/{sectionId}/rubrics|$COURSE_RC_FC"
  "qtcloud-course-course-blueprint|GET|/qtcloud-course/courses/{courseId}/blueprint|/courses/{courseId}/blueprint|$COURSE_RC_FC"
  "qtcloud-course-course-blueprint-put|PUT|/qtcloud-course/courses/{courseId}/blueprint|/courses/{courseId}/blueprint|$COURSE_RC_FC"
  "qtcloud-course-course-outline|GET|/qtcloud-course/courses/{courseId}/outline|/courses/{courseId}/outline|$COURSE_RC_FC"
  "qtcloud-course-course-outline-put|PUT|/qtcloud-course/courses/{courseId}/outline|/courses/{courseId}/outline|$COURSE_RC_FC"
  "qtcloud-course-lesson-sections|GET|/qtcloud-course/lessons/{lessonId}/sections|/lessons/{lessonId}/sections|$COURSE_RC_FC"
  "qtcloud-course-lesson-sections-post|POST|/qtcloud-course/lessons/{lessonId}/sections|/lessons/{lessonId}/sections|$COURSE_RC_FC"
  "qtcloud-course-section|GET|/qtcloud-course/sections/{id}|/sections/{id}|$COURSE_RC_FC"
  "qtcloud-course-section-put|PUT|/qtcloud-course/sections/{id}|/sections/{id}|$COURSE_RC_FC"
  "qtcloud-course-section-delete|DELETE|/qtcloud-course/sections/{id}|/sections/{id}|$COURSE_RC_FC"
  "qtcloud-course-course-examples|GET|/qtcloud-course/courses/{courseId}/examples|/courses/{courseId}/examples|$COURSE_RC_FC"
  "qtcloud-course-course-example|GET|/qtcloud-course/courses/{courseId}/examples/{version}|/courses/{courseId}/examples/{version}|$COURSE_RC_FC"
  "qtcloud-course-course-example-put|PUT|/qtcloud-course/courses/{courseId}/examples/{version}|/courses/{courseId}/examples/{version}|$COURSE_RC_FC"
  "qtcloud-course-course-cases|GET|/qtcloud-course/courses/{courseId}/cases|/courses/{courseId}/cases|$COURSE_RC_FC"
  "qtcloud-course-course-case|GET|/qtcloud-course/courses/{courseId}/cases/{version}|/courses/{courseId}/cases/{version}|$COURSE_RC_FC"
  "qtcloud-course-course-case-put|PUT|/qtcloud-course/courses/{courseId}/cases/{version}|/courses/{courseId}/cases/{version}|$COURSE_RC_FC"
  "qtcloud-course-course-prompt|GET|/qtcloud-course/courses/{courseId}/prompt/{example}/{lessonId}|/courses/{courseId}/prompt/{example}/{lessonId}|$COURSE_RC_FC"
  "qtcloud-course-course-lesson-plans-preview|GET|/qtcloud-course/courses/{courseId}/lesson-plans/preview/{case}/{lessonId}|/courses/{courseId}/lesson-plans/preview/{case}/{lessonId}|$COURSE_RC_FC"
  "qtcloud-course-course-plans|GET|/qtcloud-course/courses/{courseId}/plans|/courses/{courseId}/plans|$COURSE_RC_FC"
  "qtcloud-course-course-plans-post|POST|/qtcloud-course/courses/{courseId}/plans|/courses/{courseId}/plans|$COURSE_RC_FC"
  "qtcloud-course-course-lesson-plans|GET|/qtcloud-course/courses/{courseId}/lesson-plans|/courses/{courseId}/lesson-plans|$COURSE_RC_FC"
  "qtcloud-course-course-lesson-plans-post|POST|/qtcloud-course/courses/{courseId}/lesson-plans|/courses/{courseId}/lesson-plans|$COURSE_RC_FC"
  "qtcloud-course-levels|GET|/qtcloud-course/levels|/levels|$COURSE_RC_FC"
  "qtcloud-course-levels-post|POST|/qtcloud-course/levels|/levels|$COURSE_RC_FC"
  "qtcloud-course-level|GET|/qtcloud-course/levels/{id}|/levels/{id}|$COURSE_RC_FC"
  "qtcloud-course-level-put|PUT|/qtcloud-course/levels/{id}|/levels/{id}|$COURSE_RC_FC"
  "qtcloud-course-level-delete|DELETE|/qtcloud-course/levels/{id}|/levels/{id}|$COURSE_RC_FC"
)
if [ "${GATEWAY_STAGE}" = "rc" ]; then
  ROUTE_ENTRIES=("${APIS_RC[@]}")
else
  ROUTE_ENTRIES=("${APIS[@]}")
fi

# 线上定义与清单的逐字段比对（只读）：输出灰度描述，空字符串表示一致。
# 注意用 -c 传代码而不是 heredoc——heredoc 会抢走管道的 stdin。
read -r -d '' DIFF_PY <<'PY_DIFF' || true
import json, sys
d = json.loads(sys.stdin.read())
method, reqpath, fc, svcpath, result = sys.argv[1:6]
rc = d.get("RequestConfig", {}) or {}
sc = d.get("ServiceConfig", {}) or {}
diff = []
if rc.get("RequestHttpMethod") != method:
    diff.append("method %s→%s" % (rc.get("RequestHttpMethod"), method))
if rc.get("RequestPath") != reqpath:
    diff.append("reqpath %s→%s" % (rc.get("RequestPath"), reqpath))
if sc.get("ServiceAddress") != fc:
    diff.append("address %s→%s" % (sc.get("ServiceAddress"), fc))
if sc.get("ServicePath") != svcpath:
    diff.append("svcpath %s→%s" % (sc.get("ServicePath"), svcpath))
# ServiceTimeout 单位不统一：CLI 建的是毫秒（60000），控制台建的是秒（60）。
# 按秒归一后比较，否则会把 150 条语义相同的定义全判成漂移。
raw_timeout = sc.get("ServiceTimeout")
try:
    secs = float(raw_timeout)
    if secs >= 1000:
        secs /= 1000
except (TypeError, ValueError):
    secs = None
if secs != 60:
    diff.append("timeout %s→60s" % raw_timeout)
if d.get("ResultType") != result:
    diff.append("result %s→%s" % (d.get("ResultType"), result))
print("; ".join(diff))
PY_DIFF

for entry in "${ROUTE_ENTRIES[@]}"; do
  IFS='|' read -r name method reqpath svcpath fc <<< "$entry"
  API_NAME="${API_PREFIX}${name}"
  API_ID=$(aliyun_retry aliyun cloudapi DescribeApis --GroupId "$GROUP_ID" --ApiName "$API_NAME" --PageNumber 1 --PageSize 100 |
    "$PYTHON" -c "
import json,sys
d=json.load(sys.stdin)
for a in d.get('ApiSummarys',{}).get('ApiSummary',[]):
    if a['ApiName']=='$API_NAME': print(a['ApiId'])
" || true)
  REQ="{\"RequestProtocol\":\"HTTPS\",\"RequestHttpMethod\":\"$method\",\"RequestPath\":\"$reqpath\",\"BodyFormat\":\"STREAM\"}"
  # ServiceTimeout 单位为毫秒：FC 冷启动和 provider 外部 CLI 调用需要完整的 60s 窗口。
  SVC="{\"ServiceProtocol\":\"HTTP\",\"ServiceAddress\":\"$fc\",\"ServicePath\":\"$svcpath\",\"ServiceHttpMethod\":\"$method\",\"Mock\":\"FALSE\",\"ContentTypeCatagory\":\"CLIENT\",\"ServiceTimeout\":60000}"
  # Authorization 头透传（JWT 鉴权；传统网关默认丢弃未定义 Header）
  P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"}]'
  P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"}]'
  P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"}]'
  if [[ "$reqpath" == /qtcloud/* ]]; then
    # qtcloud provider 需要透传租户、乐观锁与查询参数（传统网关默认丢弃未定义参数）
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"X-Qtcloud-Tenant","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"tenant"},{"ApiParameterName":"If-Match","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"etag"},{"ApiParameterName":"surface","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"surface"},{"ApiParameterName":"withCounts","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"withCounts"},{"ApiParameterName":"force","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"force"},{"ApiParameterName":"prefix","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"prefix"},{"ApiParameterName":"limit","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"limit"},{"ApiParameterName":"cursor","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"cursor"},{"ApiParameterName":"raw","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"raw"},{"ApiParameterName":"path","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"agent workspace path"},{"ApiParameterName":"project","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"project"},{"ApiParameterName":"workspace","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"workspace"}]'
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"X-Qtcloud-Tenant","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"X-Qtcloud-Tenant"},{"ServiceParameterName":"If-Match","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"If-Match"},{"ServiceParameterName":"surface","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"surface"},{"ServiceParameterName":"withCounts","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"withCounts"},{"ServiceParameterName":"force","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"force"},{"ServiceParameterName":"prefix","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"prefix"},{"ServiceParameterName":"limit","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"limit"},{"ServiceParameterName":"cursor","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"cursor"},{"ServiceParameterName":"raw","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"raw"},{"ServiceParameterName":"path","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"path"},{"ServiceParameterName":"project","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"project"},{"ServiceParameterName":"workspace","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"workspace"}]'
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"X-Qtcloud-Tenant","RequestParameterName":"X-Qtcloud-Tenant"},{"ServiceParameterName":"If-Match","RequestParameterName":"If-Match"},{"ServiceParameterName":"surface","RequestParameterName":"surface"},{"ServiceParameterName":"withCounts","RequestParameterName":"withCounts"},{"ServiceParameterName":"force","RequestParameterName":"force"},{"ServiceParameterName":"prefix","RequestParameterName":"prefix"},{"ServiceParameterName":"limit","RequestParameterName":"limit"},{"ServiceParameterName":"cursor","RequestParameterName":"cursor"},{"ServiceParameterName":"raw","RequestParameterName":"raw"},{"ServiceParameterName":"path","RequestParameterName":"path"},{"ServiceParameterName":"project","RequestParameterName":"project"},{"ServiceParameterName":"workspace","RequestParameterName":"workspace"}]'
  fi
  if [[ "$reqpath" == /qtcloud-connect/* ]]; then
    # 沟通云数据面：透传 Authorization 与列表/筛选查询参数（传统网关默认丢弃未定义参数）
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"page","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"page"},{"ApiParameterName":"page_size","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"page_size"},{"ApiParameterName":"status","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"status"},{"ApiParameterName":"direction","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"direction"},{"ApiParameterName":"relation_type","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"relation_type"}]'
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"page","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"page"},{"ServiceParameterName":"page_size","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"page_size"},{"ServiceParameterName":"status","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"status"},{"ServiceParameterName":"direction","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"direction"},{"ServiceParameterName":"relation_type","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"relation_type"}]'
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"page","RequestParameterName":"page"},{"ServiceParameterName":"page_size","RequestParameterName":"page_size"},{"ServiceParameterName":"status","RequestParameterName":"status"},{"ServiceParameterName":"direction","RequestParameterName":"direction"},{"ServiceParameterName":"relation_type","RequestParameterName":"relation_type"}]'
  fi
  if [[ "$reqpath" == /qtcloud-learn/* ]]; then
    # 学习云接口：透传 Authorization 与 class_id / learner_id / class_name / assignment_id 查询参数
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"class_id","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"class_id"},{"ApiParameterName":"learner_id","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"learner_id"},{"ApiParameterName":"class_name","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"class_name"},{"ApiParameterName":"assignment_id","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"assignment_id"}]' 
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"class_id","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"class_id"},{"ServiceParameterName":"learner_id","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"learner_id"},{"ServiceParameterName":"class_name","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"class_name"},{"ServiceParameterName":"assignment_id","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"assignment_id"}]' 
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"class_id","RequestParameterName":"class_id"},{"ServiceParameterName":"learner_id","RequestParameterName":"learner_id"},{"ServiceParameterName":"class_name","RequestParameterName":"class_name"},{"ServiceParameterName":"assignment_id","RequestParameterName":"assignment_id"}]' 
  fi
  if [[ "$reqpath" == /qtstore/* ]]; then
    # 门店中心：公开接口，只透传 storeId 查询参数
    P_REQ='[{"ApiParameterName":"storeId","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"storeId"}]'
    P_SVC='[{"ServiceParameterName":"storeId","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"storeId"}]'
    P_MAP='[{"ServiceParameterName":"storeId","RequestParameterName":"storeId"}]'
  fi
  if [[ "$reqpath" == /qtrecurit/* ]]; then
    # 招聘：透传 Authorization 与 token 查询参数（报名者凭一次性查询凭证自查申请；不声明就会在网关被丢掉，表现为 401）
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"token","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"application query token"}]'
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"token","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"token"}]'
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"token","RequestParameterName":"token"}]'
  fi
  if [[ "$reqpath" == /qtcloud-work/* ]]; then
    # qtcloud-work 工作区接口：透传共享令牌、乐观锁与 Authorization
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"Bearer"},{"ApiParameterName":"X-Qtcloud-Work-Token","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"work token"},{"ApiParameterName":"If-Match","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"etag"},{"ApiParameterName":"workspace","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"workspace"}]'
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"X-Qtcloud-Work-Token","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"X-Qtcloud-Work-Token"},{"ServiceParameterName":"If-Match","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"If-Match"},{"ServiceParameterName":"workspace","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"workspace"}]'
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"X-Qtcloud-Work-Token","RequestParameterName":"X-Qtcloud-Work-Token"},{"ServiceParameterName":"If-Match","RequestParameterName":"If-Match"},{"ServiceParameterName":"workspace","RequestParameterName":"workspace"}]'
  fi
  if [[ "$reqpath" == /qtcloud-code/* ]]; then
    # qtcloud-code 接口：透传共享令牌、乐观锁与查询参数（传统网关默认丢弃未定义参数）
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"Bearer"},{"ApiParameterName":"X-Qtcloud-Code-Token","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"code token"},{"ApiParameterName":"If-Match","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"etag"},{"ApiParameterName":"codebase","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"codebase"},{"ApiParameterName":"deliverable","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"deliverable"}]'
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"X-Qtcloud-Code-Token","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"X-Qtcloud-Code-Token"},{"ServiceParameterName":"If-Match","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"If-Match"},{"ServiceParameterName":"codebase","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"codebase"},{"ServiceParameterName":"deliverable","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"deliverable"}]'
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"X-Qtcloud-Code-Token","RequestParameterName":"X-Qtcloud-Code-Token"},{"ServiceParameterName":"If-Match","RequestParameterName":"If-Match"},{"ServiceParameterName":"codebase","RequestParameterName":"codebase"},{"ServiceParameterName":"deliverable","RequestParameterName":"deliverable"}]'
  fi
  if [[ "$reqpath" == /qtcloud-auth/admin/* ]]; then
    # 运维管理端点：共享口令 X-Admin-Token 与管理员 JWT 二选一，网关两者都透传
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"X-Admin-Token","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"admin token"}]'
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"X-Admin-Token","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"X-Admin-Token"}]'
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"X-Admin-Token","RequestParameterName":"X-Admin-Token"}]'
  fi
  if [[ "$reqpath" == /qtcloud-pay/* || "$reqpath" == /qtclass/* ]]; then
    # 支付与课堂支付代理：流水/列表接口的 limit 查询参数需要透传（传统网关默认丢弃未定义参数）
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"limit","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"limit"}]'
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"limit","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"limit"}]'
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"limit","RequestParameterName":"limit"}]'
  fi
  if [[ "$name" == "qtclass-admin-enrollments" ]]; then
    # 后台报名名单按班过滤：classId 查询参数需透传（传统网关默认丢弃未定义参数）
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"classId","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"classId"}]'
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"classId","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"classId"}]'
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"classId","RequestParameterName":"classId"}]'
  fi
  if [[ "$name" == "qtcloud-meta-domain-golden-list" ]]; then
    # 元云黄金记录列表：limit 查询参数需透传（传统网关默认丢弃未定义参数）
    P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"limit","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"limit"}]'
    P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"limit","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"limit"}]'
    P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"limit","RequestParameterName":"limit"}]'
  fi
  if [[ "$reqpath" == "/qtcloud-auth/oauth/authorize" ]]; then
    # OIDC 授权端点：浏览器会话/CSRF Cookie 必须透传；GET 的授权参数在 query（传统网关默认丢弃未定义参数）
    if [[ "$method" == "GET" ]]; then
      P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"Cookie","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"SSO/CSRF Cookie"},{"ApiParameterName":"response_type","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"response_type"},{"ApiParameterName":"client_id","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"client_id"},{"ApiParameterName":"redirect_uri","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"redirect_uri"},{"ApiParameterName":"scope","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"scope"},{"ApiParameterName":"state","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"state"},{"ApiParameterName":"nonce","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"nonce"},{"ApiParameterName":"code_challenge","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"code_challenge"},{"ApiParameterName":"code_challenge_method","Location":"QUERY","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"code_challenge_method"}]'
      P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"Cookie","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Cookie"},{"ServiceParameterName":"response_type","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"response_type"},{"ServiceParameterName":"client_id","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"client_id"},{"ServiceParameterName":"redirect_uri","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"redirect_uri"},{"ServiceParameterName":"scope","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"scope"},{"ServiceParameterName":"state","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"state"},{"ServiceParameterName":"nonce","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"nonce"},{"ServiceParameterName":"code_challenge","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"code_challenge"},{"ServiceParameterName":"code_challenge_method","Location":"QUERY","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"code_challenge_method"}]'
      P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"Cookie","RequestParameterName":"Cookie"},{"ServiceParameterName":"response_type","RequestParameterName":"response_type"},{"ServiceParameterName":"client_id","RequestParameterName":"client_id"},{"ServiceParameterName":"redirect_uri","RequestParameterName":"redirect_uri"},{"ServiceParameterName":"scope","RequestParameterName":"scope"},{"ServiceParameterName":"state","RequestParameterName":"state"},{"ServiceParameterName":"nonce","RequestParameterName":"nonce"},{"ServiceParameterName":"code_challenge","RequestParameterName":"code_challenge"},{"ServiceParameterName":"code_challenge_method","RequestParameterName":"code_challenge_method"}]'
    else
      P_REQ='[{"ApiParameterName":"Authorization","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"JWT Bearer"},{"ApiParameterName":"Cookie","Location":"HEAD","ParameterType":"String","Required":"OPTIONAL","DefaultValue":"","ApiParameterDesc":"SSO/CSRF Cookie"}]'
      P_SVC='[{"ServiceParameterName":"Authorization","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Authorization"},{"ServiceParameterName":"Cookie","Location":"HEAD","Type":"String","ParameterCatalog":"REQUEST","ServiceParameterApiName":"Cookie"}]'
      P_MAP='[{"ServiceParameterName":"Authorization","RequestParameterName":"Authorization"},{"ServiceParameterName":"Cookie","RequestParameterName":"Cookie"}]'
    fi
  fi
  RESULT_TYPE="JSON"
  if [[ "$reqpath" == /qtcloud-human/api/v1/recruitment/resume-view/* ]]; then
    RESULT_TYPE="BINARY"
  fi
  EXTRA_ARGS=()
  if [[ "$reqpath" == /qtcloud-human/api/v1/recruitment* ]]; then
    # 缺密钥只跳过 recruitment 这批，不要整跑退出——否则后面的路由连"有没有漂移"都查不到
    if [ -z "$HUMAN_GATEWAY_SHARED_SECRET" ]; then
      echo "skip: $name（缺 QTCLOUD_HUMAN_GATEWAY_SHARED_SECRET）"
      continue
    fi
    CONST_PARAMS="[{\"ServiceParameterName\":\"X-Qtcloud-Gateway-Secret\",\"Location\":\"HEAD\",\"ConstantValue\":\"$HUMAN_GATEWAY_SHARED_SECRET\",\"Description\":\"qtcloud-human gateway shared secret\"}]"
    EXTRA_ARGS+=(--constant-parameters "$CONST_PARAMS")
  fi
  NEED_DEPLOY=1
  if [ -n "$API_ID" ]; then
    # 已存在：逐个字段比对线上配置与本清单，一致就跳过——不再"存在即不管"
    DIFF=$(aliyun_retry aliyun cloudapi DescribeApi --GroupId "$GROUP_ID" --ApiId "$API_ID" |
      "$PYTHON" -c "$DIFF_PY" "$method" "$reqpath" "$fc" "$svcpath" "$RESULT_TYPE")
    # recruitment 那批的共享密钥走 constant-parameters，不在比对字段里，一律强制刷新
    if [[ "$reqpath" == /qtcloud-human/api/v1/recruitment* ]]; then
      DIFF="${DIFF:+$DIFF; }constant-parameters 刷新"
    fi
    # 招聘的报名者自查靠 query 里的 token：DIFF 只比 method/path/地址，不比参数，改了参数也不会触发更新，这里强制刷新
    if [[ "$reqpath" == /qtrecurit/* ]]; then
      DIFF="${DIFF:+$DIFF; }token 查询参数透传（强制刷新）"
    fi
    # qtclass 后台报名名单的 classId 过滤参数透传：DIFF 不比参数，这里强制刷新
    if [[ "$name" == "qtclass-admin-enrollments" ]]; then
      DIFF="${DIFF:+$DIFF; }classId 查询参数透传（强制刷新）"
    fi
    # 元云黄金记录列表的 limit 透传：DIFF 只比 method/path/地址，不比参数，这里强制刷新
    if [[ "$name" == "qtcloud-meta-domain-golden-list" ]]; then
      DIFF="${DIFF:+$DIFF; }limit 查询参数透传（强制刷新）"
    fi
    # 学习云作品列表的 assignment_id 查询参数透传：DIFF 不比参数，这里强制刷新
    if [[ "$name" == "qtcloud-learn-artifacts" ]]; then
      DIFF="${DIFF:+$DIFF; }assignment_id 查询参数透传（强制刷新）"
    fi
    if [ -z "$DIFF" ]; then
      echo "api unchanged: $API_NAME"
      NEED_DEPLOY=0
    elif [ -n "${DRY_RUN:-}" ]; then
      echo "api drift: $name — $DIFF"
      NEED_DEPLOY=0
    else
      echo "api drift: $name — $DIFF"
      # 子命令与参数名都要驼峰：kebab 版 modify-api 在这套 CLI 上直接报错
      aliyun_retry aliyun cloudapi ModifyApi \
        --GroupId "$GROUP_ID" --ApiId "$API_ID" --ApiName "$API_NAME" --Description "$API_NAME" \
        --RequestConfig "$REQ" --ServiceConfig "$SVC" \
        --RequestParameters "$P_REQ" --ServiceParameters "$P_SVC" --ServiceParametersMap "$P_MAP" \
        "${EXTRA_ARGS[@]}" \
        --Visibility PUBLIC --AuthType ANONYMOUS --ResultType "$RESULT_TYPE" --ResultSample '{}' > /dev/null
      echo "updated api: $API_NAME ($API_ID)"
    fi
  else
    if [ -n "${DRY_RUN:-}" ]; then
      echo "api missing: $name (would create)"
      continue
    fi
    API_ID=$(aliyun_retry aliyun cloudapi CreateApi \
      --GroupId "$GROUP_ID" --ApiName "$API_NAME" --Description "$API_NAME" \
      --RequestConfig "$REQ" --ServiceConfig "$SVC" \
      --RequestParameters "$P_REQ" --ServiceParameters "$P_SVC" --ServiceParametersMap "$P_MAP" \
      "${EXTRA_ARGS[@]}" \
      --Visibility PUBLIC --AuthType ANONYMOUS --ResultType "$RESULT_TYPE" --ResultSample '{}' |
      "$PYTHON" -c "import json,sys; print(json.load(sys.stdin)['ApiId'])")
    echo "created api: $API_NAME ($API_ID)"
  fi
  if [ "${NEED_DEPLOY:-1}" = "1" ]; then
    aliyun_retry aliyun cloudapi DeployApi --GroupId "$GROUP_ID" --ApiId "$API_ID" --StageName RELEASE --Description "deploy.sh" > /dev/null 2>&1 || true
  fi
done

# 已下线 API 清理：从清单移除的旧路由按名幂等删除，避免网关残留
STALE_APIS=(
  # qtclass provider v0.7.0：旧聚合/旧班级口令路由下线（改路径的旧名按新名重建）
  "qtclass-cohorts"
  "qtclass-content"
  "qtclass-tasks"
  "qtclass-admin-cohort-put"
  "qtcloud-learn-class-enroll"
  "qtcloud-learn-enrollment-progress"
  "qtcloud-learn-enrollment-progress-post"
  "qtcloud-learn-submission-review"
  # v0.2.0-alpha.1 下线上一代班级成员权限接口
  "qtcloud-learn-memberships-list"
  "qtcloud-learn-memberships-post"
  "qtcloud-learn-membership-update"
  "qtcloud-learn-me-memberships"
  # 已发布 API 不允许改路径（UnsupportModifyPath）：qtcloud-meta 数据面改按领域分片后，
  # 下面十个旧名（无域路径）在此回收；新路径用 qtcloud-meta-domain-* 新名重建
  "qtcloud-meta-golden-list-by-slug"
  "qtcloud-meta-golden-index-by-slug"
  "qtcloud-meta-golden-by-slug"
  "qtcloud-meta-golden-create-by-slug"
  "qtcloud-meta-mapping-get"
  "qtcloud-meta-ontology-list"
  "qtcloud-meta-ontology-by-slug"
  "qtcloud-meta-ontology-put-by-slug"
  "qtcloud-meta-quarantine-list"
  "qtcloud-meta-quarantine-get"
  "qtcloud-gitea-health"
  "qtrecurit-assessments"
  "qtrecurit-assessment"
  "qtrecurit-candidate-query-token"
  "qtrecurit-candidate-query-token-revoke"
  "qtrecurit-me"
  "qtrecurit-me-position-put"
  "qtrecurit-me-records-post"
  "qtcloud-agents-post"
  "qtcloud-agent-messages"
  "qtcloud-agent-delete"
  "qtcloud-agent-files"
  "qtcloud-agent-file-put"
  "qtcloud-agent-file-delete"
  "qtcloud-work-materials"
  "qtcloud-work-workflows"
  "qtcloud-work-worktasks"
  "qtcloud-products"
  "qtcloud-product"
  "qtcloud-product-put"
  "qtcloud-product-surface-put"
  "qtcloud-product-surface-delete"
  "qtcloud-projects"
  "qtcloud-projects-post"
  "qtcloud-project"
  "qtcloud-project-patch"
  "qtcloud-project-delete"
  "qtcloud-project-categories"
  "qtcloud-project-category"
  "qtcloud-project-category-put"
  "qtcloud-project-category-delete"
  "qtcloud-project-resources"
  "qtcloud-project-resource"
  "qtcloud-project-resource-put"
  "qtcloud-project-resource-delete"
  "qtcloud-project-tokens"
  "qtcloud-project-tokens-post"
  "qtcloud-project-token-delete"
  "qtcloud-project-agents-post"
  "qtcloud-project-agent-messages"
  "qtcloud-project-agent-delete"
  "qtcloud-project-agent-files"
  "qtcloud-project-agent-file-put"
  "qtcloud-project-agent-file-delete"
  "qtcloud-project-agent-workspace-changes"
  "qtcloud-project-agent-workspace-apply"
)
for name in "${STALE_APIS[@]}"; do
  API_ID=$(aliyun_retry aliyun cloudapi DescribeApis --GroupId "$GROUP_ID" --ApiName "$name" --PageNumber 1 --PageSize 100 |
    "$PYTHON" -c "
import json,sys
d=json.load(sys.stdin)
for a in d.get('ApiSummarys',{}).get('ApiSummary',[]):
    if a['ApiName']=='$name': print(a['ApiId'])
" || true)
  if [ -z "$API_ID" ]; then
    continue
  fi
  if [ -n "${DRY_RUN:-}" ]; then
    echo "stale api: $name (would delete)"
    continue
  fi
  aliyun_retry aliyun cloudapi AbolishApi --GroupId "$GROUP_ID" --ApiId "$API_ID" --StageName RELEASE > /dev/null 2>&1 || true
  aliyun_retry aliyun cloudapi DeleteApi --GroupId "$GROUP_ID" --ApiId "$API_ID" > /dev/null
  echo "deleted stale api: $name ($API_ID)"
done

# ── 3. DNS 记录（幂等） ──
DNS_STATE=$(aliyun_retry aliyun alidns DescribeDomainRecords \
  --DomainName "$DNS_ZONE" --RRKeyWord "$DNS_RR" --TypeKeyWord CNAME \
  --PageNumber 1 --PageSize 100)
DNS_EXISTS=$(printf '%s' "$DNS_STATE" | "$PYTHON" -c "
import json,sys
d=json.load(sys.stdin)
for record in d.get('DomainRecords',{}).get('Record',[]):
    if record.get('RR') == '$DNS_RR' and record.get('Type') == 'CNAME':
        print(record.get('Value',''))
        break
")
if [ -n "$DNS_EXISTS" ]; then
  echo "dns record exists: $DNS_RR CNAME -> $DNS_EXISTS"
else
  aliyun_retry aliyun alidns AddDomainRecord \
    --DomainName "$DNS_ZONE" --RR "$DNS_RR" --Type CNAME --Value "${SUB_DOMAIN}." > /dev/null
  echo "dns record added: $DNS_RR CNAME -> ${SUB_DOMAIN}."
fi

# ── 4. 域名绑定（需 DNS 生效；幂等：已绑定则跳过） ──
DOMAIN_STATE=$(aliyun_retry aliyun cloudapi DescribeDomain --GroupId "$GROUP_ID" --DomainName "$DOMAIN" 2>&1 || true)
if echo "$DOMAIN_STATE" | grep -q '"DomainName"'; then
  echo "domain bound: $DOMAIN"
elif echo "$DOMAIN_STATE" | grep -q "NoPermission"; then
  echo "domain check skipped: current Aliyun identity cannot inspect $DOMAIN"
else
  aliyun_retry aliyun cloudapi SetDomain --GroupId "$GROUP_ID" --DomainName "$DOMAIN" --IsHttpRedirectToHttps true > /dev/null
  echo "domain bound: $DOMAIN（等待证书绑定，见 ssl-cert.yml）"
fi

echo "DONE"
