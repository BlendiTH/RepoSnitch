terraform {
  required_version = ">= 1.5.0"

  required_providers {
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = var.project_name
      ManagedBy = "Terraform"
    }
  }
}

# retrieve available availability zones
data "aws_availability_zones" "available" {
  state = "available"
}

# current aws account identity
data "aws_caller_identity" "current" {}

# latest amazon linux 23 ami
data "aws_ssm_parameter" "amazon_linux_2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

locals {
  az_count = 2
  azs      = slice(data.aws_availability_zones.available.names, 0, local.az_count)
}

# main VPC
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.project_name}-vpc"
  }
}

# Internet Gateway
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-igw"
  }
}

# public subnets
resource "aws_subnet" "public" {
  count = local.az_count

  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "${var.project_name}-public-${local.azs[count.index]}"
    Tier = "Public"
  }
}

# private subnets
resource "aws_subnet" "private" {
  count = local.az_count

  vpc_id            = aws_vpc.main.id
  cidr_block        = var.private_subnet_cidrs[count.index]
  availability_zone = local.azs[count.index]

  tags = {
    Name = "${var.project_name}-private-${local.azs[count.index]}"
    Tier = "Private"
  }
}

# public route table
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "${var.project_name}-public-rt"
  }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-private-rt"
  }
}

# associate public subnets
resource "aws_route_table_association" "public" {
  count = local.az_count

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# associate private subnets
resource "aws_route_table_association" "private" {
  count = local.az_count

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# place the NAT Gateway in a public subnet for private instances outbound access

resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "${var.project_name}-nat-eip"
    Tier = "Public"
  }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  depends_on = [aws_internet_gateway.main]

  tags = {
    Name = "${var.project_name}-nat"
    Tier = "Public"
  }
}

resource "aws_route" "private_internet" {
  route_table_id         = aws_route_table.private.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main.id
}

# firewall rules

locals {
  allowed_tcp_ports = {
    ssh   = 22
    https = 443
  }

  private_ingress_rules = {
    for rule in setproduct(var.public_subnet_cidrs, [22, 80, 443]) :
    "${rule[0]}-${rule[1]}" => {
      cidr = rule[0]
      port = rule[1]
    }
  }
}

# public security group
resource "aws_security_group" "public" {
  name        = "${var.project_name}-public-sg"
  description = "Allow SSH, HTTP and HTTPS from the internet"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-public-sg"
    Tier = "Public"
  }
}

resource "aws_security_group" "alb" {
  name        = "${var.project_name}-alb-sg"
  description = "Allow HTTP from the internet to the application load balancer"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-alb-sg"
    Tier = "Public"
  }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
  description       = "Allow HTTP from the internet"
}

resource "aws_vpc_security_group_egress_rule" "alb" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Allow outbound traffic for ALB health checks"
}

resource "aws_vpc_security_group_ingress_rule" "public_from_alb_http" {
  security_group_id            = aws_security_group.public.id
  referenced_security_group_id = aws_security_group.alb.id
  from_port                    = 80
  to_port                      = 80
  ip_protocol                  = "tcp"
  description                  = "Allow HTTP only from the ALB"
}

# public inbound rules
resource "aws_vpc_security_group_ingress_rule" "public" {
  for_each = local.allowed_tcp_ports

  security_group_id = aws_security_group.public.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = each.value
  to_port           = each.value
  ip_protocol       = "tcp"
  description       = "Allow ${upper(each.key)} from the internet"
}

# public outbound rule
resource "aws_vpc_security_group_egress_rule" "public" {
  security_group_id = aws_security_group.public.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Allow all outbound traffic"
}

# private security group
resource "aws_security_group" "private" {
  name        = "${var.project_name}-private-sg"
  description = "Allow SSH, HTTP and HTTPS from public subnets only"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-private-sg"
    Tier = "Private"
  }
}

# private inbound rules
resource "aws_vpc_security_group_ingress_rule" "private" {
  for_each = local.private_ingress_rules

  security_group_id = aws_security_group.private.id
  cidr_ipv4         = each.value.cidr
  from_port         = each.value.port
  to_port           = each.value.port
  ip_protocol       = "tcp"
  description       = "Allow TCP ${each.value.port} from public subnet ${each.value.cidr}"
}

# private outbound rule
resource "aws_vpc_security_group_egress_rule" "private" {
  security_group_id = aws_security_group.private.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Allow all outbound traffic"
}

# ec2 instance

# upload public ssh key to aws
resource "aws_key_pair" "reposnitch" {
  key_name   = "${var.project_name}-ec2-key"
  public_key = file(pathexpand(var.ssh_public_key_path))

  tags = {
    Name = "${var.project_name}-ec2-key"
  }
}

# public ec2 instance
resource "aws_instance" "public" {
  ami                         = "ami-09bf9dfeeb1e9adbc" # preserves existing RepoSnitch instance AMI
  instance_type               = var.ec2_instance_type
  subnet_id                   = aws_subnet.public[0].id
  vpc_security_group_ids      = [aws_security_group.public.id]
  associate_public_ip_address = true
  key_name                    = aws_key_pair.reposnitch.key_name
  iam_instance_profile        = "LabInstanceProfile"

  # require imdsv2 for instance metadata access
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = {
    Name = "${var.project_name}-ec2"
    Tier = "Public"
  }
}

# private VM uses SSM access and the S3 backed application bootstrap

resource "aws_instance" "private" {
  ami                         = "ami-09bf9dfeeb1e9adbc"
  instance_type               = var.ec2_instance_type
  subnet_id                   = aws_subnet.private[0].id
  vpc_security_group_ids      = [aws_security_group.private.id]
  associate_public_ip_address = false
  key_name                    = aws_key_pair.reposnitch.key_name
  iam_instance_profile        = "LabInstanceProfile"
  user_data                   = file("${path.module}/scripts/ec2-bootstrap.sh")

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = {
    Name = "${var.project_name}-private-ec2"
    Tier = "Private"
  }

  depends_on = [aws_route.private_internet]
}

# s3 object storage

locals {
  public_bucket_name  = "${lower(var.project_name)}-public-${data.aws_caller_identity.current.account_id}-${var.region}"
  private_bucket_name = "${lower(var.project_name)}-protected-${data.aws_caller_identity.current.account_id}-${var.region}"
}

resource "terraform_data" "s3_buckets" {
  input = {
    public_bucket  = local.public_bucket_name
    private_bucket = local.private_bucket_name
    region         = var.region
    project_name   = var.project_name
  }

  # create buckets
  provisioner "local-exec" {
    interpreter = [
      "powershell.exe",
      "-NoProfile",
      "-ExecutionPolicy",
      "Bypass",
      "-File"
    ]

    command = "${path.module}/scripts/s3-buckets-create.ps1"

    environment = {
      PUBLIC_BUCKET      = self.input.public_bucket
      PRIVATE_BUCKET     = self.input.private_bucket
      AWS_DEFAULT_REGION = self.input.region
      PROJECT_NAME       = self.input.project_name
    }
  }

  # delete buckets during terraform destroy
  provisioner "local-exec" {
    when = destroy
    interpreter = [
      "powershell.exe",
      "-NoProfile",
      "-ExecutionPolicy",
      "Bypass",
      "-File"
    ]

    command = "${path.module}/scripts/s3-buckets-destroy.ps1"

    environment = {
      PUBLIC_BUCKET      = self.input.public_bucket
      PRIVATE_BUCKET     = self.input.private_bucket
      AWS_DEFAULT_REGION = self.input.region
    }
  }
}

# enforce bucket ownership on public bucket
resource "aws_s3_bucket_ownership_controls" "public" {
  bucket = local.public_bucket_name

  rule {
    object_ownership = "BucketOwnerEnforced"
  }

  depends_on = [terraform_data.s3_buckets]
}

# enforce bucket ownership on protected bucket
resource "aws_s3_bucket_ownership_controls" "private" {
  bucket = local.private_bucket_name

  rule {
    object_ownership = "BucketOwnerEnforced"
  }

  depends_on = [terraform_data.s3_buckets]
}

# public bucket access settings
resource "aws_s3_bucket_public_access_block" "public" {
  bucket = local.public_bucket_name

  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = false
  restrict_public_buckets = false

  depends_on = [terraform_data.s3_buckets]
}

# protected bucket blocks all public access
resource "aws_s3_bucket_public_access_block" "private" {
  bucket = local.private_bucket_name

  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true

  depends_on = [terraform_data.s3_buckets]
}

# encryption for public bucket
resource "aws_s3_bucket_server_side_encryption_configuration" "public" {
  bucket = local.public_bucket_name

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }

  depends_on = [terraform_data.s3_buckets]
}

# encryption for protected bucket
resource "aws_s3_bucket_server_side_encryption_configuration" "private" {
  bucket = local.private_bucket_name

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }

  depends_on = [terraform_data.s3_buckets]
}

# allow public read-only access to objects
resource "aws_s3_bucket_policy" "public" {
  bucket = local.public_bucket_name

  policy = jsonencode({
    Version = "2012-10-17"

    Statement = [
      {
        Sid       = "AllowPublicReadOnly"
        Effect    = "Allow"
        Principal = "*"
        Action    = "s3:GetObject"
        Resource  = "arn:aws:s3:::${local.public_bucket_name}/*"
      }
    ]
  })

  depends_on = [
    terraform_data.s3_buckets,
    aws_s3_bucket_public_access_block.public
  ]
}

# outputs
output "vpc_id" {
  description = "RepoSnitch VPC ID"
  value       = aws_vpc.main.id
}

output "availability_zones" {
  description = "Availability Zones used"
  value       = local.azs
}

output "public_subnet_ids" {
  description = "Public subnet IDs"
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "Private subnet IDs"
  value       = aws_subnet.private[*].id
}

output "public_security_group_id" {
  description = "Public security group ID"
  value       = aws_security_group.public.id
}

output "private_security_group_id" {
  description = "Private security group ID"
  value       = aws_security_group.private.id
}

output "ec2_instance_id" {
  description = "EC2 instance ID"
  value       = aws_instance.public.id
}

output "ec2_public_ip" {
  description = "EC2 public IPv4 address"
  value       = aws_instance.public.public_ip
}

output "ec2_public_dns" {
  description = "EC2 public DNS name"
  value       = aws_instance.public.public_dns
}

output "nat_gateway_id" {
  description = "NAT Gateway ID"
  value       = aws_nat_gateway.main.id
}

output "private_instance_id" {
  description = "Private EC2 instance ID"
  value       = aws_instance.private.id
}

output "private_instance_private_ip" {
  description = "Private EC2 instance IPv4 address"
  value       = aws_instance.private.private_ip
}

output "public_s3_bucket_name" {
  description = "Public S3 bucket name"
  value       = local.public_bucket_name
}

output "private_s3_bucket_name" {
  description = "Protected S3 bucket name"
  value       = local.private_bucket_name
}

# automated EBS backup and retention

resource "terraform_data" "ebs_backup" {
  triggers_replace = {
    instance_id = aws_instance.public.id

    backup_script_sha256 = filesha256(
      "${path.module}/scripts/ebs-backup.sh"
    )

    service_sha256 = filesha256(
      "${path.module}/scripts/rs-ebs-backup.service"
    )

    timer_sha256 = filesha256(
      "${path.module}/scripts/rs-ebs-backup.timer"
    )

    deployment_script_sha256 = filesha256(
      "${path.module}/scripts/deploy-ebs-backup.ps1"
    )
  }

  provisioner "local-exec" {
    interpreter = [
      "powershell.exe",
      "-NoProfile",
      "-ExecutionPolicy",
      "Bypass",
      "-File"
    ]

    command = "${path.module}/scripts/deploy-ebs-backup.ps1"

    environment = {
      AWS_REGION     = var.region
      INSTANCE_ID    = aws_instance.public.id
      PRIVATE_BUCKET = local.private_bucket_name

      BACKUP_SCRIPT_PATH  = "${path.module}/scripts/ebs-backup.sh"
      BACKUP_SERVICE_PATH = "${path.module}/scripts/rs-ebs-backup.service"
      BACKUP_TIMER_PATH   = "${path.module}/scripts/rs-ebs-backup.timer"
    }
  }

  depends_on = [
    aws_s3_bucket_server_side_encryption_configuration.private
  ]
}

# Discord notifier Lambda

data "aws_iam_role" "lab" {
  name = "LabRole"
}

resource "aws_secretsmanager_secret" "discord_webhook" {
  name                    = var.discord_secret_name
  description             = "Discord webhook URL for the RepoSnitch notifier Lambda"
  recovery_window_in_days = 0
}

data "archive_file" "discord_notifier" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/discord-notifier/publish"
  output_path = "${path.module}/lambda/discord-notifier.zip"
}

resource "aws_lambda_function" "discord_notifier" {
  function_name    = "${var.project_name}-discord-notifier"
  role             = data.aws_iam_role.lab.arn
  runtime          = "dotnet10"
  handler          = "DiscordNotifier::DiscordNotifier.Function::FunctionHandler"
  architectures    = ["x86_64"]
  memory_size      = 512
  timeout          = 30
  filename         = data.archive_file.discord_notifier.output_path
  source_code_hash = data.archive_file.discord_notifier.output_base64sha256

  environment {
    variables = {
      DISCORD_SECRET_ID = aws_secretsmanager_secret.discord_webhook.name
    }
  }
}

output "discord_notifier_function_name" {
  value = aws_lambda_function.discord_notifier.function_name
}

output "discord_webhook_secret_name" {
  value = aws_secretsmanager_secret.discord_webhook.name
}

# AWS budget and SNS alert to Discord Lambda

resource "aws_sns_topic" "budget_alerts" {
  name = "${var.project_name}-budget-alerts"
}

resource "aws_sns_topic_policy" "budget_alerts" {
  arn = aws_sns_topic.budget_alerts.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowBudgetsPublish"
        Effect    = "Allow"
        Principal = { Service = "budgets.amazonaws.com" }
        Action    = "sns:Publish"
        Resource  = aws_sns_topic.budget_alerts.arn
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      }
    ]
  })
}

resource "aws_sns_topic_subscription" "budget_to_discord" {
  topic_arn = aws_sns_topic.budget_alerts.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.discord_notifier.arn
}

resource "aws_lambda_permission" "allow_sns_budget" {
  statement_id  = "AllowExecutionFromSNSBudgetAlerts"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.discord_notifier.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.budget_alerts.arn
}

resource "aws_budgets_budget" "monthly_cost" {
  name         = "${var.project_name}-monthly-budget"
  budget_type  = "COST"
  limit_amount = "50"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 10
    threshold_type            = "PERCENTAGE"
    notification_type         = "ACTUAL"
    subscriber_sns_topic_arns = [aws_sns_topic.budget_alerts.arn]
  }

  depends_on = [aws_sns_topic_policy.budget_alerts]
}

output "budget_alerts_topic_arn" {
  description = "SNS topic ARN for AWS Budget alerts"
  value       = aws_sns_topic.budget_alerts.arn
}

# Application Load Balancer

resource "aws_lb" "main" {
  name               = "${var.project_name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  tags = {
    Name = "${var.project_name}-alb"
  }
}

resource "aws_lb_target_group" "app" {
  name     = "${var.project_name}-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id

  health_check {
    path                = "/health"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

resource "aws_lb_target_group_attachment" "public_ec2" {
  target_group_arn = aws_lb_target_group.app.arn
  target_id        = aws_instance.public.id
  port             = 80
}

output "alb_dns_name" {
  description = "DNS name of the RepoSnitch Application Load Balancer"
  value       = aws_lb.main.dns_name
}

# Amazon RDS PostgreSQL

resource "aws_db_subnet_group" "main" {
  name       = "${lower(var.project_name)}-db-subnets"
  subnet_ids = aws_subnet.private[*].id

  tags = {
    Name = "${var.project_name}-db-subnets"
  }
}

resource "aws_security_group" "rds" {
  name        = "${var.project_name}-rds-sg"
  description = "Allow PostgreSQL (5432) from RepoSnitch EC2 security groups"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-rds-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_public_ec2" {
  security_group_id            = aws_security_group.rds.id
  referenced_security_group_id = aws_security_group.public.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Allow PostgreSQL from public EC2 SG"
}

resource "aws_db_instance" "postgres" {
  identifier             = "${lower(var.project_name)}-postgres"
  engine                 = "postgres"
  instance_class         = "db.t3.micro"
  allocated_storage      = 20
  storage_type           = "gp3"
  storage_encrypted      = true
  db_name                = "reposnitch"
  username               = "reposnitch"
  password               = var.db_password
  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  skip_final_snapshot    = true

  tags = {
    Name = "${var.project_name}-postgres"
  }
}

output "rds_endpoint" {
  description = "RDS PostgreSQL endpoint (host:port)"
  value       = aws_db_instance.postgres.endpoint
}