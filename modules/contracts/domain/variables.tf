variable "stage" { type = string }
variable "contracts_namespace" { type = string }
variable "log_retention_days" { type = number }
variable "is_prod" { type = bool }
variable "common_tags" {
  type    = map(string)
  default = {}
}
