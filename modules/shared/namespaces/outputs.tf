output "contracts_namespace_param_name" {
  description = "SSM parameter name for Unicorn Contracts namespace"
  value       = aws_ssm_parameter.unicorn_contracts_namespace.name
}

output "contracts_namespace_value" {
  description = "Unicorn Contracts namespace value"
  value       = aws_ssm_parameter.unicorn_contracts_namespace.value
}

output "approvals_namespace_param_name" {
  description = "SSM parameter name for Unicorn Approvals namespace"
  value       = aws_ssm_parameter.unicorn_approvals_namespace.name
}

output "approvals_namespace_value" {
  description = "Unicorn Approvals namespace value"
  value       = aws_ssm_parameter.unicorn_approvals_namespace.value
}

output "web_namespace_param_name" {
  description = "SSM parameter name for Unicorn Web namespace"
  value       = aws_ssm_parameter.unicorn_web_namespace.name
}

output "web_namespace_value" {
  description = "Unicorn Web namespace value"
  value       = aws_ssm_parameter.unicorn_web_namespace.value
}
