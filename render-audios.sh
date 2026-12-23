#!/bin/bash -e
# @installable
# Renders all debate audio segments into stage videos with cumulative momentum tracking.
MYSELF="$(readlink -f "$0")"
MYDIR="${MYSELF%/*}"
ME=$(basename "$MYSELF")

trap 'catch $? $LINENO' ERR
catch() {
  if [[ "$1" != "0" ]]; then
    err "$ME - returned $1 at line $2"
  fi
}

source "$MYDIR/_env.sh"
source "$(real require.sh)"

projectd="${1:-}"
require -d projectd
shift

width=1920
height=1080
bg_video=""
subs=true
sfx=true
enable_stamps=true
enable_momentum=true
chapters_only=false

while test $# -gt 0; do
  case "$1" in
    --width|-w) shift; width="$1" ;;
    --height|-h) shift; height="$1" ;;
    --sd) width=1280; height=720 ;;
    --bg-video) shift; bg_video="$1" ;;
    --subs) subs=true ;;
    --no-subs) subs=false ;;
    --sfx) sfx=true ;;
    --no-sfx) sfx=false ;;
    --stamps) enable_stamps=true ;;
    --no-stamps) enable_stamps=false ;;
    --momentum-bar) enable_momentum=true ;;
    --no-momentum-bar) enable_momentum=false ;;
    --chapters-only) chapters_only=true ;;
    -*)
      err "bad option '$1'"
      exit 1
      ;;
  esac
  shift
done

projectd=$(readlink -f "$projectd")
if [[ -z "$bg_video" && -f "$projectd/bg-stage.mp4" ]]; then
  bg_video="$projectd/bg-stage.mp4"
fi

if command -v keep-gnome-alive.sh >/dev/null 2>&1; then
  nohup keep-gnome-alive.sh rendering >/dev/null 2>&1 &
fi

momentum=50
bg_offset="0"
segments_json="$projectd/segments.json"

if [[ -s "$segments_json" ]]; then
  seg_total=$(jq 'length' "$segments_json")
  for ((i=0; i<seg_total; i++)); do
    seg_id=$(jq -r ".[$i].id" "$segments_json")
    seg_role=$(jq -r ".[$i].role" "$segments_json")
    seg_title=$(jq -r ".[$i].title // .[$i].id" "$segments_json")
    seg_badge=$(jq -r ".[$i].round_badge // \"AI DEBATE\"" "$segments_json")
    seg_audio=$(jq -r ".[$i].audio" "$segments_json")
    seg_raw=$(jq -r ".[$i].raw_text // \"\"" "$segments_json")
    seg_spoken=$(jq -r ".[$i].spoken_text // \"\"" "$segments_json")
    seg_asker=$(jq -r ".[$i].asker_label // \"AUDIENCE Q&A\"" "$segments_json")
    seg_target=$(jq -r ".[$i].target_name // \"\"" "$segments_json")

    if [[ "$chapters_only" == true ]]; then
      echo "$seg_badge | $seg_title"
      continue
    fi

    [[ "$seg_audio" != /* ]] && seg_audio="$projectd/$seg_audio"
    [[ -n "$seg_raw" && "$seg_raw" != /* ]] && seg_raw="$projectd/$seg_raw"
    [[ -n "$seg_spoken" && "$seg_spoken" != /* ]] && seg_spoken="$projectd/$seg_spoken"

    if [[ ! -f "$seg_audio" ]]; then
      warn "missing audio for segment $seg_id: $seg_audio (skipping)"
      continue
    fi

    # Snap momentum decisively toward winner on judge turn
    if [[ "$seg_role" == "judge" && -f "$projectd/scores.json" ]]; then
      win=$(jq -r '.winner // ""' "$projectd/scores.json")
      if [[ "$win" == "positive" ]]; then
        momentum=78
      elif [[ "$win" == "negative" ]]; then
        momentum=22
      fi
    fi

    seg_out="$projectd/${seg_id}.mp4"
    declare -a r_args=(
      "$seg_audio"
      --role "$seg_role"
      --stage-title "$seg_title"
      --round-badge "$seg_badge"
      --seg-index "$i"
      --seg-total "$seg_total"
      --momentum "$momentum"
      --bg-offset "$bg_offset"
      --width "$width"
      --height "$height"
      --out "$seg_out"
      --asker-label "$seg_asker"
    )
    [[ -n "$seg_raw" && -f "$seg_raw" ]] && r_args+=(--raw-text "$seg_raw")
    [[ -n "$seg_spoken" && -f "$seg_spoken" ]] && r_args+=(--spoken-text "$seg_spoken")
    [[ -n "$bg_video" && -f "$bg_video" ]] && r_args+=(--bg-video "$bg_video")
    [[ -n "$seg_target" ]] && r_args+=(--target-name "$seg_target")
    [[ "$subs" == false ]] && r_args+=(--no-subs)
    [[ "$sfx" == false ]] && r_args+=(--no-sfx)
    [[ "$enable_stamps" == false ]] && r_args+=(--no-stamps)
    [[ "$enable_momentum" == false ]] && r_args+=(--no-momentum-bar)

    "$MYDIR/render-audio.sh" "${r_args[@]}"

    # Advance background video offset seamlessly so rounds don't restart from frame 0
    seg_dur=$(probe_duration "$seg_audio")
    if [[ -n "$seg_dur" ]]; then
      bg_offset=$(awk -v o="$bg_offset" -v d="$seg_dur" 'BEGIN{printf "%.3f", o + d}')
    fi

    # Update cumulative momentum for next turn from synced cues.json
    cues_file="$projectd/cache/cues-$(basename "${seg_audio%.*}").json"
    if [[ -f "$cues_file" && ( "$seg_role" == "positive" || "$seg_role" == "negative" ) ]]; then
      delta=$(jq -r '.net_momentum // 0' "$cues_file")
      if [[ "$seg_role" == "positive" ]]; then
        momentum=$((momentum + delta))
      else
        momentum=$((momentum - delta))
      fi
      [[ $momentum -lt 15 ]] && momentum=15
      [[ $momentum -gt 85 ]] && momentum=85
    fi
  done
else
  # Legacy fallback for older projects without segments.json
  mapfile -t audios < <(find "$projectd" -maxdepth 1 -type f -name "*-with-pause.ogg" | sort)
  [[ ${#audios[@]} -eq 0 ]] && mapfile -t audios < <(find "$projectd" -maxdepth 1 -type f -name "*.ogg" | sort)
  seg_total=${#audios[@]}
  for ((i=0; i<seg_total; i++)); do
    audio="${audios[$i]}"
    if [[ "$chapters_only" == true ]]; then
      basename "$audio"
      continue
    fi
    "$MYDIR/render-audio.sh" "$audio" \
      --seg-index "$i" --seg-total "$seg_total" \
      --momentum "$momentum" --width "$width" --height "$height" \
      ${bg_video:+--bg-video "$bg_video"}
  done
fi

if command -v keep-gnome-alive.sh >/dev/null 2>&1; then
  keep-gnome-alive.sh rendering stop >/dev/null 2>&1 || true
fi
info "$ME - done"
