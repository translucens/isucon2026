.PHONY: tools fmt vet build test frontend-install frontend-lint frontend-typecheck frontend-test frontend-e2e proto-lint proto-generate proto-build portal-fmt portal-vet portal-test portal-build portal-check router-fmt router-vet router-test router-build router-haproxy-check router-check image gcp-infra-init gcp-infra-check gcp-infra-plan gcp-infra-apply gcp-infra-destroy gcp-benchmark datagen datagen-test datagen-load check

tools:
	mise install

fmt:
	gofmt -w $$(find webapp/go -name '*.go' -type f)

vet:
	go -C webapp/go vet ./...

build:
	go -C webapp/go build ./...
	npm --prefix frontend run build

test:
	go -C webapp/go test ./...
	npm --prefix frontend test

frontend-install:
	npm --prefix frontend ci

frontend-lint:
	npm --prefix frontend run lint

frontend-typecheck:
	npm --prefix frontend run typecheck

frontend-test:
	npm --prefix frontend test

frontend-e2e:
	npm --prefix frontend run test:e2e

datagen:
	cd webapp/datagen && go run .

datagen-test:
	cd dataset && go test ./...
	cd webapp/datagen && go test ./...

# Docker Compose の DB に、ファイルを経ずに初期データを入れ直す（SCALE=large で本番の規模）。
# bench は同じ -scale で実行する。
SCALE ?= small
DB_PSQL = docker compose exec -T db-asia psql -U isureal -d isureal -v ON_ERROR_STOP=1 -q
datagen-load:
	$(DB_PSQL) < webapp/sql/001-schema.sql
	cd webapp/datagen && go run . -scale $(SCALE) -out - | $(DB_PSQL)
	$(DB_PSQL) < webapp/sql/003-initial-snapshot.sql

proto-lint:
	mise exec -- buf lint

proto-generate:
	mise exec -- buf generate
	go -C gen/go mod tidy
	npm --prefix gen/ts install --package-lock-only --ignore-scripts

proto-build:
	mise exec -- buf build -o /tmp/isucon2026-proto.binpb

portal-fmt:
	go -C portal fmt ./...

portal-vet:
	go -C portal vet ./...

portal-test:
	$(MAKE) -C portal test

portal-build:
	$(MAKE) -C portal build

portal-check: portal-vet portal-test portal-build

router-fmt:
	gofmt -w $$(find router -name '*.go' -type f)

router-vet:
	go -C router vet ./...

router-test:
	go -C router test ./...

router-build:
	go -C router build -trimpath -o /tmp/isureal-router ./cmd/router
	go -C router build -trimpath -o /tmp/isureal-router-control ./cmd/router-control

# 生成した HAProxy の設定を、コンテナと同じ版の HAProxy で検証する。既定の環境変数（HTTP だけ）と、
# 本番と同じ HTTPS あり（使い捨ての自己署名の PEM、上流は 80）の 2 通り
router-haproxy-check:
	dir="$$(mktemp -d)"; trap 'rm -rf "$$dir"' EXIT; chmod 755 "$$dir"; \
	ROUTER_HAPROXY_DIR="$$dir" go -C router run ./cmd/router haproxy-config && \
	docker run --rm -v "$$dir:$$dir:ro" mirror.gcr.io/library/haproxy:2.8.16-alpine haproxy -c -f "$$dir/haproxy.cfg"
	dir="$$(mktemp -d)"; trap 'rm -rf "$$dir"' EXIT; chmod 755 "$$dir"; \
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 -subj /CN=router.test \
		-keyout "$$dir/key.pem" -out "$$dir/cert.pem" 2>/dev/null && \
	cat "$$dir/cert.pem" "$$dir/key.pem" >"$$dir/server.pem" && chmod 644 "$$dir/server.pem" && \
	ROUTER_HAPROXY_DIR="$$dir" ROUTER_HTTPS_LISTEN_ADDRESS=0.0.0.0:443 ROUTER_TLS_CERTIFICATE="$$dir/server.pem" \
		ROUTER_UPSTREAM_PORT=80 go -C router run ./cmd/router haproxy-config && \
	docker run --rm -v "$$dir:$$dir:ro" mirror.gcr.io/library/haproxy:2.8.16-alpine haproxy -c -f "$$dir/haproxy.cfg"

router-check: router-vet router-test router-build router-haproxy-check

TF_CONTEST_DIR = provisioning/gcp
TF_RUNNER_DIR = provisioning/gcp/bench-runner
TF_SUPERVISOR_DIR = provisioning/gcp/supervisor
TF_SUPERVISOR_PROD_DIR = provisioning/gcp/supervisor/production
TF_PORTAL_DIR = portal/deploy/terraform
TF_CHECK_DIRS = $(TF_PORTAL_DIR) $(TF_CONTEST_DIR) $(TF_RUNNER_DIR) $(TF_SUPERVISOR_DIR) $(TF_SUPERVISOR_PROD_DIR)
TF_VAR_FILE = $(if $(TFVARS),-var-file="$(if $(wildcard $(TFVARS)),$(abspath $(TFVARS)),$(TFVARS))")
TF_PROJECT_VAR = $(if $(GCP_PROJECT),-var="project_id=$(GCP_PROJECT)")

image:
	cd provisioning/ansible && ansible-playbook prepare.yml
	packer init provisioning/packer
	packer build $(if $(ROLE),-only=googlecompute.$(ROLE)) $(if $(GCP_PROJECT),-var project_id=$(GCP_PROJECT)) provisioning/packer

gcp-infra-init:
	terraform -chdir=$(TF_CONTEST_DIR) init

gcp-infra-check:
	terraform fmt -check -recursive $(TF_CONTEST_DIR) $(TF_PORTAL_DIR)
	set -eu; for dir in $(TF_CHECK_DIRS); do \
		terraform -chdir="$$dir" init -backend=false >/dev/null; \
		terraform -chdir="$$dir" validate; \
		terraform -chdir="$$dir" test; \
	done

gcp-infra-plan:
	terraform -chdir=$(TF_CONTEST_DIR) plan $(TF_VAR_FILE) $(TF_PROJECT_VAR)

gcp-infra-apply:
	terraform -chdir=$(TF_CONTEST_DIR) apply $(TF_VAR_FILE) $(TF_PROJECT_VAR)

gcp-infra-destroy:
	terraform -chdir=$(TF_CONTEST_DIR) destroy $(TF_VAR_FILE) $(TF_PROJECT_VAR)

# TEAM でチームを選ぶ（1 始まり）
gcp-benchmark:
	go -C bench run . \
		-target "http://$$(terraform -chdir=$(TF_CONTEST_DIR) output -json team_outputs | jq -r '.[$(or $(TEAM),1) - 1].router_public_address'):8080" \
		-host "$$(terraform -chdir=$(TF_CONTEST_DIR) output -json team_outputs | jq -r '.[$(or $(TEAM),1) - 1].app_hostname')" \
		-scale large \
		$(BENCH_ARGS)

# ベンチを Cloud Run Jobs（本番の Supervisor と同じ 4 vCPU / 8 GiB、Cloud NAT 固定 IP）から実行する。
# supervisor/Dockerfile のビルド → Artifact Registry へ push → Cloud Run Job 実行 → 結果を var/gcp-bench/ へ取得
.PHONY: gcp-bench-runner-init gcp-bench-runner-plan gcp-bench-runner-apply gcp-bench-run gcp-bench-image gcp-bench-show

gcp-bench-runner-init:
	terraform -chdir=$(TF_RUNNER_DIR) init

gcp-bench-runner-plan:
	terraform -chdir=$(TF_RUNNER_DIR) plan $(TF_VAR_FILE) $(TF_PROJECT_VAR)

gcp-bench-runner-apply:
	terraform -chdir=$(TF_RUNNER_DIR) apply $(TF_VAR_FILE) $(TF_PROJECT_VAR)

# TEAM は必須（8,9,10 のように並べると同時に流す）。IMAGE（repository@digest）を指定するとビルドと push を省く
gcp-bench-run:
	TEAM="$(TEAM)" BENCH_ARGS="$(BENCH_ARGS)" IMAGE="$(IMAGE)" HOST_STATS="$(HOST_STATS)" $(TF_RUNNER_DIR)/run.sh run

gcp-bench-image:
	$(TF_RUNNER_DIR)/run.sh image

gcp-bench-show:
	$(TF_RUNNER_DIR)/run.sh show $(RUN)

# ポータルの Supervisor（provisioning/gcp/supervisor）用のイメージ。supervisor/Dockerfile に投稿用の写真のアーカイブと
# 初期データの画像のダイジェストの表を同梱して linux/amd64 でビルドし、Artifact Registry へ push して、
# Terraform の image に書く値（repository@digest）を表示する。どちらも bench-runner の結果バケットの assets/ から var/photos/ に取る
# （PHOTOS_GCS、DIGESTS_GCS で別の場所を指定できる）
.PHONY: supervisor-photos supervisor-image
SUPERVISOR_PHOTOS = var/photos/merged.zip
SUPERVISOR_DIGESTS = var/photos/image-digests-large.bin
SUPERVISOR_ASSETS = gs://$$(terraform -chdir=$(TF_RUNNER_DIR) output -raw bucket)/assets
supervisor-photos: $(SUPERVISOR_PHOTOS) $(SUPERVISOR_DIGESTS)
$(SUPERVISOR_PHOTOS):
	mkdir -p $(dir $@)
	gcloud storage cp "$(or $(PHOTOS_GCS),$(SUPERVISOR_ASSETS)/merged.zip)" $@
$(SUPERVISOR_DIGESTS):
	mkdir -p $(dir $@)
	gcloud storage cp "$(or $(DIGESTS_GCS),$(SUPERVISOR_ASSETS)/image-digests-large.bin)" $@

supervisor-image: $(SUPERVISOR_PHOTOS) $(SUPERVISOR_DIGESTS)
	SUPERVISOR_DIR="$(or $(SUPERVISOR_DIR),$(TF_SUPERVISOR_DIR))" $(TF_SUPERVISOR_DIR)/image.sh

# 初期データ（Large）の画像のダイジェストの表（bench -image-digests）を作る。すべての画像を描くので CPU 時間で
# 50 分ほどかかる。できた表は bench-runner の結果バケットの assets/image-digests-large.bin に置く
# （bench-runner の run.sh と make supervisor-photos がそこから取る）
.PHONY: bench-image-digests
bench-image-digests:
	cd bench && go run ./cmd/imagedigests -scale large -out ../var/image-digests/large.bin

check: proto-lint vet frontend-lint frontend-typecheck test build

.PHONY: dev-up dev-down dev-logs dev-check

dev-up:
	docker compose up -d --build --wait --wait-timeout 180

dev-down:
	docker compose down

dev-logs:
	docker compose logs -f

dev-check:
	python3 deploy/dev/smoke.py
