resource "aws_ssm_parameter" "jenkins_admin_pw" {
  name  = "/builder/jenkins/initial-admin-password"
  type  = "SecureString"
  value = "placeholder" # יידרס ע"י ה-provisioner

  lifecycle {
    # בלי זה, כל apply יחזיר את הערך ל-placeholder
    ignore_changes = [value]
  }

  tags = {
    ManagedBy = "terraform"
  }
}

resource "terraform_data" "jenkins_ssm_sync" {
  depends_on = [aws_instance.builder, aws_ssm_parameter.jenkins_admin_pw]

  triggers_replace = [
    aws_instance.builder.id,
    aws_ssm_parameter.jenkins_admin_pw.id,
    "v1"
  ]

  connection {
    type        = "ssh"
    user        = "ec2-user"
    private_key = file(pathexpand("~/.ssh/my-ec2-key"))
    host        = aws_instance.builder.public_ip
    timeout     = "5m"
  }

  # provisioner "remote-exec" {
  #   inline = [
  #     "set -euo pipefail",
  #     # מחכה עד שג'נקינס ייצר את קובץ הסיסמה (עד ~5 דקות)
  #     "for i in $(seq 1 60); do sudo docker exec jenkins test -f /var/jenkins_home/secrets/initialAdminPassword && break; sleep 5; done",
  #     "ADMIN_PW=$(sudo docker exec jenkins cat /var/jenkins_home/secrets/initialAdminPassword)",
  #     "aws ssm put-parameter --name '${aws_ssm_parameter.jenkins_admin_pw.name}' --value \"$ADMIN_PW\" --type SecureString --overwrite --region us-east-1 >/dev/null",
  #     "unset ADMIN_PW",
  #     "echo 'Synced initialAdminPassword to SSM.'"
  #   ]
  # }
}