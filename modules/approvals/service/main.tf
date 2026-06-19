data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

# ─────────────────────────────────────────────
# SQS — two separate DLQs for different failure modes
# ─────────────────────────────────────────────

# Captures EventBridge rule delivery failures (event couldn't reach its target)
resource "aws_sqs_queue" "approvals_event_bus_rule_dlq" {
  name                      = "ApprovalsEventBusRuleDLQ-${var.stage}"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 604800 # 7 days

  tags = local.tags
}

# Captures Lambda async invocation failures and Step Functions rule delivery failures
resource "aws_sqs_queue" "approvals_service_dlq" {
  name                      = "ApprovalsServiceDLQ-${var.stage}"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 604800 # 7 days

  tags = local.tags
}

# ─────────────────────────────────────────────
# DynamoDB — contract approval state + Step Functions task tokens
# Streams enabled so PropertiesApprovalSyncFunction can resume waiting executions
# ─────────────────────────────────────────────

resource "aws_dynamodb_table" "contract_status" {
  name         = "ContractStatusTable-${var.stage}"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "property_id"

  attribute {
    name = "property_id"
    type = "S"
  }

  stream_enabled   = true
  stream_view_type = "NEW_AND_OLD_IMAGES"

  tags = local.tags
}

# ─────────────────────────────────────────────
# Lambda source archive (shared across all three functions)
# ─────────────────────────────────────────────

resource "null_resource" "lambda_build" {
  triggers = {
    src_hash = sha1(join("", [
      for f in sort(fileset("${path.root}/lambda/approvals", "**/*.py")) :
      filesha1("${path.root}/lambda/approvals/${f}")
    ]))
    requirements_hash = filesha1("${path.root}/lambda/approvals/requirements.txt")
  }

  provisioner "local-exec" {
    command = <<-EOT
      rm -rf ${path.root}/build/approvals
      mkdir -p ${path.root}/build/approvals
      pip install -r ${path.root}/lambda/approvals/requirements.txt \
                  -t ${path.root}/build/approvals --quiet
      cp -r ${path.root}/lambda/approvals/. ${path.root}/build/approvals/
    EOT
  }
}

data "archive_file" "lambda_zip" {
  depends_on  = [null_resource.lambda_build]
  type        = "zip"
  source_dir  = "${path.root}/build/approvals"
  output_path = "${path.module}/lambda.zip"
}

# ─────────────────────────────────────────────
# Lambda: ContractStatusChangedHandlerFunction
# Triggered by EventBridge rule; updates ContractStatusTable when contract status changes
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "contract_status_changed_handler" {
  name              = "/aws/lambda/unicorn-approvals-contract-status-handler-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "contract_status_changed_handler" {
  function_name = "unicorn-approvals-contract-status-handler-${var.stage}"
  role          = aws_iam_role.contract_status_changed_handler_exec.arn

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  handler          = "approvals_service.contract_status_changed_event_handler.lambda_handler"
  runtime          = "python3.13"
  memory_size      = 512
  timeout          = 10

  environment {
    variables = {
      CONTRACT_STATUS_TABLE         = aws_dynamodb_table.contract_status.name
      EVENT_BUS                     = var.event_bus_name
      SERVICE_NAMESPACE             = var.approvals_namespace
      POWERTOOLS_SERVICE_NAME       = var.approvals_namespace
      POWERTOOLS_METRICS_NAMESPACE  = var.approvals_namespace
      POWERTOOLS_TRACE_DISABLED     = "false"
      POWERTOOLS_LOGGER_LOG_EVENT   = var.is_prod ? "false" : "true"
      POWERTOOLS_LOGGER_SAMPLE_RATE = var.is_prod ? "0.1" : "0"
      POWERTOOLS_LOG_LEVEL          = "INFO"
      LOG_LEVEL                     = "INFO"
    }
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.contract_status_changed_handler]
}

resource "aws_lambda_function_event_invoke_config" "contract_status_changed_handler" {
  function_name = aws_lambda_function.contract_status_changed_handler.function_name

  destination_config {
    on_failure {
      destination = aws_sqs_queue.approvals_service_dlq.arn
    }
  }
}

# ─────────────────────────────────────────────
# Lambda: WaitForContractApprovalFunction
# Invoked by Step Functions (waitForTaskToken); stores token in DynamoDB to pause workflow
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "wait_for_contract_approval" {
  name              = "/aws/lambda/unicorn-approvals-wait-for-contract-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "wait_for_contract_approval" {
  function_name = "unicorn-approvals-wait-for-contract-${var.stage}"
  role          = aws_iam_role.wait_for_contract_approval_exec.arn

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  handler          = "approvals_service.wait_for_contract_approval_function.lambda_handler"
  runtime          = "python3.13"
  memory_size      = 512
  timeout          = 10

  environment {
    variables = {
      CONTRACT_STATUS_TABLE         = aws_dynamodb_table.contract_status.name
      EVENT_BUS                     = var.event_bus_name
      SERVICE_NAMESPACE             = var.approvals_namespace
      POWERTOOLS_SERVICE_NAME       = var.approvals_namespace
      POWERTOOLS_METRICS_NAMESPACE  = var.approvals_namespace
      POWERTOOLS_TRACE_DISABLED     = "false"
      POWERTOOLS_LOGGER_LOG_EVENT   = var.is_prod ? "false" : "true"
      POWERTOOLS_LOGGER_SAMPLE_RATE = var.is_prod ? "0.1" : "0"
      POWERTOOLS_LOG_LEVEL          = "INFO"
      LOG_LEVEL                     = "INFO"
    }
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.wait_for_contract_approval]
}

# ─────────────────────────────────────────────
# Lambda: PropertiesApprovalSyncFunction
# Triggered by DynamoDB stream; sends task success to resume paused Step Functions executions
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "properties_approval_sync" {
  name              = "/aws/lambda/unicorn-approvals-properties-sync-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_lambda_function" "properties_approval_sync" {
  function_name = "unicorn-approvals-properties-sync-${var.stage}"
  role          = aws_iam_role.properties_approval_sync_exec.arn

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  handler          = "approvals_service.properties_approval_sync_function.lambda_handler"
  runtime          = "python3.13"
  memory_size      = 512
  timeout          = 10

  environment {
    variables = {
      CONTRACT_STATUS_TABLE         = aws_dynamodb_table.contract_status.name
      EVENT_BUS                     = var.event_bus_name
      SERVICE_NAMESPACE             = var.approvals_namespace
      POWERTOOLS_SERVICE_NAME       = var.approvals_namespace
      POWERTOOLS_METRICS_NAMESPACE  = var.approvals_namespace
      POWERTOOLS_TRACE_DISABLED     = "false"
      POWERTOOLS_LOGGER_LOG_EVENT   = var.is_prod ? "false" : "true"
      POWERTOOLS_LOGGER_SAMPLE_RATE = var.is_prod ? "0.1" : "0"
      POWERTOOLS_LOG_LEVEL          = "INFO"
      LOG_LEVEL                     = "INFO"
    }
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.properties_approval_sync]
}

# DynamoDB stream → PropertiesApprovalSyncFunction
# batch_size=100 and TRIM_HORIZON to process all existing + new stream records
resource "aws_lambda_event_source_mapping" "dynamodb_stream" {
  event_source_arn  = aws_dynamodb_table.contract_status.stream_arn
  function_name     = aws_lambda_function.properties_approval_sync.arn
  batch_size        = 100
  starting_position = "TRIM_HORIZON"

  maximum_retry_attempts = 3

  destination_config {
    on_failure {
      destination_arn = aws_sqs_queue.approvals_service_dlq.arn
    }
  }
}

resource "aws_lambda_function_event_invoke_config" "properties_approval_sync" {
  function_name = aws_lambda_function.properties_approval_sync.function_name

  destination_config {
    on_failure {
      destination = aws_sqs_queue.approvals_service_dlq.arn
    }
  }
}

# ─────────────────────────────────────────────
# Step Functions State Machine
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "state_machine" {
  name              = "/aws/states/unicorn-approvals-${var.stage}"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_sfn_state_machine" "approval" {
  name     = "unicorn-approvals-${var.stage}"
  role_arn = aws_iam_role.step_functions.arn
  type     = "STANDARD"

  definition = templatefile("${path.module}/state_machine.asl.json.tftpl", {
    table_name                     = aws_dynamodb_table.contract_status.name
    wait_for_contract_approval_arn = aws_lambda_function.wait_for_contract_approval.arn
    images_bucket_name             = var.images_bucket_name
    event_bus_name                 = var.event_bus_name
    service_name                   = var.approvals_namespace
  })

  logging_configuration {
    log_destination        = "${aws_cloudwatch_log_group.state_machine.arn}:*"
    include_execution_data = true
    level                  = "ALL"
  }

  tracing_configuration {
    enabled = true
  }

  tags = local.tags

  depends_on = [aws_cloudwatch_log_group.state_machine]
}

# ─────────────────────────────────────────────
# EventBridge Rule: PublicationApprovalRequested → Step Functions
# ─────────────────────────────────────────────

resource "aws_cloudwatch_event_rule" "publication_approval_requested" {
  name           = "unicorn-approvals-PublicationApprovalRequested"
  description    = "Routes PublicationApprovalRequested events from Web to the approval state machine"
  event_bus_name = var.event_bus_name

  event_pattern = jsonencode({
    source      = [var.web_namespace]
    detail-type = ["PublicationApprovalRequested"]
  })

  state = "ENABLED"

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "publication_approval_requested" {
  rule           = aws_cloudwatch_event_rule.publication_approval_requested.name
  event_bus_name = var.event_bus_name
  target_id      = "unicorn-approvals-state-machine"
  arn            = aws_sfn_state_machine.approval.arn
  role_arn       = aws_iam_role.eventbridge_sfn.arn

  retry_policy {
    maximum_retry_attempts       = 5
    maximum_event_age_in_seconds = 900
  }

  dead_letter_config {
    arn = aws_sqs_queue.approvals_service_dlq.arn
  }
}

# ─────────────────────────────────────────────
# EventBridge Rule: ContractStatusChanged → Lambda
# ─────────────────────────────────────────────

resource "aws_cloudwatch_event_rule" "contract_status_changed" {
  name           = "unicorn-approvals-ContractStatusChanged"
  description    = "Routes ContractStatusChanged events from Contracts to the handler Lambda"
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
  target_id      = "unicorn-approvals-contract-status-handler"
  arn            = aws_lambda_function.contract_status_changed_handler.arn

  retry_policy {
    maximum_retry_attempts       = 5
    maximum_event_age_in_seconds = 900
  }

  dead_letter_config {
    arn = aws_sqs_queue.approvals_event_bus_rule_dlq.arn
  }
}

resource "aws_lambda_permission" "eventbridge_contract_status_changed" {
  statement_id  = "AllowEventBridgeInvokeContractStatusHandler"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.contract_status_changed_handler.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.contract_status_changed.arn
}

# ─────────────────────────────────────────────
# CatchAll Rule — captures all events from Contracts and Web namespaces for debugging
# ─────────────────────────────────────────────

resource "aws_cloudwatch_log_group" "catchall" {
  name              = "/aws/events/${var.stage}/${var.approvals_namespace}-catchall"
  retention_in_days = var.log_retention_days

  tags = local.tags
}

resource "aws_cloudwatch_event_rule" "catchall" {
  name           = "approvals.catchall"
  description    = "Catch all events published by Contracts and Web services to this bus"
  event_bus_name = var.event_bus_name

  event_pattern = jsonencode({
    account = [data.aws_caller_identity.current.account_id]
    source  = [var.contracts_namespace, var.web_namespace]
  })

  state = "ENABLED"

  tags = local.tags
}

resource "aws_cloudwatch_event_target" "catchall" {
  rule           = aws_cloudwatch_event_rule.catchall.name
  event_bus_name = var.event_bus_name
  target_id      = "${var.approvals_namespace}-catchall-target-${var.stage}"
  arn            = aws_cloudwatch_log_group.catchall.arn
}

resource "aws_cloudwatch_log_resource_policy" "eventbridge" {
  policy_name = "eventbridge-to-cloudwatch-approvals-${var.stage}"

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
# Schema — PublicationEvaluationCompleted
# ─────────────────────────────────────────────

resource "aws_schemas_schema" "publication_evaluation_completed" {
  name          = "${var.approvals_namespace}@PublicationEvaluationCompleted"
  registry_name = var.schema_registry_name
  type          = "OpenApi3"
  description   = "Schema for PublicationEvaluationCompleted events published by Unicorn Approvals"
  content       = file("${path.module}/schemas/PublicationEvaluationCompleted.json")

  tags = local.tags
}
