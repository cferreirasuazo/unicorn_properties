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
# Equivalent to: uni-prop-namespaces.yaml
# ─────────────────────────────────────────────
module "namespaces" {
  source = "./modules/shared/namespaces"
}

# ─────────────────────────────────────────────
# Module: Images (deploy per stage)
# Equivalent to: uni-prop-images.yaml
# ─────────────────────────────────────────────
module "images" {
  source = "./modules/shared/images"

  stage          = var.stage
  aws_account_id = data.aws_caller_identity.current.account_id
  aws_region     = var.region
}

module "contracts" {
  source              = "./modules/contracts/domain"
  stage               = var.stage
  contracts_namespace = module.namespaces.contracts_namespace_value
  log_retention_days  = 7
  is_prod             = false


}
