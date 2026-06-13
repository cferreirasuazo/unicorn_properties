# Outputs duplicate some of the SSM values — SSM is for runtime (Lambdas reading at deploy/boot time), outputs are for Terraform (other modules referencing values during plan/apply).

output "event_bus_name" {
  value = aws_cloudwatch_event_bus.contracts.name
}

output "event_bus_arn" {
  value = aws_cloudwatch_event_bus.contracts.arn
}

output "schema_registry_name" {
  value = aws_schemas_registry.contracts.name
}

output "eventbridge_role_arn" {
  value = aws_iam_role.eventbridge.arn
}

