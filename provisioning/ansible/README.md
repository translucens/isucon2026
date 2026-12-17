# Ansible

GCE イメージの中身を作ります。Packer（`provisioning/packer`）から呼ばれます。

| playbook | 対象 | 内容 |
|---|---|---|
| `prepare.yml` | localhost | webapp と isureal-guard のソース、frontend、datagen、Router（isureal-digest は Docker でビルドする）、Portal を `build/` に作る |
| `problem-server.yml` | `problem_servers` | app1〜3 と db1 で共用。isucon ユーザー、Go、PostgreSQL、nginx、webapp、isureal-guard を入れ、初期データを投入する |
| `router.yml` | `routers` | Router と検証用 Portal のバイナリ、HAProxy、systemd unit |

同じ GCP プロジェクトに複数のチームの環境を作るので、アドレスはイメージに焼き込みません。
チームごとに違うもの（app のリージョンと DB の接続先、どのサービスを動かすか、Router の設定ファイル、
NIC 設定、TLS 証明書）は Terraform の startup script（user-data）が設定します。

Coding agent instruction files are installed for `isucon` by the
[agent-instructions role](roles/agent-instructions/README.md).

## 配布するソースから取り除くもの

`prepare.yml` は webapp と isureal-guard のソースを tar で固めたあと、`scripts/sanitize_archive.py` で
次のものを取り除きます。

- テスト: `test/`、`tests/`、`testdata/` の各ディレクトリの中身と、`*_test.go`
- `[作問]` コメント: 行コメント（`//`、`#`、`--`）の直後に `[作問]` を書いたもの。コメントだけの行は消し、
  コードの後ろに書いたものはコメントの部分を切り落とす。消した跡が残らないよう、前後の空行は 1 行にまとめ、
  書き換えた Go のファイルは gofmt で整える（コントローラーの PATH に `gofmt` が要る）

取り除いたあとも「作問」という文字列が残るファイル（ブロックコメントに書いたものなど）があれば、
ファイル名と行番号を出して `prepare.yml` が失敗します。規則のテストは次で実行します。

```sh
python3 -m unittest discover -s provisioning/ansible/tests -p 'test_sanitize_archive.py'
```

## サーバー内の構成

- アプリ: `/home/isucon/webapp/{go,sql,public}`。`isureal-go.service` が `/home/isucon/env.sh` を読んで `:8080` で起動する
- ビルド: `/home/isucon/webapp/go` で `make`。Go は `/home/isucon/local/go`（`~/.profile` で PATH を通す）
- nginx: `:80` で `public/` を返し、`/api/` を `127.0.0.1:8080` へ転送する。Router の HAProxy はここへ転送する
- PostgreSQL 16: 全台に入り、初期データも全台にある。接続情報は `isureal` / `isureal` 固定
- 監視プログラム: ソースは `/opt/isureal-guard/src`（`_test.go` を除く）、バイナリは `/opt/isureal-guard/bin/isureal-guard`。
  `isureal-guard.service` が `/home/isucon/env.sh` を読み、`isureal-*.service`（`isureal-guard.service` を除く）のログを
  journalctl で読んで DB の `ip_bans` に BAN を書く
- イメージでは isureal-go、isureal-guard、nginx、PostgreSQL をすべて止めておき、app と db で必要なものを起動時に有効にする

初期データは本番の規模（datagen の `-scale large`）で、ビルド用インスタンス上で datagen の出力をそのまま
psql に流して投入します（seed は十数 GB あるので、ファイルにしません）。
