terraform {
  required_version = ">= 1.0"
  
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # S3 backend configuration - will be initialized by setup script
  backend "s3" {
    # Backend config will be provided via backend-config file
  }
}

provider "aws" {
  region = var.aws_region
}

# Get all VPCs to check if default exists
data "aws_vpcs" "all" {
}

# Try to get default VPC
data "aws_vpc" "default" {
  count   = length(data.aws_vpcs.all.ids) > 0 ? 1 : 0
  default = true
}

# Use default VPC or the first available VPC
locals {
  vpc_id = length(data.aws_vpc.default) > 0 ? data.aws_vpc.default[0].id : (
    length(data.aws_vpcs.all.ids) > 0 ? data.aws_vpcs.all.ids[0] : null
  )
}

# Data source to get latest Ubuntu AMI
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# Security Group for Web Server
resource "aws_security_group" "webserver" {
  name        = var.security_group_name
  description = "Security group for web server with HTTP and SSH access"
  vpc_id      = local.vpc_id

  # HTTP access
  ingress {
    description = "HTTP access"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # SSH access
  ingress {
    description = "SSH access"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Outbound internet access
  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name    = var.security_group_name
    Purpose = "Terraform-Automation"
  }

  # Allow recreation if name changes
  lifecycle {
    create_before_destroy = false
  }
}

# SSH Key Pair
resource "aws_key_pair" "webserver" {
  key_name   = var.key_name
  public_key = var.ssh_public_key != "" ? var.ssh_public_key : file("${path.module}/${var.key_name}.pub")

  tags = {
    Name    = var.key_name
    Purpose = "Terraform-Automation"
  }

  # Allow recreation if key changes
  lifecycle {
    create_before_destroy = false
  }
}

# EC2 Instance
resource "aws_instance" "webserver" {
  ami           = data.aws_ami.ubuntu.id
  instance_type = var.instance_type
  key_name      = aws_key_pair.webserver.key_name

  vpc_security_group_ids = [aws_security_group.webserver.id]

  # Minimal user_data - just install Python for Ansible
  user_data = <<-EOF
    #!/bin/bash
    set -e
    exec > >(tee /var/log/user-data.log)
    exec 2>&1
    echo "Starting initial setup..."
    apt-get update -y
    apt-get install -y python3 python3-pip
    echo "Setup completed at $(date)" > /tmp/user_data_complete.txt
    echo "Ready for Ansible configuration"
  EOF

  user_data_replace_on_change = true

  root_block_device {
    volume_size = var.root_volume_size
    volume_type = "gp3"
    encrypted   = true
    tags = {
      Name = "${var.instance_name}-root"
    }
  }

  tags = {
    Name    = var.instance_name
    Purpose = "Terraform-Automation"
  }

  # Ensure the instance is fully running before completing
  lifecycle {
    create_before_destroy = false
  }
}

# Null resource to wait for web server and download index page
resource "null_resource" "download_index" {
  depends_on = [aws_instance.webserver]

  # Re-run if instance is recreated
  triggers = {
    instance_id = aws_instance.webserver.id
  }

  provisioner "local-exec" {
    command = <<-EOT
      echo "Waiting for web server to be ready..."
      max_attempts=30
      attempt=1
      
      while [ $attempt -le $max_attempts ]; do
        echo "Attempt $attempt/$max_attempts - Testing http://${aws_instance.webserver.public_ip}"
        
        if curl -s -f -o downloaded_index.html "http://${aws_instance.webserver.public_ip}" --max-time 5; then
          echo "✓ Successfully downloaded index page!"
          echo "  Saved to: downloaded_index.html"
          exit 0
        fi
        
        if [ $attempt -lt $max_attempts ]; then
          echo "  Waiting 10 seconds before retry..."
          sleep 10
        fi
        
        attempt=$((attempt + 1))
      done
      
      echo "⚠ Warning: Could not download index page after $max_attempts attempts"
      echo "  The instance may still be initializing. You can manually check: http://${aws_instance.webserver.public_ip}"
      exit 1
    EOT
    
    working_dir = path.module
  }
}

