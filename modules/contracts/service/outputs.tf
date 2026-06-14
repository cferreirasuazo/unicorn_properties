output "api_url" {
  value = aws_api_gateway_stage.contracts.invoke_url
}

output "contracts_table_name" {
  value = aws_dynamodb_table.contracts.name
}

output "lambda_function_arn" {
  value = aws_lambda_function.contract_event_handler.arn
}
