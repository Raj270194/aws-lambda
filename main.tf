provider "aws" {
  version = "~>5.0"
  region = var.aws_region
}

# IAM Role for Lambda
resource "aws_iam_role" "lambda_exec_role" {
  name = "lambda_exec_role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [{
      Action = "sts:AssumeRole",
      Principal = { Service = "lambda.amazonaws.com" },
      Effect = "Allow",
      Sid    = ""
    }]
  })
}

# Attach basic execution + SQS + DynamoDB access
resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.lambda_exec_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

#resource "aws_iam_role_policy_attachment" "lambda_sqs" {
 # role       = aws_iam_role.lambda_exec_role.name
  #policy_arn = "arn:aws:iam::aws:policy/AWSLambdaSQSFullAccess"
#}

resource "aws_iam_role_policy" "lambda_sqs_send" {
  name = "lambda_sqs_send_policy"
  role = aws_iam_role.lambda_exec_role.id

  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "sqs:SendMessage"
        ],
        Resource = [
          aws_sqs_queue.main_queue.arn,
          aws_sqs_queue.dlq_a.arn,
          aws_sqs_queue.dlq_b.arn
        ]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_dynamo" {
  role       = aws_iam_role.lambda_exec_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess"
}

# DLQs
resource "aws_sqs_queue" "dlq_a" {
  name = "dlq_lambda_a"
}

resource "aws_sqs_queue" "dlq_b" {
  name = "dlq_lambda_b"
}

# Main SQS Queue
resource "aws_sqs_queue" "main_queue" {
  name = "main_queue"

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq_a.arn,
    maxReceiveCount     = 3
  })
}

# DynamoDB Table
resource "aws_dynamodb_table" "data_table" {
  name         = var.dynamodb_table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }
}

# SNS Topic for Alarms
resource "aws_sns_topic" "alarm_topic" {
  name = "lambda_alarm_topic"
}

resource "aws_sns_topic_subscription" "email_sub" {
  topic_arn = aws_sns_topic.alarm_topic.arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

# Zip Lambda A
resource "null_resource" "zip_lambda_a" {
  provisioner "local-exec" {
    command = "tar -a -c -f lambda_a.zip -C lambda_a lambda_function.py"
  }

  triggers = {
    always_run = "${timestamp()}"
  }
}

# Zip Lambda B
resource "null_resource" "zip_lambda_b" {
  provisioner "local-exec" {
    command = "tar -a -c -f lambda_b.zip -C lambda_b lambda_function.py"
  }

  triggers = {
    always_run = "${timestamp()}"
  }
}

# Lambda A
resource "aws_lambda_function" "lambda_a" {
    depends_on = [
    null_resource.zip_lambda_a,
    aws_iam_role.lambda_exec_role,
    aws_iam_role_policy.lambda_s3_read,
    aws_iam_role_policy.lambda_sqs_send,
    aws_iam_role_policy_attachment.lambda_basic,
    aws_iam_role_policy_attachment.lambda_dynamo
  ]
  function_name    = "lambda_a"
  filename         = "lambda_a.zip"
  source_code_hash = filebase64sha256("lambda_a.zip")
  role             = aws_iam_role.lambda_exec_role.arn
  handler          = "lambda_function.handler"
  runtime          = "python3.9"

  environment {
    variables = {
      QUEUE_URL = aws_sqs_queue.main_queue.id
    }
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.dlq_a.arn
  }
}

# Lambda B
resource "aws_lambda_function" "lambda_b" {
  depends_on       = [null_resource.zip_lambda_b]
  function_name    = "lambda_b"
  filename         = "lambda_b.zip"
  source_code_hash = filebase64sha256("lambda_b.zip")
  role             = aws_iam_role.lambda_exec_role.arn
  handler          = "lambda_function.handler"
  runtime          = "python3.9"

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.data_table.name
    }
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.dlq_b.arn
  }
}

# S3 Bucket with versioning
resource "aws_s3_bucket" "trigger_bucket" {
  bucket        = var.bucket_name
  force_destroy = true

  versioning {
    enabled = true
  }
}

#Lambda B to read from SQS

resource "aws_iam_role_policy" "lambda_b_sqs_read" {
  name = "lambda_b_sqs_read"
  role = aws_iam_role.lambda_exec_role.id

  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "sqs:ReceiveMessage",
          "sqs:DeleteMessage",
          "sqs:GetQueueAttributes"
        ],
        Resource = aws_sqs_queue.main_queue.arn
      }
    ]
  })
}
# Lambda Permission for S3
resource "aws_lambda_permission" "allow_s3" {
  statement_id  = "AllowExecutionFromS3"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.lambda_a.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.trigger_bucket.arn
}

# S3 Notification
resource "aws_s3_bucket_notification" "bucket_notify" {
  bucket = aws_s3_bucket.trigger_bucket.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.lambda_a.arn
    events              = ["s3:ObjectCreated:*"]
  }

  depends_on = [aws_lambda_permission.allow_s3]
}

# Event Source Mapping: SQS → Lambda B
resource "aws_lambda_event_source_mapping" "sqs_to_lambda_b" {
  event_source_arn = aws_sqs_queue.main_queue.arn
  function_name    = aws_lambda_function.lambda_b.arn
}

# CloudWatch Alarms
resource "aws_cloudwatch_metric_alarm" "lambda_a_errors" {
  alarm_name          = "LambdaAErrorAlarm"
  comparison_operator = "GreaterThanOrEqualToThreshold"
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

  alarm_actions = [aws_sns_topic.alarm_topic.arn]
}

resource "aws_cloudwatch_metric_alarm" "lambda_b_errors" {
  alarm_name          = "LambdaBErrorAlarm"
  comparison_operator = "GreaterThanOrEqualToThreshold"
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

  alarm_actions = [aws_sns_topic.alarm_topic.arn]
}

# S3 read permission for Lambda
resource "aws_iam_role_policy" "lambda_s3_read" {
  name = "lambda_s3_read_policy"
  role = aws_iam_role.lambda_exec_role.id

  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "s3:GetObject"
        ],
        Resource = "${aws_s3_bucket.trigger_bucket.arn}/*"
      },
      {
        Effect = "Allow",
        Action = [
          "s3:ListBucket"
        ],
        Resource = aws_s3_bucket.trigger_bucket.arn
      }
    ]
  })
}