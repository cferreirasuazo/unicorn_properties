locals {
  tags = merge(var.common_tags, {
    Namespace = var.contracts_namespace
  })
}
