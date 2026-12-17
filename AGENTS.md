This repository is used to develop an ISUCON challenge, where teams optimize a
web application on three identical VMs to maximize its benchmark score.

## Infrastructure changes

- Reflect all infrastructure and runtime configuration changes in Terraform code or
  target `.tfvars` / configuration. Do not leave changes only in Google Cloud
  Console / `gcloud` CLI settings or generated GCS deployment configuration
  (`infra.json` / `releases/*.json`).
- Preserve the existing ownership boundary: Terraform manages infrastructure and
  base runtime configuration; `deploy.sh` manages Cloud Run revisions, `migrate`
  Cloud Run Job execution, and GCE MIG rolling updates from immutable Artifact
  Registry image digests. Apply Terraform changes and redeploy affected services
  through `deploy.sh`.
- Keep secret values in Google Secret Manager. Record only secret names/IDs and
  references in Terraform and deployment definitions; never commit secret values.
- If an emergency change is made directly in Google Cloud, reconcile it into
  Terraform and deployment configuration during the same task and verify that
  subsequent deployments preserve it.
