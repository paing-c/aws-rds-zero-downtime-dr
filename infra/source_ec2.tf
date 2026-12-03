data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

data "aws_caller_identity" "current" {}

resource "aws_key_pair" "source" {
  key_name   = "${var.project_name}-source"
  public_key = var.ssh_public_key
}

resource "aws_iam_role" "source" {
  name = "${var.project_name}-source"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "source_secret" {
  name = "read-rds-secret"
  role = aws_iam_role.source.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
      Resource = local.rds_secret_arn
    }]
  })
}

resource "aws_iam_instance_profile" "source" {
  name = "${var.project_name}-source"
  role = aws_iam_role.source.name
}

resource "aws_iam_role_policy" "source_rds" {
  name = "operate-lab-rds"
  role = aws_iam_role.source.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "rds:DescribeDBInstances"
        Resource = concat([aws_db_instance.primary.arn], aws_db_instance.replica[*].arn)
      },
      {
        Effect   = "Allow"
        Action   = "rds:RebootDBInstance"
        Resource = aws_db_instance.primary.arn
      },
      {
        Effect = "Allow"
        Action = "rds:DescribeDBSnapshots"
        Resource = concat(
          [aws_db_instance.primary.arn, "arn:aws:rds:${var.aws_region}:${data.aws_caller_identity.current.account_id}:snapshot:*"],
          aws_db_instance.replica[*].arn,
        )
      },
    ]
  })
}

resource "aws_instance" "source" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = "t3.micro"
  subnet_id                   = aws_subnet.public.id
  associate_public_ip_address = true
  key_name                    = aws_key_pair.source.key_name
  iam_instance_profile        = aws_iam_instance_profile.source.name
  vpc_security_group_ids      = [aws_security_group.source_db_sg.id]
  user_data_replace_on_change = true

  depends_on = [
    aws_route_table_association.public,
    aws_vpc_security_group_egress_rule.source_outbound,
    aws_iam_role_policy.source_secret,
    aws_iam_role_policy.source_rds,
    aws_secretsmanager_secret_version.rds,
  ]

  metadata_options {
    http_tokens = "required"
  }

  credit_specification {
    cpu_credits = "standard"
  }

  root_block_device {
    encrypted = true
  }

  user_data = <<-BASH
    #!/bin/bash
    set -euo pipefail
    dnf -y install docker postgresql15 jq
    systemctl enable --now docker

    install -d -m 0700 /etc/source-pg
    umask 077
    openssl rand -hex 32 > /etc/source-pg/password
    docker run --detach --name source-pg --restart unless-stopped \
      --publish 5432:5432 \
      --mount type=volume,source=source-pg-data,target=/var/lib/postgresql/data \
      --mount type=bind,source=/etc/source-pg/password,target=/run/secrets/source-pg-password,readonly \
      --env POSTGRES_PASSWORD_FILE=/run/secrets/source-pg-password \
      --env POSTGRES_DB=${var.db_name} \
      postgres:15 -c wal_level=logical -c max_replication_slots=5 -c max_wal_senders=5
  BASH
}
