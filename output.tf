output "private_key_path" {
  description = "The path in my machine to private key"
  value       = pathexpand(var.private_key_path) # Private Key path to know where is it in your machine
}

output "ec2_public_ip" {
  description = "Public IP address of the EC2"
  value       = aws_instance.builder.public_ip
}

output "ec2_connection" {
  description = "copy paste this command to connect SSH to ec2"
  value       = "ssh -i ${pathexpand(var.private_key_path)} ec2-user@${aws_instance.builder.public_ip}"
}

output "urls" {
  description = "Web UIs on the builder instance"
  value = {
    argocd    = "https://${aws_instance.builder.public_ip}:30443"
    jenkins   = "http://${aws_instance.builder.public_ip}:30081"
    hello_app = "http://${aws_instance.builder.public_ip}:30082"
    grafana   = "http://${aws_instance.builder.public_ip}:30083"
  }
}

output "get_passwords" {
  description = "Commands to read the admin passwords from SSM"
  value = {
    argocd  = "aws ssm get-parameter --name ${aws_ssm_parameter.argocd_admin_pw.name} --with-decryption --query Parameter.Value --output text --region us-east-1"
    jenkins = "aws ssm get-parameter --name ${aws_ssm_parameter.jenkins_admin_pw.name} --with-decryption --query Parameter.Value --output text --region us-east-1"
    grafana = "aws ssm get-parameter --name ${aws_ssm_parameter.grafana_admin_pw.name} --with-decryption --query Parameter.Value --output text --region us-east-1"
  }
}

output "show_passwords" {
  value = "aws ssm get-parameters-by-path --path /builder --recursive --with-decryption --query \"Parameters[?contains(Name,'admin-password')].[Name,Value]\" --output table --region us-east-1"
}