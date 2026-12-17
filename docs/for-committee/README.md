# 運営向けインフラ

ISUCON2026 の大会運営で使用したインフラと、その構築・運用手順への索引です。
過去問として環境を再現する手順は [README](../../README.md) を参照してください。

## 構成

- 参加者の環境は、ポータルが発行する Terraform テンプレートで各チームの専用 Google Cloud プロジェクトに作成しました
- ポータルは、専用の Google Cloud プロジェクト上で Cloud Run v2 (`portal`, `migrate`)、GCE COS Regional MIG (`worker`, `notifyloop`, `bot`)、Cloud SQL PostgreSQL 17、Memorystore for Redis 7.2、GCS を用いて稼働します
- ベンチマーカーは、ポータルからジョブを受け取る Supervisor が GCE COS Regional MIG (`c4-highcpu-4`) 上で実行しました
- 作問・検証用の環境は `provisioning/gcp/` の Terraform で専用の Google Cloud プロジェクトに作成しました

Terraform がインフラ、IAM、Secret Manager のシークレット入れ物、基本の実行時設定、`infra.json` を管理し、`portal/deploy/deploy.sh` が Artifact Registry の不変 digest (`sha256:...`) を用いた Cloud Run リビジョン更新、`migrate` ジョブ実行、GCE MIG ローリング更新を管理します。
秘密情報は Google Secret Manager に置き、Terraform とデプロイ定義にはシークレット名/ID と参照だけを記録します。

## ディレクトリ構成

| ディレクトリ | 内容 |
|---|---|
| `webapp/` | 問題アプリケーションの初期実装（Go）と SQL |
| `webapp/datagen/` | 初期データ生成プログラム |
| `frontend/` | フロントエンド |
| `bench/` | ベンチマーカー |
| `dataset/` | 初期データの定義 |
| `guard/` | アプリケーションログを監視するプログラム |
| `router/` | 地域間の通信制御と、設定配信サービス `isureal-router-control` |
| `portal/` | 競技用ポータル |
| `supervisor/` | ベンチマークジョブの実行管理 |
| `proto/`, `gen/` | Protobuf 定義と生成コード |
| `provisioning/` | Ansible、Packer (`googlecompute`)、Terraform (`gcp/`) による環境構築 |
| `docs/` | マニュアル、設計資料、開発時の調査記録 |
| `scripts/` | 運営用スクリプト |

## 手順書

### 参加者環境

- [参加者向け Terraform テンプレート](../../portal/internal/cloudformation/README.md)
- [Router の構成と isureal-router-control の配備](../../router/README.md)
- [既存の Router にデータ側の HTTP(S) ブロックを入れるツール](../../portal/cmd/router-data-proxy-block/README.md)

### ポータル

- [ポータル](../../portal/README.md)
- [ポータルのデプロイ](../../portal/deploy/README.md)
- [ポータルの Terraform モジュール](../../portal/deploy/terraform/README.md)

### ベンチマーカー

- [Supervisor の構成と配備](../../provisioning/gcp/supervisor/README.md)
- [ベンチの単発実行](../../provisioning/gcp/bench-runner/README.md)

### 作問・検証用の GCP 環境

- [GCE イメージの作成と Terraform の設定](../../provisioning/README.md)
  - envcheck イメージの作成、既存環境を保持した追加構築、競技後の環境検証を含みます
- [Ansible によるイメージの構成](../../provisioning/ansible/README.md)

## 開発時の検証

```sh
make test
make build
make router-check
make portal-check
make gcp-infra-check
make datagen-test
```

`make test` と `make build` は Go 初期実装とフロントエンドを対象にします。
フロントエンドの依存パッケージは事前に `make frontend-install` でインストールしてください。
各コンポーネントの追加テスト（DB 結合テスト等）は、それぞれの README を参照してください。
