resource "aws_instance" "builder" {
  ami                         = "ami-000d209a4fc9822c4"
  instance_type               = "m7i-flex.large"
  availability_zone           = "us-east-1a"
  key_name                    = aws_key_pair.my_ec2_key.key_name       # attach key pair to this ec2
  vpc_security_group_ids      = [aws_security_group.builder_ssh_sg.id] # attach security group to this ec2
  user_data_replace_on_change = true
  iam_instance_profile        = aws_iam_instance_profile.jenkins_ec2_ssm.name

  user_data = templatefile("${path.module}/user_data.sh", {
    jenkins_values = file("${path.module}/jenkins/jenkins-values.yaml")
    argocd_app     = file("${path.module}/argocd/hello-app-application.yaml")
    kps_values     = file("${path.module}/monitoring/kube-prometheus-stack-values.yaml")
    loki_values    = file("${path.module}/monitoring/loki-values.yaml")
    alloy_values   = file("${path.module}/monitoring/alloy-values.yaml")
  })

  root_block_device {
    volume_size = 20
  }

  tags = {
    Name      = "builder"
    CreatedBy = "Terraform"
  }

}

resource "aws_key_pair" "my_ec2_key" {
  key_name   = "my-ec2-key"
  public_key = file(pathexpand("~/.ssh/my-ec2-key.pub")) # Public key for attach to EC2
}


