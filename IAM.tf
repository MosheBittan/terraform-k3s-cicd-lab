# IAM Policy for EC2 to put password on SSM

data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "jenkins_ec2_ssm" {
  name               = "jenkins-builder-ssm-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
}

data "aws_iam_policy_document" "jenkins_ssm_put" {
  statement {
    effect    = "Allow"
    actions   = ["ssm:PutParameter"]
    resources = [aws_ssm_parameter.jenkins_admin_pw.arn]
  }
}


resource "aws_iam_role_policy" "jenkins_ssm_put" {
  name   = "jenkins-ssm-put-password"
  role   = aws_iam_role.jenkins_ec2_ssm.id
  policy = data.aws_iam_policy_document.jenkins_ssm_put.json
}

resource "aws_iam_instance_profile" "jenkins_ec2_ssm" {
  name = "jenkins-builder-ssm-profile"
  role = aws_iam_role.jenkins_ec2_ssm.name
}

