#!/usr/bin/env bash
# =============================================================================
# auto/run-daily.sh : 매일 실행 (systemd 타이머 dba-repo-auto.timer)
#
#   1) 보류 확인: /etc/dba-repo/hold 가 있으면 알림만 하고 종료 (hold-<저장소 ID> 는 그 저장소만 제외)
#   2) git pull (GIT_PULL=1)
#   3) OS 마다 (기본 al2023 = targets.conf, 그다음 EXTRA_OS 의 OS = targets-<os>.conf):
#      check-updates.sh 로 새 버전 확인
#   4) MODE=notify  → 결과만 Slack 으로
#      MODE=publish → 새 버전마다 release.sh (빌드·검사·서명·S3 업로드, OSS_OS 면 OSS 사본까지), 결과를 Slack 으로
#                     같은 버전이라도 함께 빌드하는 구성 요소(감사 플러그인)가 새로 나왔으면 Release+1 로 재빌드·배포
#      보관 정책 (publish-s3.sh prune): 기본은 확인만, 정리 대상이 바뀐 날만 알림 (PRUNE_DELETE=1 이면 정리)
#   5) 현황 페이지 갱신 (status-page.sh → <BASE_URL>/status/index.html, 배포 기록은 $STATE_DIR/history.tsv)
#      (현황 페이지는 기본 OS 만. 다른 OS 의 배포 기록은 history-<os>.tsv)
#   한 저장소가 실패해도 나머지는 계속 진행. 로그: $LOG_DIR/<날짜>/
# =============================================================================
set -uo pipefail
. "$(dirname "$0")/lib.sh"

mkdir -p "$LOG_DIR" "$STATE_DIR"
exec 9>"$STATE_DIR/run.lock"
flock -n 9 || die "이미 실행 중입니다 ($STATE_DIR/run.lock)"

DAY_LOG="$LOG_DIR/$(date +%Y%m%d-%H%M)"; mkdir -p "$DAY_LOG"
HOST="$(hostname -s)"

if [ -e "$HOLD_FILE" ]; then
  notify ":double_vertical_bar: [dba-repo] 자동 배포 보류 중 ($HOLD_FILE 있음, $HOST)"
  bash "$AUTO_DIR/status-page.sh" >"$DAY_LOG/status-page.log" 2>&1 || true   # 보류 표시 (마지막 확인 결과로)
  exit 0
fi

if [ "${GIT_PULL:-1}" = "1" ]; then
  git -C "$ROOT_DIR" pull -q --ff-only >"$DAY_LOG/git-pull.log" 2>&1 \
    || { notify ":x: [dba-repo] git pull 실패 ($HOST) — 로그: $DAY_LOG/git-pull.log"; exit 1; }
  # pull 로 바뀐 스크립트를 쓰도록 다시 읽음
  . "$AUTO_DIR/lib.sh"
fi

# OS 하나 처리: 새 버전 확인 → (publish) 빌드·검사·배포. 기본 OS(al2023)는 targets.conf, check.tsv, history.tsv
#   EXTRA_OS 의 OS 는 targets-<os>.conf, check-<os>.tsv, history-<os>.tsv, 알림 머리말 [dba-repo/<os>]
run_os() {  # run_os <os>   (하위 셸에서 실행: lib.sh 를 그 OS 로 다시 읽음)
  export TARGET_OS="$1"; unset TARGETS_FILE
  . "$AUTO_DIR/lib.sh"
  local sfx="" tag="[dba-repo]" st repo pkg cv cr nv why u nrel lf start result extra hist
  [ "$TARGET_OS" = al2023 ] || { sfx="-$TARGET_OS"; tag="[dba-repo/$TARGET_OS]"; }
  [ -f "$TARGETS_FILE" ] || { log "$TARGET_OS: 대상 목록 없음 ($TARGETS_FILE), 건너뜀"; return 0; }
  hist="$STATE_DIR/history$sfx.tsv"

  log "새 버전 확인: $TARGET_OS (MODE=$MODE)"
  bash "$AUTO_DIR/check-updates.sh" > "$DAY_LOG/check$sfx.tsv" 2> "$DAY_LOG/check$sfx.log"
  local updates=() lines=()
  # updates 항목: "<저장소 ID> <버전> <Release>"  (update = 새 버전 Release 1, rebuild = 같은 버전 Release+1)
  while IFS=$'\t' read -r st repo pkg cv cr nv why; do
    case "$st" in
      update)  if held "$repo"; then lines+=("• $repo: $pkg $cv → *$nv* (보류)")
               else updates+=("$repo $nv 1"); lines+=("• $repo: $pkg $cv → *$nv*"); fi ;;
      rebuild) if held "$repo"; then lines+=("• $repo: $pkg $cv-$cr → *$cv-$nv* 재빌드 ($why) (보류)")
               else updates+=("$repo $cv $nv"); lines+=("• $repo: $pkg $cv-$cr → *$cv-$nv* 재빌드 ($why)"); fi ;;
      wait)    log "$repo: $pkg $cv → $nv 대기 (배포 간격, $why 이후 배포)" ;;   # 매일 알리지 않음
      empty)   lines+=("• $repo: S3 에 없음 (벤더 최신 $nv) → TARGET_OS=$TARGET_OS publish-s3.sh bootstrap 필요") ;;
      error)   lines+=("• $repo: :warning: $nv") ;;
    esac
  done < "$DAY_LOG/check$sfx.tsv"

  if [ "${#lines[@]}" -eq 0 ]; then
    log "새 버전 없음: $TARGET_OS"
    [ "${NOTIFY_NO_UPDATE:-0}" = "1" ] && notify "$tag 새 버전 없음 ($HOST)"
  else
    notify "$(printf '%s 새 버전 확인 결과 (MODE=%s, %s)\n' "$tag" "$MODE" "$HOST"; printf '%s\n' "${lines[@]}")"
  fi

  [ "$MODE" = publish ] || return 0
  for u in ${updates[@]+"${updates[@]}"}; do
    read -r repo nv nrel <<<"$u"
    lf="$DAY_LOG/$repo$sfx-$nv-$nrel.log"
    start=$(date +%s)
    if bash "$AUTO_DIR/release.sh" "$repo" "$nv" "$nrel" >"$lf" 2>&1; then
      result="$(grep -Eo 'PASS [0-9]+ / FAIL [0-9]+' "$lf" | tail -1)"
      extra="$(grep -Eo '구성 요소: .*' "$lf" | tail -1)"
      # 배포 기록 (현황 페이지): 시각 저장소 버전 Release 결과 검사 분
      printf '%s\t%s\t%s\t%s\tok\t%s\t%s\n' "$(date +%s)" "$repo" "$nv" "$nrel" "$result" "$(( ($(date +%s)-start)/60 ))" >> "$hist"
      notify ":white_check_mark: $tag $repo $nv-$nrel 배포 완료 (검사 ${result:-?}, $(( ($(date +%s)-start)/60 ))분)${extra:+
$extra}
yum 반영: 최대 1시간 (metadata_expire)"
    else
      printf '%s\t%s\t%s\t%s\tfail\t%s\t%s\n' "$(date +%s)" "$repo" "$nv" "$nrel" \
        "$(grep -Eo 'PASS [0-9]+ / FAIL [0-9]+' "$lf" | tail -1)" "$(( ($(date +%s)-start)/60 ))" >> "$hist"
      notify ":x: $tag $repo $nv-$nrel 배포 실패 — S3 는 바뀌지 않음. 로그: $HOST:$lf
\`\`\`$(grep -E '\[FAIL\]|\[오류\]|error|Error' "$lf" | tail -15)\`\`\`"
    fi
    docker ps -aq --filter 'name=^rpmtest-' | xargs -r docker rm -f >/dev/null 2>&1 || true
  done
}

# 보관 정책 (publish-s3.sh prune). 기본은 확인만: 정리 대상이 어제와 달라졌을 때만 Slack 으로 알림.
#   PRUNE_DELETE=1 (그리고 MODE=publish) 일 때만 정리: repodata 에서 빼고, 하루 뒤 파일 삭제
run_prune() {  # run_prune <os>
  export TARGET_OS="$1"; unset TARGETS_FILE
  . "$AUTO_DIR/lib.sh"
  local sfx="" tag="[dba-repo]" out last cand del n sz act=--dry-run
  [ "$TARGET_OS" = al2023 ] || { sfx="-$TARGET_OS"; tag="[dba-repo/$TARGET_OS]"; }
  out="$DAY_LOG/prune$sfx.tsv"; last="$STATE_DIR/prune-last$sfx.tsv"
  [ "$MODE" = publish ] && [ "${PRUNE_DELETE:-0}" = 1 ] && act=--delete
  bash "$AUTO_DIR/publish-s3.sh" prune "$act" > "$out" 2> "$DAY_LOG/prune$sfx.log" \
    || { notify ":warning: $tag 보관 정책(prune) 실패 — 로그: $HOST:$DAY_LOG/prune$sfx.log"; return 0; }
  cand="$(awk -F'\t' '$1=="candidate" {printf "• %s: %s\n", $2, $3}' "$out")"
  read -r n sz < <(awk -F'\t' '$1=="candidate" {n++; s+=$4} END {printf "%d %.1f\n", n, s/1048576}' "$out")
  del="$(awk -F'\t' '$1=="deleted" {n++; s+=$4} END {if (n) printf "%d개 (%.1f MB)", n, s/1048576}' "$out")"
  if [ "$act" = --delete ]; then
    [ "$n" -gt 0 ] && notify "$tag 보관 정책: ${n}개 (${sz} MB) repodata 에서 뺌 — 파일은 ${PRUNE_DELAY_HOURS:-24}시간 뒤 삭제
$cand"
    [ -n "$del" ] && notify "$tag 보관 정책: 파일 삭제 $del"
  elif [ "$n" -gt 0 ] && ! cmp -s <(grep '^candidate' "$out") <(grep '^candidate' "$last" 2>/dev/null); then
    notify "$tag 보관 정책 확인 (지우지 않음, PRUNE_DELETE=1 이면 정리): ${n}개 ${sz} MB
$cand"
  fi
  cp "$out" "$last"
}

for os in al2023 $EXTRA_OS; do
  ( run_os "$os" ) || notify ":x: [dba-repo/$os] 처리 중 오류 ($HOST) — 로그: $DAY_LOG"
  ( run_prune "$os" ) || true
done

# 현황 페이지 (<BASE_URL>/status/index.html). 실패해도 배포 결과에는 영향 없음
bash "$AUTO_DIR/status-page.sh" "$DAY_LOG/check.tsv" >"$DAY_LOG/status-page.log" 2>&1 \
  || notify ":warning: [dba-repo] 현황 페이지 갱신 실패 — 로그: $HOST:$DAY_LOG/status-page.log"

# 정리: 오래된 원본 tarball, 로그
find "$ROOT_DIR/sources" -maxdepth 1 -type f -mtime +"${SOURCES_KEEP_DAYS:-7}" -delete 2>/dev/null || true
find "$LOG_DIR" -mindepth 1 -maxdepth 1 -type d -mtime +90 -exec rm -rf {} + 2>/dev/null || true
log "종료"
