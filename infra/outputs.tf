output "source_ec2_public_ip" {
  value = aws_instance.source.public_ip
}

output "rds_primary_endpoint" {
  value = aws_db_instance.primary.endpoint
}

output "rds_replica_endpoint" {
  value = one(aws_db_instance.replica[*].endpoint)
}

output "rds_primary_identifier" {
  value = aws_db_instance.primary.identifier
}

output "rds_secret_arn" {
  value = local.rds_secret_arn
}
