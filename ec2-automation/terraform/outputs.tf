output "instance_id" {
  description = "EC2 instance ID"
  value       = aws_instance.webserver.id
}

output "instance_public_ip" {
  description = "Public IP address of the EC2 instance"
  value       = aws_instance.webserver.public_ip
}

output "instance_public_dns" {
  description = "Public DNS name of the EC2 instance"
  value       = aws_instance.webserver.public_dns
}

output "web_url" {
  description = "URL to access the web server"
  value       = "http://${aws_instance.webserver.public_ip}"
}

output "ssh_connection" {
  description = "SSH connection command"
  value       = "ssh -i ${var.key_name}.pem ubuntu@${aws_instance.webserver.public_ip}"
}

output "security_group_id" {
  description = "Security group ID"
  value       = aws_security_group.webserver.id
}

output "ami_id" {
  description = "AMI ID used for the instance"
  value       = data.aws_ami.ubuntu.id
}

output "ami_name" {
  description = "AMI name used for the instance"
  value       = data.aws_ami.ubuntu.name
}

