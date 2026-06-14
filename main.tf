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
}

module "contracts_domain" {
  source              = "./modules/contracts/domain"
  stage               = var.stage
  contracts_namespace = module.namespaces.contracts_namespace_value
  log_retention_days  = 7
  is_prod             = false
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
}
