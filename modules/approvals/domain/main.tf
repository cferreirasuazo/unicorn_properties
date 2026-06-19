data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

resource "aws_cloudwatch_event_bus" "approvals" {
  name = "unicorn-approvals-eventbus-${var.stage}"

  tags = local.tags
}

// Single policy combining publish restriction and rule-management boundary.
// AWS stores only one resource-based policy per event bus; two separate
// aws_cloudwatch_event_bus_policy resources targeting the same bus would
// conflict — the last one applied silently overwrites the first.

resource "aws_cloudwatch_event_bus_policy" "this" {
  event_bus_name = aws_cloudwatch_event_bus.approvals.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "OnlyApprovalsServiceCanPublishToEventBus-${var.stage}"
        Effect = "Allow"
        Principal = {
          AWS = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "events:PutEvents"
        Resource = aws_cloudwatch_event_bus.approvals.arn
        Condition = {
          StringEquals = {
            "events:source" = [var.approvals_namespace]
          }
        }
      },
      {
        Sid    = "OnlyRulesForApprovalsServiceEvents-${var.stage}"
        Effect = "Allow"
        Principal = {
          AWS = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action = [
          "events:PutRule", "events:DeleteRule", "events:DescribeRule",
          "events:DisableRule", "events:EnableRule",
          "events:PutTargets", "events:RemoveTargets"
        ]
        Resource = "arn:${data.aws_partition.current.partition}:events:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:rule/${aws_cloudwatch_event_bus.approvals.name}/*"
        Condition = {
          StringEqualsIfExists = { "events:creatorAccount" = "$${aws:PrincipalAccount}" }
          StringEquals         = { "events:source" = [var.approvals_namespace] }
          Null                 = { "events:source" = "false" }
        }
      }
    ]
  })
}

resource "aws_iam_role" "eventbridge" {
  name = "unicorn-approvals-eventbridge-role-${var.stage}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "events.amazonaws.com" }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "eventbridge_put_events" {
  name = "PutEventsOnApprovalsEventBus"
  role = aws_iam_role.eventbridge.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "events:PutEvents"
      Resource = aws_cloudwatch_event_bus.approvals.arn
    }]
  })
}

resource "aws_cloudwatch_log_group" "event_bus" {
  name              = "/aws/vendedlogs/events/event-bus/unicorn-approvals-eventbus-${var.stage}-logs"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_cloudwatch_log_delivery_source" "error" {
  name         = "unicorn-approvals-eventbus-${var.stage}-ERROR-LOGS"
  log_type     = "ERROR_LOGS"
  resource_arn = aws_cloudwatch_event_bus.approvals.arn
}

resource "aws_cloudwatch_log_delivery_source" "info" {
  name         = "unicorn-approvals-eventbus-${var.stage}-INFO-LOGS"
  log_type     = "INFO_LOGS"
  resource_arn = aws_cloudwatch_event_bus.approvals.arn
}

resource "aws_cloudwatch_log_delivery_destination" "event_bus" {
  name = "unicorn-approvals-eventbus-${var.stage}-DeliveryDestination"

  delivery_destination_configuration {
    destination_resource_arn = aws_cloudwatch_log_group.event_bus.arn
  }
}

resource "aws_cloudwatch_log_resource_policy" "event_bus_delivery" {
  policy_name = "unicorn-approvals-eventbus-${var.stage}-delivery-policy"

  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "delivery.logs.amazonaws.com" }
      Action    = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource  = "${aws_cloudwatch_log_group.event_bus.arn}:*"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:*" }
      }
    }]
  })
}

resource "aws_cloudwatch_log_delivery_destination_policy" "event_bus" {
  delivery_destination_name = aws_cloudwatch_log_delivery_destination.event_bus.name

  delivery_destination_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowLogDeliveryToDestination"
      Effect    = "Allow"
      Principal = { Service = "logs.amazonaws.com" }
      Action    = "logs:CreateDelivery"
      Resource  = aws_cloudwatch_log_delivery_destination.event_bus.arn
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:*" }
      }
    }]
  })
}

resource "aws_cloudwatch_log_delivery" "error" {
  delivery_source_name     = aws_cloudwatch_log_delivery_source.error.name
  delivery_destination_arn = aws_cloudwatch_log_delivery_destination.event_bus.arn

  depends_on = [
    aws_cloudwatch_log_resource_policy.event_bus_delivery,
    aws_cloudwatch_log_delivery_destination_policy.event_bus,
  ]
}

resource "aws_cloudwatch_log_delivery" "info" {
  delivery_source_name     = aws_cloudwatch_log_delivery_source.info.name
  delivery_destination_arn = aws_cloudwatch_log_delivery_destination.event_bus.arn

  depends_on = [
    aws_cloudwatch_log_resource_policy.event_bus_delivery,
    aws_cloudwatch_log_delivery_destination_policy.event_bus,
    aws_cloudwatch_log_delivery.error,
  ]
}

resource "aws_schemas_registry" "approvals" {
  name        = "${var.approvals_namespace}-${var.stage}"
  description = "Event schemas for Unicorn Approvals"

  tags = local.tags
}

resource "aws_schemas_registry_policy" "approvals" {
  registry_name = aws_schemas_registry.approvals.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "AllowExternalServices"
      Effect = "Allow"
      Principal = {
        AWS = data.aws_caller_identity.current.account_id
      }
      Action = [
        "schemas:DescribeCodeBinding",
        "schemas:DescribeRegistry",
        "schemas:DescribeSchema",
        "schemas:GetCodeBindingSource",
        "schemas:ListSchemas",
        "schemas:ListSchemaVersions",
        "schemas:SearchSchemas"
      ]
      Resource = [
        aws_schemas_registry.approvals.arn,
        "arn:${data.aws_partition.current.partition}:schemas:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:schema/${aws_schemas_registry.approvals.name}*"
      ]
    }]
  })
}

resource "aws_ssm_parameter" "event_bus_name" {
  name  = "/uni-prop/${var.stage}/ApprovalsEventBus"
  type  = "String"
  value = aws_cloudwatch_event_bus.approvals.name

  tags = local.tags
}

resource "aws_ssm_parameter" "event_bus_arn" {
  name  = "/uni-prop/${var.stage}/ApprovalsEventBusArn"
  type  = "String"
  value = aws_cloudwatch_event_bus.approvals.arn

  tags = local.tags
}

resource "aws_ssm_parameter" "schema_registry_name" {
  name  = "/uni-prop/${var.stage}/ApprovalsSchemaRegistryName"
  type  = "String"
  value = aws_schemas_registry.approvals.name

  tags = local.tags
}
