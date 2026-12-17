# --------------------------------------------------
# Variables
# --------------------------------------------------

variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "prod"
}

variable "vpc_cidr" {
  description = "VPC CIDR block"
  type        = string
  default     = "10.0.0.0/16"
}

variable "availability_zone" {
  description = "Single availability zone"
  type        = string
  default     = "us-east-1a"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t4g.xlarge"
}

variable "instance_arch" {
  description = "Instance architecture: arm64 or x86_64"
  type        = string
  default     = "arm64"
}

variable "root_volume_size" {
  description = "Root EBS volume size in GB"
  type        = number
  default     = 50
}

variable "ssh_public_key" {
  description = "SSH public key for instance access"
  type        = string
  default     = ""
}

variable "ssh_allowed_cidrs" {
  description = "CIDR blocks allowed SSH access. Empty (default) opens no SSH port."
  type        = list(string)
  default     = []
}

variable "allowed_cidrs" {
  description = "CIDR blocks allowed HTTP/HTTPS access. Empty (default) keeps access inside the VPC CIDR."
  type        = list(string)
  default     = []
}

variable "allow_internet_open_http" {
  description = "Allow a range wider than /8 (such as 0.0.0.0/0) in allowed_cidrs. DANGER: it opens the VM's web page and its /v1 route to a large part of the internet, over plain HTTP. Default false."
  type        = bool
  default     = false
}

variable "dns_firewall_rule_group_id" {
  description = "Optional Route 53 Resolver DNS Firewall rule group ID (rslvr-frg-...) from your account to attach to the VPC. Empty (default) attaches none."
  type        = string
  default     = ""
}

variable "api_bearer_token" {
  description = "API bearer token"
  type        = string
  sensitive   = true
}

variable "github_token" {
  description = "GitHub personal access token"
  type        = string
  sensitive   = true
  default     = ""
}

variable "anthropic_api_key" {
  description = "Anthropic API key (leave empty if using Bedrock)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "use_bedrock" {
  description = "Use AWS Bedrock for LLM access"
  type        = bool
  default     = false
}
