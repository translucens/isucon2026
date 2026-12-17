# Production Supervisor (GCP / Terraform)

This stack provisions an independent production benchmark worker pool on GCP.
It reuses [`../modules/supervisor-pool`](../modules/supervisor-pool) and deploys a **GCE Regional Managed Instance Group** across three zones (`asia-northeast1-a`, `asia-northeast1-b`, `asia-northeast1-c`).

## Architecture

- **Compute**: `c4-highcpu-4` (4 vCPU / 8 GiB RAM) running Container-Optimized OS (`cos-cloud/cos-stable`) with `hyperdisk-balanced` boot disks and `--ulimit nofile=100000:100000 --ulimit nproc=100000:100000`.
- **Networking**: Creates a dedicated `/20` pool subnetwork (either inside the existing `portal_network` VPC or a dedicated VPC). By default (`assign_public_ip = true`), each worker VM gets an external IP directly so benchmark traffic reaches contestant Routers without going through the Portal Cloud NAT.
- **Benchmark Runtime**:
  - Polls all teams and zones (`ISUXPORTAL_SUPERVISOR_INSTANCE_NAME=""`, no `ISUXPORTAL_SUPERVISOR_TEAM_ID`).
  - Uses `--scale large`, `--timeout 300s`, `ISUXPORTAL_SUPERVISOR_HARD_TIMEOUT=310`, bundled photo archive (`/opt/isucon/photos/merged.zip`), and bundled initial image digests (`/opt/isucon/photos/image-digests-large.bin`).
  - Requires Portal Router registration (`--host` argument mandatory; rejects unregistered jobs with `Router registration required`).
- **Secret Hygiene**:
  - Only the worker Service Account is granted `roles/secretmanager.secretAccessor` on `token_secret_id`.
  - No secret values are ever stored in Terraform files, tfvars, state, or VM metadata.
- **Rolling Updates**:
  - `max_surge_fixed = 0` (stop-before-start), `max_unavailable_fixed = 3` (equal to the 3 zones). Drain running benchmark jobs before applying template changes.

## Deploy

```sh
cp provisioning/gcp/supervisor/production/terraform.tfvars.example provisioning/gcp/supervisor/production/terraform.tfvars
terraform -chdir=provisioning/gcp/supervisor/production init
terraform -chdir=provisioning/gcp/supervisor/production plan
terraform -chdir=provisioning/gcp/supervisor/production apply
```

## Validate

```sh
terraform -chdir=provisioning/gcp/supervisor/production fmt -check
terraform -chdir=provisioning/gcp/supervisor/production init -backend=false
terraform -chdir=provisioning/gcp/supervisor/production validate
terraform -chdir=provisioning/gcp/supervisor/production test
```
