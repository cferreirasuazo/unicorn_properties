output "event_bus_name" {
  value = aws_cloudwatch_event_bus.approvals.name
}

output "event_bus_arn" {
  value = aws_cloudwatch_event_bus.approvals.arn
}

output "schema_registry_name" {
  value = aws_schemas_registry.approvals.name
}

output "eventbridge_role_arn" {
  value = aws_iam_role.eventbridge.arn
}
