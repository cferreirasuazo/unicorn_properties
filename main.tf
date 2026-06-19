terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.6"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
  }
}

provider "aws" {
  region = var.region
}

data "aws_caller_identity" "current" {}

# ─────────────────────────────────────────────
# Module: Namespaces (deploy once, all stages share these)
# ─────────────────────────────────────────────
module "namespaces" {
  source = "./modules/shared/namespaces"
}

# ─────────────────────────────────────────────
# Module: Images (deploy per stage)
# ─────────────────────────────────────────────
module "images" {
  source = "./modules/shared/images"

  stage          = var.stage
  aws_account_id = data.aws_caller_identity.current.account_id
  aws_region     = var.region
  common_tags    = local.common_tags
}

module "contracts_domain" {
  source              = "./modules/contracts/domain"
  stage               = var.stage
  contracts_namespace = module.namespaces.contracts_namespace_value
  log_retention_days  = var.log_retention_days
  is_prod             = var.is_prod
  common_tags         = local.common_tags
}

# ─────────────────────────────────────────────
# Module: Contracts Service (deploy per stage)
# ─────────────────────────────────────────────
module "contracts_service" {
  source = "./modules/contracts/service"

  stage                = var.stage
  contracts_namespace  = module.namespaces.contracts_namespace_value
  event_bus_name       = module.contracts_domain.event_bus_name
  event_bus_arn        = module.contracts_domain.event_bus_arn
  schema_registry_name = module.contracts_domain.schema_registry_name
  eventbridge_role_arn = module.contracts_domain.eventbridge_role_arn
  log_retention_days   = var.log_retention_days
  is_prod              = var.is_prod
  common_tags          = local.common_tags
}

# ─────────────────────────────────────────────
# Module: Approvals Domain (deploy per stage)
# ─────────────────────────────────────────────
module "approvals_domain" {
  source = "./modules/approvals/domain"

  stage               = var.stage
  approvals_namespace = module.namespaces.approvals_namespace_value
  log_retention_days  = var.log_retention_days
  is_prod             = var.is_prod
  common_tags         = local.common_tags
}

# ─────────────────────────────────────────────
# Module: Approvals Service (deploy per stage)
# ─────────────────────────────────────────────
module "approvals_service" {
  source = "./modules/approvals/service"

  stage               = var.stage
  approvals_namespace = module.namespaces.approvals_namespace_value
  contracts_namespace = module.namespaces.contracts_namespace_value
  web_namespace       = module.namespaces.web_namespace_value
  event_bus_name      = module.approvals_domain.event_bus_name
  event_bus_arn       = module.approvals_domain.event_bus_arn
  schema_registry_name = module.approvals_domain.schema_registry_name
  eventbridge_role_arn = module.approvals_domain.eventbridge_role_arn
  images_bucket_name  = module.images.images_bucket_name
  log_retention_days  = var.log_retention_days
  is_prod             = var.is_prod
  common_tags         = local.common_tags
}

# ─────────────────────────────────────────────
# Module: Web Domain (deploy per stage)
# ─────────────────────────────────────────────
module "web_domain" {
  source = "./modules/web/domain"

  stage              = var.stage
  web_namespace      = module.namespaces.web_namespace_value
  log_retention_days = var.log_retention_days
  is_prod            = var.is_prod
  common_tags        = local.common_tags
}

# ─────────────────────────────────────────────
# Module: Web Service (deploy per stage)
# ─────────────────────────────────────────────
module "web_service" {
  source = "./modules/web/service"

  stage                = var.stage
  web_namespace        = module.namespaces.web_namespace_value
  approvals_namespace  = module.namespaces.approvals_namespace_value
  contracts_namespace  = module.namespaces.contracts_namespace_value
  event_bus_name       = module.web_domain.event_bus_name
  event_bus_arn        = module.web_domain.event_bus_arn
  schema_registry_name = module.web_domain.schema_registry_name
  eventbridge_role_arn = module.web_domain.eventbridge_role_arn
  log_retention_days   = var.log_retention_days
  is_prod              = var.is_prod
  common_tags          = local.common_tags
}

# ─────────────────────────────────────────────
# Module: Subscriptions — bus-to-bus EventBridge rules
# ─────────────────────────────────────────────
module "subscriptions" {
  source = "./modules/subscriptions"

  stage               = var.stage
  contracts_namespace = module.namespaces.contracts_namespace_value
  approvals_namespace = module.namespaces.approvals_namespace_value
  web_namespace       = module.namespaces.web_namespace_value

  contracts_event_bus_arn = module.contracts_domain.event_bus_arn
  approvals_event_bus_arn = module.approvals_domain.event_bus_arn
  web_event_bus_arn       = module.web_domain.event_bus_arn

  approvals_eventbridge_role_arn = module.approvals_domain.eventbridge_role_arn
  web_eventbridge_role_arn       = module.web_domain.eventbridge_role_arn

  common_tags = local.common_tags
}
