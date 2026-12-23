terraform {
  required_version = ">= 1.9, < 2.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Partial backend: bucket/key/region come from CI -backend-config
  # (repo variables TF_STATE_BUCKET / AWS_REGION) so no account-specific
  # values are hard-coded here. Bootstrap the bucket FIRST (README):
  # versioning + SSE + public access block + TLS-only policy.
  # use_lockfile = native S3 locking, no DynamoDB table needed.
  backend "s3" {
    key          = "aws-tagging/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
