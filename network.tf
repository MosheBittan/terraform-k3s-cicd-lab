data "http" "my_ip" {
  url = "https://checkip.amazonaws.com"
}

resource "aws_security_group" "builder_ssh_sg" {
  name        = "builder-ssh-sh"
  description = "Allow SSH inbound traffic only from my IP"

  tags = {
    Name = "builder-ssh-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "allow_ssh_my_ip" {
  security_group_id = aws_security_group.builder_ssh_sg.id # attach this rule to security group
  cidr_ipv4         = "${chomp(data.http.my_ip.response_body)}/32"
  from_port         = 22
  ip_protocol       = "tcp"
  to_port           = 22
}


resource "aws_vpc_security_group_ingress_rule" "allow_nodeport_my_ip" {
  security_group_id = aws_security_group.builder_ssh_sg.id
  cidr_ipv4         = "${chomp(data.http.my_ip.response_body)}/32"
  from_port         = 30000
  ip_protocol       = "tcp"
  to_port           = 32767
}

resource "aws_vpc_security_group_egress_rule" "allow_all_outbound" {
  security_group_id = aws_security_group.builder_ssh_sg.id # attach this rule to security group
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1" # all the protocols
}