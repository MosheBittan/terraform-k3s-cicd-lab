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