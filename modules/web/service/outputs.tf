output "api_url" {
  value = aws_api_gateway_stage.web.invoke_url
}

output "properties_table_name" {
  value = aws_dynamodb_table.properties.name
}

output "search_function_arn" {
  value = aws_lambda_function.search.arn
}

output "request_approval_function_arn" {
  value = aws_lambda_function.request_approval.arn
}

output "eval_handler_function_arn" {
  value = aws_lambda_function.eval_handler.arn
}
