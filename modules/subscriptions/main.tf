# ─────────────────────────────────────────────
# Rule 1: Contracts bus → Approvals bus
# Forwards ContractStatusChanged so Approvals can update its workflow state.
# ─────────────────────────────────────────────

resource "aws_cloudwatch_event_rule" "contracts_to_approvals" {
  name           = "${var.approvals_namespace}-ContractStatusChanged"
  description    = "Routes ContractStatusChanged from Contracts bus to Approvals bus"
  event_bus_name = var.contracts_event_bus_arn

  event_pattern = jsonencode({
    source      = [var.contracts_namespace]
    detail-type = ["ContractStatusChanged"]
  })

  state = "ENABLED"
  tags  = var.common_tags
}

resource "aws_cloudwatch_event_target" "contracts_to_approvals" {
  rule           = aws_cloudwatch_event_rule.contracts_to_approvals.name
  event_bus_name = var.contracts_event_bus_arn
  target_id      = "SendToApprovalsEventBus"
  arn            = var.approvals_event_bus_arn
  role_arn       = var.approvals_eventbridge_role_arn
}

# ─────────────────────────────────────────────
# Rule 2: Web bus → Approvals bus
# Forwards PublicationApprovalRequested so Approvals can start the Step Functions workflow.
# ─────────────────────────────────────────────

resource "aws_cloudwatch_event_rule" "web_to_approvals" {
  name           = "${var.approvals_namespace}-PublicationApprovalRequested"
  description    = "Routes PublicationApprovalRequested from Web bus to Approvals bus"
  event_bus_name = var.web_event_bus_arn

  event_pattern = jsonencode({
    source      = [var.web_namespace]
    detail-type = ["PublicationApprovalRequested"]
  })

  state = "ENABLED"
  tags  = var.common_tags
}

resource "aws_cloudwatch_event_target" "web_to_approvals" {
  rule           = aws_cloudwatch_event_rule.web_to_approvals.name
  event_bus_name = var.web_event_bus_arn
  target_id      = "SendToApprovalsEventBus"
  arn            = var.approvals_event_bus_arn
  role_arn       = var.approvals_eventbridge_role_arn
}

# ─────────────────────────────────────────────
# Rule 3: Approvals bus → Web bus
# Forwards PublicationEvaluationCompleted so Web can update the property listing status.
# ─────────────────────────────────────────────

resource "aws_cloudwatch_event_rule" "approvals_to_web" {
  name           = "${var.web_namespace}-PublicationEvaluationCompleted"
  description    = "Routes PublicationEvaluationCompleted from Approvals bus to Web bus"
  event_bus_name = var.approvals_event_bus_arn

  event_pattern = jsonencode({
    source      = [var.approvals_namespace]
    detail-type = ["PublicationEvaluationCompleted"]
  })

  state = "ENABLED"
  tags  = var.common_tags
}

resource "aws_cloudwatch_event_target" "approvals_to_web" {
  rule           = aws_cloudwatch_event_rule.approvals_to_web.name
  event_bus_name = var.approvals_event_bus_arn
  target_id      = "SendToWebEventBus"
  arn            = var.web_event_bus_arn
  role_arn       = var.web_eventbridge_role_arn
}
