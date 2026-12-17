# ISUCON2026 Participant Terraform Templates

`templates/contest.tf.tmpl` and `templates/test.tf.tmpl` generate self-contained
single-file GCP Terraform configurations for each team. The Go package remains
named `cloudformation` to preserve existing API and handler boundaries.

## Contest Topology (`contest.tf`)

- Two VPCs per team matching `provisioning/gcp`:
  - `public-vpc` (`192.168.11.0/24`, MTU `1460`) for Router `nic0`
  - `data-vpc` (`192.168.1..4.0/24` for `app1..3`, `db1`; `192.168.10.0/24` for Router `nic1`, MTU `8896`)
- Five `c4-highcpu-2` VMs with `hyperdisk-balanced` boot disks:
  - `app1` (`asia`, `192.168.1.10`), `app2` (`europe`, `192.168.2.10`), `app3` (`america`, `192.168.3.10`): 60 GiB
  - `db1` (`192.168.4.10`): 60 GiB, 6000 IOPS, 200 MiB/s throughput
  - `router` (`nic0` `192.168.11.10`, `nic1` `192.168.10.10`, `can_ip_forward = true`): 20 GiB
- Twelve `/32` custom `google_compute_route` resources in `data-vpc` routing
  peer-to-peer server traffic through `192.168.10.10`.
- Dedicated service account with `roles/compute.viewer` for `contest-envcheck`.
- Router SSH lockdown: `enable-oslogin = "FALSE"`, `block-project-ssh-keys = "true"`,
  `accounts_daemon = false` in `/etc/default/instance_configs.cfg`, and
  `AuthorizedKeysCommand none` in sshd; only `isuadmin` retains SSH access.
- `files/register.py` and `files/router-bootstrap.py` read GCE Metadata Server
  (`http://metadata.google.internal/computeMetadata/v1/` with `Metadata-Flavor: Google`)
  and configure `data0` with MTU `8896`.

## Portal Configuration

- `ISUXPORTAL_TEST_IMAGE`: GCE image or image family for `envcheck.tf` (fallback: `ISUXPORTAL_TEST_AMI_ID`)
- `ISUXPORTAL_CONTEST_IMAGE`: GCE image or image family for contest servers (fallbacks: `ISUXPORTAL_CONTEST_AMI_ID`, `ISUXPORTAL_QUALIFY_AMI_ID`)
- `ISUXPORTAL_ROUTER_IMAGE`: GCE image or image family for the Router (fallback: `ISUXPORTAL_ROUTER_AMI_ID`)
- `ISUXPORTAL_AVAILABILITY_ZONES`: comma-separated GCE zones (default `asia-northeast1-a,asia-northeast1-b,asia-northeast1-c`)
