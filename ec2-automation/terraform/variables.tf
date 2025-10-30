variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "eu-west-2"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t2.micro"
}

variable "instance_name" {
  description = "Name tag for the EC2 instance"
  type        = string
  default     = "WebServer-Terraform-Automated"
}

variable "key_name" {
  description = "SSH key pair name"
  type        = string
  default     = "ec2-webserver-terraform-key"
}

variable "ssh_public_key" {
  description = "SSH public key content (if empty, will read from key_name.pub file)"
  type        = string
  default     = ""
}

variable "security_group_name" {
  description = "Name for the security group"
  type        = string
  default     = "webserver-terraform-sg"
}

variable "root_volume_size" {
  description = "Root volume size in GB"
  type        = number
  default     = 8
}

