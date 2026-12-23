#!/bin/bash -e
# Creates YouTube timestamps for debate videos (accounts for xfade transition overlap).
MYSELF="$(readlink -f "$0")"
MYDIR="${MYSELF%/*}"
ME=$(basename "$MYSELF")

trap 'catch $? $LINENO' ERR
catch() {
  if [[ "$1" != "0" ]]; then
    error="$ME - returned $1 at line $2"
    >&2 echo "$error"
    notify-send "$error" 2>/dev/null || true
  fi
}

source "$MYDIR/_env.sh"
source "$(real require.sh)"

projectd="${1:-}"
require -d projectd
shift
projectd=$(readlink -f "$projectd")

transition_dur=""
while test $# -gt 0; do
  case "$1" in
    --transition-duration|-td) shift; transition_dur="$1" ;;
    -*) err "bad option '$1'"; exit 1 ;;
  esac
  shift
done

if [[ -z "$transition_dur" ]]; then
  if [[ -f "$projectd/.transition_dur" ]]; then
    transition_dur=$(tr -d '[:space:]' < "$projectd/.transition_dur")
  else
    transition_dur="0"
  fi
fi

chapters="$projectd/chapters.md"
echo "# CHAPTERS" > "$chapters"

elapsed_sec="0.0"
segments_json="$projectd/segments.json"

if [[ -s "$segments_json" ]]; then
  n=$(jq 'length' "$segments_json")
  for ((i=0; i<n; i++)); do
    seg_id=$(jq -r ".[$i].id" "$segments_json")
    seg_title=$(jq -r ".[$i].title // .[$i].id" "$segments_json")
    seg_audio=$(jq -r ".[$i].audio" "$segments_json")
    [[ "$seg_audio" != /* ]] && seg_audio="$projectd/$seg_audio"
    seg_mp4="$projectd/${seg_id}.mp4"

    src="$seg_mp4"
    [[ -f "$src" ]] || src="$seg_audio"
    [[ -f "$src" ]] || continue

    if [[ $i -eq 0 ]]; then
      echo "0:00 $seg_title" >> "$chapters"
    else
      rounded=$(awk -v t="$elapsed_sec" 'BEGIN{printf "%d", int(t + 0.5)}')
      ts=$(clock.sh "$rounded")
      echo "$ts $seg_title" >> "$chapters"
    fi

    dur=$(probe_duration "$src")
    [[ -z "$dur" ]] && dur="0"
    elapsed_sec=$(awk -v e="$elapsed_sec" -v d="$dur" -v td="$transition_dur" 'BEGIN{v=e+d-td; printf "%.3f", (v>0?v:0)}')
  done
else
  # Legacy fallback
  echo "0:00 INTRO" >> "$chapters"
  mapfile -t segs < <(find "$projectd" -maxdepth 1 -type f -name "*-with-pause.ogg" | sort)
  idx=0
  for seg in "${segs[@]}"; do
    dur=$(probe_duration "$seg")
    [[ -z "$dur" ]] && dur="0"
    if [[ $idx -gt 0 ]]; then
      rounded=$(awk -v t="$elapsed_sec" 'BEGIN{printf "%d", int(t + 0.5)}')
      ts=$(clock.sh "$rounded")
      label=$(basename "$seg" | sed -E 's/^[0-9]+-debate-//; s/-with-pause\.ogg$//; s/_/ /g')
      echo "$ts ${label^}" >> "$chapters"
    fi
    elapsed_sec=$(awk -v e="$elapsed_sec" -v d="$dur" -v td="$transition_dur" 'BEGIN{v=e+d-td; printf "%.3f", (v>0?v:0)}')
    idx=$((idx+1))
  done
fi

cat "$chapters"
