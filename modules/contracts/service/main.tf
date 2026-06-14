data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

# API Gateway sends requests directly to SQS — the Lambda never gets hit synchronously. This decouples the API from processing: if the Lambda is throttled or fails, messages wait in the queue rather than returning errors to the caller.

resource "aws_sqs_queue" "ingest_dlq" {
  name                      = "UnicornContractsIngestDLQ-${var.stage}"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 1209600 # 14 days

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_sqs_queue" "ingest" {
  name                       = "UnicornContractsIngestQueue-${var.stage}"
  sqs_managed_sse_enabled    = true
  message_retention_seconds  = 1209600
  visibility_timeout_seconds = 20
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.ingest_dlq.arn
    maxReceiveCount     = 1
  })

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}


resource "aws_dynamodb_table" "contracts" {
  name         = "UnicornContracts-${var.stage}"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "property_id"

  attribute {
    name = "property_id"
    type = "S"
  }

  stream_enabled   = true
  stream_view_type = "NEW_AND_OLD_IMAGES"

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/unicorn-contracts-event-handler-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}


resource "aws_lambda_function" "contract_event_handler" {
  function_name = "unicorn-contracts-event-handler-${var.stage}"
  role          = aws_iam_role.lambda_exec.arn # defined in iam.tf

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  handler          = "contracts_service.contract_event_handler.lambda_handler"
  runtime          = "python3.13"

  memory_size = 512
  timeout     = 15

  environment {
    variables = {
      DYNAMODB_TABLE                = aws_dynamodb_table.contracts.name
      SERVICE_NAMESPACE             = var.contracts_namespace
      POWERTOOLS_SERVICE_NAME       = var.contracts_namespace
      POWERTOOLS_METRICS_NAMESPACE  = var.contracts_namespace
      POWERTOOLS_TRACE_DISABLED     = "false"
      POWERTOOLS_LOGGER_LOG_EVENT   = var.is_prod ? "false" : "true"
      POWERTOOLS_LOGGER_SAMPLE_RATE = var.is_prod ? "0.1" : "0"
      POWERTOOLS_LOG_LEVEL          = "INFO"
      LOG_LEVEL                     = "INFO"
    }
  }

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }

  depends_on = [aws_cloudwatch_log_group.lambda]
}


resource "aws_lambda_event_source_mapping" "sqs_trigger" {
  event_source_arn = aws_sqs_queue.ingest.arn
  function_name    = aws_lambda_function.contract_event_handler.arn
  batch_size       = 1
  enabled          = true

  scaling_config {
    maximum_concurrency = 5
  }
}

data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.root}/lambda/contracts"
  output_path = "${path.module}/lambda.zip"
}


# DynamoDB Stream  →  [Filter]  →  [Transform]  →  EventBridge Bus
#                         ↓ (on failure)
#                      Pipe DLQ




resource "aws_sqs_queue" "pipe_dlq" {
  name                      = "ContractsTableStreamToEventPipeDLQ-${var.stage}"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 1209600

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_cloudwatch_log_group" "pipe" {
  name              = "/aws/pipes/unicorn-contracts-pipe-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}


# DynamoDB Streams is a durable, ordered log of every change to the table. The Pipe reads from that log, not from the Lambda.

# Lambda → DynamoDB → Stream → Pipe → EventBridge
# The stream is the source of truth. If the Pipe fails to deliver, it retries from the stream. The event is guaranteed to fire if and only if the DynamoDB write succeeded. Your data and events stay in sync automatically.

# This pattern is called Change Data Capture (CDC) — you capture changes at the database level rather than in application code.


resource "aws_pipes_pipe" "dynamodb_to_eventbridge" {
  name     = "unicorn-contracts-pipe-${var.stage}"
  role_arn = aws_iam_role.pipe.arn # defined in iam.tf

  source = aws_dynamodb_table.contracts.stream_arn
  source_parameters {
    dynamodb_stream_parameters {
      starting_position      = "LATEST"
      batch_size             = 1
      maximum_retry_attempts = 3
      dead_letter_config {
        arn = aws_sqs_queue.pipe_dlq.arn
      }
    }
    filter_criteria {
      filter {
        pattern = jsonencode({
          eventName = ["INSERT", "MODIFY"]
          dynamodb = {
            NewImage = {
              contract_status = { S = ["DRAFT", "APPROVED"] }
            }
          }
        })
      }
    }
  }

  target = var.event_bus_arn
  target_parameters {
    eventbridge_event_bus_parameters {
      detail_type = "ContractStatusChanged"
      source      = var.contracts_namespace
    }
    input_template = <<-EOT
      {
        "property_id": "<$.dynamodb.Keys.property_id.S>",
        "contract_id": "<$.dynamodb.NewImage.contract_id.S>",
        "contract_status": "<$.dynamodb.NewImage.contract_status.S>",
        "contract_last_modified_on": "<$.dynamodb.NewImage.contract_last_modified_on.S>"
      }
    EOT
  }

  log_configuration {
    cloudwatch_logs_log_destination {
      log_group_arn = aws_cloudwatch_log_group.pipe.arn
    }
    level = "ERROR"
  }

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}



# CatchAll Rule + CloudWatch Resource Policy
# This is a debugging and monitoring tool, not core business logic. It captures every event published to the Contracts bus and dumps it to a CloudWatch log group so you can inspect the event flow.



resource "aws_cloudwatch_log_group" "catchall" {
  name              = "/aws/events/${var.stage}/${var.contracts_namespace}-catchall"
  retention_in_days = var.log_retention_days

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_cloudwatch_event_rule" "catchall" {
  name           = "${var.contracts_namespace}-CatchAllEvents"
  description    = "Catch all events published by the Contracts service"
  event_bus_name = var.event_bus_name

  event_pattern = jsonencode({
    account = [data.aws_caller_identity.current.account_id]
    source  = [var.contracts_namespace]
  })

  state = "ENABLED"

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_cloudwatch_event_target" "catchall" {
  rule           = aws_cloudwatch_event_rule.catchall.name
  event_bus_name = var.event_bus_name
  target_id      = "${var.contracts_namespace}-catchall-target-${var.stage}"
  arn            = aws_cloudwatch_log_group.catchall.arn
}

resource "aws_cloudwatch_log_resource_policy" "eventbridge" {
  policy_name = "eventbridge-to-cloudwatch-${var.stage}"

  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = ["delivery.logs.amazonaws.com", "events.amazonaws.com"]
      }
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "${aws_cloudwatch_log_group.catchall.arn}:*"
    }]
  })
}


# It registers the shape of the ContractStatusChanged event into the Schema Registry that the domain module created.

resource "aws_schemas_schema" "contract_status_changed" {
  name          = "${var.contracts_namespace}@ContractStatusChanged"
  registry_name = var.schema_registry_name
  type          = "OpenApi3"
  description   = "Schema for ContractStatusChanged events published by Unicorn Contracts"
  content       = file("${path.module}/schemas/ContractStatusChanged.json")

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}


# API Gateway

# This is the entry point — it receives HTTP requests and puts them directly onto SQS without any Lambda in between. It's a native AWS service integration.

# HTTP POST/PUT  →  API GW  →  SQS Ingest Queue  →  Lambda




resource "aws_cloudwatch_log_group" "api_gw" {
  name              = "/aws/apigateway/unicorn-contracts-api-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_api_gateway_rest_api" "contracts" {
  name = "UnicornContractsApi-${var.stage}"

  body = templatefile("${path.module}/api_definition.tftpl", {
    integration_role_arn = aws_iam_role.api_gw_sqs.arn
    region               = data.aws_region.current.name
    account_id           = data.aws_caller_identity.current.account_id
    queue_name           = aws_sqs_queue.ingest.name
  })

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }
}

resource "aws_api_gateway_deployment" "contracts" {
  rest_api_id = aws_api_gateway_rest_api.contracts.id

  triggers = {
    redeployment = sha256(aws_api_gateway_rest_api.contracts.body)
  }

  lifecycle {
    create_before_destroy = true
  }
}


resource "aws_api_gateway_stage" "contracts" {
  rest_api_id   = aws_api_gateway_rest_api.contracts.id
  deployment_id = aws_api_gateway_deployment.contracts.id
  stage_name    = var.stage

  xray_tracing_enabled = true

  tags = {
    Namespace = var.contracts_namespace
    Stage     = var.stage
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_gw.arn
    format = jsonencode({
      requestId             = "$context.requestId"
      integration-error     = "$context.integration.error"
      integration-status    = "$context.integration.status"
      integration-latency   = "$context.integration.latency"
      integration-requestId = "$context.integration.requestId"
      response-latency      = "$context.responseLatency"
      status                = "$context.status"
    })
  }
}


resource "aws_api_gateway_method_settings" "contracts" {
  rest_api_id = aws_api_gateway_rest_api.contracts.id
  stage_name  = aws_api_gateway_stage.contracts.stage_name
  method_path = "*/*"

  settings {
    metrics_enabled        = true
    logging_level          = var.is_prod ? "ERROR" : "INFO"
    throttling_burst_limit = 10
    throttling_rate_limit  = 100
  }
}


resource "aws_api_gateway_account" "contracts" {
  cloudwatch_role_arn = aws_iam_role.api_gw_cloudwatch.arn
}
