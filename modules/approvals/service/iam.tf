# ─────────────────────────────────────────────
# ContractStatusChangedHandlerFunction execution role
# (DynamoDB read+write + SQS send to service DLQ)
# ─────────────────────────────────────────────

resource "aws_iam_role" "contract_status_changed_handler_exec" {
  name = "unicorn-approvals-contract-handler-exec-${var.stage}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "contract_status_changed_handler_exec_dynamodb" {
  name = "dynamodb-read-write"
  role = aws_iam_role.contract_status_changed_handler_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:UpdateItem",
        "dynamodb:Query",
        "dynamodb:Scan"
      ]
      Resource = aws_dynamodb_table.contract_status.arn
    }]
  })
}

resource "aws_iam_role_policy" "contract_status_changed_handler_exec_sqs" {
  name = "sqs-send-dlq"
  role = aws_iam_role.contract_status_changed_handler_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "sqs:SendMessage"
      Resource = aws_sqs_queue.approvals_service_dlq.arn
    }]
  })
}

resource "aws_iam_role_policy_attachment" "contract_status_changed_handler_exec_logs" {
  role       = aws_iam_role.contract_status_changed_handler_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "contract_status_changed_handler_exec_xray" {
  role       = aws_iam_role.contract_status_changed_handler_exec.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

# ─────────────────────────────────────────────
# WaitForContractApprovalFunction execution role
# (DynamoDB CRUD — stores and reads task tokens)
# ─────────────────────────────────────────────

resource "aws_iam_role" "wait_for_contract_approval_exec" {
  name = "unicorn-approvals-wait-for-contract-exec-${var.stage}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "wait_for_contract_approval_exec_dynamodb" {
  name = "dynamodb-crud"
  role = aws_iam_role.wait_for_contract_approval_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:UpdateItem",
        "dynamodb:DeleteItem",
        "dynamodb:Query",
        "dynamodb:Scan"
      ]
      Resource = aws_dynamodb_table.contract_status.arn
    }]
  })
}

resource "aws_iam_role_policy_attachment" "wait_for_contract_approval_exec_logs" {
  role       = aws_iam_role.wait_for_contract_approval_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "wait_for_contract_approval_exec_xray" {
  role       = aws_iam_role.wait_for_contract_approval_exec.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

# ─────────────────────────────────────────────
# PropertiesApprovalSyncFunction execution role
# (DynamoDB read + Streams read + SQS send + states:SendTaskSuccess)
# ─────────────────────────────────────────────

resource "aws_iam_role" "properties_approval_sync_exec" {
  name = "unicorn-approvals-properties-sync-exec-${var.stage}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "properties_approval_sync_exec_dynamodb" {
  name = "dynamodb-read"
  role = aws_iam_role.properties_approval_sync_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["dynamodb:GetItem", "dynamodb:Query", "dynamodb:Scan"]
      Resource = aws_dynamodb_table.contract_status.arn
    }]
  })
}

resource "aws_iam_role_policy" "properties_approval_sync_exec_streams" {
  name = "dynamodb-streams-read"
  role = aws_iam_role.properties_approval_sync_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetRecords",
        "dynamodb:GetShardIterator",
        "dynamodb:DescribeStream",
        "dynamodb:ListStreams"
      ]
      Resource = aws_dynamodb_table.contract_status.stream_arn
    }]
  })
}

resource "aws_iam_role_policy" "properties_approval_sync_exec_sqs" {
  name = "sqs-send-dlq"
  role = aws_iam_role.properties_approval_sync_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "sqs:SendMessage"
      Resource = aws_sqs_queue.approvals_service_dlq.arn
    }]
  })
}

resource "aws_iam_role_policy" "properties_approval_sync_exec_sfn" {
  name = "sfn-send-task-success"
  role = aws_iam_role.properties_approval_sync_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "states:SendTaskSuccess"
      Resource = aws_sfn_state_machine.approval.arn
    }]
  })
}

resource "aws_iam_role_policy_attachment" "properties_approval_sync_exec_logs" {
  role       = aws_iam_role.properties_approval_sync_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "properties_approval_sync_exec_xray" {
  role       = aws_iam_role.properties_approval_sync_exec.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

# ─────────────────────────────────────────────
# Step Functions execution role
# (Comprehend, Rekognition, Lambda invoke, DynamoDB, S3, EventBridge, CloudWatch Logs)
# ─────────────────────────────────────────────

resource "aws_iam_role" "step_functions" {
  name = "unicorn-approvals-sfn-exec-${var.stage}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "states.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "step_functions_exec" {
  name = "sfn-execution-policy"
  role = aws_iam_role.step_functions.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "comprehend:DetectSentiment"
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = "rekognition:DetectModerationLabels"
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = "lambda:InvokeFunction"
        Resource = aws_lambda_function.wait_for_contract_approval.arn
      },
      {
        Effect = "Allow"
        Action = ["dynamodb:GetItem", "dynamodb:Query", "dynamodb:Scan"]
        Resource = aws_dynamodb_table.contract_status.arn
      },
      {
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = "arn:${data.aws_partition.current.partition}:s3:::${var.images_bucket_name}/*"
      },
      {
        Effect   = "Allow"
        Action   = "events:PutEvents"
        Resource = var.event_bus_arn
      },
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogDelivery",
          "logs:GetLogDelivery",
          "logs:UpdateLogDelivery",
          "logs:DeleteLogDelivery",
          "logs:ListLogDeliveries",
          "logs:PutResourcePolicy",
          "logs:DescribeResourcePolicies",
          "logs:DescribeLogGroups",
          "cloudwatch:PutMetricData"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "step_functions_xray" {
  role       = aws_iam_role.step_functions.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

# ─────────────────────────────────────────────
# EventBridge → Step Functions role
# Required for EventBridge to start Step Functions executions as a target
# ─────────────────────────────────────────────

resource "aws_iam_role" "eventbridge_sfn" {
  name = "unicorn-approvals-eventbridge-sfn-${var.stage}"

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

resource "aws_iam_role_policy" "eventbridge_sfn_start_execution" {
  name = "start-step-functions-execution"
  role = aws_iam_role.eventbridge_sfn.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "states:StartExecution"
      Resource = aws_sfn_state_machine.approval.arn
    }]
  })
}
