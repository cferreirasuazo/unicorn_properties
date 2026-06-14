variable "stage" {
  description = "Deployment stage (local | dev | prod)"
  type        = string
  default     = "local"
}

variable "region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "log_retention_days" {
  description = "CloudWatch log retention in days"
  type        = number
  default     = 3
}

variable "is_prod" {
  description = "true when stage == prod"
  type        = bool
  default     = false
}

