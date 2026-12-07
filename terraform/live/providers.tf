terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.70"
    }
  }

  # Partial config: terraform init -backend-config=backend.hcl
  backend "s3" {}
}

# One provider per account. Terraform runs with a CI identity that can assume
# a narrow deploy role in each account (multi-account strategy: workloads are
# separated by account, the network is owned by the network account).

provider "aws" {
  alias  = "network"
  region = local.net.region

  assume_role {
    role_arn     = "arn:aws:iam::${var.account_ids["network"]}:role/${var.deploy_role_name}"
    session_name = "terraform-network"
  }

  default_tags {
    tags = local.tags
  }
}

provider "aws" {
  alias  = "prod"
  region = local.net.region

  assume_role {
    role_arn     = "arn:aws:iam::${var.account_ids["workload-prod"]}:role/${var.deploy_role_name}"
    session_name = "terraform-network"
  }

  default_tags {
    tags = local.tags
  }
}

provider "aws" {
  alias  = "nonprod"
  region = local.net.region

  assume_role {
    role_arn     = "arn:aws:iam::${var.account_ids["workload-nonprod"]}:role/${var.deploy_role_name}"
    session_name = "terraform-network"
  }

  default_tags {
    tags = local.tags
  }
}
