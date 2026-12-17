# Portal GCP Terraform Module

This Terraform root module provisions the dedicated GCP project infrastructure for the ISUCON2026 portal.
See [deploy README](../README.md) for the full architecture and release sequence, and [external-integrations.md](../external-integrations.md) for out-of-band Secret Manager registration.

## Resources Provisioned

- **Required GCP APIs** (`versions.tf`): Cloud Run, Compute Engine, Certificate Manager, Cloud SQL Admin, Memorystore for Redis, Secret Manager, Artifact Registry, Service Networking, Cloud DNS, Cloud Monitoring, IAM, IAM Credentials, STS.
- **Network** (`network.tf`): Dedicated VPC (`10.26.0.0/16`), regional subnet with Private Google Access (`10.26.0.0/20`), Private Service Access peering (`/20`), regional proxy-only subnet (`REGIONAL_MANAGED_PROXY`, default `10.26.32.0/23`), Cloud Router, Cloud NAT with reserved static external IPs (`nat_public_ips`), and restrictive MIG firewall rules (deny unsolicited ingress, allow IAP SSH).
- **Data** (`database.tf`): Cloud SQL for PostgreSQL 17 (`REGIONAL` HA, private IP only, `ENCRYPTED_ONLY`, 14-day backups + PITR, deletion protection) and Memorystore for Redis 7.2 (`STANDARD_HA`, private service access, RDB persistence).
- **Storage & Registry** (`storage.tf`): Artifact Registry Docker repository (`immutable_tags = true`), publicly readable `avatars` GCS bucket (`allUsers` `objectViewer`, uploads restricted to `avatars/`) with CORS, private config GCS bucket (`public_access_prevention = "enforced"`), and non-secret `infra.json` consumed by `../deploy.sh`.
- **Secrets** (`secrets.tf`): Google Secret Manager containers for each key in `var.secret_keys`, `${var.name}-admin-ssh-key`, and Terraform-generated `${var.name}-db-password`. Secret values for application keys and the SSH key are NEVER stored in Terraform state or tfvars.
- **IAM & CI Auth** (`iam.tf`): Five least-privilege workload service accounts (`portal`, `worker`, `notifyloop`, `bot`, `migrate`) with strict secret isolation, self-signing `roles/iam.serviceAccountTokenCreator` for `portal` GCS V4 Signed URLs, and GitHub Actions Workload Identity Federation (`github-deploy` SA with zero Secret Manager access).
- **Compute** (`compute.tf`):
  - `portal`: Cloud Run v2 Service (`:8081`, `/site/sha` probes, Direct VPC Egress, `INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER`).
  - `migrate`: Cloud Run v2 Job (`./bin/migrate`, Direct VPC Egress, DB password + optional conditional rehearsal snapshot read only).
  - `worker`, `notifyloop`, `bot`: GCE Regional Managed Instance Groups on Container-Optimized OS (private IP only, read-only container rootfs, secrets fetched from Secret Manager at container startup, `max_surge_fixed = 0` for singletons `bot` and `notifyloop`).
- **Load Balancing & DNS** (`loadbalancer.tf`): Regional External Application Load Balancer (`EXTERNAL_MANAGED`), Serverless NEG, optional regional Cloud Armor (`CLOUD_ARMOR`) security policy, regional Google-managed Certificate Manager certificate (DNS authorization) or existing regional SSL / Certificate Manager certificate, regional TLS 1.2+ SSL policy, HTTP->HTTPS 301 redirect, and optional Cloud DNS `A` and DNS authorization `CNAME` records.
- **Monitoring** (`monitoring.tf`): Cloud Monitoring alert policies for Regional LB 5xx, Cloud Run latency, Cloud Run active instances, Cloud SQL CPU, and Cloud SQL memory.

## Usage

Authenticate with `gcloud auth login` and `gcloud auth application-default login` on a dedicated GCP project (using Terraform from `mise.toml`), then:

```sh
cd portal/deploy/terraform
cp terraform.tfvars.example develop.tfvars
# Edit develop.tfvars (gitignored); set project_id, name, domain_name, dns_management, etc.

terraform init \
  -backend-config="bucket=<tfstate-bucket>" \
  -backend-config="prefix=portal/develop"
terraform plan -var-file=develop.tfvars
terraform apply -var-file=develop.tfvars
terraform output
```

When `dns_management = "external"`, configure the `A` record for `domain_name` to `load_balancer_ip` and the DNS authorization `CNAME` record from `terraform output -json dns_authorization_record` in your external DNS provider. Next, populate Secret Manager versions (see [external-integrations.md](../external-integrations.md)) and deploy the container image via [deploy README](../README.md).

### Offline Verification

```sh
terraform -chdir=portal/deploy/terraform fmt -check
terraform -chdir=portal/deploy/terraform init -backend=false
terraform -chdir=portal/deploy/terraform validate
terraform -chdir=portal/deploy/terraform test
```

## Ownership Boundary

- **Terraform** owns all GCP infrastructure, IAM bindings, secret references, environment variables, MIG target sizes (`standby`, `enable_bot`, `enable_bot_in_standby`), and `gs://<config-bucket>/infra.json`.
- **`../deploy.sh`** owns immutable image rollouts (`IMAGE_DIGEST=sha256:...`): executing the `migrate` Cloud Run Job first, updating the `portal` Cloud Run Service image, publishing `releases/<service>.json`, and rolling active GCE COS MIGs. Terraform ignores container image changes on Cloud Run so subsequent `terraform apply` runs never revert deployed releases.
