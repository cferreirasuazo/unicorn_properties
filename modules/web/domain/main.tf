data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

resource "aws_cloudwatch_event_bus" "web" {
  name = "unicorn-web-eventbus-${var.stage}"

  tags = local.tags
}

// Single policy combining publish restriction and rule-management boundary.
// AWS stores only one resource-based policy per event bus; two separate
// aws_cloudwatch_event_bus_policy resources targeting the same bus would
// conflict — the last one applied silently overwrites the first.

resource "aws_cloudwatch_event_bus_policy" "this" {
  event_bus_name = aws_cloudwatch_event_bus.web.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "OnlyWebServiceCanPublishToEventBus-${var.stage}"
        Effect = "Allow"
        Principal = {
          AWS = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "events:PutEvents"
        Resource = aws_cloudwatch_event_bus.web.arn
        Condition = {
          StringEquals = {
            "events:source" = [var.web_namespace]
          }
        }
      },
      {
        Sid    = "OnlyRulesForWebServiceEvents-${var.stage}"
        Effect = "Allow"
        Principal = {
          AWS = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action = [
          "events:PutRule", "events:DeleteRule", "events:DescribeRule",
          "events:DisableRule", "events:EnableRule",
          "events:PutTargets", "events:RemoveTargets"
        ]
        Resource = "arn:${data.aws_partition.current.partition}:events:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:rule/${aws_cloudwatch_event_bus.web.name}/*"
        Condition = {
          StringEqualsIfExists = { "events:creatorAccount" = "$${aws:PrincipalAccount}" }
          StringEquals         = { "events:source" = [var.web_namespace] }
          Null                 = { "events:source" = "false" }
        }
      }
    ]
  })
}


resource "aws_iam_role" "eventbridge" {
  name = "unicorn-web-eventbridge-role-${var.stage}"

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
  name = "PutEventsOnWebEventBus"
  role = aws_iam_role.eventbridge.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "events:PutEvents"
      Resource = aws_cloudwatch_event_bus.web.arn
    }]
  })
}


resource "aws_cloudwatch_log_group" "event_bus" {
  name              = "/aws/vendedlogs/events/event-bus/unicorn-web-eventbus-${var.stage}-logs"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_cloudwatch_log_delivery_source" "error" {
  name         = "unicorn-web-eventbus-${var.stage}-ERROR-LOGS"
  log_type     = "ERROR_LOGS"
  resource_arn = aws_cloudwatch_event_bus.web.arn
}

resource "aws_cloudwatch_log_delivery_source" "info" {
  name         = "unicorn-web-eventbus-${var.stage}-INFO-LOGS"
  log_type     = "INFO_LOGS"
  resource_arn = aws_cloudwatch_event_bus.web.arn
}

resource "aws_cloudwatch_log_delivery_destination" "event_bus" {
  name = "unicorn-web-eventbus-${var.stage}-DeliveryDestination"

  delivery_destination_configuration {
    destination_resource_arn = aws_cloudwatch_log_group.event_bus.arn
  }
}

resource "aws_cloudwatch_log_resource_policy" "event_bus_delivery" {
  policy_name = "unicorn-web-eventbus-${var.stage}-delivery-policy"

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


resource "aws_schemas_registry" "web" {
  name        = "${var.web_namespace}-${var.stage}"
  description = "Event schemas for Unicorn Web"

  tags = local.tags
}

resource "aws_schemas_registry_policy" "web" {
  registry_name = aws_schemas_registry.web.name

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
        aws_schemas_registry.web.arn,
        "arn:${data.aws_partition.current.partition}:schemas:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:schema/${aws_schemas_registry.web.name}*"
      ]
    }]
  })
}


resource "aws_ssm_parameter" "event_bus_name" {
  name  = "/uni-prop/${var.stage}/WebEventBus"
  type  = "String"
  value = aws_cloudwatch_event_bus.web.name

  tags = local.tags
}

resource "aws_ssm_parameter" "event_bus_arn" {
  name  = "/uni-prop/${var.stage}/WebEventBusArn"
  type  = "String"
  value = aws_cloudwatch_event_bus.web.arn

  tags = local.tags
}

resource "aws_ssm_parameter" "schema_registry_name" {
  name  = "/uni-prop/${var.stage}/WebSchemaRegistryName"
  type  = "String"
  value = aws_schemas_registry.web.name

  tags = local.tags
}
