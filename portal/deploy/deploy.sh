#!/bin/sh
# Shared local/CI deployment sequence for GCP Cloud Run and GCE COS MIG workloads.
set -eu

: "${PORTAL_CONFIG_URI:?Set PORTAL_CONFIG_URI from Terraform portal_config_uri output (gs://.../infra.json)}"
: "${IMAGE_DIGEST:?Set IMAGE_DIGEST to an immutable Artifact Registry sha256 digest}"

case "$PORTAL_CONFIG_URI" in
gs://*)
  ;;
*)
  echo 'PORTAL_CONFIG_URI must be a gs:// URI' >&2
  exit 1
  ;;
esac

if ! printf '%s\n' "$IMAGE_DIGEST" | grep -Eq '^sha256:[0-9a-f]{64}$'; then
  echo 'IMAGE_DIGEST must be an immutable sha256 digest' >&2
  exit 1
fi

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

infra_file="$work_dir/infra.json"
gcloud storage cp "$PORTAL_CONFIG_URI" "$infra_file"

eval "$(
  python3 - "$infra_file" <<'PY'
import json
import shlex
import sys

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    infra = json.load(fh)

def emit(name, value):
    print(f"{name}={shlex.quote(str(value))}")

emit("PROJECT_ID", infra["projectId"])
emit("REGION", infra["region"])
emit("ZONE_COUNT", infra.get("zoneCount", len(infra.get("availabilityZones", [])) or 1))
emit("REPOSITORY", infra["repository"])
emit("PORTAL_SERVICE", infra["portalService"])
emit("MIGRATE_JOB", infra["migrateJob"])

migs = infra.get("migs", {})
for svc in ("worker", "notifyloop", "bot"):
    cfg = migs[svc]
    upper = svc.upper()
    emit(f"MIG_{upper}_NAME", cfg["name"])
    emit(f"MIG_{upper}_TARGET_SIZE", int(cfg["targetSize"]))
    emit(f"MIG_{upper}_SINGLETON", "1" if cfg.get("singleton") else "0")
    emit(f"MIG_{upper}_RELEASE_URI", cfg["releaseUri"])
PY
)"

image="${REPOSITORY}@${IMAGE_DIGEST}"

# 1. Run database migrations first; abort before touching any serving or background workload on failure.
gcloud run jobs update "$MIGRATE_JOB" \
  --project="$PROJECT_ID" \
  --region="$REGION" \
  --image="$image"
gcloud run jobs execute "$MIGRATE_JOB" \
  --project="$PROJECT_ID" \
  --region="$REGION" \
  --wait

# 2. Roll out portal web service on Cloud Run v2.
gcloud run services update "$PORTAL_SERVICE" \
  --project="$PROJECT_ID" \
  --region="$REGION" \
  --image="$image"

# 3. Publish immutable release pointers and roll active GCE COS Regional MIGs.
roll_mig() {
  svc="$1"
  mig_name="$2"
  target_size="$3"
  singleton="$4"
  release_uri="$5"

  release_file="$work_dir/release-${svc}.json"
  printf '{"image":"%s"}\n' "$image" >"$release_file"
  gcloud storage cp "$release_file" "$release_uri" --content-type=application/json

  if [ "$target_size" -le 0 ]; then
    return 0
  fi

  if [ "$singleton" = "1" ]; then
    # Guarantee zero overlap for singleton workloads (notifyloop, bot).
    gcloud compute instance-groups managed rolling-action replace "$mig_name" \
      --project="$PROJECT_ID" \
      --region="$REGION" \
      --max-surge=0 \
      --max-unavailable="$ZONE_COUNT"
  else
    gcloud compute instance-groups managed rolling-action replace "$mig_name" \
      --project="$PROJECT_ID" \
      --region="$REGION" \
      --max-surge="$ZONE_COUNT" \
      --max-unavailable=0
  fi

  gcloud compute instance-groups managed wait-until "$mig_name" \
    --project="$PROJECT_ID" \
    --region="$REGION" \
    --stable
}

roll_mig worker "$MIG_WORKER_NAME" "$MIG_WORKER_TARGET_SIZE" "$MIG_WORKER_SINGLETON" "$MIG_WORKER_RELEASE_URI"
roll_mig notifyloop "$MIG_NOTIFYLOOP_NAME" "$MIG_NOTIFYLOOP_TARGET_SIZE" "$MIG_NOTIFYLOOP_SINGLETON" "$MIG_NOTIFYLOOP_RELEASE_URI"
roll_mig bot "$MIG_BOT_NAME" "$MIG_BOT_TARGET_SIZE" "$MIG_BOT_SINGLETON" "$MIG_BOT_RELEASE_URI"
