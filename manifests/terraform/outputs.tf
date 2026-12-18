# 系统级输出：供应用仓库（quanttide-pay 等）通过 terraform_remote_state 或 data source 引用
output "vpc_id" {
  description = "系统级 VPC ID"
  value       = alicloud_vpc.this.id
}

output "vswitch_id" {
  description = "系统级交换机 ID（cn-hangzhou-k）"
  value       = alicloud_vswitch.this.id
}

output "vswitch_id_h" {
  description = "系统级交换机 ID（cn-hangzhou-h，PrivateLink 终端节点用）"
  value       = alicloud_vswitch.this_h.id
}

output "vpc_cidr" {
  description = "系统级 VPC 网段"
  value       = var.vpc_cidr
}

output "security_group_id" {
  description = "系统级安全组 ID（应用 FC 挂载用）"
  value       = alicloud_security_group.this.id
}

output "rds_instance_id" {
  description = "共享 RDS 实例 ID"
  value       = alicloud_db_instance.this.id
}

output "rds_connection_string" {
  description = "共享 RDS 内网连接地址（应用建库/连接用）"
  value       = alicloud_db_instance.this.connection_string
}

output "rds_port" {
  description = "RDS 端口"
  value       = alicloud_db_instance.this.port
}

output "resource_group_id" {
  description = "quanttide 资源组 ID（应用资源归入同一组）"
  value       = local.resource_group_id
}

output "nas_file_system_id" {
  description = "系统级 NAS 文件系统 ID"
  value       = alicloud_nas_file_system.this.id
}

output "nas_mount_target_domains" {
  description = "系统级 NAS 挂载点域名（k / h 两可用区，FC 挂载用）"
  value = {
    k = alicloud_nas_mount_target.this_k.mount_target_domain
    h = alicloud_nas_mount_target.this_h.mount_target_domain
  }
}
