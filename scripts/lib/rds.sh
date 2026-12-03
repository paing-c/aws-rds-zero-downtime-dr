#!/usr/bin/env bash

load_rds_credentials() {
  : "${SECRET_ARN:?Set SECRET_ARN from the rds_secret_arn Terraform output}"
  export AWS_PAGER=""
  local secret_region secret_json
  secret_region=$(cut -d: -f4 <<< "$SECRET_ARN")
  secret_json=$(aws --region "$secret_region" secretsmanager get-secret-value \
    --secret-id "$SECRET_ARN" --query SecretString --output text)
  RDS_USER=$(jq -er '.username | strings | select(length > 0)' <<< "$secret_json")
  RDS_PASSWORD=$(jq -er '.password | strings | select(length > 0)' <<< "$secret_json")
  DB_NAME=${DB_NAME:-$(jq -r '.dbname // "erp_prod"' <<< "$secret_json")}
  RDS_REGION=$secret_region
  export PGSSLMODE="${PGSSLMODE:-require}" PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-5}"
  export PGTZ=UTC PGOPTIONS="-c statement_timeout=30000"
}

rds_client() {
  local client=$1 endpoint=$2
  shift 2
  local port=5432
  if [[ $endpoint == *:* ]]; then
    port=${endpoint##*:}
  fi
  PGPASSWORD="$RDS_PASSWORD" "$client" --no-password \
    --host="${endpoint%:*}" --port="$port" \
    --username="$RDS_USER" --dbname="$DB_NAME" "$@"
}

rds_sql() {
  local endpoint=$1
  shift
  rds_client psql "$endpoint" -X -v ON_ERROR_STOP=1 -At "$@"
}

# Compare the complete lab rows, including status changes that preserve counts.
read -r -d '' ERP_FINGERPRINT_SQL <<'SQL' || true
SELECT
    (SELECT count(*) FROM public.customers),
    (SELECT count(*) FROM public.products),
    (SELECT count(*) FROM public.sales_orders),
    (SELECT md5(coalesce(string_agg(to_jsonb(c)::text, E'\n' ORDER BY customer_id), ''))
     FROM public.customers AS c),
    (SELECT md5(coalesce(string_agg(to_jsonb(p)::text, E'\n' ORDER BY product_id), ''))
     FROM public.products AS p),
    (SELECT md5(coalesce(string_agg(to_jsonb(o)::text, E'\n' ORDER BY order_id), ''))
     FROM public.sales_orders AS o);
SQL

print_erp_counts() {
  local title=$1 fingerprint=$2 customers products orders
  IFS='|' read -r customers products orders _ <<< "$fingerprint"
  printf '%-17s %10s %10s %14s\n' "$title" "$customers" "$products" "$orders"
}
