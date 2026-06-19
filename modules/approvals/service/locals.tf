locals {
  tags = merge(var.common_tags, {
    Namespace = var.approvals_namespace
  })
}
