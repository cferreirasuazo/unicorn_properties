data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

# ─────────────────────────────────────────────
# SQS Queues
# ─────────────────────────────────────────────

resource "aws_sqs_queue" "ingest_dlq" {
  name                      = "UnicornWebIngestDLQ-${var.stage}"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 1209600

  tags = local.tags
}

resource "aws_sqs_queue" "ingest" {
  name                       = "UnicornWebIngestQueue-${var.stage}"
  sqs_managed_sse_enabled    = true
  message_retention_seconds  = 1209600
  visibility_timeout_seconds = 20
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.ingest_dlq.arn
    maxReceiveCount     = 1
  })

  tags = local.tags
}

# Receives failed async invocations from PublicationEvaluationEventHandlerFunction
resource "aws_sqs_queue" "eval_handler_dlq" {
  name                      = "PublicationEvaluationEventHandlerDLQ-${var.stage}"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 1209600

  tags = local.tags
}

# ─────────────────────────────────────────────
# SQS — property listing events (POST/PUT from API + ContractStatusChanged from EventBridge)
# ─────────────────────────────────────────────

resource "aws_sqs_queue" "properties_dlq" {
  name                      = "UnicornWebPropertiesDLQ-${var.stage}"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 1209600

  tags = local.tags
}

resource "aws_sqs_queue" "properties" {
  name                       = "UnicornWebPropertiesQueue-${var.stage}"
  sqs_managed_sse_enabled    = true
  message_retention_seconds  = 1209600
  visibility_timeout_seconds = 20
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.properties_dlq.arn
    maxReceiveCount     = 1
  })

  tags = local.tags
}

# Allow EventBridge to deliver ContractStatusChanged events into the properties queue
resource "aws_sqs_queue_policy" "properties" {
  queue_url = aws_sqs_queue.properties.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "AllowEventBridgeSendMessage"
      Effect = "Allow"
      Principal = {
        Service = "events.amazonaws.com"
      }
      Action   = "sqs:SendMessage"
      Resource = aws_sqs_queue.properties.arn
      Condition = {
        ArnEquals = {
          "aws:SourceArn" = var.event_bus_arn
        }
      }
    }]
  })
}

# ─────────────────────────────────────────────
# DynamoDB — property listings (composite PK+SK, no streams)
# ─────────────────────────────────────────────

resource "aws_dynamodb_table" "properties" {
  name         = "UnicornProperties-${var.stage}"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "PK"
  range_key    = "SK"

  attribute {
    name = "PK"
    type = "S"
  }

  attribute {
    name = "SK"
    type = "S"
  }

  tags = local.tags
}

# ─────────────────────────────────────────────
# Lambda source archive (shared across all three functions)
# ─────────────────────────────────────────────

resource "null_resource" "lambda_build" {
  triggers = {
    src_hash = sha1(join("", [
      for f in sort(fileset("${path.root}/lambda/web", "**/*.py")) :
      filesha1("${path.root}/lambda/web/${f}")
    ]))
    requirements_hash = filesha1("${path.root}/lambda/web/requirements.txt")
  }

  provisioner "local-exec" {
    command = <<-EOT
      rm -rf ${path.root}/build/web
      mkdir -p ${path.root}/build/web
      pip install -r ${path.root}/lambda/web/requirements.txt \
                  -t ${path.root}/build/web --quiet
      cp -r ${path.root}/lambda/web/. ${path.root}/build/web/
    EOT
  }
}

data "archive_file" "lambda_zip" {
  depends_on  = [null_resource.lambda_build]
  type        = "zip"
  source_dir  = "${path.root}/build/web"
  output_path = "${path.module}/lambda.zip"
}

# ─────────────────────────────────────────────
# Lambda: SearchFunction
# Handles GET /search/* and GET /properties/* — reads PropertiesTable synchronously
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "search" {
  name              = "/aws/lambda/unicorn-web-search-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "search" {
  function_name = "unicorn-web-search-${var.stage}"
  role          = aws_iam_role.search_exec.arn

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  handler          = "search_service.property_search_function.lambda_handler"
  runtime          = "python3.13"
  memory_size      = 512
  timeout          = 10

  environment {
    variables = {
      DYNAMODB_TABLE                = aws_dynamodb_table.properties.name
      EVENT_BUS                     = var.event_bus_name
      SERVICE_NAMESPACE             = var.web_namespace
      POWERTOOLS_SERVICE_NAME       = var.web_namespace
      POWERTOOLS_METRICS_NAMESPACE  = var.web_namespace
      POWERTOOLS_TRACE_DISABLED     = "false"
      POWERTOOLS_LOGGER_LOG_EVENT   = var.is_prod ? "false" : "true"
      POWERTOOLS_LOGGER_SAMPLE_RATE = var.is_prod ? "0.1" : "0"
      POWERTOOLS_LOG_LEVEL          = "INFO"
      LOG_LEVEL                     = "INFO"
    }
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.search]
}

# ─────────────────────────────────────────────
# Lambda: RequestApprovalFunction
# Triggered by SQS ingest queue; publishes PublicationApprovalRequested to Web bus
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "request_approval" {
  name              = "/aws/lambda/unicorn-web-request-approval-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "request_approval" {
  function_name = "unicorn-web-request-approval-${var.stage}"
  role          = aws_iam_role.request_approval_exec.arn

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  handler          = "publication_manager_service.request_approval_function.lambda_handler"
  runtime          = "python3.13"
  memory_size      = 512
  timeout          = 10

  environment {
    variables = {
      DYNAMODB_TABLE                = aws_dynamodb_table.properties.name
      EVENT_BUS                     = var.event_bus_name
      SERVICE_NAMESPACE             = var.web_namespace
      POWERTOOLS_SERVICE_NAME       = var.web_namespace
      POWERTOOLS_METRICS_NAMESPACE  = var.web_namespace
      POWERTOOLS_TRACE_DISABLED     = "false"
      POWERTOOLS_LOGGER_LOG_EVENT   = var.is_prod ? "false" : "true"
      POWERTOOLS_LOGGER_SAMPLE_RATE = var.is_prod ? "0.1" : "0"
      POWERTOOLS_LOG_LEVEL          = "INFO"
      LOG_LEVEL                     = "INFO"
    }
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.request_approval]
}

resource "aws_lambda_event_source_mapping" "ingest_queue" {
  event_source_arn = aws_sqs_queue.ingest.arn
  function_name    = aws_lambda_function.request_approval.arn
  batch_size       = 1
  enabled          = true

  scaling_config {
    maximum_concurrency = 5
  }
}

# ─────────────────────────────────────────────
# Lambda: PublicationEvaluationEventHandlerFunction
# Triggered by EventBridge rule; updates PropertiesTable when Approvals sends verdict
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "eval_handler" {
  name              = "/aws/lambda/unicorn-web-eval-handler-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "eval_handler" {
  function_name = "unicorn-web-eval-handler-${var.stage}"
  role          = aws_iam_role.eval_handler_exec.arn

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  handler          = "publication_manager_service.publication_evaluation_event_handler.lambda_handler"
  runtime          = "python3.13"
  memory_size      = 512
  timeout          = 10

  environment {
    variables = {
      DYNAMODB_TABLE                = aws_dynamodb_table.properties.name
      EVENT_BUS                     = var.event_bus_name
      SERVICE_NAMESPACE             = var.web_namespace
      POWERTOOLS_SERVICE_NAME       = var.web_namespace
      POWERTOOLS_METRICS_NAMESPACE  = var.web_namespace
      POWERTOOLS_TRACE_DISABLED     = "false"
      POWERTOOLS_LOGGER_LOG_EVENT   = var.is_prod ? "false" : "true"
      POWERTOOLS_LOGGER_SAMPLE_RATE = var.is_prod ? "0.1" : "0"
      POWERTOOLS_LOG_LEVEL          = "INFO"
      LOG_LEVEL                     = "INFO"
    }
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.eval_handler]
}

# Routes failed async invocations to eval_handler_dlq
resource "aws_lambda_function_event_invoke_config" "eval_handler" {
  function_name = aws_lambda_function.eval_handler.function_name

  destination_config {
    on_failure {
      destination = aws_sqs_queue.eval_handler_dlq.arn
    }
  }
}

# ─────────────────────────────────────────────
# EventBridge Rule: PublicationEvaluationCompleted
# Routes Approvals verdict back to eval_handler Lambda
# ─────────────────────────────────────────────

resource "aws_cloudwatch_event_rule" "publication_evaluation_completed" {
  name           = "unicorn-web-PublicationEvaluationCompleted"
  description    = "Routes PublicationEvaluationCompleted events from Approvals to eval handler"
  event_bus_name = var.event_bus_name

  event_pattern = jsonencode({
    source      = [var.approvals_namespace]
    detail-type = ["PublicationEvaluationCompleted"]
  })

  state = "ENABLED"

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "publication_evaluation_completed" {
  rule           = aws_cloudwatch_event_rule.publication_evaluation_completed.name
  event_bus_name = var.event_bus_name
  target_id      = "unicorn-web-eval-handler"
  arn            = aws_lambda_function.eval_handler.arn
}

resource "aws_lambda_permission" "eventbridge_eval" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.eval_handler.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.publication_evaluation_completed.arn
}

# ─────────────────────────────────────────────
# Lambda: PropertyEventHandlerFunction
# Triggered by SQS properties queue; handles property CRUD (POST/PUT) and ContractStatusChanged
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "property_event_handler" {
  name              = "/aws/lambda/unicorn-web-property-handler-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "property_event_handler" {
  function_name = "unicorn-web-property-handler-${var.stage}"
  role          = aws_iam_role.property_event_handler_exec.arn

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  handler          = "web_service.property_event_handler.lambda_handler"
  runtime          = "python3.13"
  memory_size      = 512
  timeout          = 10

  environment {
    variables = {
      DYNAMODB_TABLE                = aws_dynamodb_table.properties.name
      EVENT_BUS                     = var.event_bus_name
      SERVICE_NAMESPACE             = var.web_namespace
      POWERTOOLS_SERVICE_NAME       = var.web_namespace
      POWERTOOLS_METRICS_NAMESPACE  = var.web_namespace
      POWERTOOLS_TRACE_DISABLED     = "false"
      POWERTOOLS_LOGGER_LOG_EVENT   = var.is_prod ? "false" : "true"
      POWERTOOLS_LOGGER_SAMPLE_RATE = var.is_prod ? "0.1" : "0"
      POWERTOOLS_LOG_LEVEL          = "INFO"
      LOG_LEVEL                     = "INFO"
    }
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.property_event_handler]
}

resource "aws_lambda_event_source_mapping" "properties_queue" {
  event_source_arn = aws_sqs_queue.properties.arn
  function_name    = aws_lambda_function.property_event_handler.arn
  batch_size       = 1
  enabled          = true

  scaling_config {
    maximum_concurrency = 5
  }
}

# ─────────────────────────────────────────────
# EventBridge Rule: ContractStatusChanged → properties SQS queue
# Routes contract status updates into the property event handler
# ─────────────────────────────────────────────

resource "aws_cloudwatch_event_rule" "contract_status_changed" {
  name           = "unicorn-web-ContractStatusChanged"
  description    = "Routes ContractStatusChanged events from Contracts to the properties queue"
  event_bus_name = var.event_bus_name

  event_pattern = jsonencode({
    source      = [var.contracts_namespace]
    detail-type = ["ContractStatusChanged"]
  })

  state = "ENABLED"

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "contract_status_changed" {
  rule           = aws_cloudwatch_event_rule.contract_status_changed.name
  event_bus_name = var.event_bus_name
  target_id      = "unicorn-web-properties-queue"
  arn            = aws_sqs_queue.properties.arn
}

# ─────────────────────────────────────────────
# CatchAll Rule — captures all events on the Web bus for debugging
# Matches the same observability pattern used by contracts and approvals services
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "catchall" {
  name              = "/aws/events/${var.stage}/${var.web_namespace}-catchall"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_cloudwatch_event_rule" "catchall" {
  name           = "${var.web_namespace}-CatchAllEvents"
  description    = "Catch all events published to the Web bus by any service"
  event_bus_name = var.event_bus_name

  event_pattern = jsonencode({
    account = [data.aws_caller_identity.current.account_id]
    source  = [var.web_namespace, var.approvals_namespace, var.contracts_namespace]
  })

  state = "ENABLED"

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "catchall" {
  rule           = aws_cloudwatch_event_rule.catchall.name
  event_bus_name = var.event_bus_name
  target_id      = "${var.web_namespace}-catchall-target-${var.stage}"
  arn            = aws_cloudwatch_log_group.catchall.arn
}

resource "aws_cloudwatch_log_resource_policy" "eventbridge" {
  policy_name = "eventbridge-to-cloudwatch-web-${var.stage}"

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

# ─────────────────────────────────────────────
# Schema — PublicationApprovalRequested
# ─────────────────────────────────────────────

resource "aws_schemas_schema" "publication_approval_requested" {
  name          = "${var.web_namespace}@PublicationApprovalRequested"
  registry_name = var.schema_registry_name
  type          = "OpenApi3"
  description   = "Schema for PublicationApprovalRequested events published by Unicorn Web"
  content       = file("${path.module}/schemas/PublicationApprovalRequested.json")

  tags = local.tags
}

# ─────────────────────────────────────────────
# API Gateway
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "api_gw" {
  name              = "/aws/apigateway/unicorn-web-api-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_api_gateway_rest_api" "web" {
  name = "UnicornWebApi-${var.stage}"

  body = templatefile("${path.module}/api_definition.tftpl", {
    integration_role_arn  = aws_iam_role.api_gw_integration.arn
    region                = data.aws_region.current.name
    account_id            = data.aws_caller_identity.current.account_id
    queue_name            = aws_sqs_queue.ingest.name
    properties_queue_name = aws_sqs_queue.properties.name
    search_function_arn   = aws_lambda_function.search.arn
  })

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  tags = local.tags
}

resource "aws_api_gateway_deployment" "web" {
  rest_api_id = aws_api_gateway_rest_api.web.id

  triggers = {
    redeployment = sha256(aws_api_gateway_rest_api.web.body)
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_stage" "web" {
  rest_api_id   = aws_api_gateway_rest_api.web.id
  deployment_id = aws_api_gateway_deployment.web.id
  stage_name    = var.stage

  xray_tracing_enabled = true

  tags = local.tags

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

resource "aws_api_gateway_method_settings" "web" {
  rest_api_id = aws_api_gateway_rest_api.web.id
  stage_name  = aws_api_gateway_stage.web.stage_name
  method_path = "*/*"

  settings {
    metrics_enabled        = true
    logging_level          = var.is_prod ? "ERROR" : "INFO"
    throttling_burst_limit = 10
    throttling_rate_limit  = 100
  }
}

