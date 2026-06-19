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

output "approvals_event_bus_name" {
  value = module.approvals_domain.event_bus_name
}

output "approvals_event_bus_arn" {
  value     = module.approvals_domain.event_bus_arn
  sensitive = true
}

output "approvals_state_machine_arn" {
  value     = module.approvals_service.state_machine_arn
  sensitive = true
}

output "approvals_table_name" {
  value = module.approvals_service.contract_status_table_name
}

output "contracts_event_bus_name" {
  value = module.contracts_domain.event_bus_name
}

output "contracts_event_bus_arn" {
  value     = module.contracts_domain.event_bus_arn
  sensitive = true
}

output "contracts_schema_registry_name" {
  value     = module.contracts_domain.schema_registry_name
  sensitive = true
}

output "contracts_eventbridge_role_arn" {
  value     = module.contracts_domain.eventbridge_role_arn
  sensitive = true
}

output "contracts_api_url" {
  value     = module.contracts_service.api_url
  sensitive = true
}

output "contracts_table_name" {
  value = module.contracts_service.contracts_table_name
}

output "contracts_lambda_arn" {
  value     = module.contracts_service.lambda_function_arn
  sensitive = true
}

output "web_event_bus_name" {
  value = module.web_domain.event_bus_name
}

output "web_event_bus_arn" {
  value     = module.web_domain.event_bus_arn
  sensitive = true
}

output "web_schema_registry_name" {
  value     = module.web_domain.schema_registry_name
  sensitive = true
}

output "web_api_url" {
  value     = module.web_service.api_url
  sensitive = true
}

output "web_properties_table_name" {
  value = module.web_service.properties_table_name
}

output "web_search_function_arn" {
  value     = module.web_service.search_function_arn
  sensitive = true
}

output "web_request_approval_function_arn" {
  value     = module.web_service.request_approval_function_arn
  sensitive = true
}

output "web_eval_handler_function_arn" {
  value     = module.web_service.eval_handler_function_arn
  sensitive = true
}
