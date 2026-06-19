variable "stage" {
  description = "Deployment stage"
  type        = string
  default     = "local"

  validation {
    condition     = contains(["local", "dev", "prod"], var.stage)
    error_message = "Stage must be one of: local, dev, prod."
  }
}

variable "aws_account_id" {
  description = "AWS account ID (used for unique bucket naming)"
  type        = string
}

variable "aws_region" {
  description = "AWS region (used for unique bucket naming)"
  type        = string
}

variable "common_tags" {
  description = "Common tags applied to all resources"
  type        = map(string)
  default     = {}
}
