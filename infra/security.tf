resource "aws_security_group" "source_db_sg" {
  name   = "${var.project_name}-source"
  vpc_id = aws_vpc.lab.id
}

resource "aws_vpc_security_group_ingress_rule" "source_ssh" {
  security_group_id = aws_security_group.source_db_sg.id
  cidr_ipv4         = var.my_ip_cidr
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

resource "aws_vpc_security_group_egress_rule" "source_outbound" {
  security_group_id = aws_security_group.source_db_sg.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_security_group" "rds_sg" {
  name   = "${var.project_name}-rds"
  vpc_id = aws_vpc.lab.id
}

resource "aws_vpc_security_group_ingress_rule" "rds_postgres" {
  security_group_id            = aws_security_group.rds_sg.id
  referenced_security_group_id = aws_security_group.source_db_sg.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

# The RDS subscriber initiates the logical replication connection.
resource "aws_vpc_security_group_egress_rule" "rds_to_publisher" {
  security_group_id            = aws_security_group.rds_sg.id
  referenced_security_group_id = aws_security_group.source_db_sg.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_ingress_rule" "source_postgres" {
  security_group_id            = aws_security_group.source_db_sg.id
  referenced_security_group_id = aws_security_group.rds_sg.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}
