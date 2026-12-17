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

必要なツールとバージョンは [mise.toml](mise.toml) に記録しています。
`gcloud auth login` および `gcloud auth application-default login` で Google Cloud の認証情報を設定してから実行してください。

### GCE イメージのビルド

リポジトリルートで以下を実行します。
問題サーバー（app1〜3 と db1 で共用）と Router の2種類の GCE イメージを作成します。

```sh
make image GCP_PROJECT=<PROJECT_ID>                          # 両方
make image ROLE=problem-server GCP_PROJECT=<PROJECT_ID>      # 問題サーバーのみ
make image ROLE=router GCP_PROJECT=<PROJECT_ID>              # Router のみ
```

問題サーバーのイメージには本番規模の初期データ（DB で約 18GB）を投入するため、ビルドに 45 分ほどかかります。
ビルド用マシンタイプは `problem-server` が `c4-highcpu-8`（ディスク 60GB）、`router` が `c4-highcpu-4`（ディスク 20GB）で、どちらも `hyperdisk-balanced` を使用します。

### Terraform による環境の構築

`provisioning/gcp/terraform.tfvars.example` を `provisioning/gcp/terraform.tfvars` にコピーし、専用の GCP プロジェクト ID や `client_cidrs` を設定してください（`*.tfvars` は git 管理対象外です）。

```sh
cp provisioning/gcp/terraform.tfvars.example provisioning/gcp/terraform.tfvars
# project_id = "<PROJECT_ID>" と client_cidrs = ["203.0.113.10/32"] などを編集

make gcp-infra-init
make gcp-infra-plan TFVARS=provisioning/gcp/terraform.tfvars
make gcp-infra-apply TFVARS=provisioning/gcp/terraform.tfvars
```

イメージを指定しない場合は、`isucon2026-problem-server` / `isucon2026-router` ファミリーの最新イメージを使用します。
TLS 証明書を指定しない場合は自己署名証明書を生成します。
その他の設定項目は [provisioning/README.md](provisioning/README.md) を参照してください。

使い終わったら環境を削除してください。
Packer で作成した GCE イメージは自動では削除されません。

```sh
make gcp-infra-destroy TFVARS=provisioning/gcp/terraform.tfvars
```

### 構築時の注意事項

- 1チームで 10 vCPU (`c4-highcpu-2` × 5) を使用します。GCP プロジェクトの Compute Engine vCPU クォータ（`C4_CPUS`）に注意してください
- Router の `TCP/443` と `TCP/8080` は `client_cidrs` からのみ受け付けます。手元の IP アドレスが変わったら設定し直してください
- SSH はインターネットに公開していません。Cloud IAP 経由で接続してください
  ```sh
  gcloud compute ssh isucon2026-team1-app1 --project <PROJECT_ID> --zone asia-northeast1-a --tunnel-through-iap
  ```
  - 接続後は `sudo su - isucon` で `isucon` ユーザーに切り替えてください
- Router の IP アドレスとホスト名は `terraform -chdir=provisioning/gcp output team_outputs` で確認できます

## Ansible によるイメージの構成

GCE イメージの中身は [provisioning/ansible](provisioning/ansible/README.md) の Ansible で構成します。
`make image` から Packer（`googlecompute` ビルダー）経由で実行されます。

| playbook | 内容 |
|---|---|
| `prepare.yml` | 手元で webapp（Go）、frontend、datagen、Router などをビルドする |
| `problem-server.yml` | 問題サーバー（app1〜3 と db1）の Go 環境、PostgreSQL、nginx、webapp を構成し、初期データを投入する |
| `router.yml` | Router と HAProxy を構成する |

チームごとに異なる設定（地域、DB の接続先、起動するサービス、Router の設定、NIC 設定）は Terraform の cloud-init / startup script が起動時に設定します。

## ベンチマーカーの実行

構築した環境の Router を対象に、リポジトリルートから実行します。
ベンチマーカーは開始時に対象アプリケーションのデータを初期化します。

```sh
make gcp-benchmark TEAM=1
```

Router のアドレスを直接指定する場合は、以下のように実行します。

```sh
go -C bench run . -target "http://ROUTER_IP:8080" -host "APP_HOSTNAME" -scale large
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
go -C webapp/datagen run .
docker compose up -d --build --wait
```

停止するときは `docker compose down`、DB を初期状態に戻すときは `docker compose down -v` を実行します。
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
