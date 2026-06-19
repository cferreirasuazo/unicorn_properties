variable "stage" { type = string }
variable "approvals_namespace" { type = string }
variable "contracts_namespace" { type = string }
variable "web_namespace" { type = string }
variable "log_retention_days" { type = number }
variable "is_prod" { type = bool }

variable "event_bus_name" { type = string }
variable "event_bus_arn" { type = string }
variable "schema_registry_name" { type = string }
variable "eventbridge_role_arn" { type = string }
variable "images_bucket_name" { type = string }

variable "common_tags" {
  type    = map(string)
  default = {}
}
