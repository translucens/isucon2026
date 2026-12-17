#!/usr/bin/env bash
# ポータルの Supervisor 用のイメージを作って Artifact Registry へ push し、
# Terraform の image に書く値（repository@digest）を表示する。
# supervisor/Dockerfile を PHOTOS=archive でビルドするので、var/photos/merged.zip（投稿に使う写真のアーカイブ）と
# var/photos/image-digests-large.bin（初期データの画像のダイジェストの表）を /opt/isucon/photos/ に同梱する。
#
# 環境変数:
#   SUPERVISOR_DIR（Supervisor Terraform ディレクトリ、既定 provisioning/gcp/supervisor）
#   REPOSITORY（Artifact Registry のリポジトリ URL。省略時は Terraform 出力 repository_url）
#   SUPERVISOR_PLATFORM（既定 linux/amd64）
#   TAG（省略時はイメージの内容から決める。同じタグが Artifact Registry にあれば push を省く）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SUPERVISOR_DIR="${SUPERVISOR_DIR:-$ROOT/provisioning/gcp/supervisor}"
PHOTOS="$ROOT/var/photos/merged.zip"
DIGESTS="$ROOT/var/photos/image-digests-large.bin"
SUPERVISOR_PLATFORM="${SUPERVISOR_PLATFORM:-linux/amd64}"

log() { printf '[supervisor-image] %s\n' "$*" >&2; }
die() {
	log "$*"
	exit 2
}

[[ -s "$PHOTOS" ]] || die "$PHOTOS がない。GCS の assets/merged.zip を var/photos/ に取得する"
[[ -s "$DIGESTS" ]] || die "$DIGESTS がない。GCS の assets/image-digests-large.bin を var/photos/ に取得する"

if [[ -z "${REPOSITORY:-}" ]]; then
	REPOSITORY="$(terraform -chdir="$SUPERVISOR_DIR" output -raw repository_url)"
fi
[[ "$REPOSITORY" == *-docker.pkg.dev/*/* ]] || die "Artifact Registry の Docker repository ではない: $REPOSITORY"
REGISTRY="${REPOSITORY%%/*}"
REST="${REPOSITORY#*/}"
PROJECT_ID="${REST%%/*}"

iid="$(mktemp)"
trap 'rm -f "$iid"' EXIT
log "building supervisor/Dockerfile with $PHOTOS and $DIGESTS"
# provenance を付けるとビルドのたびに ID が変わる
docker build --platform "$SUPERVISOR_PLATFORM" --provenance=false --build-arg PHOTOS=archive \
	-f "$ROOT/supervisor/Dockerfile" -t isucon2026-supervisor:photos --iidfile "$iid" "$ROOT" >&2
# containerd image store では iidfile の config digest で実行できないため、登録済みの ID を使う
id="$(docker image inspect isucon2026-supervisor:photos --format '{{.Id}}')"
# 同梱したアーカイブと表が手元のものと一致することを確かめてから push する
for file in "$PHOTOS" "$DIGESTS"; do
	expected="$(sha256sum "$file" | cut -d' ' -f1)"
	actual="$(docker run --rm --platform "$SUPERVISOR_PLATFORM" --entrypoint /bin/sh "$id" -c "sha256sum /opt/isucon/photos/$(basename "$file") 2>/dev/null" | cut -d' ' -f1)"
	[[ "$actual" == "$expected" ]] || die "the image does not contain $file (sha256 ${actual:-none} != $expected)"
done
tag="${TAG:-photos-$(cut -d: -f2 <<<"$id" | cut -c1-16)}"

if digest="$(gcloud artifacts docker images describe "$REPOSITORY:$tag" \
	--project="$PROJECT_ID" --format='value(image_summary.digest)' 2>/dev/null)" && [[ -n "$digest" ]]; then
	log "image $tag is already in Artifact Registry"
else
	log "pushing $REPOSITORY:$tag"
	gcloud auth configure-docker "$REGISTRY" --quiet >/dev/null
	docker tag "$id" "$REPOSITORY:$tag"
	docker push "$REPOSITORY:$tag" >&2
	digest="$(gcloud artifacts docker images describe "$REPOSITORY:$tag" \
		--project="$PROJECT_ID" --format='value(image_summary.digest)')"
fi
[[ "$digest" == sha256:* ]] || die "failed to resolve digest for $REPOSITORY:$tag"
echo "$REPOSITORY@$digest"
