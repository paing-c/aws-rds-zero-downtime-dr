#!/usr/bin/env bash
set -euo pipefail
set +x

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/rds.sh
source "$script_dir/lib/rds.sh"

: "${RDS_PRIMARY_ENDPOINT:?Set RDS_PRIMARY_ENDPOINT from the Terraform output}"
: "${RDS_REPLICA_ENDPOINT:?Set RDS_REPLICA_ENDPOINT from the Terraform output}"
load_rds_credentials

source_docker() {
  if [[ $EUID -eq 0 ]]; then
    docker exec -i -e TZ=UTC -e PGTZ=UTC source-pg "$@"
  else
    sudo -n docker exec -i -e TZ=UTC -e PGTZ=UTC source-pg "$@"
  fi
}

source_sql() {
  source_docker psql -X -v ON_ERROR_STOP=1 -At -U postgres -d "$DB_NAME" "$@"
}

# Explicit DB_NAME supports labs deployed with a non-default database name.
if [[ ! $DB_NAME =~ ^[A-Za-z][A-Za-z0-9_]{0,62}$ ]]; then
  printf 'Invalid DB_NAME for the source container.\n' >&2
  exit 1
fi

source_sql < "$script_dir/../sql/seed_source_db.sql"
source_sql <<'SQL'
DO $publication$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_publication WHERE pubname = 'erp_pub') THEN
        CREATE PUBLICATION erp_pub FOR ALL TABLES;
    END IF;
END
$publication$;
SQL

subscription_exists=$(rds_sql "$RDS_PRIMARY_ENDPOINT" -c "
    SELECT EXISTS (
        SELECT FROM pg_subscription
        WHERE subname = 'erp_sub'
          AND subdbid = (SELECT oid FROM pg_database WHERE datname = current_database())
    );")

if [[ $subscription_exists == f ]]; then
  table_count=$(rds_sql "$RDS_PRIMARY_ENDPOINT" -c "
      SELECT count(*) FROM information_schema.tables
      WHERE table_schema = 'public' AND table_name IN ('customers', 'products', 'sales_orders');")
  case "$table_count" in
    0)
      source_docker pg_dump -U postgres -d "$DB_NAME" --schema-only --no-owner \
        --no-privileges --no-publications --no-subscriptions \
        --table=public.customers --table=public.products --table=public.sales_orders |
        rds_sql "$RDS_PRIMARY_ENDPOINT" --single-transaction --file=-
      ;;
    3) ;; # A previous run may have finished restoring the schema.
    *)
      printf 'RDS has a partial ERP schema. Check the target before retrying.\n' >&2
      exit 1
      ;;
  esac

  target_has_rows=$(rds_sql "$RDS_PRIMARY_ENDPOINT" -c "
      SELECT EXISTS (SELECT FROM public.customers)
          OR EXISTS (SELECT FROM public.products)
          OR EXISTS (SELECT FROM public.sales_orders);")
  if [[ $target_has_rows != f ]]; then
    printf 'RDS already has ERP rows without erp_sub. Initial copy would conflict.\n' >&2
    exit 1
  fi

  metadata_url=http://169.254.169.254/latest
  token=$(curl -fsS --max-time 5 -X PUT \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' "$metadata_url/api/token")
  source_ip=$(curl -fsS --max-time 5 \
    -H "X-aws-ec2-metadata-token: $token" "$metadata_url/meta-data/local-ipv4")
  source_password=$(source_docker cat /run/secrets/source-pg-password)
  if [[ ! $source_ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ || ! $source_password =~ ^[a-f0-9]{64}$ ]]; then
    printf 'Unexpected source private IP or bootstrap password format.\n' >&2
    exit 1
  fi

  ERP_CONNINFO="host=$source_ip port=5432 dbname=$DB_NAME user=postgres password=$source_password connect_timeout=5" \
    rds_sql "$RDS_PRIMARY_ENDPOINT" <<'SQL'
\getenv conninfo ERP_CONNINFO
CREATE SUBSCRIPTION erp_sub CONNECTION :'conninfo' PUBLICATION erp_pub;
SQL
  unset source_password token
fi

printf 'Waiting for initial table synchronization.\n'
deadline=$((SECONDS + 300))
while :; do
  ready=$(rds_sql "$RDS_PRIMARY_ENDPOINT" -c "
      SELECT count(*) = 3 AND bool_and(r.srsubstate = 'r')
      FROM pg_subscription_rel AS r
      JOIN pg_subscription AS s ON s.oid = r.srsubid
      WHERE s.subname = 'erp_sub' AND s.subenabled
        AND r.srrelid IN ('public.customers'::regclass, 'public.products'::regclass, 'public.sales_orders'::regclass);")
  [[ $ready == t ]] && break
  if (( SECONDS >= deadline )); then
    printf 'Initial synchronization timed out. Inspect pg_stat_subscription and the server logs.\n' >&2
    exit 1
  fi
  sleep 3
done

source_sql < "$script_dir/../sql/live_writes.sql"
source_rows=$(source_sql -c "$ERP_FINGERPRINT_SQL")
sleep 5

deadline=$((SECONDS + 120))
while :; do
  primary_rows=$(rds_sql "$RDS_PRIMARY_ENDPOINT" -c "$ERP_FINGERPRINT_SQL")
  replica_rows=$(rds_sql "$RDS_REPLICA_ENDPOINT" -c "$ERP_FINGERPRINT_SQL")
  [[ $source_rows == "$primary_rows" && $source_rows == "$replica_rows" ]] && break
  if (( SECONDS >= deadline )); then
    printf 'Primary and replica did not match the source workload before timeout.\n' >&2
    exit 1
  fi
  sleep 3
done

printf '%-17s %10s %10s %14s\n' 'Database' 'Customers' 'Products' 'Sales orders'
print_erp_counts 'Source' "$source_rows"
print_erp_counts 'RDS Primary' "$primary_rows"
print_erp_counts 'RDS Read Replica' "$replica_rows"
printf 'All three databases contain the same ERP rows after the live writes.\n'
