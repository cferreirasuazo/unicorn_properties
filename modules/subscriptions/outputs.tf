output "contracts_to_approvals_rule_arn" {
  value = aws_cloudwatch_event_rule.contracts_to_approvals.arn
}

output "web_to_approvals_rule_arn" {
  value = aws_cloudwatch_event_rule.web_to_approvals.arn
}

output "approvals_to_web_rule_arn" {
  value = aws_cloudwatch_event_rule.approvals_to_web.arn
}
