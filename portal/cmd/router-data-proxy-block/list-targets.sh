#!/usr/bin/env bash
# list-targets.sh [project] [region] [service] > targets.tsv
#
# Runs targets.sql once in a read-only transaction using Cloud SQL / PostgreSQL
# credentials from Google Secret Manager via a one-off Cloud Run Job or local psql
# when ISUXPORTAL_DATABASE_URL is already set in the operator environment.
set -euo pipefail

project="${1:-${GCP_PROJECT:-}}"
region="${2:-${GCP_REGION:-asia-northeast1}}"
job_name="${3:-portal-production-migrate}"
here="$(cd "$(dirname "$0")" && pwd)"
sql="$(cat "$here/targets.sql")"

if [ -n "${ISUXPORTAL_DATABASE_URL:-}" ]; then
	PGOPTIONS="-c default_transaction_read_only=on" \
		psql "$ISUXPORTAL_DATABASE_URL" -X -q -A -t -v ON_ERROR_STOP=1 -P pager=off <<<"$sql" \
		| awk -F'\t' '$1 == "target" { sub(/^target\t/, ""); print }'
	exit 0
fi

if [ -z "$project" ]; then
	project="$(gcloud config get-value project 2>/dev/null || true)"
fi
if [ -z "$project" ]; then
	echo "usage: list-targets.sh <gcp-project> [region] [migrate-job-name]" >&2
	echo "   or: ISUXPORTAL_DATABASE_URL=postgres://... list-targets.sh" >&2
	exit 2
fi

job_json="$(gcloud run jobs describe "$job_name" --project "$project" --region "$region" --format=json)"
vpc_connector="$(jq -r '.spec.template.metadata.annotations["run.googleapis.com/vpc-access-connector"] // empty' <<<"$job_json")"
network_interfaces="$(jq -c '.spec.template.metadata.annotations["run.googleapis.com/network-interfaces"] // empty' <<<"$job_json")"
service_account="$(jq -r '.spec.template.spec.template.spec.serviceAccountName // empty' <<<"$job_json")"
tmp_job="${job_name%-migrate}-router-targets-$(date -u +%Y%m%d%H%M%S)"
sql_b64="$(base64 <"$here/targets.sql" | tr -d '\r\n')"
script='printf "%s" "$SQL_B64" | base64 -d | PGOPTIONS="-c default_transaction_read_only=on" psql "$ISUXPORTAL_DATABASE_URL" -X -q -A -t -v ON_ERROR_STOP=1 -P pager=off'

env_file="$(mktemp "${TMPDIR:-/tmp}/list-targets-env.XXXXXX")"
created_job=""
cleanup() {
	rm -f "$env_file"
	if [ -n "$created_job" ]; then
		gcloud run jobs delete "$created_job" --project "$project" --region "$region" --quiet >/dev/null 2>&1 || true
	fi
}
trap cleanup EXIT

# Copy DB env vars from the migrate job and pass SQL_B64 via --env-vars-file so
# commas or special characters never break gcloud argument parsing.
jq -r --arg sql_b64 "$sql_b64" '
	([.spec.template.spec.template.spec.containers[0].env[]?
		| select(.value != null and (.name | test("^(PG|ISUXPORTAL_DATABASE)")))
		| {key: .name, value: .value}]
	+ [{key: "SQL_B64", value: $sql_b64}])
	| .[] | "\(.key): \(.value | tojson)"
' <<<"$job_json" >"$env_file"

create_args=(
	gcloud run jobs create "$tmp_job"
	--project "$project"
	--region "$region"
	--image "mirror.gcr.io/library/postgres:17-alpine"
	--command "sh"
	--args "-c,$script"
	--env-vars-file "$env_file"
	--max-retries 0
)
if [ -n "$service_account" ]; then
	create_args+=(--service-account "$service_account")
fi
if [ -n "$vpc_connector" ]; then
	create_args+=(--vpc-connector "$vpc_connector")
elif [ -n "$network_interfaces" ]; then
	net="$(jq -r 'fromjson[0].network // empty' <<<"$network_interfaces")"
	subnet="$(jq -r 'fromjson[0].subnetwork // empty' <<<"$network_interfaces")"
	[ -n "$net" ] && create_args+=(--network "$net")
	[ -n "$subnet" ] && create_args+=(--subnet "$subnet")
fi

# Copy DB secrets from the migrate job.
secrets_csv="$(jq -r '[.spec.template.spec.template.spec.containers[0].env[]? | select(.valueFrom.secretKeyRef != null and (.name | test("^(PG|ISUXPORTAL_DATABASE)"))) | "\(.name)=\(.valueFrom.secretKeyRef.name):\(.valueFrom.secretKeyRef.key)"] | join(",")' <<<"$job_json")"
if [ -n "$secrets_csv" ]; then
	create_args+=(--set-secrets "$secrets_csv")
fi

created_job="$tmp_job"
"${create_args[@]}" >/dev/null
execution="$(gcloud run jobs execute "$tmp_job" --project "$project" --region "$region" --wait --format='value(metadata.name)')"
logs="$(gcloud logging read "resource.type=cloud_run_job AND labels.\"run.googleapis.com/execution_name\"=\"$execution\"" --project "$project" --order=asc --format='value(textPayload)')"
if ! grep -qx "targets-complete" <<<"$logs"; then
	printf '%s\n' "$logs" >&2
	echo "query job failed: $execution" >&2
	exit 1
fi
awk -F'\t' '$1 == "target" { sub(/^target\t/, ""); print }' <<<"$logs"
