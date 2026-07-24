terraform {
  required_version = ">= 1.7"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region  = var.region
  profile = "render-admin" # SSO profile — no static keys anywhere

  default_tags {
    tags = {
      project    = "render-service"
      managed_by = "terraform"
    }
  }
}

# resolves the current account id at plan time (keeps it out of source)
data "aws_caller_identity" "current" {}
