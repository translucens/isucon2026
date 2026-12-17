# Provisioning

Google Cloud 上に、Router 1 台、app 3 台（app1=asia、app2=europe、app3=america）、db 1 台の環境（チーム）を作ります。
同じ専用の GCP プロジェクトに複数のチーム（最大 15 チーム）を作れます。作業は GCE イメージの作成と、Terraform でのデプロイの 2 つです。

| ディレクトリ | 内容 |
|---|---|
| `ansible/` | GCE イメージの中身（webapp、PostgreSQL、nginx、Router、HAProxy）。詳細は [ansible/README.md](ansible/README.md) |
| `packer/` | Ubuntu 24.04 の公式イメージから、Ansible で `problem-server` と `router` の 2 種類の GCE イメージを作る |
| `gcp/` | Terraform。共有の 2-VPC（public / data）に、チームごとのサブネット、Internal Passthrough NLB + Policy-Based Routes（ヘアピンルーティング）、Router、GCE VM を作り、startup script / cloud-init で各ノードの役割とアドレスを設定する |

## GCE イメージの作成

事前に専用の GCP プロジェクトでツール導入（`mise install`）、Google Cloud 認証（`gcloud auth login` および `gcloud auth application-default login`）、API 有効化（`gcloud services enable compute.googleapis.com iap.googleapis.com --project <PROJECT_ID>`）を済ませてから実行します。成果物のビルド（`ansible/prepare.yml`）のあと、Packer (`googlecompute` ビルダー) で両方のイメージを作ります。

```sh
make image GCP_PROJECT=<PROJECT_ID>                 # 両方
make image ROLE=router GCP_PROJECT=<PROJECT_ID>     # 片方だけ（problem-server または router）
```

イメージには `project=isucon2026` と `role=<role>` のラベルが付き、イメージファミリー `isucon2026-problem-server` / `isucon2026-router` に登録されます。
`problem-server` には本番の規模の初期データ（datagen の `-scale large`、DB で約 18 GB）を入れるので、ビルドに 45 分ほどかかります（ビルド用マシンタイプは `c4-highcpu-8`、ディスクは 60 GB の `hyperdisk-balanced`。`router` は `c4-highcpu-4`、20 GB の `hyperdisk-balanced`）。
既定では `use_iap = true` で Cloud IAP 経由の SSH を使用します。古い GCE イメージは自動では消えないので、不要になったら `gcloud compute images delete <IMAGE_NAME> --project <PROJECT_ID>` で削除してください。

## envcheck イメージの作成

envcheck は競技用イメージとは別に作成します。
Go チェッカーは起動時に `test-boot`、`isucon` ユーザーの SSH ログイン時に `test-ssh` を JSON POST でポータルへ送信します。
同じデータ VPC にある 5 台（`isucon_team_id` ラベル一致）の名前、マシンタイプ、イメージ、ゾーン、起動状態、ディスクとネットワークインターフェースの数を検査します。

```sh
go -C portal test ./cmd/envcheck
python3 -m unittest discover -s provisioning/packer/envcheck -p 'test_*.py'
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go -C portal build -o bin/isucon-env-checker ./cmd/envcheck
packer init provisioning/packer/envcheck
packer build -var project_id=<PROJECT_ID> provisioning/packer/envcheck
```

既定 VPC 以外でビルドする場合は `-var 'network=...' -var 'subnetwork=...'` を指定します。
一時的なビルド用 GCE VM は Packer が削除し、イメージファミリー `isucon2026-envcheck` にイメージが残ります。
起動時のサービスは `cloud-init.target` に登録し、認証情報と SSH 公開鍵の配置を行う `cloud-final.service` の終了を待ちます。
Ubuntu の `cloud-final.service` は `multi-user.target` より後に動くため、チェッカーを `multi-user.target` に登録すると起動順序が循環します。

作成したイメージ名またはファミリーは、ポータル Terraform（`portal/deploy/terraform`）の `environment.ISUXPORTAL_TEST_IMAGE` に設定します。
Terraform 適用後、検証用チームにゾーンと SSH 公開鍵を設定して検証用 Terraform テンプレート（`test.tf`）を取得し、5 台の作成完了、各 IP の `test-boot` 成功、各台への SSH ログイン後の `test-ssh` 成功をポータルのチェック履歴で確認してから、検証用環境を `terraform destroy` で削除します。
進捗表示は各インスタンスの最新の起動結果と、その後の SSH 結果で判定します。
すべて成功した場合だけ完了になり、インスタンスを作り直すと以前の成功は引き継ぎません。

## デプロイ

イメージを指定しない場合は、`isucon2026-problem-server` / `isucon2026-router` ファミリーの最新イメージを使います。

```sh
cp provisioning/gcp/terraform.tfvars.example provisioning/gcp/terraform.tfvars
# terraform.tfvars に project_id, team_count, client_cidrs 等を設定（*.tfvars は git 管理対象外）

make gcp-infra-init
make gcp-infra-plan TFVARS=provisioning/gcp/terraform.tfvars
make gcp-infra-apply TFVARS=provisioning/gcp/terraform.tfvars
make gcp-benchmark TEAM=2   # 手元からチーム 2 へベンチ（-scale large、TEAM の既定は 1）
make gcp-infra-destroy TFVARS=provisioning/gcp/terraform.tfvars
```

Router の `TCP/443` と `TCP/8080` は `client_cidrs`（複数指定可）からしか受け付けないので、手元の IP が変わったら設定し直してください。
`db1` のブートディスクは Hyperdisk Balanced（60 GB、6,000 IOPS、200 MiB/s）です。

任意の設定は `team_count`（既定 1、最大 15）、`service_image` / `router_image` / `image_project_id`、`service_machine_type`（海外の app、既定 `c4-highcpu-2`）/ `asia_machine_type`（asia の app、既定 `c4-highcpu-2`）/ `database_machine_type`（`db1`、既定 `c4-highcpu-2`）/ `router_machine_type`（既定 `c4-highcpu-2`）、`zone` です。
`team_server_machine_types`（例: `{"2" = { app2 = "c4-highcpu-4" }}`）と `team_router_machine_types` でチームやサーバーごとにマシンタイプを変えられます。
外部 TLS 証明書を使う場合は `tls_certificate` と `tls_private_key`（`sensitive` 変数）を指定します（未指定時は自己署名証明書を生成）。
チームごとの Router の IP とホスト名は `terraform -chdir=provisioning/gcp output team_outputs` で確認します。

1 チームは 10 vCPU（`c4-highcpu-2` × 5）を使います。GCP プロジェクトの Compute Engine vCPU クォータ（`C4_CPUS`）に注意してください。

## ネットワーク

- GCE では 1 台の VM に同一 VPC の NIC を 2 つ付けられないため、共有の 2 VPC を作成する:
  - `isucon2026-public`（MTU `1460`）: Router の `nic0`（外部静的 IPv4 付き）
  - `isucon2026-data`（MTU `8896`）: Router の `nic1`（`data0`, `can_ip_forward = true`）およびサーバー 4 台（`app1..3`, `db1`）
- チーム n（1 始まり）は `192.168.(16(n-1)+k).0/24` を使う。k = 1〜4 がサーバー（`.10`）、10 が Router のデータ用（`.10`）、11 が Router のパブリック用（`.10`）。
  ホスト名は `app.team<n>-gcp.127.0.0.1.nip.io`（ベースドメイン `team<n>-gcp.127.0.0.1.nip.io`）
- GCE ではローカルサブネットルートが静的ルートより優先されるため、`data` VPC 内のサーバー間通信を Router `nic1` へ折り返すために、チームごとに Router `nic1` をバックエンドとする Internal Passthrough NLB（`TCP` / `all_ports = true` / `allow_global_access = true`、next-hop ILB として全プロトコル・全ポートを転送）と Policy-Based Routes（`google_network_connectivity_policy_based_route`、`networkconnectivity.googleapis.com`）を配置し、NAT なしで Router を経由させる
- Router の `nic1`（`data0`）の MAC 自動検出と MTU `8896` の netplan 設定は、`provisioning/scripts/router_network.py`（GCE Metadata Server 参照）と `isucon-router-data-link.service` が行う
- 地域間の遅延と帯域は、Router が `data0` に置く `tc`（送信元と宛先の IP の組で分類）と `nftables` で再現する
- 同じ共有 VPC 内の他チームとの通信は、サーバーごとのファイアウォール（`server_internal_ingress`、`router_data_ingress`）で自チームのサブネットと Router のみに制限する
- サーバーの EGRESS ファイアウォール（優先度 100 `DENY`）で自チームの Router 外部 IP `/32` と Router パブリックサブネットへの直接通信を拒否し（競技テンプレート `contest.tf` では他サーバーの静的外部 IP も同様に遮断）、さらに Router 上の `isucon-data-proxy-block.service`（`nftables`）で Router `nic1` / ILB VIP への TCP/8080, 443, 18081（GCP ヘルスチェック元からの TCP/18081 を除く）を遮断して `tc` シェーピングのバイパスを防ぐ
- サーバーのエフェメラル外部 IPv4 は外向き通信専用で、インターネットからの着信は受けない
- SSH はインターネットに公開しない（Cloud IAP `35.235.240.0/20` のみ許可、必要に応じて `ssh_cidrs` でサーバーのみ一時許可可能、`0.0.0.0/0` は不可）。Cloud IAP 経由で接続する:

```sh
gcloud compute ssh isucon2026-team1-app1 --project <PROJECT_ID> --zone asia-northeast1-a --tunnel-through-iap
```

Router の設定配信サービス `isureal-router-control` は `router/cmd/router-control` からビルドします。
本番の競技環境でも使うローカル専用サービスです。
詳細は [Router の README](../router/README.md) を、競技用ポータルの構築は [portal/README.md](../portal/README.md) を参照してください。

`make gcp-infra-destroy` は GCE VM、サブネット、VPC、ルート、ファイアウォールを削除しますが、Packer で作成した GCE イメージは削除しません。

## 試し解き用 Supervisor

実ポータルからベンチジョブを受け取る GCE COS Regional MIG の共有プールと基盤は、[Supervisor の構成と配備手順](gcp/supervisor/README.md) を参照してください。
`provisioning/gcp/supervisor`（および本番用 `provisioning/gcp/supervisor/production`）の独立した Terraform ルートモジュールで管理します。

### 既存環境を保持した追加構築

既存チームが稼働している場合は、`service_image` と `router_image` を稼働中のイメージに固定してから新しい GCE イメージを作成する。
未指定の場合は最新イメージファミリーを自動選択するため、新規イメージの作成後に既存インスタンスも再作成対象になる。

- `team_images` にチーム番号キーで `service_image` / `router_image` を指定すると、追加チームだけに別のイメージを割り当てられる
- `disabled_instance_teams` でネットワークを残したまま VM の作成を抑止、`stopped_teams` でディスクと IP を保ったまま `TERMINATED` 状態で維持できる
- `independent_tls_teams` に追加チームの番号を指定すると、そのチーム専用の自己署名証明書を作成し、共通証明書の SAN を変更しない（外部の `tls_certificate` / `tls_private_key` 指定時はそちらが優先される）
- `team_ssh_public_keys` は初回起動時に回答用サーバーの `isucon` ユーザーへ公開鍵を設定し、`team_admin_ssh_public_keys` はポータルのコマンド実行に使う `isuadmin` ユーザーと運営公開鍵を設定する（秘密鍵は Google Secret Manager で管理し、`.tfvars` や Terraform state には含めない）
- `portal_team_ids` でネットワーク番号とポータルのチーム ID を対応させると、ポータル同期用のラベル（`isucon_team_id`, `isucon_instance_num`, `role=contestant|router`）、`isucon-benchmark-host` メタデータ、`/etc/isucon/envcheck.json` を設定する（Router の SSH ロックダウンおよび `enable-oslogin=FALSE` / `block-project-ssh-keys=true` は全チームで無条件に適用される）
- `protected_database_teams` に指定したチームの `db1` インスタンスは、GCE `deletion_protection` を有効にして削除・置換から保護する
- `guard_teams` / `guard_stopped_teams` で `isureal-guard` を、`early_jpeg_teams` で早期 JPEG 拒否パッチを有効化できる

変更前に `terraform plan` で差分を確認し、既存リソースの意図しない置換・削除がないことを確かめてから適用してください。

## ベンチの単発実行

ベンチの開発中に手元の変更を Cloud Run Jobs から流す手順は、[ベンチの単発実行](gcp/bench-runner/README.md) を参照してください。
`make gcp-bench-run TEAM=N` で、ビルド、Artifact Registry への push、Cloud Run v2 Job 実行、結果の取得（`var/gcp-bench/`）まで進みます。

## Post-contest validation

The `envcheck` Ansible role installs `/usr/local/bin/isucon-contest-envcheck`,
`/usr/local/bin/envcheck`, `envcheck-baseline.service`, and `envcheck.service` in both
the problem-server and Router GCE images. Rebuild both images after building the
artifacts in `prepare.yml`. Participant Terraform (`contest.tf`) and `provisioning/gcp`
supply the expected GCE images and five machine types in `/etc/isucon/envcheck.json`.
Participant `contest.tf` runs in an isolated per-team project and attaches a service
account with read-only Compute Engine inspection permissions (`roles/compute.viewer`);
in multi-team `provisioning/gcp` deployments, `roles/compute.viewer` is gated behind
`enable_instance_compute_viewer` (default `false` to prevent cross-team metadata access).
`provisioning/gcp` enables envcheck configuration for teams with `portal_team_ids` mappings.

On the first boot, `envcheck-baseline.service` waits for `cloud-init` and records
`/var/lib/isucon-envcheck/baseline.json` once. It requires all four servers and the
Router to be `RUNNING`, with the declared GCE images/machine types, single NIC on
servers, two NICs across separate VPCs on the Router, and one boot disk per VM. It
retries while the environment is still being created. The baseline must be recorded on
a trusted, freshly provisioned environment before handing it to participants. It is not
regenerated on reboot or during validation.
`envcheck.service` runs after baseline collection and server registration on every boot,
including reboot. Startup configuration also queues it without blocking `cloud-init`.
If initial baseline collection needs a retry, its successful completion queues the check
again. Failed validation does not regenerate the baseline. Protect this file and the
checker executable as competition-managed files; do not capture an already modified
environment as a new baseline.

Validation compares GCE instance IDs, zones, machine types, boot images, private IPs,
network interfaces, boot disk IDs/types/sizes/IOPS/throughput, `can_ip_forward`, tags,
security-relevant metadata (`enable-oslogin`, `block-project-ssh-keys`,
`isucon-benchmark-host`), VPC Policy-Based Routes / custom routes, ILB forwarding rules, and firewall rules. There must be exactly
five `RUNNING` instances bearing the team's `isucon_team_id` label, numbered 1
through 5 (`role=contestant` on 1..4, `role=router` on 5).

On the Router, validation also compares live `tc` qdiscs/classes/filters, `nftables`,
OS routes/rules, live HAProxy backend destinations/weights, SSH configuration, protected
Router configuration (`/etc/default/instance_configs.cfg`, `/etc/isucon/`, `/etc/netplan/`,
systemd units), and executable hashes. Counters and transient nftables rule handles are
ignored. It rejects an active GCE `accounts_daemon` (`google-guest-agent`), an enabled
`AuthorizedKeysCommand`, or non-`isuadmin` SSH keys under `/home/*/.ssh/authorized_keys`.
It checks the current state, not historical logins or reverted changes.

The admin restart action schedules a reboot of the Router first, then the four servers.
The operator's SSH key (`isuadmin`) is used on both hops: an accessible contestant server
is the jump host and the Router's `data` VPC IP (`nic1`) is the destination. Public Router
SSH ingress remains closed to participants. Router registration and GCE synchronization
(`worker --sync-instances`) store the `data` NIC address for this purpose. A missing Router
or jump host or a failed SSH command is recorded as a failed command result, not silently
skipped. A scheduled reboot's command success does not prove that the instance has booted
again; wait for recovery before starting environment validation.

The environment-check action removes the previous result before each run, waits for
`envcheck.service`, and exposes `/var/lib/isucon-envcheck/result.json` in the command
output. Instances provisioned by the participant Terraform template also POST a
`post-contest` result to the portal. Existing instances do not acquire the checker,
initial baseline, or revised Router registration merely by deploying the portal. Roll out
the GCE images/configuration and verify baseline collection before using these actions.

Apply portal migrations (`migrate` Cloud Run Job) and deploy the portal/worker and
Supervisor/bench together. The Supervisor passes its job-specific evidence credential
through `ISUXBENCH_VALIDATION_TOKEN`, never through command-line arguments. For
infrastructure rollout, use Terraform (`portal/deploy/terraform`) and redeploy affected
services through `portal/deploy/deploy.sh`.
