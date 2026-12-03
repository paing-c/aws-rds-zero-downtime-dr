#!/usr/bin/env bash
set -euo pipefail
set +x

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/rds.sh
source "$script_dir/lib/rds.sh"

: "${RDS_PRIMARY_ENDPOINT:?Set RDS_PRIMARY_ENDPOINT from the Terraform output}"
: "${RDS_PRIMARY_ID:?Set RDS_PRIMARY_ID from the rds_primary_identifier Terraform output}"
load_rds_credentials

umask 077
dump_file=$(mktemp -- "${BACKUP_DIR:-.}/rds-primary-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX.dump")
trap 'rm -f -- "$dump_file"' EXIT
# Exclude the subscription so the archive does not contain its publisher credential.
rds_client pg_dump "$RDS_PRIMARY_ENDPOINT" --format=custom --no-subscriptions \
  --no-publications --file="$dump_file"
if [[ ! -s $dump_file ]]; then
  printf 'The logical backup is empty.\n' >&2
  exit 1
fi
pg_restore --list "$dump_file" >/dev/null
trap - EXIT
printf 'Validated backup archive listing: %s\n' "$dump_file"

aws --region "$RDS_REGION" rds describe-db-snapshots \
  --db-instance-identifier "$RDS_PRIMARY_ID" --snapshot-type automated \
  --query 'DBSnapshots[].{Snapshot:DBSnapshotIdentifier,Created:SnapshotCreateTime,Status:Status}' \
  --output table
