output "aws_plan_role_arn" {
  description = "Set repo variable AWS_PLAN_ROLE_ARN to this."
  value       = aws_iam_role.github_plan.arn
}

output "aws_apply_role_arn" {
  description = "Set repo variable AWS_APPLY_ROLE_ARN to this."
  value       = aws_iam_role.github_apply.arn
}

output "target_a_tagging_role_arn" {
  description = "TaggingRole ARN in target A."
  value       = module.target_a.role_arn
}

output "target_b_tagging_role_arn" {
  description = "TaggingRole ARN in target B (null if disabled)."
  value       = var.enable_target_b ? module.target_b[0].role_arn : null
}
