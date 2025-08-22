output "lambda_a_name" {
  description = "Name of Lambda A"
  value       = aws_lambda_function.lambda_a.function_name
}

output "lambda_b_name" {
  description = "Name of Lambda B"
  value       = aws_lambda_function.lambda_b.function_name
}

output "sqs_queue_url" {
  description = "Main SQS Queue URL"
  value       = aws_sqs_queue.main_queue.url
}

output "dynamodb_table_name" {
  description = "DynamoDB table name"
  value       = aws_dynamodb_table.lambda_table.name
}

output "sns_topic_arn" {
  description = "SNS Topic ARN for alarms"
  value       = aws_sns_topic.lambda_topic.arn
}