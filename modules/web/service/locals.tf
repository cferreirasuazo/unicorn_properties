locals {
  tags = merge(var.common_tags, {
    Namespace = var.web_namespace
  })
}
