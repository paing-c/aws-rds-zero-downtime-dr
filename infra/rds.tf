resource "aws_kms_key" "rds" {
  description             = "Storage encryption for ${var.project_name} RDS"
  deletion_window_in_days = 7
  enable_key_rotation     = true
}

resource "aws_db_subnet_group" "private" {
  name       = "${var.project_name}-private"
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_db_parameter_group" "postgres15" {
  name   = "${var.project_name}-postgres15"
  family = "postgres15"

  parameter {
    name         = "rds.logical_replication"
    value        = "1"
    apply_method = "pending-reboot"
  }
}

# AWS rejects replica creation while RDS manages the source password.
resource "random_password" "rds" {
  count = var.enable_read_replica ? 1 : 0

  length  = 32
  special = false
}

resource "aws_db_instance" "primary" {
  identifier                  = "${var.project_name}-primary"
  instance_class              = "db.t3.micro"
  engine                      = "postgres"
  engine_version              = "15"
  db_name                     = var.db_name
  username                    = "lab_admin"
  password                    = one(random_password.rds[*].result)
  manage_master_user_password = var.enable_read_replica ? null : true
  db_subnet_group_name        = aws_db_subnet_group.private.name
  parameter_group_name        = aws_db_parameter_group.postgres15.name
  vpc_security_group_ids      = [aws_security_group.rds_sg.id]
  allocated_storage           = 20
  storage_type                = "gp3"
  multi_az                    = true
  publicly_accessible         = false
  storage_encrypted           = true
  kms_key_id                  = aws_kms_key.rds.arn
  backup_retention_period     = 1
  skip_final_snapshot         = true
  deletion_protection         = false
}

resource "aws_db_instance" "replica" {
  count = var.enable_read_replica ? 1 : 0

  identifier             = "${var.project_name}-replica"
  instance_class         = "db.t3.micro"
  replicate_source_db    = aws_db_instance.primary.identifier
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  publicly_accessible    = false
  skip_final_snapshot    = true
  deletion_protection    = false
}

resource "aws_secretsmanager_secret" "rds" {
  count = var.enable_read_replica ? 1 : 0

  name_prefix             = "${var.project_name}-rds-"
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "rds" {
  count = var.enable_read_replica ? 1 : 0

  secret_id = aws_secretsmanager_secret.rds[0].id
  secret_string = jsonencode({
    engine   = "postgres"
    host     = aws_db_instance.primary.address
    port     = aws_db_instance.primary.port
    dbname   = var.db_name
    username = aws_db_instance.primary.username
    password = random_password.rds[0].result
  })
}

locals {
  rds_secret_arn = var.enable_read_replica ? aws_secretsmanager_secret.rds[0].arn : aws_db_instance.primary.master_user_secret[0].secret_arn
}
