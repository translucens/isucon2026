# Supervisor の構成と配備（GCP / Terraform）

ポータルのベンチマークジョブを実行する Supervisor ワーカー群を GCP 上の **GCE Regional Managed Instance Group (Container-Optimized OS)** と **Artifact Registry** で管理します。

| ディレクトリ | 役割 |
| --- | --- |
| `modules/supervisor-pool/` | 再利用可能な Supervisor ワーカープールモジュール（COS インスタンステンプレート、Regional MIG、Secret Manager 最小権限 IAM） |
| `provisioning/gcp/supervisor/` | 開発・検証用 Supervisor（共有プールおよびチーム別ワーカー、Artifact Registry、専用 VPC/Cloud NAT または既存 VPC 再利用、任意で Router `:8080` ファイアウォール） |
| [`production/`](production/README.md) | 本番用独立 Supervisor プール（3 ゾーン均等配置、`c4-highcpu-4`、各ワーカー外部 IP 付与、Router 登録必須） |

## 設計ポイント

- **コンピュート仕様**: `c4-highcpu-4`（4 vCPU / 8 GiB RAM）+ `hyperdisk-balanced` + Container-Optimized OS (`cos-cloud/cos-stable`)。Docker systemd ユニットで `--init --stop-timeout 120 --ulimit nofile=100000:100000 --ulimit nproc=100000:100000 --log-driver gcplogs` を適用。
- **シークレット衛生（`AGENTS.md` 準拠）**:
  - `ISUXPORTAL_BENCH_TOKEN` の値は Terraform 変数・tfvars・state・VM メタデータには一切保存せず、**Google Secret Manager** のシークレット ID（`token_secret_id`）のみを記録します。
  - ワーカー SA には対象シークレットに対する `roles/secretmanager.secretAccessor` のみを付与し、起動時に GCE Metadata Server の OAuth2 トークンで Secret Manager REST API から取得して tmpfs（`/run/supervisor.env`, mode `0600`）経由でコンテナへ渡します。
- **ローリング更新**: `max_surge_fixed = 0`（stop-before-start）、`max_unavailable_fixed` は既定で配置ゾーン数（単一ゾーンでは `1`、3 ゾーンでは `3`、変数で上書き可）。
- **ネットワーク**:
  - 既定では専用 VPC + サブネット + Cloud Router + Cloud NAT + 静的外部 IP（`egress_public_ips` 出力）を作成（本番用 `production/` は ポータルの `10.26.32.0/23` proxy-only サブネット等と重複しない `10.27.48.0/20` を既定として使用）。
  - `shared_network` を指定するとポータル VPC 等を再利用（移行中は `retain_dedicated_network = true` で段階切替可）。
  - `assign_public_ip = true` とすると NAT を経由せず各ワーカー VM に外部 IP を直接付与。
  - `router_public_network` を指定すると、固定 egress IP（`/32`）から競技 Router（`router_target_tags` 既定 `["isucon2026-router-public", "isucon-router"]`）の TCP/8080 への ingress ファイアウォールルールを作成。
- **ターゲットルーティング**:
  - `require_router_registration = true`: ポータルの Router 登録から渡される `--host` を必須とし、未登録ジョブを `Router registration required` で拒否（共有・本番プール既定）。
  - `target_overrides`: アプリ IPv4（`ISUXBENCH_TARGET`）を Router IPv4 と HTTP Host へ変換する `bench-proxy` を生成（未登録 IP は終了コード 2 で拒否）。

## イメージのビルドと push

`var/photos/merged.zip` と `var/photos/image-digests-large.bin` を用意したうえで `image.sh` を実行します:

```sh
BUCKET="$(terraform -chdir=provisioning/gcp/bench-runner output -raw bucket)"
mkdir -p var/photos
gcloud storage cp "gs://$BUCKET/assets/merged.zip" var/photos/merged.zip
gcloud storage cp "gs://$BUCKET/assets/image-digests-large.bin" var/photos/image-digests-large.bin

./provisioning/gcp/supervisor/image.sh
```

`image.sh` は `supervisor/Dockerfile` を `--build-arg PHOTOS=archive` でビルドし、イメージ内の `merged.zip` と `image-digests-large.bin` の SHA-256 を検証してから Artifact Registry へ push し、不変の `<repository_url>@sha256:<digest>` を出力します。

## 初期設定・適用

```sh
cp provisioning/gcp/supervisor/terraform.tfvars.example provisioning/gcp/supervisor/terraform.tfvars
# terraform.tfvars の project_id / image / token_secret_id を設定（シークレット値は書かない）
terraform -chdir=provisioning/gcp/supervisor init
terraform -chdir=provisioning/gcp/supervisor plan
terraform -chdir=provisioning/gcp/supervisor apply
```

## 検証

```sh
terraform -chdir=provisioning/gcp/supervisor fmt -check
terraform -chdir=provisioning/gcp/supervisor init -backend=false
terraform -chdir=provisioning/gcp/supervisor validate
terraform -chdir=provisioning/gcp/supervisor test
bash -n provisioning/gcp/supervisor/image.sh
python3 -m unittest discover -s provisioning/gcp/supervisor/tests -v
```
