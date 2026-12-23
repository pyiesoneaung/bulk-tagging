variable "role_name" {
  description = "TaggingRole name to create in this target account."
  type        = string
  default     = "TaggingRole"
}

variable "trusted_principal_arn" {
  description = "Only this principal may assume the role: the hub GitHub apply role ARN."
  type        = string
}

variable "tags" {
  description = "Tags for created resources."
  type        = map(string)
  default     = {}
}
