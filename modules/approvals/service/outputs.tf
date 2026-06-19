output "state_machine_arn" {
  value = aws_sfn_state_machine.approval.arn
}

output "state_machine_name" {
  value = aws_sfn_state_machine.approval.name
}

output "contract_status_table_name" {
  value = aws_dynamodb_table.contract_status.name
}

output "contract_status_changed_handler_arn" {
  value = aws_lambda_function.contract_status_changed_handler.arn
}

output "wait_for_contract_approval_arn" {
  value = aws_lambda_function.wait_for_contract_approval.arn
}

output "properties_approval_sync_arn" {
  value = aws_lambda_function.properties_approval_sync.arn
}
