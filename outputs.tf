output "contracts_namespace" {
  value     = module.namespaces.contracts_namespace_value
  sensitive = true
}

output "approvals_namespace" {
  value     = module.namespaces.approvals_namespace_value
  sensitive = true
}

output "web_namespace" {
  value     = module.namespaces.web_namespace_value
  sensitive = true
}

output "images_bucket_name" {
  value     = module.images.images_bucket_name
  sensitive = true
}

output "images_bucket_ssm_param" {
  value     = module.images.images_bucket_ssm_param
  sensitive = true
}
