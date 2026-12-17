# ベンチの単発実行（Cloud Run Jobs）

ベンチの開発中に、手元の変更を GCP 上の競技環境へ流して結果を確かめるための仕組みです。
1 つのコマンドで、ビルド、Artifact Registry への push、Cloud Run v2 Job での実行、GCS からの結果取得と要約の表示まで進みます。
ポータルとジョブキューは通しません。

```sh
TEAM=5 ./provisioning/gcp/bench-runner/run.sh run
TEAM=5 BENCH_ARGS='-duration 25s -cpuprofile /results/cpu.pprof' ./provisioning/gcp/bench-runner/run.sh run
TEAM=8,9,10 ./provisioning/gcp/bench-runner/run.sh run  # 複数チームへ同時に流す
./provisioning/gcp/bench-runner/run.sh show            # 最新の結果をもう一度表示
./provisioning/gcp/bench-runner/run.sh show 20261026T040000Z-team5
```

`TEAM` は `provisioning/gcp` の Terraform 出力 `team_outputs` に含まれるチーム番号です。
接続先は Router の公開 IP と `app_hostname` から決め、`-scale large` を付けます。
ベンチは initialize で対象のデータを消すため、ほかの人が使っていないチームを指定してください。
同じ Host に対して実行中の Cloud Run Job 実行がある場合は起動せずに止まります。

`TEAM` にチーム番号をカンマ区切りで並べると、各チームへ同時に流します。
ビルド、push、Terraform 出力の読み出し、Cloud Run Job のイメージ更新は 1 回だけ行い、チームごとの実行とサーバーの記録を並行して動かします。

## 流れ

1. `supervisor/Dockerfile` を `linux/amd64` でビルドし、Artifact Registry へ push する。
   タグはイメージの内容から決めるため、変更がなければ push を省く。
2. 対象チームの Router、app1〜3、db1 で、`gcloud compute ssh --tunnel-through-iap` 経由で `sampler.sh` を起動する（`HOST_STATS=0` で省略可）。
3. `gcloud run jobs execute --wait` が Cloud Run v2 Job（4 vCPU / 8 GiB RAM、Direct VPC Egress `ALL_TRAFFIC`、Cloud NAT 固定 IP 経由）を 1 タスク起動し、完了を待つ。
4. ベンチ実行中はローカルの `/results`（`empty_dir`）へ `result.json`、`bench.log`、`stats.tsv`、`exit-code` と任意の `-cpuprofile` 等を書き、終了後に GCS FUSE ボリューム `/gcs/runs/<RUN_ID>/` へコピーする。
   写真のアーカイブと画像ダイジェスト表は同じ GCS バケットの `/gcs/assets/` から直接読む。
5. チームの VM から統計を回収し、`gcloud compute disks describe` で GCE ディスク（Hyperdisk / Persistent Disk）の IOPS・スループット上限を `hosts/<役割>/disk.json` に保存する。
6. `gs://<bucket>/runs/<RUN_ID>/` を手元の `var/gcp-bench/<RUN_ID>/` へダウンロードし、スコアと `report.py` の要約を表示する。

`var/gcp-bench/<RUN_ID>/` に保存される主なファイル:

| ファイル | 内容 |
| --- | --- |
| `result.json` | bench の標準出力（結果 JSON） |
| `bench.log` | bench の標準エラー出力（進行ログ） |
| `exit-code` | bench の終了コード |
| `meta.json` | チーム、接続先、イメージ、コミット、bench の引数 |
| `stats.tsv` | Cloud Run Job コンテナの CPU、メモリ、ネットワーク |
| `hosts/<役割>/` | Router、app1〜3、db1 の `stats.tsv` と `disk.json`（GCE ディスク上限）。Router には `tc -s qdisc` と HAProxy `show stat` の前後値も含む |
| `report.txt`、`timeline.csv` | 使用率の要約と 1 秒ごとの CSV タイムライン |

## 構成（Terraform）

- **APIs**: `run`, `artifactregistry`, `storage`, `compute`, `iap`, `logging`, `iam`
- **Artifact Registry**: Docker リポジトリ（`immutable_tags = true`、未タグの削除および直近 `image_retention_count` 件の保持ポリシー）
- **GCS バケット**: `uniform_bucket_level_access = true`、`public_access_prevention = "enforced"`、`runs/` と `host-stats/` を `result_retention_days`（既定 90 日）で自動削除、`assets/` は保持
- **ネットワーク**:
  - 既定では専用 VPC + サブネット + Cloud Router + Cloud NAT + 静的外部 IP（`egress_public_ips` 出力）を作成
  - `shared_network` を指定すると既存の VPC / サブネット / NAT IP を再利用
  - `router_public_network` を指定すると、競技 Router の `:8080` へ静的 egress IP の `/32` からの ingress を許可する `google_compute_firewall` を作成（`router_target_tags` 既定: `["isucon2026-router-public", "isucon-router"]`）
- **IAM**: 実行用 Service Account に対し、バケット上の `roles/storage.objectUser`、リポジトリの `roles/artifactregistry.reader`、プロジェクトの `roles/logging.logWriter` のみ付与
- **Cloud Run v2 Job**: Gen2 実行環境、4 vCPU / 8 GiB RAM、timeout 1800s、Direct VPC Egress (`ALL_TRAFFIC`)、`/results` (`empty_dir`) + `/gcs` (GCS FUSE)

## 初期設定

```sh
cp provisioning/gcp/bench-runner/terraform.tfvars.example provisioning/gcp/bench-runner/terraform.tfvars
# project_id 等を編集（*.tfvars は git 管理対象外）
make gcp-bench-runner-init
make gcp-bench-runner-plan TFVARS=provisioning/gcp/bench-runner/terraform.tfvars
make gcp-bench-runner-apply TFVARS=provisioning/gcp/bench-runner/terraform.tfvars
```

写真アーカイブと初期データの画像ダイジェスト表を初回に GCS バケットの `assets/` へアップロードします:

```sh
BUCKET="$(terraform -chdir=provisioning/gcp/bench-runner output -raw bucket)"
gcloud storage cp merged.zip "gs://$BUCKET/assets/merged.zip"
make bench-image-digests
gcloud storage cp var/image-digests/large.bin "gs://$BUCKET/assets/image-digests-large.bin"
```

## 検証

```sh
terraform -chdir=provisioning/gcp/bench-runner fmt -check
terraform -chdir=provisioning/gcp/bench-runner init -backend=false
terraform -chdir=provisioning/gcp/bench-runner validate
terraform -chdir=provisioning/gcp/bench-runner test
bash -n provisioning/gcp/bench-runner/run.sh provisioning/gcp/bench-runner/sampler.sh
python3 -m unittest discover -s provisioning/gcp/bench-runner/tests -v
```
