# ISUCON2026 問題

ISUCON2026 の問題アプリケーション「ISUReal」、ベンチマーカー、競技環境の構築コードを収録しています。
ISUReal は、asia、europe、america の3地域で写真を共有する SNS です。

- [ISUCON2026 当日マニュアル](https://gist.github.com/whywaita/17f3ab1a8c1b7585c571f4f8afe5f531)

## ISUCON2026 で使用した競技環境

1チームあたり、以下の5台で構成されます。
地域間の遅延と帯域は Router が再現します。
初期状態の DB は asia の db1 です。

| ホスト | 役割 | マシンタイプ |
|---|---|---|
| app1 | asia のアプリケーションサーバー | c4-highcpu-2 (2vCPU, 4GiB Mem) |
| app2 | europe のアプリケーションサーバー | c4-highcpu-2 (2vCPU, 4GiB Mem) |
| app3 | america のアプリケーションサーバー | c4-highcpu-2 (2vCPU, 4GiB Mem) |
| db1 | asia の DB サーバー | c4-highcpu-2 (2vCPU, 4GiB Mem) |
| Router | 地域間の通信制御とベンチマーカーの入口 | c4-highcpu-2 (2vCPU, 4GiB Mem) |

- ボリューム: Hyperdisk Balanced (`hyperdisk-balanced`)、アプリケーションサーバーと DB サーバーは 60GB、Router は 20GB
  - db1 は 6,000 IOPS、200 MiB/s
- ベンチマーカー: GCE (Container-Optimized OS, `c4-highcpu-4`: 4vCPU, 8GiB Mem) / Cloud Run Jobs (4vCPU, 8GiB Mem)

初期実装は Go です。

## Google Cloud 上での過去問環境の構築方法

GCE イメージは提供していません。
Packer と Ansible で GCE イメージを作成し、専用の GCP プロジェクトに Terraform で環境を構築してください。

### 前提条件と認証

- **ツール**: 必要なツールとバージョンは [mise.toml](mise.toml) に記録しています。リポジトリルートで `mise install`（または `make tools`）を実行してください。
- **専用の GCP プロジェクト**: 既存リソースとの競合や権限の混在を防ぐため、課金が有効な新しい専用 GCP プロジェクトを用意して選択してください。
  ```sh
  export GCP_PROJECT="<your-project-id>"
  gcloud config set project "$GCP_PROJECT"
  gcloud auth login
  gcloud auth application-default login
  ```
- **API の有効化**: イメージビルド前に Compute Engine API と Cloud IAP API を有効化してください（`provisioning/gcp` の Terraform 実行時は必要な追加 API も自動で有効化されます）。
  ```sh
  gcloud services enable compute.googleapis.com iap.googleapis.com --project "$GCP_PROJECT"
  ```
- **クォータ**: 構築する競技環境は 1 チームあたり 10 vCPU（`c4-highcpu-2` × 5 台）、イメージビルド時は一時的に `c4-highcpu-8`（8 vCPU）および `c4-highcpu-4`（4 vCPU）を使用します。`asia-northeast1` リージョンの Compute Engine `C4_CPUS` クォータを確認してください。

### GCE イメージのビルド

リポジトリルートで以下を実行します。
問題サーバー（`app1`〜`3` と `db1` で共用）と Router の 2 種類の GCE イメージを作成します。

```sh
make image GCP_PROJECT="$GCP_PROJECT"                          # 両方
make image ROLE=problem-server GCP_PROJECT="$GCP_PROJECT"      # 問題サーバーのみ
make image ROLE=router GCP_PROJECT="$GCP_PROJECT"              # Router のみ
```

- イメージファミリーは `isucon2026-problem-server`（60 GB `hyperdisk-balanced`、ビルド時 `c4-highcpu-8`）と `isucon2026-router`（20 GB `hyperdisk-balanced`、ビルド時 `c4-highcpu-4`）です。
- 問題サーバーのイメージには本番規模の初期データ（DB で約 18 GB）を投入するため、ビルドに 45 分ほどかかります。
- 既定では `default` VPC と Cloud IAP 経由の SSH（`use_iap = true`）を使用します。カスタム VPC でビルドする場合は `PKR_VAR_network` / `PKR_VAR_subnetwork` を指定し、Cloud IAP（`35.235.240.0/20`）からの TCP/22 を許可してください。

### Terraform による環境の構築

`provisioning/gcp/terraform.tfvars.example` を `provisioning/gcp/terraform.tfvars` にコピーし、専用の GCP プロジェクト ID や `client_cidrs` を設定してください（`*.tfvars` は git 管理対象外です）。

```sh
cp provisioning/gcp/terraform.tfvars.example provisioning/gcp/terraform.tfvars
# project_id = "<your-project-id>" と client_cidrs = ["203.0.113.10/32"] 等を編集

make gcp-infra-init
make gcp-infra-plan TFVARS=provisioning/gcp/terraform.tfvars
make gcp-infra-apply TFVARS=provisioning/gcp/terraform.tfvars
```

イメージを指定しない場合は、`isucon2026-problem-server` / `isucon2026-router` ファミリーの最新イメージを使用します。
TLS 証明書を指定しない場合は自己署名証明書を生成します。
その他の設定項目は [provisioning/README.md](provisioning/README.md) を参照してください。

### 構築時の注意事項とネットワーク構成

- **2-VPC 構成とヘアピンルーティング**:
  - `isucon2026-public`（MTU `1460`）に Router の `nic0`（外部静的 IPv4 付き）、`isucon2026-data`（MTU `8896`）に Router の `nic1`（`data0`）と `app1`〜`3`・`db1` を配置します。
  - `data` VPC 内のサーバー間通信は Internal Passthrough NLB と Policy-Based Routes により NAT なしで Router `nic1` へ折り返され、Router が地域間の遅延と帯域制限を再現します。
  - サーバーの EGRESS ファイアウォール（優先度 100 `DENY`）によりサーバーから Router の外部 IP / パブリックサブネットへの直接接続を遮断し、Router 上の `isucon-data-proxy-block.service` で Router `nic1` への HTTP(S) を拒否して `tc` シェーピングの迂回を防ぎます。
- **ベンチマーカーからのアクセス**: Router の `TCP/443` と `TCP/8080` は `client_cidrs` からのみ受け付けます。手元の IP アドレスが変わったら `terraform.tfvars` を更新して再適用してください。
- **SSH 接続**: SSH はインターネットに公開していません。Cloud IAP 経由で接続し、接続後は `sudo su - isucon` で `isucon` ユーザーに切り替えてください。
  ```sh
  gcloud compute ssh isucon2026-team1-app1 --project "$GCP_PROJECT" --zone asia-northeast1-a --tunnel-through-iap
  ```
- **出力の確認**: チームごとの Router IP とホスト名は以下で確認できます。
  ```sh
  terraform -chdir=provisioning/gcp output team_outputs
  ```

### 環境の削除

使い終わったら Terraform で構築した VM・ネットワークを削除してください。

```sh
make gcp-infra-destroy TFVARS=provisioning/gcp/terraform.tfvars
```

Packer で作成した GCE イメージは自動では削除されません。不要になったイメージは手動で削除してください。

```sh
gcloud compute images list --project "$GCP_PROJECT" --filter="labels.project=isucon2026"
gcloud compute images delete <IMAGE_NAME> --project "$GCP_PROJECT"
```

## Ansible によるイメージの構成

GCE イメージの中身は [provisioning/ansible](provisioning/ansible/README.md) の Ansible で構成します。
`make image` から Packer（`googlecompute` ビルダー）経由で実行されます。

| playbook | 内容 |
|---|---|
| `prepare.yml` | 手元で webapp（Go）、frontend、datagen、Router などをビルドする |
| `problem-server.yml` | 問題サーバー（app1〜3 と db1）の Go 環境、PostgreSQL、nginx、webapp を構成し、初期データを投入する |
| `router.yml` | Router と HAProxy を構成する |

チームごとに異なる設定（地域、DB の接続先、起動するサービス、Router の設定、NIC 設定）は Terraform の startup script / cloud-init が起動時に設定します。

## ベンチマーカーの実行

構築した環境の Router を対象に、リポジトリルートから実行します。
ベンチマーカーは開始時に対象アプリケーションのデータを初期化します。

```sh
make gcp-benchmark TEAM=1
```

Router のアドレスを直接指定する場合は、`team_outputs` から取得した値を使って以下のように実行します。

```sh
ROUTER_IP="$(terraform -chdir=provisioning/gcp output -json team_outputs | jq -r '.[0].router_public_address')"
APP_HOSTNAME="$(terraform -chdir=provisioning/gcp output -json team_outputs | jq -r '.[0].app_hostname')"
go -C bench run . -target "http://${ROUTER_IP}:8080" -host "${APP_HOSTNAME}" -scale large
```

`-scale` はイメージに投入した初期データの規模（本番は `large`）に合わせてください。
写真データ、負荷や検証のオプションは [bench/README.md](bench/README.md) を参照してください。

## 初期データ

初期データの生成には Go が必要です。

```sh
make datagen
```

生成した `webapp/sql/002-seed.sql` は git 管理対象外です。
本番規模のデータ生成と投入方法は [webapp/datagen/README.md](webapp/datagen/README.md) を参照してください。

## docker compose での環境構築

作問時に利用した docker compose で、3地域のアプリケーション（Go 初期実装）、DB、Router を手元に構築できます。
ただし、スペックなどは競技環境と異なります。
地域間の遅延は Router が再現します（既定 100ms）。

### アプリケーションの起動

事前に初期データを生成してから起動します。

```sh
make datagen
make dev-up      # docker compose up -d --build --wait --wait-timeout 180
make dev-check   # python3 deploy/dev/smoke.py
```

停止するときは `make dev-down`（`docker compose down`）、DB を初期状態に戻すときは `docker compose down -v` を実行します。
詳細は [deploy/dev/README.md](deploy/dev/README.md) を参照してください。

### 負荷走行の実行

ベンチマーカーは既定で `http://app.127.0.0.1.nip.io:18090` を対象にします。

```sh
go -C bench run .
```

## 運営向けの資料

ポータル、Supervisor など大会運営のためのインフラについては [docs/for-committee](docs/for-committee/README.md) を参照してください。

## Links

- [ISUCON2026 まとめ](https://isucon.net/archives/60124520.html)
- 講評・講評: TBD

## License

[MIT License](LICENSE)
