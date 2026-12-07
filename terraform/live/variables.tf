variable "organization_arn" {
  description = "AWS Organization ARN; TGW and resolver rules are shared with it via RAM."
  type        = string
}

variable "account_ids" {
  description = "Account name as used in network.yaml -> AWS account id."
  type        = map(string)

  validation {
    condition     = alltrue([for k in ["network", "workload-prod", "workload-nonprod"] : contains(keys(var.account_ids), k)])
    error_message = "account_ids needs network, workload-prod and workload-nonprod."
  }
}

variable "deploy_role_name" {
  type    = string
  default = "network-deployer"
}

variable "endpoint_service_certificates" {
  description = "endpoint service name -> ACM certificate ARN for its ALB."
  type        = map(string)
}

variable "endpoint_service_principals" {
  description = "endpoint service name -> partner principals allowed to connect."
  type        = map(list(string))
  default     = {}
}
