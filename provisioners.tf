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