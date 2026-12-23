terraform {
  required_version = ">= 1.9, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# TaggingRole in ONE target account. Trusted only by the hub apply role.
# Least privilege: tagging APIs + IAM user/role tagging + service-level
# tagging permissions TagResources checks per resource type.
# Remove services you do not tag.
data "aws_iam_policy_document" "assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = [var.trusted_principal_arn]
    }
  }
}

#checkov:skip=CKV_AWS_355:TagResources/service tagging APIs do not support resource-level scoping for arbitrary existing resources; actions are tag-only.
#checkov:skip=CKV_AWS_290:Write actions are tag/untag only, required for the tagging job.
data "aws_iam_policy_document" "tagging" {
  statement {
    sid    = "TaggingApi"
    effect = "Allow"
    actions = [
      "tag:GetResources",
      "tag:TagResources",
      "tag:UntagResources",
    ]
    resources = ["*"]
  }

  statement {
    sid    = "IamUserRoleTagging"
    effect = "Allow"
    actions = [
      "iam:ListUserTags",
      "iam:TagUser",
      "iam:UntagUser",
      "iam:ListRoleTags",
      "iam:TagRole",
      "iam:UntagRole",
    ]
    resources = [
      "arn:aws:iam::*:user/*",
      "arn:aws:iam::*:role/*",
    ]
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

resource "aws_iam_role" "tagging" {
  name                 = var.role_name
  description          = "Assumed from hub GitHub apply role to bulk-tag resources."
  max_session_duration = 3600
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  tags                 = var.tags
}

resource "aws_iam_role_policy" "tagging" {
  name   = "TaggingPolicy"
  role   = aws_iam_role.tagging.id
  policy = data.aws_iam_policy_document.tagging.json
}
