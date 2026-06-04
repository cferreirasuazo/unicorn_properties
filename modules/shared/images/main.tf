locals {
  common_tags = {
    stage   = var.stage
    project = "AWS Serverless Developer Experience"
    service = "Unicorn Base Infrastructure"
  }
}

# ─────────────────────────────────────────────
# S3 Bucket for property images
# ─────────────────────────────────────────────
resource "aws_s3_bucket" "images" {
  bucket        = "uni-prop-${var.stage}-images-${var.aws_account_id}-${var.aws_region}"
  force_destroy = true # Allows Terraform destroy to empty and delete the bucket

  tags = local.common_tags
}

# ─────────────────────────────────────────────
# SSM Parameter pointing to the bucket name
# ─────────────────────────────────────────────
resource "aws_ssm_parameter" "images_bucket" {
  name  = "/uni-prop/${var.stage}/ImagesBucket"
  type  = "String"
  value = aws_s3_bucket.images.bucket

  tags = local.common_tags
}

# ─────────────────────────────────────────────
# IAM role for the image-upload Lambda
# ─────────────────────────────────────────────
resource "aws_iam_role" "image_upload_lambda" {
  name = "uni-prop-${var.stage}-image-upload-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.image_upload_lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "s3_crud" {
  name = "uni-prop-${var.stage}-image-upload-s3"
  role = aws_iam_role.image_upload_lambda.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "S3CrudPolicy"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:ListBucket"
        ]
        Resource = [
          aws_s3_bucket.images.arn,
          "${aws_s3_bucket.images.arn}/*"
        ]
      },
      {
        Sid      = "S3DeleteBucketPolicy"
        Effect   = "Allow"
        Action   = ["s3:DeleteBucket"]
        Resource = aws_s3_bucket.images.arn
      }
    ]
  })
}

# # ─────────────────────────────────────────────
# # Lambda function — seeds property images into S3
# # (equivalent to the SAM ImageUploadFunction + Custom::ImageUpload)
# # ─────────────────────────────────────────────
# data "archive_file" "image_upload" {
#   type = "zip"

#   source {
#     content  = <<-PYTHON
#       import os
#       import zipfile
#       from urllib.request import urlopen
#       import boto3

#       zip_file_name = 'property_images.zip'
#       url = f"https://aws-serverless-developer-experience-workshop-assets.s3.amazonaws.com/property_images/{zip_file_name}"
#       temp_zip = f"/tmp/{zip_file_name}"

#       s3 = boto3.resource('s3')

#       def lambda_handler(event, context):
#           bucket_name = os.environ['DESTINATION_BUCKET']
#           bucket = s3.Bucket(bucket_name)

#           print(f"Downloading {url} -> {temp_zip}")
#           with open(temp_zip, 'wb') as f:
#               f.write(urlopen(url).read())

#           print("Extracting zip...")
#           with zipfile.ZipFile(temp_zip, 'r') as z:
#               z.extractall('/tmp')

#           for root, _, files in os.walk('/tmp/property_images'):
#               for file in files:
#                   local_path = os.path.join(root, file)
#                   s3_key = f"property_images/{file}"
#                   print(f"Uploading {local_path} -> s3://{bucket_name}/{s3_key}")
#                   bucket.upload_file(local_path, s3_key)

#           print("Done.")
#           return {"status": "ok"}
#     PYTHON
#     filename = "index.py"
#   }

#   output_path = "${path.module}/image_upload_lambda.zip"
# }

# resource "aws_lambda_function" "image_upload" {
#   function_name    = "uni-prop-${var.stage}-image-upload"
#   role             = aws_iam_role.image_upload_lambda.arn
#   runtime          = "python3.13"
#   handler          = "index.lambda_handler"
#   timeout          = 15
#   memory_size      = 512
#   filename         = data.archive_file.image_upload.output_path
#   source_code_hash = data.archive_file.image_upload.output_base64sha256

#   architectures = ["arm64"]

#   environment {
#     variables = {
#       DESTINATION_BUCKET = aws_s3_bucket.images.bucket
#     }
#   }

#   tags = local.common_tags
# }

# resource "aws_cloudwatch_log_group" "image_upload" {
#   name              = "/aws/lambda/${aws_lambda_function.image_upload.function_name}"
#   retention_in_days = 14
# }

# # ─────────────────────────────────────────────
# # Invoke the Lambda once on apply to seed images
# # (replaces the SAM Custom::ImageUpload resource)
# # ─────────────────────────────────────────────
# resource "terraform_data" "invoke_image_upload" {
#   depends_on = [
#     aws_lambda_function.image_upload,
#     aws_s3_bucket.images,
#     aws_iam_role_policy.s3_crud
#   ]

#   # Re-run if the bucket or function changes
#   triggers_replace = [
#     aws_s3_bucket.images.bucket,
#     aws_lambda_function.image_upload.source_code_hash
#   ]

#   provisioner "local-exec" {
#     command = <<-CMD
#       aws lambda invoke \
#         --function-name ${aws_lambda_function.image_upload.function_name} \
#         --region ${var.aws_region} \
#         --payload '{}' \
#         /tmp/uni-prop-image-upload-response.json && \
#       cat /tmp/uni-prop-image-upload-response.json
#     CMD
#   }
# }
