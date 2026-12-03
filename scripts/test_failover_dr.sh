#!/usr/bin/env bash
set -euo pipefail
set +x

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/rds.sh
source "$script_dir/lib/rds.sh"

: "${RDS_PRIMARY_ENDPOINT:?Set RDS_PRIMARY_ENDPOINT from the Terraform output}"
: "${RDS_REPLICA_ENDPOINT:?Set RDS_REPLICA_ENDPOINT from the Terraform output}"
: "${RDS_PRIMARY_ID:?Set RDS_PRIMARY_ID from the rds_primary_identifier Terraform output}"
load_rds_credentials

describe_primary() {
  aws --region "$RDS_REGION" rds describe-db-instances \
    --db-instance-identifier "$RDS_PRIMARY_ID" \
    --query 'DBInstances[0].[DBInstanceStatus,AvailabilityZone,Endpoint.Address]' --output text
}

instance=$(describe_primary)
read -r status before_az address <<< "$instance"
if [[ $status != available || "${RDS_PRIMARY_ENDPOINT%:*}" != "$address" ]]; then
  printf 'Primary must be available and RDS_PRIMARY_ID must match RDS_PRIMARY_ENDPOINT.\n' >&2
  exit 1
fi

# Keep the test workload idle so the pre-failover snapshot can be compared exactly.
before_primary=$(rds_sql "$RDS_PRIMARY_ENDPOINT" -c "$ERP_FINGERPRINT_SQL")
before_replica=$(rds_sql "$RDS_REPLICA_ENDPOINT" -c "$ERP_FINGERPRINT_SQL")
if [[ $before_primary != "$before_replica" ]]; then
  printf 'Primary and replica differ before failover. Wait for the replica to catch up.\n' >&2
  exit 1
fi

printf 'Primary AZ before failover: %s\n' "$before_az"
aws --region "$RDS_REGION" rds reboot-db-instance \
  --db-instance-identifier "$RDS_PRIMARY_ID" --force-failover >/dev/null

deadline=$((SECONDS + 900))
while :; do
  instance=$(describe_primary)
  read -r status after_az _ <<< "$instance"
  if [[ $status == available && $after_az != "$before_az" && $after_az != None ]]; then
    break
  fi
  if (( SECONDS >= deadline )); then
    printf 'AZ switchover was not confirmed before timeout. Last status: %s (%s).\n' "$status" "$after_az" >&2
    exit 1
  fi
  sleep 10
done
printf 'Primary AZ after failover: %s\n' "$after_az"

deadline=$((SECONDS + 120))
while :; do
  if after_primary=$(rds_sql "$RDS_PRIMARY_ENDPOINT" -c "$ERP_FINGERPRINT_SQL") &&
    after_replica=$(rds_sql "$RDS_REPLICA_ENDPOINT" -c "$ERP_FINGERPRINT_SQL") &&
    [[ $after_primary == "$before_primary" && $after_replica == "$before_primary" ]]; then
    break
  fi
  if (( SECONDS >= deadline )); then
    printf 'Could not verify the pre-failover ERP rows on both instances before timeout.\n' >&2
    exit 1
  fi
  sleep 5
done

printf '%-17s %10s %10s %14s\n' 'Database' 'Customers' 'Products' 'Sales orders'
print_erp_counts 'Before failover' "$before_primary"
print_erp_counts 'RDS Primary' "$after_primary"
print_erp_counts 'RDS Read Replica' "$after_replica"
printf 'Both instances match the pre-failover ERP rows.\n'
