variable "aws_region" {
  description = "Hub account region (OIDC/roles are global; used for provider + state)."
  type        = string
  default     = "us-east-1"
}

variable "hub_account_id" {
  description = "12-digit hub account ID: GitHub OIDC + plan/apply roles live here; script runs from here."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.hub_account_id))
    error_message = "hub_account_id must be 12 digits."
  }
}

variable "github_org" {
  description = "GitHub owner (user or org) of the tagging repo. EDIT ME."
  type        = string
}

variable "github_repo" {
  description = "GitHub repo name (no owner). EDIT ME. NOTE: newer repos may use immutable owner/repo IDs in the OIDC sub claim - check a failed assume-role log and adjust trust in main.tf if so."
  type        = string
}

variable "create_oidc_provider" {
  description = "true = create GitHub OIDC provider in hub; false = one already exists, look it up."
  type        = bool
  default     = true
}

variable "oidc_thumbprint" {
  description = "GitHub OIDC root CA thumbprint. Verify current value before first apply; AWS validates the JWKS endpoint."
  type        = string
  default     = "6938fd4d98bab03faadb97b34396831e3780aea1"
}

variable "target_a_account_id" {
  description = "12-digit target account A ID. EDIT ME."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.target_a_account_id))
    error_message = "target_a_account_id must be 12 digits."
  }
}

variable "target_b_account_id" {
  description = "12-digit target account B ID. EDIT ME (or set enable_target_b=false and remove its provider alias/module)."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.target_b_account_id))
    error_message = "target_b_account_id must be 12 digits."
  }
}

variable "enable_target_b" {
  description = "Create TaggingRole in target B. If false, also delete provider aws.target_b + module target_b (aliases cannot be dynamic)."
  type        = bool
  default     = true
}

variable "target_deploy_role_name" {
  description = "PRE-EXISTING role in each target account that Terraform assumes to create TaggingRole (e.g. OrganizationAccountAccessRole). Must trust the hub apply/plan roles. Bootstrap item - Terraform cannot create this for itself."
  type        = string
  default     = "OrganizationAccountAccessRole"
}

variable "tagging_role_name" {
  description = "Role name created in each target account; script assumes it (ROLE_NAME env must match)."
  type        = string
  default     = "TaggingRole"
}

variable "state_bucket_name" {
  description = "S3 bucket holding Terraform state (created in bootstrap, NOT by this config). Used to scope plan/apply state permissions."
  type        = string
}

variable "default_tags" {
  description = "Tags on Terraform-created IAM resources."
  type        = map(string)
  default = {
    Environment = "prod"
    Owner       = "platform"
    ManagedBy   = "terraform"
  }
}
