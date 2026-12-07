# Expose an internal HTTPS service to partner accounts over PrivateLink.
#
#   partner VPC endpoint -> NLB (TCP 443) -> internal ALB (HTTPS 443) -> service
#
# PrivateLink endpoint services only front NLBs (or GWLBs), so to keep L7
# routing, TLS policy and header checks we put the NLB in front of an ALB.
# Partners never route into our VPC: they get an ENI in theirs, and overlapping
# CIDRs on their side do not matter.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.40, < 6.0"
    }
  }
}

variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "certificate_arn" {
  description = "ACM certificate for the ALB listener."
  type        = string
}

variable "allowed_principals" {
  description = "IAM principals (account root ARNs) allowed to create endpoints."
  type        = list(string)
  default     = []
}

variable "acceptance_required" {
  description = "Require a human/automation decision for each new endpoint connection."
  type        = bool
  default     = true
}

variable "deletion_protection" {
  type    = bool
  default = true
}

variable "tags" {
  type    = map(string)
  default = {}
}

resource "aws_security_group" "alb" {
  name_prefix = "${var.name}-alb-"
  description = "Internal ALB behind the PrivateLink NLB"
  vpc_id      = var.vpc_id
  tags        = var.tags

  lifecycle {
    create_before_destroy = true
  }
}

# The NLB has no security group here, so traffic reaching the ALB keeps the
# NLB's private IPs as source: allowing the VPC CIDR covers them.
resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from the PrivateLink NLB"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.vpc_cidr
}

resource "aws_vpc_security_group_egress_rule" "alb_to_targets" {
  security_group_id = aws_security_group.alb.id
  description       = "To service targets inside the VPC"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.vpc_cidr
}

resource "aws_lb" "alb" {
  name                       = substr("${var.name}-alb", 0, 32)
  internal                   = true
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.alb.id]
  subnets                    = var.subnet_ids
  drop_invalid_header_fields = true
  enable_deletion_protection = var.deletion_protection
  tags                       = var.tags
}

resource "aws_lb_listener" "alb_https" {
  load_balancer_arn = aws_lb.alb.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  # Placeholder until the Fargate service's target group is attached.
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "application/json"
      message_body = "{\"status\":\"ok\"}"
      status_code  = "200"
    }
  }
}

resource "aws_lb" "nlb" {
  name                             = substr("${var.name}-nlb", 0, 32)
  internal                         = true
  load_balancer_type               = "network"
  subnets                          = var.subnet_ids
  enable_cross_zone_load_balancing = true
  enable_deletion_protection       = var.deletion_protection
  tags                             = var.tags
}

resource "aws_lb_target_group" "alb" {
  name        = substr("${var.name}-alb-tg", 0, 32)
  target_type = "alb"
  port        = 443
  protocol    = "TCP"
  vpc_id      = var.vpc_id
  tags        = var.tags

  health_check {
    protocol = "HTTPS"
    path     = "/"
    port     = "443"
  }
}

resource "aws_lb_target_group_attachment" "alb" {
  target_group_arn = aws_lb_target_group.alb.arn
  target_id        = aws_lb.alb.arn
  port             = 443
  depends_on       = [aws_lb_listener.alb_https]
}

resource "aws_lb_listener" "nlb" {
  load_balancer_arn = aws_lb.nlb.arn
  port              = 443
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.alb.arn
  }
}

resource "aws_vpc_endpoint_service" "this" {
  acceptance_required        = var.acceptance_required
  network_load_balancer_arns = [aws_lb.nlb.arn]
  supported_ip_address_types = ["ipv4"]
  tags                       = merge(var.tags, { Name = var.name })
}

resource "aws_vpc_endpoint_service_allowed_principal" "this" {
  for_each                = toset(var.allowed_principals)
  vpc_endpoint_service_id = aws_vpc_endpoint_service.this.id
  principal_arn           = each.value
}

output "service_id" {
  value = aws_vpc_endpoint_service.this.id
}

output "service_name" {
  description = "Give this to the partner; they create an interface endpoint for it."
  value       = aws_vpc_endpoint_service.this.service_name
}

output "alb_arn" {
  value = aws_lb.alb.arn
}
