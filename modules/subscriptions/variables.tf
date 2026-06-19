variable "stage" { type = string }

variable "contracts_namespace" { type = string }
variable "approvals_namespace" { type = string }
variable "web_namespace"       { type = string }

variable "contracts_event_bus_arn" { type = string }
variable "approvals_event_bus_arn" { type = string }
variable "web_event_bus_arn"       { type = string }

# EventBridge roles created by each domain module — used as the delivery role
# when forwarding events into that service's own bus.
variable "approvals_eventbridge_role_arn" { type = string }
variable "web_eventbridge_role_arn"       { type = string }

variable "common_tags" {
  type    = map(string)
  default = {}
}
