variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "alarm_email" {
  description = "Email address to receive CloudWatch alarm notifications"
  type        = string
  default     = "shekarr094@gmail.com"
}

variable "s3_bucket_name" {
  description = "Unique name for the S3 bucket"
  type        = string
  default     = "my-lambda-trigger-bucket-20250821"
}

variable "dynamodb_table_name" {
  description = "Unique name for the DynamoDB"
  type        = string
  default     = "data_table21"
}