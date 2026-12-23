output "role_arn" {
  description = "TaggingRole ARN in this target account."
  value       = aws_iam_role.tagging.arn
}
