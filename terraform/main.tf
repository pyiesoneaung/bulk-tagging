# ============================================================
# Hub: GitHub OIDC provider + plan (read-only) / apply roles.
# Targets: TaggingRole per account (modules/tagging-role).
#
# HONEST LIMIT: Terraform has no generic resource to tag arbitrary
# EXISTING resources (SG / IAM user / role / EC2 / S3 across accounts
# and regions). Terraform provisions the identities; the bash script
# (scripts/tag_multi.sh, run by GitHub Actions) does the tagging.
# ============================================================

locals {
  repo_slug = "${var.github_org}/${var.github_repo}"
  # Exact OIDC subject claims. A job referencing an environment presents
  # the environment claim INSTEAD of the branch claim.
  plan_sub  = "repo:${local.repo_slug}:pull_request"
  apply_sub = "repo:${local.repo_slug}:environment:prod"

  target_tagging_role_arns = [
    "arn:aws:iam::${var.target_a_account_id}:role/${var.tagging_role_name}",
    "arn:aws:iam::${var.target_b_account_id}:role/${var.tagging_role_name}",
  ]
  target_deploy_role_arns = [
    "arn:aws:iam::${var.target_a_account_id}:role/${var.target_deploy_role_name}",
    "arn:aws:iam::${var.target_b_account_id}:role/${var.target_deploy_role_name}",
  ]
  state_bucket_arn = "arn:aws:s3:::${var.state_bucket_name}"
  state_object_arn = "arn:aws:s3:::${var.state_bucket_name}/aws-tagging/*"
}

# ---------- GitHub OIDC provider (hub) ----------
resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 1 : 0

  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [var.oidc_thumbprint]
  tags            = var.default_tags
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 0 : 1
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  oidc_provider_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
}

# ---------- Trust policies: exact sub + aud, no wildcards ----------
data "aws_iam_policy_document" "plan_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.plan_sub]
    }
  }
}

data "aws_iam_policy_document" "apply_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.apply_sub]
    }
  }
}

# ---------- Shared tagging permissions (hub resources) ----------
#checkov:skip=CKV_AWS_355:TagResources/service tagging APIs do not support resource-level scoping for arbitrary existing resources; actions are tag-only.
#checkov:skip=CKV_AWS_290:Write actions are tag/untag only, required for the tagging job.
data "aws_iam_policy_document" "tagging_write" {
  statement {
    sid       = "TaggingApi"
    effect    = "Allow"
    actions   = ["tag:GetResources", "tag:TagResources", "tag:UntagResources"]
    resources = ["*"]
  }
  statement {
    sid    = "IamUserRoleTagging"
    effect = "Allow"
    actions = [
      "iam:ListUserTags", "iam:TagUser", "iam:UntagUser",
      "iam:ListRoleTags", "iam:TagRole", "iam:UntagRole",
    ]
    resources = ["arn:aws:iam::*:user/*", "arn:aws:iam::*:role/*"]
  }
  statement {
    sid    = "ServiceTagging"
    effect = "Allow"
    actions = [
      "ec2:CreateTags", "ec2:DeleteTags", "ec2:DescribeTags",
      "s3:GetBucketTagging", "s3:PutBucketTagging",
      "lambda:TagResource", "lambda:UntagResource", "lambda:ListTags",
      "rds:AddTagsToResource", "rds:RemoveTagsFromResource", "rds:ListTagsForResource",
      "eks:TagResource", "eks:UntagResource", "eks:ListTagsForResource",
      "elasticloadbalancing:AddTags", "elasticloadbalancing:RemoveTags", "elasticloadbalancing:DescribeTags",
      "kms:TagResource", "kms:UntagResource", "kms:ListResourceTags",
      "dynamodb:TagResource", "dynamodb:UntagResource", "dynamodb:ListTagsOfResource",
      "sqs:TagQueue", "sqs:UntagQueue", "sqs:ListQueueTags",
      "sns:TagResource", "sns:UntagResource", "sns:ListTagsForResource",
    ]
    resources = ["*"]
  }
}

data "aws_iam_policy_document" "tagging_read" {
  statement {
    sid       = "TaggingRead"
    effect    = "Allow"
    actions   = ["tag:GetResources", "ec2:DescribeTags", "s3:GetBucketTagging"]
    resources = ["*"]
  }
  statement {
    sid       = "IamTagRead"
    effect    = "Allow"
    actions   = ["iam:ListUserTags", "iam:ListRoleTags", "iam:GetRole", "iam:GetRolePolicy", "iam:ListRolePolicies", "iam:GetOpenIDConnectProvider"]
    resources = ["*"]
  }
}

# ---------- Plan role: PRs only, read-only ----------
resource "aws_iam_role" "github_plan" {
  name                 = "github-tagging-plan"
  description          = "GitHub Actions PR plan + tagging dry-run. Read-only."
  max_session_duration = 3600
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  tags                 = var.default_tags
}

data "aws_iam_policy_document" "plan" {
  source_policy_documents = [data.aws_iam_policy_document.tagging_read.json]

  statement {
    sid       = "StateRead"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket_arn]
  }
  statement {
    sid       = "StateObjectsReadAndLock"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [local.state_object_arn] # state read + .tflock write for plan locking
  }
  statement {
    sid       = "AssumeTargetDeployRolesForRefresh"
    effect    = "Allow"
    actions   = ["sts:AssumeRole"]
    resources = local.target_deploy_role_arns
  }
}

resource "aws_iam_role_policy" "github_plan" {
  name   = "TaggingPlanPolicy"
  role   = aws_iam_role.github_plan.id
  policy = data.aws_iam_policy_document.plan.json
}

# ---------- Apply role: prod environment only ----------
resource "aws_iam_role" "github_apply" {
  name                 = "github-tagging-apply"
  description          = "GitHub Actions apply (prod environment) + bulk tagging run."
  max_session_duration = 3600
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  tags                 = var.default_tags
}

data "aws_iam_policy_document" "apply" {
  source_policy_documents = [data.aws_iam_policy_document.tagging_write.json]

  statement {
    sid       = "AssumeTargetTaggingAndDeployRoles"
    effect    = "Allow"
    actions   = ["sts:AssumeRole"]
    resources = concat(local.target_tagging_role_arns, local.target_deploy_role_arns)
  }
  statement {
    sid       = "StateReadWrite"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket_arn]
  }
  statement {
    sid       = "StateObjects"
    effect    = "Allow"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [local.state_object_arn]
  }
  # Terraform manages only its own IAM objects in the hub.
  statement {
    sid    = "ManageOwnIamRoles"
    effect = "Allow"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:UpdateRole",
      "iam:UpdateAssumeRolePolicy", "iam:TagRole", "iam:UntagRole",
      "iam:ListRoleTags", "iam:PutRolePolicy", "iam:DeleteRolePolicy",
      "iam:GetRolePolicy", "iam:ListRolePolicies",
    ]
    resources = [
      "arn:aws:iam::${var.hub_account_id}:role/github-tagging-*",
    ]
  }
  statement {
    sid    = "ManageOidcProvider"
    effect = "Allow"
    actions = [
      "iam:CreateOpenIDConnectProvider", "iam:DeleteOpenIDConnectProvider",
      "iam:GetOpenIDConnectProvider", "iam:TagOpenIDConnectProvider",
      "iam:UntagOpenIDConnectProvider",
    ]
    resources = ["arn:aws:iam::${var.hub_account_id}:oidc-provider/token.actions.githubusercontent.com"]
  }
}

resource "aws_iam_role_policy" "github_apply" {
  name   = "TaggingApplyPolicy"
  role   = aws_iam_role.github_apply.id
  policy = data.aws_iam_policy_document.apply.json
}

# ---------- TaggingRole in each target account ----------
module "target_a" {
  source = "./modules/tagging-role"
  providers = {
    aws = aws.target_a
  }
  role_name             = var.tagging_role_name
  trusted_principal_arn = aws_iam_role.github_apply.arn
  tags                  = var.default_tags
}

module "target_b" {
  count  = var.enable_target_b ? 1 : 0
  source = "./modules/tagging-role"
  providers = {
    aws = aws.target_b
  }
  role_name             = var.tagging_role_name
  trusted_principal_arn = aws_iam_role.github_apply.arn
  tags                  = var.default_tags
}
