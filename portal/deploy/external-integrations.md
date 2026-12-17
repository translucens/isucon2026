# 外部連携と秘密値

公開前に、対象環境用の GitHub OAuth App と Discord Application を用意してください。
初期状態は `ISUXPORTAL_ADMIN_ONLY=1` で、確定していない競技時刻は設定しません。
平文の認証情報をリポジトリ、Terraform 変数 (`.tfvars`)、または GCS の `infra.json` に保存しないでください。

## Google Secret Manager への登録

Terraform は `var.secret_keys` に列挙された各キーに対応するシークレット（`<name>-<lowercase-hyphenated-key>`）と `<name>-admin-ssh-key` の入れ物だけを作成します。
DB パスワード (`<name>-db-password`) のみ Terraform がランダム生成して Secret Manager へ格納します。
アプリケーション秘密値と Admin SSH 秘密鍵は、アクセス制限された作業ディレクトリから `gcloud secrets versions add` で登録し、登録後にローカルファイルを削除してください。

```sh
umask 077
PROJECT_ID="<gcp-project-id>"
ENV_NAME="portal-develop"

# 例: ランダム秘密値の登録（Terraform output application_secret_ids で ID を確認可能）
openssl rand -base64 32 | tr -d '\n' \
  | gcloud secrets versions add "${ENV_NAME}-isuxportal-session-secret" --project="$PROJECT_ID" --data-file=-

# 例: Admin SSH 秘密鍵（PEM 本文）の登録
gcloud secrets versions add "${ENV_NAME}-admin-ssh-key" \
  --project="$PROJECT_ID" \
  --data-file=/secure/path/isucon_admin.key
```

既定の `secret_keys` に含まれる必須・標準キーは次の通りです。
`secret_keys` に含まれるシークレットにバージョンが存在しない場合、Cloud Run リビジョン起動および GCE COS サービス起動は失敗します。

| 環境変数キー | 内容 |
|---|---|
| `ISUXPORTAL_SESSION_SECRET` | セッション署名用の十分に長いランダム値 |
| `ISUXPORTAL_BYPASS_SECRET` | 32 バイト以上のランダム値を base64 化 |
| `ISUXPORTAL_CHECKER_SECRET` | 32 バイト以上のランダム値を base64 化。checker 実行側にも配布 |
| `ISUXPORTAL_BENCH_TOKEN` | supervisor と共有するランダム token |
| `ISUXPORTAL_ADMIN_PASSWORD` | 運営ログイン用パスワード |
| `ISUXPORTAL_GITHUB_CLIENT_SECRET` | GitHub OAuth App の secret |
| `ISUXPORTAL_DISCORD_CLIENT_SECRET` | Discord OAuth2 の secret |

必要に応じて次も `secret_keys` に追加し、Secret Manager に値を登録します。

- `ISUXPORTAL_DISCORD_BOT_TOKEN`（`worker`、および `enable_bot = true` 時の `bot` のみに IAM 付与・注入）
- `ISUXPORTAL_DISCORD_CHANNEL_ID`（開発環境で通知チャンネル ID を秘密管理する場合）
- `ISUXPORTAL_DISCORD_INVITE_URL`（Discord 招待 URL は必ず Secret Manager 経由）
- `ISUXPORTAL_SLACK_WEBHOOK_URL`
- `ISUXPORTAL_VAPID_PRIVATE_KEY`（PEM を JSON 文字列化した値）

### 秘密値の最小権限分離

- **`migrate`**: `PGPASSWORD` のみ参照可能。アプリケーション秘密値・Bot トークン・Admin SSH 鍵へは一切アクセス不可。
- **`portal`**: `PGPASSWORD`、Bot トークン以外のアプリケーション秘密値、および Admin SSH 鍵（選手用 Terraform テンプレートへ埋め込む公開鍵の導出用）を参照可能。
- **`worker`**: `PGPASSWORD`、全アプリケーション秘密値（`ISUXPORTAL_DISCORD_BOT_TOKEN` を含む）、および Admin SSH 鍵（選手 VM への `isuadmin` SSH 用）を参照可能。
- **`notifyloop`**: `PGPASSWORD` と Bot トークン以外のアプリケーション秘密値のみ。Admin SSH 鍵は不可。
- **`bot`**: `PGPASSWORD` とアプリケーション秘密値（`ISUXPORTAL_DISCORD_BOT_TOKEN` は `enable_bot = true` の場合のみ）。Admin SSH 鍵は不可。
- **`github-deploy` (WIF)**: Secret Manager への読み取り権限を持たない。

`docker-entrypoint.sh` は `ISUXPORTAL_ADMIN_SSH_PRIVATE_KEY` を `/tmp/isucon_admin.key`（mode `0600`）へ書き出した直後に環境変数から `unset` します。
選手 VM の TCP 22 には Terraform output `nat_public_ips`（Cloud NAT の固定外部 IP）から接続できるよう許可してください。
開発環境と本番環境で Admin SSH 秘密鍵を共有しないでください。

## Terraform `environment` の設定（非秘密値）

非秘密の設定値は `.tfvars` の `environment` map に指定します。
Terraform のバリデーションにより、`SECRET` / `PASSWORD` / `TOKEN` / `PRIVATE_KEY` / `DATABASE_URL` / `WEBHOOK_URL` を含むキーおよび `ISUXPORTAL_DISCORD_INVITE_URL` は `environment` への設定が拒否されます。

| 連携 | 設定キーと確認対象 |
|---|---|
| GitHub | `ISUXPORTAL_GITHUB_CLIENT_ID`。callback は `https://<domain>/auth/github/callback`。ログイン・再ログインを確認 |
| Discord OAuth | `ISUXPORTAL_DISCORD_CLIENT_ID`。redirect は `https://<domain>/auth/discord/callback`。紐付けと差し替えを確認 |
| Discord OAuth callback 互換 | Django 時代の callback URL を維持する場合は `ISUXPORTAL_DISCORD_CALLBACK_PATH = "/auth/discord/complete/"`（末尾スラッシュ必須）を指定 |
| Discord bot | `ISUXPORTAL_DISCORD_SERVER_ID`、`ISUXPORTAL_DISCORD_CHANNEL_ID`、`ISUXPORTAL_DISCORD_CONTESTANT_ROLE_ID`、`ISUXPORTAL_DISCORD_ADMIN_ROLE_ID`、`ISUXPORTAL_DISCORD_SUPPORT_COMM_CHANNEL_ROLES` |
| 選手 GCE イメージ | `ISUXPORTAL_TEST_IMAGE`、`ISUXPORTAL_CONTEST_IMAGE`、`ISUXPORTAL_ROUTER_IMAGE`、`ISUXPORTAL_CLOUDFORMATION_STAGING` |
| Web Push | `ISUXPORTAL_VAPID_SUBJECT`。HTTPS で購読・配信を確認 |
| Sentry | `SENTRY_DSN` |
| 公開文書 | `ISUXPORTAL_TERMS_URL`、`ISUXPORTAL_RULES_URL`、`ISUXPORTAL_DOCS_URL` |
| 参加上限 | `ISUXPORTAL_MAX_TEAMS`（既定 `1000`） |

### Terraform が自動設定する GCP 環境変数

次の環境変数は Terraform (`locals.tf`) がリソース出力から自動設定します。

- `GCP_PROJECT`
- `GCP_REGION`
- `ISUXPORTAL_AVAILABILITY_ZONES`（例: `asia-northeast1-a,asia-northeast1-b,asia-northeast1-c`）
- `ISUXPORTAL_AVATAR_BUCKET` / `ISUXPORTAL_AVATAR_GCS_BUCKET`
- `ISUXPORTAL_AVATAR_BASE_PATH`（`avatars/`）
- `ISUXPORTAL_AVATAR_SIGN_SERVICE_ACCOUNT`（`portal` サービスアカウント。自身への `roles/iam.serviceAccountTokenCreator` により Cloud Run 上で GCS V4 署名付き PUT URL を発行）
- `ISUXPORTAL_DATABASE_URL` / `PGHOST` / `PGPORT` / `PGUSER`
- `REDIS_URL`
- `PORTAL_LISTEN` / `PORTAL_NOTIFYLOOP_TARGET` / `DEFAULT_URL_HOST` / `MONITOR_ENV`

競技時刻は RFC3339 で次の 7 キーに設定します。

- `ISUXPORTAL_TIMING_REGISTRATION_OPEN`
- `ISUXPORTAL_TIMING_REGISTRATION_CLOSE`
- `ISUXPORTAL_TIMING_REGISTRATION_INVITATION_CLOSE`
- `ISUXPORTAL_TIMING_REGISTRATION_UPDATE_CLOSE`
- `ISUXPORTAL_TIMING_CONTEST_START`
- `ISUXPORTAL_TIMING_CONTEST_FREEZE`
- `ISUXPORTAL_TIMING_CONTEST_END`

ドメイン変更時は OAuth callback、Discord redirect、GCS CORS（`avatars` バケット）、Cookie、DNS、SSL 証明書を合わせて更新してください。
