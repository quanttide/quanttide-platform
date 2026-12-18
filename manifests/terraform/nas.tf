# ================================================================
# 系统级共享文件存储 NAS（quanttide 体系统一管理）
# 一环境一个文件系统，跨环境不互挂；选型与规划见
# quanttide-infra data/profile/quanttide-tech/nas.md
# ================================================================

# 访问组：白名单放行 VPC 网段（与 RDS security_ips 同一判据）
resource "alicloud_nas_access_group" "this" {
  access_group_name = local.name_prefix
  access_group_type = "Vpc"
}

resource "alicloud_nas_access_rule" "this" {
  access_group_name = alicloud_nas_access_group.this.access_group_name
  source_cidr_ip    = var.vpc_cidr
  rw_access_type    = "RDWR"
  user_access_type  = "no_squash"
}

# 通用型-性能型 NFS 按量起步：容量小、时延一般、增长未知；容量上来再评估容量型/极速型
resource "alicloud_nas_file_system" "this" {
  protocol_type     = "NFS"
  storage_type      = "Performance"
  description       = local.name_prefix
  resource_group_id = local.resource_group_id
  lifecycle {
    prevent_destroy = true
  }
  tags = {
    project     = "quanttide"
    environment = var.environment
  }
}

# 两可用区挂载点：k（应用主交换机）/ h，FC 函数按可用区就近挂载
resource "alicloud_nas_mount_target" "this_k" {
  file_system_id    = alicloud_nas_file_system.this.id
  vswitch_id        = alicloud_vswitch.this.id
  access_group_name = alicloud_nas_access_group.this.access_group_name
  network_type      = "Vpc"
}

resource "alicloud_nas_mount_target" "this_h" {
  file_system_id    = alicloud_nas_file_system.this.id
  vswitch_id        = alicloud_vswitch.this_h.id
  access_group_name = alicloud_nas_access_group.this.access_group_name
  network_type      = "Vpc"
}
