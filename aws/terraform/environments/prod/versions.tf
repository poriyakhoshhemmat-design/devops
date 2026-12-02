# Provider and version pins for the production composition.
#
# Pinning the provider minor (not just ">= 5") is deliberate: the AWS provider ships
# breaking changes inside a major version more often than anyone would like, and a
# `tofu init` that silently upgrades the provider is how a plan becomes unreviewable.
terraform {
  required_version = ">= 1.8.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = var.region

  # Every resource gets the environment and owner tags, whether or not the module sets
  # them. Cost allocation and the "who owns this?" question both depend on it, and a
  # resource that escapes tagging is a resource nobody can attribute a bill to.
  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "opentofu"
      Repository  = "devops/aws"
    }
  }
}

# A second, aliased provider for the DR region. Only the resources that must exist there
# (KMS replicas, snapshot copies, the standby network) are created with it.
provider "aws" {
  alias  = "dr"
  region = var.dr_region

  default_tags {
    tags = {
      Project     = var.project
      Environment = "${var.environment}-dr"
      ManagedBy   = "opentofu"
      Repository  = "devops/aws"
    }
  }
}
