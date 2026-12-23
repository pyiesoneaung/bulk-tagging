# Safe EXAMPLE values so the first non-interactive CI plan has every
# required variable. EDIT every placeholder before the first real run.
aws_region              = "us-east-1"
hub_account_id          = "111111111111" # EDIT: hub account
github_org              = "pyiesoneaung" # EDIT: repo owner
github_repo             = "aws-tagging"  # EDIT: repo name
create_oidc_provider    = true           # false if GitHub OIDC provider already exists in hub
target_a_account_id     = "222222222222" # EDIT: target account A
target_b_account_id     = "333333333333" # EDIT: target account B
enable_target_b         = true
target_deploy_role_name = "OrganizationAccountAccessRole" # EDIT if different
tagging_role_name       = "TaggingRole"
state_bucket_name       = "my-tf-state-bucket" # EDIT: must match repo var TF_STATE_BUCKET

default_tags = {
  Environment = "prod"
  Owner       = "platform"
  ManagedBy   = "terraform"
}
