#!/usr/bin/env bash
# ベンチを Cloud Run Job で 1 回走らせる。ビルド → Artifact Registry へ push → Cloud Run Job 実行 → GCS から結果を取得 → 要約を表示。
#
#   run.sh run           TEAM（必須。8,9,10 のように並べると各チームへ同時に流す）、BENCH_ARGS、
#                        IMAGE（指定するとビルドと push を省く）、HOST_STATS=0（チームの VM の統計を取らない）、
#                        PHOTOS（投稿に使う写真のアーカイブの GCS キー。既定 assets/merged.zip。none なら生成画像）、
#                        DIGESTS（初期データの画像のダイジェストの表の GCS キー。既定 assets/image-digests-large.bin。
#                        none なら渡さず、ベンチは画像を描き直して比べる）
#   run.sh image         ビルドと push だけ行い、イメージ（repository@digest）を表示する
#   run.sh show [RUN_ID] 取得済みの結果の要約を表示する（省略すると最新）
#
# 環境変数:
#   CONTEST_DIR（チーム環境の Terraform ディレクトリ、既定 provisioning/gcp）
#   RUNNER_DIR（この基盤の Terraform ディレクトリ、既定 provisioning/gcp/bench-runner）
#   RESULTS_DIR（結果の保存先、既定 var/gcp-bench）
#   GCE_ZONE（チーム VM のゾーン。team_outputs に zone がない場合の既定値: asia-northeast1-a）
#   CONTEST_PROJECT_ID（チーム VM がある GCP プロジェクト。未指定時は runner の project_id）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
RUNNER_DIR="${RUNNER_DIR:-$ROOT/provisioning/gcp/bench-runner}"
CONTEST_DIR="${CONTEST_DIR:-$ROOT/provisioning/gcp}"
RESULTS_DIR="${RESULTS_DIR:-$ROOT/var/gcp-bench}"
GCE_ZONE="${GCE_ZONE:-asia-northeast1-a}"

log() { printf '[gcp-bench] %s\n' "$*" >&2; }
die() {
	log "$*"
	exit 2
}

# 複数チームへ同時に流すときは、親が読んだ Terraform の出力を BENCH_RUN_INFRA と BENCH_RUN_TEAM_OUTPUTS で子に渡す
load_infra() {
	INFRA="${BENCH_RUN_INFRA:-$(terraform -chdir="$RUNNER_DIR" output -json infra)}"
	PROJECT_ID="$(jq -r .project_id <<<"$INFRA")"
	REGION="$(jq -r .region <<<"$INFRA")"
	REPOSITORY="$(jq -r .repository_url <<<"$INFRA")"
	BUCKET="$(jq -r .bucket <<<"$INFRA")"
	JOB_NAME="$(jq -r .job_name <<<"$INFRA")"
	CONTEST_PROJECT_ID="${CONTEST_PROJECT_ID:-$PROJECT_ID}"
}

# supervisor/Dockerfile をそのまま使い、本番の Supervisor と同じ bench のバイナリを作る。
# タグはイメージの内容から決めるので、変更がなければ push を省く。
build_and_push() {
	local local_tag="isucon2026-bench-runner:local" id tag digest registry
	log "building supervisor/Dockerfile"
	# provenance を付けるとビルドのたびに ID が変わる
	docker build --platform linux/amd64 --provenance=false -f "$ROOT/supervisor/Dockerfile" \
		-t "$local_tag" "$ROOT" >&2
	# containerd image store では iidfile の config digest でタグ付けできないため、登録済みの ID を使う
	id="$(docker image inspect "$local_tag" --format '{{.Id}}')"
	tag="$(cut -d: -f2 <<<"$id" | cut -c1-16)"
	registry="${REPOSITORY%%/*}"
	if digest="$(gcloud artifacts docker images describe "$REPOSITORY:$tag" \
		--project="$PROJECT_ID" --format='value(image_summary.digest)' 2>/dev/null)" && [[ -n "$digest" ]]; then
		log "image $tag is already in Artifact Registry"
	else
		log "pushing $REPOSITORY:$tag"
		gcloud auth configure-docker "$registry" --quiet >/dev/null
		docker tag "$id" "$REPOSITORY:$tag"
		docker push "$REPOSITORY:$tag" >&2
		digest="$(gcloud artifacts docker images describe "$REPOSITORY:$tag" \
			--project="$PROJECT_ID" --format='value(image_summary.digest)')"
	fi
	[[ "$digest" == sha256:* ]] || die "failed to resolve digest for $REPOSITORY:$tag"
	IMAGE="$REPOSITORY@$digest"
}

# Cloud Run Job のイメージを更新する（並行実行では親が 1 回だけ行う）
update_job_image() {
	local image="$1"
	log "updating Cloud Run Job $JOB_NAME image to $image"
	gcloud run jobs update "$JOB_NAME" \
		--project="$PROJECT_ID" \
		--region="$REGION" \
		--image="$image" \
		--quiet >/dev/null
}

# 同じ Host へ走行中の Cloud Run Job 実行があれば止める（initialize が互いのデータを消すため）
ensure_idle() {
	local host="$1" busy
	busy="$(gcloud run jobs executions list \
		--job="$JOB_NAME" \
		--project="$PROJECT_ID" \
		--region="$REGION" \
		--format=json 2>/dev/null |
		jq -r --arg host "$host" '
			.[]
			| select((.status.runningCount // 0) > 0)
			| select(any(.spec.template.spec.containers[]?.env[]?; .name == "BENCH_HOST" and .value == $host))
			| .metadata.name' || true)"
	[[ -z "$busy" ]] || die "another benchmark is running against $host: $busy"
}

HOST_STATS_DIR=/tmp/isureal-bench-stats
# Router の HAProxy の統計（runtime API の show stat）を「プロキシ.サーバー.列: 値」の行にする。ほかのホストでは何も出さない。
HAPROXY_STATS="$(
	cat <<'EOF'
timeout 5 bash -c 'exec 3<>/dev/tcp/127.0.0.1/18001 && echo "show stat" >&3 && cat <&3' 2>/dev/null | awk -F, 'NR == 1 { sub(/^# /, ""); for (i = 1; i <= NF; i++) column[i] = $i; next } NF > 2 { for (i = 3; i <= NF; i++) if ($i ~ /^[0-9]+$/) print $1 "." $2 "." column[i] ": " $i }'
EOF
)"

# Router、app、db の GCE インスタンス名・役割・ゾーンを "INSTANCE ROLE ZONE" の行で返す
team_hosts() {
	local team_json="$1" zone
	zone="$(jq -r --arg fallback "$GCE_ZONE" '.zone // $fallback' <<<"$team_json")"
	# インスタンス名マップまたは一覧から "name role zone" を解決する
	local names
	names="$(jq -r '
		if (.router_instance_name // "") != "" then
			[(.router_instance_name)] + (.service_instance_names // [])
		elif (.router_instance_id // "") != "" then
			[(.router_instance_id)] + (.service_instance_ids // [])
		else
			[(.routerInstanceId // empty)] + (.serviceInstanceIds // [])
		end
		| .[] | select(. != "")
	' <<<"$team_json")"
	[[ -n "$names" ]] || return 0
	local inst role
	while read -r inst; do
		[[ -n "$inst" ]] || continue
		# インスタンス名末尾（team1-router → router、team1-db1 → db1）を役割として使う。
		# 数値 ID の場合は gcloud compute instances list で名前を引く。
		if [[ "$inst" =~ ^[0-9]+$ ]]; then
			local resolved
			resolved="$(gcloud compute instances list \
				--project="$CONTEST_PROJECT_ID" \
				--filter="id=$inst" \
				--format='value(name,zone.basename())' | head -1)"
			[[ -n "$resolved" ]] || continue
			inst="$(awk '{print $1}' <<<"$resolved")"
			zone="$(awk '{print $2}' <<<"$resolved")"
		fi
		role="${inst##*-}"
		printf '%s %s %s\n' "$inst" "$role" "$zone"
	done <<<"$names"
}

gce_ssh() {
	local inst="$1" zone="$2" script="$3"
	gcloud compute ssh "$inst" \
		--project="$CONTEST_PROJECT_ID" \
		--zone="$zone" \
		--tunnel-through-iap \
		--quiet \
		--command="sudo bash -s" <<<"$script"
}

start_host_stats() {
	local run_id="$1" hosts="$2"
	local script inst role zone pids=()
	script="$(
		cat <<EOF
set -eu
d=$HOST_STATS_DIR/$run_id
rm -rf "\$d"
mkdir -p "\$d"
cat >"\$d/sampler.sh" <<'SAMPLER'
$(cat "$RUNNER_DIR/sampler.sh")
SAMPLER
tc -s qdisc show >"\$d/tc-start.txt" 2>&1 || true
$HAPROXY_STATS >"\$d/haproxy-start.txt"
[ -s "\$d/haproxy-start.txt" ] || rm -f "\$d/haproxy-start.txt"
nohup setsid sh "\$d/sampler.sh" "\$d/stop" 1800 >"\$d/stats.tsv" 2>/dev/null </dev/null &
EOF
	)"
	while read -r inst role zone; do
		[[ -n "$inst" ]] || continue
		(gce_ssh "$inst" "$zone" "$script" >/dev/null || log "failed to start stats on $role ($inst)") &
		pids+=("$!")
	done <<<"$hosts"
	local pid
	for pid in "${pids[@]}"; do
		wait "$pid" || true
	done
}

collect_host_stats() {
	local run_id="$1" dir="$2" hosts="$3"
	local script inst role zone pids=() tmp
	script="$(
		cat <<EOF
d=$HOST_STATS_DIR/$run_id
[ -d "\$d" ] || exit 1
touch "\$d/stop"
sleep 2
tc -s qdisc show >"\$d/tc-end.txt" 2>&1 || true
[ ! -e "\$d/haproxy-start.txt" ] || $HAPROXY_STATS >"\$d/haproxy-end.txt"
rm -f "\$d/sampler.sh" "\$d/stop"
tar -C "\$d" -czf - . | base64 -w0
rm -rf "\$d"
EOF
	)"
	tmp="$(mktemp -d)"
	while read -r inst role zone; do
		[[ -n "$inst" ]] || continue
		(gce_ssh "$inst" "$zone" "$script" >"$tmp/$role.b64" 2>/dev/null || true) &
		pids+=("$!")
	done <<<"$hosts"
	local pid
	for pid in "${pids[@]}"; do
		wait "$pid" || true
	done
	while read -r inst role zone; do
		[[ -n "$inst" ]] || continue
		if [[ -s "$tmp/$role.b64" ]]; then
			mkdir -p "$dir/hosts/$role"
			base64 -d <"$tmp/$role.b64" | tar -xz -C "$dir/hosts/$role" || log "failed to extract stats of $role"
		else
			log "no stats from $role ($inst)"
		fi
	done <<<"$hosts"
	rm -rf "$tmp"
	if [[ -d "$dir/hosts" ]]; then
		gcloud storage cp -r "$dir/hosts" "gs://$BUCKET/host-stats/$run_id/" >/dev/null 2>&1 || true
	fi
}

# ディスクの実測値と比べるため、GCE VM のマシンタイプと接続ディスク（Hyperdisk / PD の IOPS・スループット）を hosts/<役割>/disk.json に書く
save_disk_limits() {
	local dir="$1" hosts="$2" inst role zone info machine_type disk_entries disk_name dev_name disk_info
	while read -r inst role zone; do
		[[ -n "$inst" && -d "$dir/hosts/$role" ]] || continue
		info="$(gcloud compute instances describe "$inst" \
			--project="$CONTEST_PROJECT_ID" \
			--zone="$zone" \
			--format=json 2>/dev/null || true)"
		[[ -n "$info" ]] || continue
		machine_type="$(jq -r '.machineType | split("/") | last' <<<"$info")"
		disk_entries="[]"
		while read -r dev_name disk_name; do
			[[ -n "$disk_name" ]] || continue
			disk_info="$(gcloud compute disks describe "$disk_name" \
				--project="$CONTEST_PROJECT_ID" \
				--zone="$zone" \
				--format=json 2>/dev/null || true)"
			[[ -n "$disk_info" ]] || continue
			disk_entries="$(jq -n \
				--argjson acc "$disk_entries" \
				--arg dev "$dev_name" \
				--argjson d "$disk_info" '
				$acc + [{
					name: $d.name,
					deviceName: $dev,
					type: (($d.type // "") | split("/") | last),
					sizeGb: (($d.sizeGb // "0") | tonumber),
					provisionedIops: (if $d.provisionedIops then ($d.provisionedIops | tonumber) else null end),
					provisionedThroughput: (if $d.provisionedThroughput then ($d.provisionedThroughput | tonumber) else null end)
				}]')"
		done < <(jq -r '.disks[] | [(.deviceName // ""), ((.source // "") | split("/") | last)] | @tsv' <<<"$info")
		jq -n --arg mt "$machine_type" --argjson disks "$disk_entries" \
			'{machineType: $mt, disks: $disks}' >"$dir/hosts/$role/disk.json"
	done <<<"$hosts"
}

show() {
	local dir="$1" result="$1/result.json"
	jq -r '"run:     \(.runId)", "team:    \(.team) (\(.host) via \(.target))", "commit:  \(.commit)", "image:   \(.image)", "args:    \(.benchArgs | join(" "))", "exit:    \(.exitCode)"' "$dir/meta.json"
	if [[ ! -s "$result" ]]; then
		log "result.json is missing; see $dir/bench.log or Cloud Logging"
		return
	fi
	jq -r '
		"pass:    \(.pass)", "score:   \(.score)",
		(if .reason then "reason:  \(.reason)" else empty end),
		"seed:    \(.seed)", "users:   \(.users | tojson)", "grandPrix: \(.grandPrix | tojson)", "reputation: \(.reputation)",
		"breakdown: \(.breakdown | tojson)",
		"days (region day: users at the start + newcomers -> gate passes (gate p50/p90), failure rate; from the previous day: quick passes, missed):",
		((.days // [])[] | "  \(.region) \(.day): \(.population) + \(.newcomers) -> \(.passes) (\((.gateP50 // 0) / 1e6 | round)/\((.gateP90 // 0) / 1e6 | round) ms), \(.failRate * 10000 | round / 100)% of \(.ops); quick \(.quick // 0), missed \(.missed // 0)"),
		(.critical[]? | "critical: \(.)"),
		((.messages // [])[:20][] | "message: \(.)")
	' "$result"
	if [[ -e "$dir/stats.tsv" || -d "$dir/hosts" ]]; then
		echo
		python3 "$RUNNER_DIR/report.py" "$dir" | tee "$dir/report.txt"
	fi
	log "files: $dir"
}

team_outputs() {
	if [[ -n "${BENCH_RUN_TEAM_OUTPUTS:-}" ]]; then
		printf '%s' "$BENCH_RUN_TEAM_OUTPUTS"
	else
		terraform -chdir="$CONTEST_DIR" output -json team_outputs
	fi
}

# 複数チームへ同時に流す。ビルド、push、Terraform 出力の読み出し、Cloud Run Job のイメージ更新は 1 回だけ行い、
# チームごとの実行とサーバーの記録を並行して動かす。各チームの出力には [teamN] を付け、最後に全チームの結果をまとめて表示する。
run_many() {
	local t
	for t in "$@"; do
		[[ "$t" =~ ^[1-9][0-9]*$ ]] || die "invalid team number: $t"
	done
	[[ "$(printf '%s\n' "$@" | sort -u | wc -l)" -eq $# ]] || die "duplicate teams: $*"
	load_infra
	[[ -n "${IMAGE:-}" ]] || build_and_push
	update_job_image "$IMAGE"
	mkdir -p "$RESULTS_DIR"
	[[ -e "$RESULTS_DIR/runs.tsv" ]] || printf 'run\tteam\tcommit\tpass\tscore\targs\n' >"$RESULTS_DIR/runs.tsv"
	local parent pids=() status=0 pid
	parent="$(mktemp -d)"
	BENCH_RUN_TEAM_OUTPUTS="$(team_outputs)"
	export IMAGE BENCH_RUN_INFRA="$INFRA" BENCH_RUN_TEAM_OUTPUTS BENCH_RUN_PARENT="$parent" BENCH_RUN_JOB_UPDATED=1
	log "running teams $* in parallel with $IMAGE"
	for t in "$@"; do
		(TEAM="$t" "$0" run 2>&1 | sed -u "s/^/[team$t] /") &
		pids+=("$!")
	done
	for pid in "${pids[@]}"; do
		wait "$pid" || status=1
	done

	echo
	printf '%-5s %-24s %-5s %9s %4s\n' team run pass score exit
	local run_id dir
	for t in "$@"; do
		run_id="$(cat "$parent/$t" 2>/dev/null || true)"
		dir="$RESULTS_DIR/$run_id"
		if [[ -z "$run_id" || ! -s "$dir/result.json" ]]; then
			printf '%-5s %s\n' "$t" "${run_id:-(not started)} no result; see the [team$t] log above"
			status=1
			continue
		fi
		# shellcheck disable=SC2046
		printf '%-5s %-24s %-5s %9s %4s\n' "$t" "$run_id" $(jq -r '[.pass, .score] | @tsv' "$dir/result.json") \
			"$(jq -r .exitCode "$dir/meta.json")"
		[[ "$(jq -r .exitCode "$dir/meta.json")" == 0 ]] || status=1
	done
	for t in "$@"; do
		run_id="$(cat "$parent/$t" 2>/dev/null || true)"
		[[ -n "$run_id" && -e "$RESULTS_DIR/$run_id/report.txt" ]] || continue
		grep '^! ' "$RESULTS_DIR/$run_id/report.txt" | sed "s/^! /  team$t: /" || true
	done
	rm -r -- "$parent"
	log "details: $0 show <run>"
	return "$status"
}

cmd_run() {
	local teams list="${TEAM:-}"
	read -r -a teams <<<"${list//,/ }"
	if ((${#teams[@]} > 1)); then
		run_many "${teams[@]}"
		return
	fi
	[[ "${TEAM:-}" =~ ^[1-9][0-9]*$ ]] || die "set TEAM to the team number in $CONTEST_DIR"
	load_infra
	local team target host
	team="$(team_outputs | jq -c --argjson n "$TEAM" '.[] | select(.number == $n)')"
	target="$(jq -r '.router_public_address // .routerPublicAddress // empty' <<<"$team")"
	host="$(jq -r '.app_hostname // .appHostname // empty' <<<"$team")"
	[[ -n "$target" && -n "$host" ]] || die "team $TEAM has no Router in $CONTEST_DIR"
	ensure_idle "$host"

	[[ -n "${IMAGE:-}" ]] || build_and_push
	if [[ -z "${BENCH_RUN_JOB_UPDATED:-}" ]]; then
		update_job_image "$IMAGE"
	fi

	local run_id dir extra record_args rc started commit scale photos digests
	commit="$(git -C "$ROOT" rev-parse --short HEAD)"
	# イメージに入るディレクトリに未コミットの変更があれば印を付ける
	[[ -z "$(git -C "$ROOT" status --porcelain -- bench dataset supervisor portal)" ]] || commit+="+dirty"
	run_id="$(date -u +%Y%m%dT%H%M%SZ)-team$TEAM"
	dir="$RESULTS_DIR/$run_id"
	mkdir -p "$dir"
	[[ -z "${BENCH_RUN_PARENT:-}" ]] || echo "$run_id" >"$BENCH_RUN_PARENT/$TEAM"

	scale="${BENCH_SCALE:-large}"
	photos="${PHOTOS:-assets/merged.zip}"
	digests="${DIGESTS:-assets/image-digests-large.bin}"
	read -r -a extra <<<"${BENCH_ARGS:-}"

	local photo_record=() digest_record=""
	if [[ "$photos" != none && " ${extra[*]} " != *" -images "* ]]; then
		photo_record=(-images "gs://$BUCKET/$photos")
	fi
	if [[ "$digests" != none ]]; then
		digest_record="gs://$BUCKET/$digests"
	fi
	record_args="$(jq -n '$ARGS.positional' --args -- \
		-target "$target" -target-port 8080 -host "$host" -scale "$scale" "${photo_record[@]}" "${extra[@]}")"

	started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	jq -n --arg runId "$run_id" --arg team "$TEAM" --arg target "$target" --arg host "$host" \
		--arg image "$IMAGE" --arg commit "$commit" \
		--argjson benchArgs "$record_args" --arg imageDigests "$digest_record" --arg started "$started" \
		'{runId: $runId, team: ($team | tonumber), target: $target, host: $host, image: $image,
		  commit: $commit, benchArgs: $benchArgs, imageDigests: $imageDigests, startedAt: $started, exitCode: null}' >"$dir/meta.json"

	local hosts=""
	if [[ "${HOST_STATS:-1}" != 0 ]]; then
		hosts="$(team_hosts "$team")"
		if [[ -n "$hosts" ]]; then
			log "recording stats on $(awk '{print $2}' <<<"$hosts" | paste -sd, -)"
			start_host_stats "$run_id" "$hosts" || log "failed to start stats on the team servers"
		fi
	fi

	log "run $run_id: $IMAGE -> $host via $target"
	local env_spec
	env_spec="^@^RUN_ID=${run_id}@BENCH_TARGET=${target}@BENCH_HOST=${host}@BENCH_SCALE=${scale}@BENCH_PHOTOS=${photos}@BENCH_DIGESTS=${digests}@BENCH_EXTRA_ARGS=${BENCH_ARGS:-}"
	set +e
	gcloud run jobs execute "$JOB_NAME" \
		--project="$PROJECT_ID" \
		--region="$REGION" \
		--wait \
		--update-env-vars="$env_spec" >&2
	set -e

	if [[ -n "$hosts" ]]; then
		collect_host_stats "$run_id" "$dir" "$hosts" || log "failed to collect stats from the team servers"
		save_disk_limits "$dir" "$hosts" || log "failed to read the GCE disk limits"
	fi
	gcloud storage cp -r "gs://$BUCKET/runs/$run_id/*" "$dir/" >/dev/null 2>&1 || log "failed to download results"
	rc="$(cat "$dir/exit-code" 2>/dev/null || echo 2)"
	jq --argjson rc "$rc" --arg finished "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '.exitCode = $rc | .finishedAt = $finished' \
		"$dir/meta.json" >"$dir/meta.json.tmp" && mv "$dir/meta.json.tmp" "$dir/meta.json"
	if [[ -s "$dir/result.json" ]]; then
		mkdir -p "$RESULTS_DIR"
		[[ -e "$RESULTS_DIR/runs.tsv" ]] || printf 'run\tteam\tcommit\tpass\tscore\targs\n' >"$RESULTS_DIR/runs.tsv"
		jq -r --slurpfile meta "$dir/meta.json" \
			'[$meta[0].runId, $meta[0].team, $meta[0].commit, .pass, .score, ($meta[0].benchArgs | join(" "))] | @tsv' \
			"$dir/result.json" >>"$RESULTS_DIR/runs.tsv"
	fi
	if [[ -n "${BENCH_RUN_PARENT:-}" ]]; then
		# 並行実行では親がまとめて表示するので、要約はファイルに書くだけにする
		if [[ -e "$dir/stats.tsv" || -d "$dir/hosts" ]]; then
			python3 "$RUNNER_DIR/report.py" "$dir" >"$dir/report.txt"
		fi
		log "finished $run_id (exit $rc)"
	else
		show "$dir"
	fi
	return "$rc"
}

cmd_show() {
	local run_id="${1:-}"
	if [[ -z "$run_id" ]]; then
		[[ -d "$RESULTS_DIR" ]] && run_id="$(find "$RESULTS_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort | tail -1)"
		[[ -n "$run_id" ]] || die "no results in $RESULTS_DIR"
	fi
	[[ -d "$RESULTS_DIR/$run_id" ]] || die "no results for $run_id"
	show "$RESULTS_DIR/$run_id"
}

case "${1:-run}" in
run) cmd_run ;;
image)
	load_infra
	build_and_push
	echo "$IMAGE"
	;;
show) cmd_show "${2:-}" ;;
*) die "usage: $0 [run|image|show [RUN_ID]]" ;;
esac
