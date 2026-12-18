# 系统级共享网络：全应用共用（quanttide 体系统一管理）
data "alicloud_zones" "default" {
  available_resource_creation = "Rds"
}

resource "alicloud_vpc" "this" {
  vpc_name          = local.name_prefix
  cidr_block        = var.vpc_cidr
  resource_group_id = local.resource_group_id
  lifecycle {
    prevent_destroy = true
  }
}

resource "alicloud_vswitch" "this" {
  vpc_id     = alicloud_vpc.this.id
  cidr_block = var.vswitch_cidr
  # 可用区固定 cn-hangzhou-k：工单确认 B 区无 RDS Serverless 库存，K 区有
  zone_id      = "cn-hangzhou-k"
  vswitch_name = local.name_prefix
}

# FC 等应用资源挂载用安全组（RDS 走白名单而非安全组）
resource "alicloud_security_group" "this" {
  security_group_name = local.name_prefix
  vpc_id              = alicloud_vpc.this.id
  resource_group_id   = local.resource_group_id
}

# PrivateLink 终端节点要求 cn-hangzhou 的 g/h/i 可用区；系统主交换机在 k，
# 单独补一个 h 区交换机给 Agent Sandbox 等私网终端节点使用。
resource "alicloud_vswitch" "this_h" {
  vpc_id       = alicloud_vpc.this.id
  cidr_block   = var.vswitch_h_cidr
  zone_id      = "cn-hangzhou-h"
  vswitch_name = "${local.name_prefix}-h"
}

# PrivateLink 终端节点安全组放行：允许 VPC 内客户端访问终端节点 TCP 443。
resource "alicloud_security_group_rule" "privatelink_https" {
  security_group_id = alicloud_security_group.this.id
  type              = "ingress"
  ip_protocol       = "tcp"
  nic_type          = "intranet"
  policy            = "accept"
  port_range        = "443/443"
  priority          = 1
  cidr_ip           = var.vpc_cidr
  description       = "privatelink-https-from-vpc"
}
