# ─────────────────────────────────────────────
# SearchFunction execution role (DynamoDB read only)
# ─────────────────────────────────────────────

resource "aws_iam_role" "search_exec" {
  name = "unicorn-web-search-exec-${var.stage}"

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

resource "aws_iam_role_policy" "search_exec_dynamodb" {
  name = "dynamodb-read"
  role = aws_iam_role.search_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:Query",
        "dynamodb:Scan",
        "dynamodb:BatchGetItem",
        "dynamodb:DescribeTable",
        "dynamodb:ConditionCheckItem"
      ]
      Resource = aws_dynamodb_table.properties.arn
    }]
  })
}

resource "aws_iam_role_policy_attachment" "search_exec_logs" {
  role       = aws_iam_role.search_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "search_exec_xray" {
  role       = aws_iam_role.search_exec.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

# ─────────────────────────────────────────────
# RequestApprovalFunction execution role
# (EventBridge PutEvents + DynamoDB read + SQS receive from ingest queue)
# ─────────────────────────────────────────────

resource "aws_iam_role" "request_approval_exec" {
  name = "unicorn-web-request-approval-exec-${var.stage}"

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

resource "aws_iam_role_policy" "request_approval_exec_eventbridge" {
  name = "eventbridge-put-events"
  role = aws_iam_role.request_approval_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "events:PutEvents"
      Resource = var.event_bus_arn
    }]
  })
}

resource "aws_iam_role_policy" "request_approval_exec_dynamodb" {
  name = "dynamodb-read"
  role = aws_iam_role.request_approval_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:Query",
        "dynamodb:Scan",
        "dynamodb:BatchGetItem",
        "dynamodb:DescribeTable",
        "dynamodb:ConditionCheckItem"
      ]
      Resource = aws_dynamodb_table.properties.arn
    }]
  })
}

resource "aws_iam_role_policy" "request_approval_exec_sqs" {
  name = "sqs-receive"
  role = aws_iam_role.request_approval_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
      Resource = aws_sqs_queue.ingest.arn
    }]
  })
}

resource "aws_iam_role_policy_attachment" "request_approval_exec_logs" {
  role       = aws_iam_role.request_approval_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "request_approval_exec_xray" {
  role       = aws_iam_role.request_approval_exec.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

# ─────────────────────────────────────────────
# PublicationEvaluationEventHandlerFunction execution role
# (DynamoDB CRUD + SQS send to failure DLQ)
# ─────────────────────────────────────────────

resource "aws_iam_role" "eval_handler_exec" {
  name = "unicorn-web-eval-handler-exec-${var.stage}"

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

resource "aws_iam_role_policy" "eval_handler_exec_dynamodb" {
  name = "dynamodb-crud"
  role = aws_iam_role.eval_handler_exec.id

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
        "dynamodb:Scan",
        "dynamodb:BatchGetItem",
        "dynamodb:BatchWriteItem"
      ]
      Resource = aws_dynamodb_table.properties.arn
    }]
  })
}

resource "aws_iam_role_policy" "eval_handler_exec_sqs_dlq" {
  name = "sqs-send-dlq"
  role = aws_iam_role.eval_handler_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "sqs:SendMessage"
      Resource = aws_sqs_queue.eval_handler_dlq.arn
    }]
  })
}

resource "aws_iam_role_policy_attachment" "eval_handler_exec_logs" {
  role       = aws_iam_role.eval_handler_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "eval_handler_exec_xray" {
  role       = aws_iam_role.eval_handler_exec.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}

# ─────────────────────────────────────────────
# API Gateway: Integration role (SQS + Lambda invoke)
# Used by both the /request_approval SQS route and the /search/* Lambda proxy routes
# ─────────────────────────────────────────────

resource "aws_iam_role" "api_gw_integration" {
  name = "unicorn-web-apigw-integration-${var.stage}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "apigateway.amazonaws.com" }
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "api_gw_integration_sqs" {
  name = "AllowSqsIntegration"
  role = aws_iam_role.api_gw_integration.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["sqs:SendMessage", "sqs:GetQueueUrl"]
      Resource = [
        aws_sqs_queue.ingest.arn,
        aws_sqs_queue.properties.arn,
      ]
    }]
  })
}

resource "aws_iam_role_policy" "api_gw_integration_lambda" {
  name = "AllowLambdaInvocation"
  role = aws_iam_role.api_gw_integration.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.search.arn
    }]
  })
}

# ─────────────────────────────────────────────
# PropertyEventHandlerFunction execution role
# (DynamoDB CRUD + SQS receive from properties queue)
# ─────────────────────────────────────────────

resource "aws_iam_role" "property_event_handler_exec" {
  name = "unicorn-web-property-handler-exec-${var.stage}"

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

resource "aws_iam_role_policy" "property_event_handler_exec_dynamodb" {
  name = "dynamodb-crud"
  role = aws_iam_role.property_event_handler_exec.id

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
        "dynamodb:Scan",
        "dynamodb:BatchGetItem",
        "dynamodb:BatchWriteItem"
      ]
      Resource = aws_dynamodb_table.properties.arn
    }]
  })
}

resource "aws_iam_role_policy" "property_event_handler_exec_sqs" {
  name = "sqs-receive"
  role = aws_iam_role.property_event_handler_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
      Resource = aws_sqs_queue.properties.arn
    }]
  })
}

resource "aws_iam_role_policy_attachment" "property_event_handler_exec_logs" {
  role       = aws_iam_role.property_event_handler_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "property_event_handler_exec_xray" {
  role       = aws_iam_role.property_event_handler_exec.name
  policy_arn = "arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess"
}
