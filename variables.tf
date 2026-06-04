variable "stage" {
  description = "Deployment stage (local | dev | prod)"
  type        = string
  default     = "local"
}

variable "region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "ap-southeast-2"
}
