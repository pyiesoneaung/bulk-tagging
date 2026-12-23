# Hub account: GitHub OIDC provider + plan/apply roles.
# Credentials come from GitHub Actions OIDC (or your local profile for bootstrap).
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = var.default_tags
  }
}

# Target accounts: provider aliases cannot be created dynamically from a
# map, so each target is explicit. To add account C: copy an alias block
# (aws.target_c), add variables, copy a module block in main.tf.
# Each alias assumes a PRE-EXISTING deploy role in that account
# (var.target_deploy_role_name) - see README bootstrap.
provider "aws" {
  alias  = "target_a"
  region = var.aws_region

  assume_role {
    role_arn     = "arn:aws:iam::${var.target_a_account_id}:role/${var.target_deploy_role_name}"
    session_name = "terraform-tagging"
  }

  default_tags {
    tags = var.default_tags
  }
}

provider "aws" {
  alias  = "target_b"
  region = var.aws_region

  assume_role {
    role_arn     = "arn:aws:iam::${var.target_b_account_id}:role/${var.target_deploy_role_name}"
    session_name = "terraform-tagging"
  }

  default_tags {
    tags = var.default_tags
  }
}
