output "images_bucket_name" {
  description = "S3 bucket name for property images"
  value       = aws_s3_bucket.images.bucket
}

output "images_bucket_arn" {
  description = "S3 bucket ARN for property images"
  value       = aws_s3_bucket.images.arn
}

output "images_bucket_ssm_param" {
  description = "SSM parameter name storing the images bucket name"
  value       = aws_ssm_parameter.images_bucket.name
}
