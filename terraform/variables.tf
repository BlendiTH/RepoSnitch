variable "region" {
  description = "Learner Lab AWS region"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefix for resource names"
  type        = string
  default     = "RepoSnitch"
}

# network

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs (AZ1, AZ2)"
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24"]

  validation {
    condition     = length(var.public_subnet_cidrs) == 2
    error_message = "2 public subnet CIDRs are required (one per AZ)."
  }
}

variable "private_subnet_cidrs" {
  description = "Private subnet CIDRs (AZ1, AZ2)"
  type        = list(string)
  default     = ["10.0.11.0/24", "10.0.12.0/24"]

  validation {
    condition     = length(var.private_subnet_cidrs) == 2
    error_message = "2 private subnet CIDRs are required (one per AZ)."
  }
}

# ec2 config

variable "ec2_instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t2.micro"
}

variable "ssh_public_key_path" {
  description = "Path to the local SSH public key"
  type        = string
  default     = "~/.ssh/reposnitch-ec2.pub"
}

# discord notifier

variable "discord_secret_name" {
  description = "Secrets Manager name that holds the Discord webhook URL (value is set outside Terraform)"
  type        = string
  default     = "reposnitch/discord-webhook"
}

# database

variable "db_password" {
  description = "Master password for the RepoSnitch RDS PostgreSQL instance (pass via TF_VAR_db_password)"
  type        = string
  sensitive   = true
}
