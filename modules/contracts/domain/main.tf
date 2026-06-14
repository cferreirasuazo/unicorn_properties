data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

resource "aws_cloudwatch_event_bus" "contracts" {
  name = "unicorn-contracts-eventbus-${var.stage}"

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

// Define policies for security boundary between services, Without these, any service could spam your bus or attach rogue rules. 

resource "aws_cloudwatch_event_bus_policy" "publish" {
  event_bus_name = aws_cloudwatch_event_bus.contracts.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "OnlyContractsServiceCanPublish-${var.stage}"
      Effect = "Allow"
      Principal = {
        AWS = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"
      }
      Action   = "events:PutEvents"
      Resource = aws_cloudwatch_event_bus.contracts.arn
      Condition = {
        StringEquals = {
          "events:source" = [var.contracts_namespace]
        }
      }
    }]
  })
}


resource "aws_cloudwatch_event_bus_policy" "rule_management" {
  event_bus_name = aws_cloudwatch_event_bus.contracts.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "OnlyRulesForContractsEvents-${var.stage}"
      Effect = "Allow"
      Principal = {
        AWS = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"
      }
      Action = [
        "events:PutRule", "events:DeleteRule", "events:DescribeRule",
        "events:DisableRule", "events:EnableRule",
        "events:PutTargets", "events:RemoveTargets"
      ]
      Resource = "arn:${data.aws_partition.current.partition}:events:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:rule/${aws_cloudwatch_event_bus.contracts.name}/*"
      Condition = {
        StringEqualsIfExists = { "events:creatorAccount" = "$${aws:PrincipalAccount}" }
        StringEquals         = { "events:source" = [var.contracts_namespace] }
        Null                 = { "events:source" = "false" }
      }
    }]
  })
}




# EventBus  →  DeliverySource  →  DeliveryDestination  →  Delivery  →  LogGroup


# LogGroup = the bucket where logs end up
# DeliverySource = the tap (attached to the event bus, captures log data)
# DeliveryDestination = the drain (points to the log group)
# Delivery = the pipe connecting tap to drain


# The log group name uses /aws/vendedlogs/events/ — that prefix is required by AWS for EventBridge bus logging. Using any other prefix will fail at apply time.
resource "aws_cloudwatch_log_group" "event_bus" {
  name              = "/aws/vendedlogs/events/event-bus/unicorn-contracts-eventbus-${var.stage}-logs"
  retention_in_days = var.log_retention_days

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_cloudwatch_log_delivery_source" "error" {
  name         = "unicorn-contracts-eventbus-${var.stage}-ERROR-LOGS"
  log_type     = "ERROR_LOGS"
  resource_arn = aws_cloudwatch_event_bus.contracts.arn

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}


resource "aws_cloudwatch_log_delivery_source" "info" {
  name         = "unicorn-contracts-eventbus-${var.stage}-INFO-LOGS"
  log_type     = "INFO_LOGS"
  resource_arn = aws_cloudwatch_event_bus.contracts.arn

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}


resource "aws_cloudwatch_log_delivery_destination" "event_bus" {
  name = "unicorn-contracts-eventbus-${var.stage}-DeliveryDestination"

  delivery_destination_configuration {
    destination_resource_arn = aws_cloudwatch_log_group.event_bus.arn
  }

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}


# Allows delivery.logs.amazonaws.com to write log streams/events into the log group.
resource "aws_cloudwatch_log_resource_policy" "event_bus_delivery" {
  policy_name = "unicorn-contracts-eventbus-${var.stage}-delivery-policy"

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

# Allows logs.amazonaws.com to attach deliveries to this destination.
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

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }

  depends_on = [
    aws_cloudwatch_log_resource_policy.event_bus_delivery,
    aws_cloudwatch_log_delivery_destination_policy.event_bus,
  ]
}

resource "aws_cloudwatch_log_delivery" "info" {
  delivery_source_name     = aws_cloudwatch_log_delivery_source.info.name
  delivery_destination_arn = aws_cloudwatch_log_delivery_destination.event_bus.arn

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }

  depends_on = [
    aws_cloudwatch_log_resource_policy.event_bus_delivery,
    aws_cloudwatch_log_delivery_destination_policy.event_bus,
    aws_cloudwatch_log_delivery.error,
  ]
}



# The Schema Registry is a catalog of event shapes. When the Contracts service emits a ContractStatusChanged event, the registry stores the JSON schema describing what that event looks like.

# Other services (Approvals, Web) can browse the registry to:

# Discover what events Contracts produces
# Generate type-safe code bindings automatically


resource "aws_schemas_registry" "contracts" {
  name        = "${var.contracts_namespace}-${var.stage}"
  description = "Event schemas for Unicorn Contracts"

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}



# The policy grants read-only actions only. No schemas:CreateSchema, no schemas:PutCodeBinding. Other services can look but not modify.
resource "aws_schemas_registry_policy" "contracts" {
  registry_name = aws_schemas_registry.contracts.name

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
        aws_schemas_registry.contracts.arn,
        "arn:${data.aws_partition.current.partition}:schemas:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:schema/${aws_schemas_registry.contracts.name}*"
      ]
    }]
  })
}


resource "aws_iam_role" "eventbridge" {
  name = "unicorn-contracts-eventbridge-role-${var.stage}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "events.amazonaws.com" }
    }]
  })

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_iam_role_policy" "eventbridge_put_events" {
  name = "PutEventsOnContractsEventBus"
  role = aws_iam_role.eventbridge.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "events:PutEvents"
      Resource = aws_cloudwatch_event_bus.contracts.arn
    }]
  })
}


resource "aws_ssm_parameter" "event_bus_name" {
  name  = "/uni-prop/${var.stage}/ContractsEventBus"
  type  = "String"
  value = aws_cloudwatch_event_bus.contracts.name

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_ssm_parameter" "event_bus_arn" {
  name  = "/uni-prop/${var.stage}/ContractsEventBusArn"
  type  = "String"
  value = aws_cloudwatch_event_bus.contracts.arn

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_ssm_parameter" "schema_registry_name" {
  name  = "/uni-prop/${var.stage}/ContractsSchemaRegistryName"
  type  = "String"
  value = aws_schemas_registry.contracts.name

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}
