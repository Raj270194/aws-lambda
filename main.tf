terraform {
  required_version = ">= 1.12.2"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

# S3 bucket
resource "aws_s3_bucket" "lambda_bucket" {
  bucket = var.s3_bucket_name
}

# DynamoDB table
resource "aws_dynamodb_table" "lambda_table" {
  name         = var.dynamodb_table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"
  attribute {
    name = "id"
    type = "S"
  }
}

# SQS queues
resource "aws_sqs_queue" "main_queue" {
  name = "main-queue"
}

resource "aws_sqs_queue" "dlq" {
  name = "main-queue-dlq"
}

# SNS topic
resource "aws_sns_topic" "lambda_topic" {
  name = "lambda-topic"
}

# IAM role for Lambda
resource "aws_iam_role" "lambda_role" {
  name = "lambda-exec-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })
}

# IAM policy for Lambda
resource "aws_iam_role_policy" "lambda_policy" {
  name = "lambda-exec-policy"
  role = aws_iam_role.lambda_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject"
        ]
        Resource = "${aws_s3_bucket.lambda_bucket.arn}/*"
      },
      {
        Effect = "Allow"
        Action = [
          "sqs:SendMessage",
          "sqs:ReceiveMessage",
          "sqs:DeleteMessage",
          "sqs:GetQueueAttributes"
        ]
        Resource = [
          aws_sqs_queue.main_queue.arn,
          aws_sqs_queue.dlq.arn
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "dynamodb:PutItem",
          "dynamodb:GetItem"
        ]
        Resource = aws_dynamodb_table.lambda_table.arn
      },
      {
        Effect = "Allow"
        Action = [
          "sns:Publish"
        ]
        Resource = aws_sns_topic.lambda_topic.arn
      }
    ]
  })
}

# Archive Lambda A
data "archive_file" "lambda_a_zip" {
  type        = "zip"
  source_dir  = "${path.module}/AWS_Lambda/lambda_a"
  output_path = "${path.module}/AWS_Lambda/lambda_a.zip"
}

# Archive Lambda B
data "archive_file" "lambda_b_zip" {
  type        = "zip"
  source_dir  = "${path.module}/AWS_Lambda/lambda_b"
  output_path = "${path.module}/AWS_Lambda/lambda_b.zip"
}

# Lambda A function
resource "aws_lambda_function" "lambda_a" {
  function_name    = "lambda-a"
  handler          = "lambda_function.handler"
  runtime          = "python3.9"
  role             = aws_iam_role.lambda_role.arn
  filename         = data.archive_file.lambda_a_zip.output_path
  source_code_hash = data.archive_file.lambda_a_zip.output_base64sha256
  environment {
    variables = {
      SQS_QUEUE_URL = aws_sqs_queue.main_queue.url
      S3_BUCKET     = aws_s3_bucket.lambda_bucket.bucket
    }
  }
}

# Lambda B function
resource "aws_lambda_function" "lambda_b" {
  function_name    = "lambda-b"
  handler          = "lambda_function.handler"
  runtime          = "python3.9"
  role             = aws_iam_role.lambda_role.arn
  filename         = data.archive_file.lambda_b_zip.output_path
  source_code_hash = data.archive_file.lambda_b_zip.output_base64sha256
  environment {
    variables = {
      DYNAMODB_TABLE = aws_dynamodb_table.lambda_table.name
      S3_BUCKET      = aws_s3_bucket.lambda_bucket.bucket
    }
  }
}

# S3 event notification to Lambda A
resource "aws_s3_bucket_notification" "lambda_trigger" {
  bucket = aws_s3_bucket.lambda_bucket.id
  lambda_function {
    lambda_function_arn = aws_lambda_function.lambda_a.arn
    events              = ["s3:ObjectCreated:*"]
  }
  depends_on = [aws_lambda_permission.allow_s3]
}

# Lambda permission for S3
resource "aws_lambda_permission" "allow_s3" {
  statement_id  = "AllowExecutionFromS3"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.lambda_a.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.lambda_bucket.arn
}

# Event source mapping: SQS to Lambda B
resource "aws_lambda_event_source_mapping" "sqs_to_lambda_b" {
  event_source_arn = aws_sqs_queue.main_queue.arn
  function_name    = aws_lambda_function.lambda_b.arn
  batch_size       = 1
  enabled          = true
}

# Lambda permission for SQS
resource "aws_lambda_permission" "allow_sqs" {
  statement_id  = "AllowExecutionFromSQS"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.lambda_b.function_name
  principal     = "sqs.amazonaws.com"
  source_arn    = aws_sqs_queue.main_queue.arn
}

# CloudWatch alarm for Lambda errors
resource "aws_cloudwatch_metric_alarm" "lambda_a_errors" {
  alarm_name          = "LambdaAErrorAlarm"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 60
  statistic           = "Sum"
  threshold           = 1
  alarm_description   = "Alarm for Lambda A errors"
  dimensions = {
    FunctionName = aws_lambda_function.lambda_a.function_name
  }
  alarm_actions = [aws_sns_topic.lambda_topic.arn]
}

resource "aws_cloudwatch_metric_alarm" "lambda_b_errors" {
  alarm_name          = "LambdaBErrorAlarm"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 60
  statistic           = "Sum"
  threshold           = 1
  alarm_description   = "Alarm for Lambda B errors"
  dimensions = {
    FunctionName = aws_lambda_function.lambda_b.function_name
  }
  alarm_actions = [aws_sns_topic.lambda_topic.arn]
}