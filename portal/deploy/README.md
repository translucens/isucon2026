# GCP (Cloud Run / GCE COS / Cloud SQL) へのデプロイ

競技ポータルを専用の GCP プロジェクト上で実行します。
インフラ基盤は `portal/deploy/terraform/` の Terraform で管理し、コンテナイメージのデプロイは `portal/deploy/deploy.sh` が Artifact Registry の不変 digest (`sha256:...`) を用いて実行します。

## 構成

```mermaid
flowchart LR
  Browser[ブラウザ / supervisor] --> LB[Regional External Application LB\nHTTPS + Regional Cloud Armor]
  LB --> Web[portal / Cloud Run v2\nmin 2〜max 10]
  subgraph VPC[専用 VPC 10.26.0.0/16 / asia-northeast1]
    Web
    Migrate[migrate / Cloud Run v2 Job]
    Worker[worker / GCE COS Regional MIG]
    Notify[notifyloop / GCE COS Regional MIG]
    Bot[bot / GCE COS Regional MIG / 任意]
    DB[(Cloud SQL PostgreSQL 17\nREGIONAL HA / Private IP)]
    Cache[(Memorystore for Redis 7.2\nSTANDARD_HA / Private IP)]
    Web & Migrate & Worker & Notify & Bot --> DB
    Web & Worker & Notify & Bot --> Cache
  end
  AR[Artifact Registry / immutable tags] --> Web
  AR --> Worker
  Secrets[Google Secret Manager] --> Web
  Secrets --> Worker
  Browser --> Avatars[GCS avatars bucket]
  Worker --> NAT[Cloud NAT / 固定外部 IP]
  NAT --> External[Discord / GitHub / 選手 GCE VM]
```

現在の Go 実装では非同期ジョブに PostgreSQL の `jobs` テーブルを使います。
Terraform はリソース ID、サービスアカウント、非秘密のアプリケーション環境変数を GCS バケット (`config`) の `infra.json` に出力します。
`deploy.sh` は実行時に `PORTAL_CONFIG_URI` (`gs://<config-bucket>/infra.json`) を読み込むため、CI は Terraform state にアクセスする必要がありません。

| 対象 | 既定値と選定理由 |
|---|---|
| Node.js | 24 LTS。SPA のビルド専用（`mirror.gcr.io/library/node:24-alpine`） |
| Go | 1.26 系。7 バイナリを静的ビルド（`mirror.gcr.io/library/golang:1.26-trixie`） |
| 実行 OS | Debian 13 trixie（`mirror.gcr.io/library/debian:trixie-slim`） |
| DB | Cloud SQL for PostgreSQL 17 (`REGIONAL` HA、Private IP のみ、`ENCRYPTED_ONLY`、14 日バックアップ + PITR) |
| キャッシュ | Memorystore for Redis 7.2 (`STANDARD_HA`、Private Service Access、RDB 永続化。`SERVER_AUTHENTICATION` 有効時は `REDIS_CA_CERT` を自動注入) |
| Web / 移行 | Cloud Run v2 Service (`portal`, ポート 8081, Direct VPC Egress) / Cloud Run v2 Job (`migrate`) |
| 常駐ジョブ | GCE Regional MIG on Container-Optimized OS (`worker`, `notifyloop`, `bot`, Private IP + Cloud NAT) |

## 初回構築

事前に `mise install`、Docker Buildx、および Google Cloud の認証（`gcloud auth login` / `gcloud auth application-default login`）を済ませたうえで、以下を順番に実行します。

1. [Terraform README](terraform/README.md) に従って専用 GCP プロジェクトの基盤を作成します。
2. [外部連携と秘密値](external-integrations.md) に従って Google Secret Manager に秘密値のバージョンを登録します。
3. 対象コミットのコンテナイメージを Artifact Registry へ push し、不変 digest を取得して `deploy.sh` を実行します。

```sh
export GCP_REGION=asia-northeast1
export PORTAL_AR_REPOSITORY="$(terraform -chdir=portal/deploy/terraform output -raw artifact_registry_repository)"
export PORTAL_CONFIG_URI="$(terraform -chdir=portal/deploy/terraform output -raw portal_config_uri)"

gcloud auth configure-docker "${GCP_REGION}-docker.pkg.dev" --quiet
tag="$(git rev-parse HEAD)-$(date -u +%Y%m%d%H%M%S)"
docker buildx build --platform linux/amd64 --push \
  -f portal/deploy/Dockerfile \
  --build-arg REVISION="$(git rev-parse HEAD)" \
  -t "${PORTAL_AR_REPOSITORY}:${tag}" portal

export IMAGE_DIGEST="$(gcloud artifacts docker images describe "${PORTAL_AR_REPOSITORY}:${tag}" \
  --format='value(image_summary.digest)')"
sh portal/deploy/deploy.sh
```

Artifact Registry のリポジトリは `immutable_tags = true` のため、コミットと時刻を組み合わせた一意のタグで push します。
`deploy.sh` は次の順序でデプロイします。

1. `IMAGE_DIGEST` が `sha256:<64桁の16進数>` であること、`PORTAL_CONFIG_URI` が `gs://` であることを検証する。
2. `gcloud storage cp` で `infra.json` を取得する。
3. `migrate` Cloud Run Job のイメージを更新し、`gcloud run jobs execute ... --wait` を実行する。**失敗した場合は直ちに終了し、`portal` や MIG を更新しない。**
4. `portal` Cloud Run Service のイメージを更新する。
5. `worker` / `notifyloop` / `bot` ごとに不変イメージ URI を `gs://<config-bucket>/releases/<service>.json` へ書き込み、`targetSize > 0` の MIG だけを `rolling-action replace` + `wait-until --stable` で更新する。

### 待機モード（Standby）と Bot の制御

- `portal` の最小インスタンス数は `portal_desired_count`（既定 `2`、上限 `portal_max_count` 既定 `10`）です。
- 通常時は `worker = 1`、`notifyloop = 1`、`bot = enable_bot ? 1 : 0` です。
- 移行準備中は Terraform で `standby = true` を設定します。この場合 `worker = 0`、`notifyloop = 0`、`bot = (enable_bot && enable_bot_in_standby) ? 1 : 0` になります。
- `notifyloop` と `bot` はシングルトンとして `max_surge_fixed = 0` で構成されており、`deploy.sh` も `--max-surge=0` で入れ替えるため新旧インスタンスが重複稼働しません。
- 参加者への公開を防ぐ場合は `environment.ISUXPORTAL_ADMIN_ONLY = "1"` を設定してください。

### 外部 DNS と既存 SSL 証明書

- 既定 (`dns_management = "cloud_dns"`) では Regional Certificate Manager の Google-managed 証明書（DNS 認証）を作成し、Cloud DNS に `A` レコードおよび DNS 認証用の `CNAME` レコードを自動作成します。
- DNS を外部管理する場合は `dns_management = "external"` を指定します。Cloud DNS レコードは作成されないため、外部 DNS で `domain_name` の `A` レコードを Terraform output `load_balancer_ip` に向け、Google-managed 証明書を使う場合は Terraform output `dns_authorization_record` の `CNAME` レコードも設定してください。
- 既存のリージョナル Compute SSL 証明書（`projects/<project>/regions/<region>/sslCertificates/<name>`）またはリージョナル Certificate Manager 証明書（`projects/<project>/locations/<region>/certificates/<name>`）を再利用する場合は `existing_certificate_id` を指定します。

### 既存イメージの再デプロイ・切り戻し

```sh
export PORTAL_CONFIG_URI="gs://<config-bucket>/infra.json"
export IMAGE_DIGEST="sha256:<64桁のdigest>"
sh portal/deploy/deploy.sh
```

同じ環境に対して `deploy.sh` を同時に実行しないでください。
マイグレーションは下方向への変更を行わないため、旧イメージが新スキーマで動作することを確認してから切り戻してください。

## 監視と復旧

- Cloud Run `portal` は `/site/sha` で startup / liveness probe を実行します。
- Cloud Monitoring アラート（LB 5xx、Cloud Run p95 レイテンシ、Cloud Run アクティブインスタンス数、Cloud SQL CPU / メモリ）を Terraform で管理します。`alert_email_address` または `alert_notification_channels` に通知先を設定してください。
- Cloud SQL は 14 日間の自動バックアップ、PITR、`deletion_protection = true` を有効にしています。復元は別インスタンスへリストアして整合性を確認してから切り替えます。
- Secret Manager の秘密値を更新した後は、既存の Cloud Run リビジョンや稼働中 COS VM へ反映するため、同じ `IMAGE_DIGEST` で `deploy.sh` を再実行してください。

## GCE インスタンス同期（`--sync-instances`）

`worker` サービスアカウントには `roles/compute.viewer` を付与しています。
GCE 上の競技 VM / Router（`labels.project=isucon2026`, `labels.role=contestant|router`, `labels.isucon_team_id`, `labels.isucon_instance_num`, metadata `isucon-benchmark-host`）をポータル DB へ同期するには、同じイメージで `worker --sync-instances=isucon2026` を実行します。

## 検証

```sh
terraform -chdir=portal/deploy/terraform fmt -check
terraform -chdir=portal/deploy/terraform init -backend=false
terraform -chdir=portal/deploy/terraform validate
terraform -chdir=portal/deploy/terraform test
sh -n portal/deploy/deploy.sh portal/deploy/docker-entrypoint.sh
python3 -m unittest discover -s portal/deploy/tests -v
docker build -f portal/deploy/Dockerfile -t isuxportal:local portal
```

## Discord invitation and account linking

Discord OAuth identifies the user; it does not automatically join the Discord server.
After linking, users must join with the same Discord account using an invitation.
The registration and contestant pages prefer `ISUXPORTAL_DISCORD_INVITE_URL` when set,
and otherwise obtain `instant_invite` from the server widget.
If neither provides an invitation, the pages ask users to contact the organizers.

When the widget returns `instant_invite: null`, add `ISUXPORTAL_DISCORD_INVITE_URL` to
`secret_keys` in the target Terraform `.tfvars` (never in `environment`), apply Terraform
to create the Secret Manager secret container, populate the value out-of-band with
`gcloud secrets versions add`, and redeploy with `deploy.sh`.
The invitation is displayed to portal users; do not use an operator-only invitation.

### Periodic account reconciliation

The worker checks a durable schedule at startup and every minute. Once per hour
it queues SSH key, Discord membership, and Discord contestant-role checks, spread
across the following hour. No additional service or public HTTP endpoint is used.
The migration `004_periodic_job_schedules.sql` must run before the updated worker
starts; `deploy.sh` runs `migrate` before updating `portal` and MIG workloads.
