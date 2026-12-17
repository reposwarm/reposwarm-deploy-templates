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

# --- Networking ---

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "availability_zones" {
  description = "List of availability zones"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b", "us-east-1c"]
}

variable "public_subnet_cidrs" {
  description = "CIDR blocks for public subnets"
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
}

variable "private_subnet_cidrs" {
  description = "CIDR blocks for private subnets"
  type        = list(string)
  default     = ["10.0.10.0/24", "10.0.11.0/24", "10.0.12.0/24"]
}

# --- EKS ---

variable "kubernetes_version" {
  description = "Kubernetes version for EKS. EKS upgrades one minor version per apply."
  type        = string
  default     = "1.37"
}

# No default on purpose: Terraform's helm/kubernetes providers talk to this
# endpoint, so a private-only endpoint ([]) works only when Terraform runs
# inside the VPC (bastion, VPN). Typical value: ["YOUR.PUBLIC.IP/32"].
variable "cluster_public_access_cidrs" {
  description = "CIDR blocks allowed to reach the EKS API endpoint from the internet. [] makes the endpoint private (VPC only)."
  type        = list(string)

  validation {
    condition     = alltrue([for c in var.cluster_public_access_cidrs : can(cidrhost(c, 0))])
    error_message = "Each entry must be a CIDR block, for example 203.0.113.7/32."
  }
}

variable "node_ami_type" {
  description = "AMI type for the managed node group. EKS ships no AL2 AMIs after Kubernetes 1.32; existing AL2 clusters can set AL2_ARM_64 to keep their nodes until they migrate."
  type        = string
  default     = "AL2023_ARM_64_STANDARD"
}

variable "node_instance_types" {
  description = "Instance types for the managed node group"
  type        = list(string)
  default     = ["t4g.large"]
}

variable "node_desired_size" {
  description = "Desired number of nodes"
  type        = number
  default     = 3
}

variable "node_min_size" {
  description = "Minimum number of nodes"
  type        = number
  default     = 2
}

variable "node_max_size" {
  description = "Maximum number of nodes"
  type        = number
  default     = 6
}

variable "node_disk_size" {
  description = "Disk size in GB for worker nodes"
  type        = number
  default     = 50
}

# --- DynamoDB ---

variable "dynamodb_billing_mode" {
  description = "DynamoDB billing mode: PROVISIONED or PAY_PER_REQUEST"
  type        = string
  default     = "PAY_PER_REQUEST"
}

variable "dynamodb_read_capacity" {
  description = "DynamoDB read capacity (only used if billing_mode is PROVISIONED)"
  type        = number
  default     = 5
}

variable "dynamodb_write_capacity" {
  description = "DynamoDB write capacity (only used if billing_mode is PROVISIONED)"
  type        = number
  default     = 5
}

# --- Helm Values ---

variable "helm_chart_path" {
  description = "Path to the RepoSwarm Helm chart (relative to module root)"
  type        = string
  default     = "../../helm/reposwarm"
}

variable "helm_values_file" {
  description = "Path to custom Helm values file. Has no effect yet: the Helm release does not read it."
  type        = string
  default     = ""
}

# --- Secrets ---

variable "api_bearer_token" {
  description = "Bearer token for API authentication"
  type        = string
  sensitive   = true
}

variable "github_token" {
  description = "GitHub personal access token"
  type        = string
  sensitive   = true
  default     = ""
}

variable "gitlab_token" {
  description = "GitLab personal access token"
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

# --- RDS ---

variable "rds_instance_class" {
  description = "RDS instance class for Temporal Postgres"
  type        = string
  default     = "db.t4g.medium"
}

variable "rds_allocated_storage" {
  description = "RDS allocated storage in GB"
  type        = number
  default     = 20
}

variable "allowed_cidrs" {
  description = "CIDR blocks allowed to access services. Has no effect yet: this template creates no Ingress and no load balancer."
  type        = list(string)
  default     = []
}
