#!/bin/bash -e
# @installable
# Re-renders a debate project from existing debate.md / segments.json & audio files.
# Delegates to ai-debate.sh --render-only (regenerating any missing TTS first via faceless-yt).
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
projectd=$(readlink -f "$projectd")

bg_mode="3d"
suspend=false
extra_args=()

while test $# -gt 0; do
  case "$1" in
    --suspend) suspend=true ;;
    --bg-mode) shift; bg_mode="$1" ;;
    --tts-regen) ;; # handled automatically for any missing segment audio
    *) extra_args+=("$1") ;;
  esac
  shift
done

# Back up previous rendered segment MP4s
mkdir -p "$projectd/leftovers"
shopt -s nullglob
for v in "$projectd"/*.mp4; do
  [[ "$(basename "$v")" == "bg-stage.mp4" ]] && continue
  mv "$v" "$projectd/leftovers/"
done
shopt -u nullglob

# Regenerate any missing audio listed in segments.json using existing script text
segments_json="$projectd/segments.json"
if [[ -s "$segments_json" ]]; then
  n=$(jq 'length' "$segments_json")
  for ((i=0; i<n; i++)); do
    seg_id=$(jq -r ".[$i].id" "$segments_json")
    seg_role=$(jq -r ".[$i].role" "$segments_json")
    seg_audio=$(jq -r ".[$i].audio" "$segments_json")
    seg_raw=$(jq -r ".[$i].raw_text // \"\"" "$segments_json")
    [[ "$seg_audio" != /* ]] && seg_audio="$projectd/$seg_audio"
    [[ -n "$seg_raw" && "$seg_raw" != /* ]] && seg_raw="$projectd/$seg_raw"

    if [[ ! -f "$seg_audio" && -f "$seg_raw" ]]; then
      voice_role="$seg_role"
      [[ "$voice_role" == "outro" ]] && voice_role="mediator"
      voicef="$projectd/tts_${voice_role}.dat"
      if [[ -f "$voicef" ]]; then
        provider=$(cut -d'|' -f1 "$voicef")
        tts_voice=$(cut -d'|' -f2 "$voicef")
        info "regenerating missing TTS for $seg_id ($provider) ..."
        "$TTS_BIN" "$(cat "$seg_raw")" --tts-provider "$provider" --voice "$tts_voice" --speed 1.14 --start 0.30 --end 0.40 -o "$seg_audio" >/dev/null
      fi
    fi
  done
fi

args=("$projectd" --render-only --bg-mode "$bg_mode" "${extra_args[@]}")
[[ "$suspend" == true ]] && args+=(--suspend)
exec "$MYDIR/ai-debate.sh" "${args[@]}"
