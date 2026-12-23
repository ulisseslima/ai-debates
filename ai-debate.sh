#!/bin/bash -e
# @installable
# Overhauled AI Debate generator reusing faceless-yt's shared engine.
# Generates structured comedic personas, a punchy 15-segment debate script with inline [tone] cues,
# expressive TTS (default: Fish Audio S2.1-Pro), topic-driven 3D stage background,
# dual-debater stage with RMS lip-sync, synced anime reactions, Ace-Attorney comic stamps,
# top momentum tug-of-war bar, Judge animated scoreboard, xfade assembly, soundtrack, chapters, & thumbnail.
#
# To resume a debate, pass the project directory or debate.md as the first argument.
MYSELF="$(readlink -f "$0")"
MYDIR="${MYSELF%/*}"
ME=$(basename "$MYSELF")

trap 'catch $? $LINENO "$BASH_COMMAND"' ERR
catch() {
  if [[ "$1" != "0" ]]; then
    err "$ME - returned $1 at line $2 ($3)"
  fi
}

source "$MYDIR/_env.sh"
source "$(real require.sh)"

usage() {
  cat <<EOF
Usage: $ME <topic | project_dir | debate.md> [options]

Options:
  --bg-mode <mode>          Background mode: 3d (default), 3d-frames, image, stock, none
  --bg-duration <sec>       Target duration for generated background loop (default: 45)
  --width, -w <n>           Output width (default: 1920)
  --height, -h <n>          Output height (default: 1080)
  --sd                      Shortcut for 1280x720
  --tts <provider>          TTS provider for ALL roles (default: fish)
  --tts-a <provider>        TTS provider for mediator/judge/audience (default: fish)
  --tts-b <provider>        TTS provider for debaters (default: fish)
  --tts-speed <float>       Base TTS playback speed (default: 1.14)
  --ai-provider <name>      LLM provider for faceless-yt ai-chat.sh
  --ai-model <name>         LLM model for faceless-yt ai-chat.sh
  --subs / --no-subs        Word-highlighted ASS subtitles (default: on)
  --sfx / --no-sfx          Procedural SFX cues (default: on)
  --loudnorm / --no-loudnorm EBU R128 -16 LUFS normalization (default: on)
  --stamps / --no-stamps    Ace-Attorney comic callout stamps (default: on)
  --momentum / --no-momentum Top tug-of-war momentum bar (default: on)
  --transition <name>       xfade transition (default: smoothleft; or dissolve, fadeblack, random)
  --transition-duration <s> xfade duration in seconds (default: 0.40)
  --no-transitions          Concatenate hard cuts without xfade
  --script-only             Generate script, personas, and scores JSON only (skip TTS/video)
  --render-only             Skip LLM/TTS script gen; ensure bg, render stages, assemble, soundtrack & thumb
  --reset                   Clear chat history for this topic before generating
  --confirm, -n             Prompt before accepting generated personas
  -y                        Skip confirmations (default)
  --suspend                 Suspend machine when finished
  --help                    Show this help
EOF
}

if [[ $# -eq 0 || "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  usage
  exit 0
fi

# ─── Defaults ────────────────────────────────────────────────────────────────
start=$(elapsed.sh)
tts_provider_a="fish"
tts_provider_b="fish"
tts_speed="1.14"
tts_lead="0.30"
tts_tail="0.40"
bg_mode="3d"
bg_duration=45
width=1920
height=1080
ai_provider=""
ai_model=""
subs=true
sfx=true
loudnorm=true
enable_stamps=true
enable_momentum=true
transition="smoothleft"
transition_dur="0.40"
script_only=false
render_only=false
reset_history=false
suspend=false
yes=true

topic="$1"
require topic
shift

while test $# -gt 0; do
  case "$1" in
    --help) usage; exit 0 ;;
    --bg-mode) shift; bg_mode="$1" ;;
    --bg-duration) shift; bg_duration="$1" ;;
    --width|-w) shift; width="$1" ;;
    --height|-h) shift; height="$1" ;;
    --sd) width=1280; height=720 ;;
    --tts) shift; tts_provider_a="$1"; tts_provider_b="$1" ;;
    --tts-a) shift; tts_provider_a="$1" ;;
    --tts-b) shift; tts_provider_b="$1" ;;
    --tts-speed) shift; tts_speed="$1" ;;
    --ai-provider) shift; ai_provider="$1" ;;
    --ai-model) shift; ai_model="$1" ;;
    --subs) subs=true ;;
    --no-subs) subs=false ;;
    --sfx) sfx=true ;;
    --no-sfx) sfx=false ;;
    --loudnorm) loudnorm=true ;;
    --no-loudnorm) loudnorm=false ;;
    --stamps) enable_stamps=true ;;
    --no-stamps) enable_stamps=false ;;
    --momentum|--momentum-bar) enable_momentum=true ;;
    --no-momentum|--no-momentum-bar) enable_momentum=false ;;
    --transition) shift; transition="$1" ;;
    --transition-duration) shift; transition_dur="$1" ;;
    --no-transitions) transition="none" ;;
    --script-only) script_only=true ;;
    --render-only) render_only=true ;;
    --reset) reset_history=true ;;
    --suspend) suspend=true; info "will suspend machine when finished" ;;
    -y) yes=true ;;
    --confirm|-n) yes=false ;;
    -*) err "bad option '$1'"; exit 1 ;;
  esac
  shift
done

# ─── Resolve project directory ───────────────────────────────────────────────
if [[ -d "$topic" ]]; then
  projectd=$(readlink -f "$topic")
  topic_name=$(basename "$projectd")
  if [[ -f "$projectd/debate.md" ]]; then
    parsed_topic=$(grep -m1 -A1 '^# TOPIC' "$projectd/debate.md" | grep -v '^# TOPIC' | cut -d'-' -f1 | xargs || true)
    [[ -n "$parsed_topic" ]] && topic="$parsed_topic"
  fi
  info "resuming '$topic' from project directory: $projectd"
elif [[ -f "$topic" ]]; then
  script=$(readlink -f "$topic")
  projectd=$(dirname "$script")
  topic_name=$(basename "$projectd")
  parsed_topic=$(grep -m1 -A1 '^# TOPIC' "$script" | grep -v '^# TOPIC' | cut -d'-' -f1 | xargs || true)
  [[ -n "$parsed_topic" ]] && topic="$parsed_topic"
  info "resuming '$topic' from script file: $script"
else
  topic_name=$(safe_name "$topic")
  projectd="$PROJECTS/$topic_name"
  mkdir -p "$projectd"
fi

script="$projectd/debate.md"
history_file="$projectd/chat-history.json"
segments_json="$projectd/segments.json"
cache="$projectd/cache"
mkdir -p "$cache"

[[ "$reset_history" == true ]] && rm -f "$history_file"
[[ -s "$history_file" ]] || echo "[]" > "$history_file"
[[ -s "$segments_json" ]] || echo "[]" > "$segments_json"

# ─── Helper functions ────────────────────────────────────────────────────────
function extract_json_object() {
  python3 -c '
import sys, re, json
raw = sys.stdin.read().strip()
raw = re.sub(r"^```(?:json)?\s*", "", raw, flags=re.I)
raw = re.sub(r"\s*```$", "", raw)
try:
    obj = json.loads(raw)
    print(json.dumps(obj))
    raise SystemExit(0)
except Exception:
    pass
m = re.search(r"\{.*\}", raw, flags=re.S)
if m:
    obj = json.loads(m.group(0))
    print(json.dumps(obj))
else:
    raise SystemExit(1)
'
}

function debate_chat() {
  local prompt="$1"
  local sys="${2:-You write razor-sharp, hilarious, YouTube-ready AI debate dialogue.}"
  local -a args=("$prompt" --system "$sys" --context "$history_file")
  [[ -n "$ai_provider" ]] && args+=(--provider "$ai_provider")
  [[ -n "$ai_model" ]] && args+=("$ai_model")

  local reply
  reply=$("$AI_CHAT_BIN" "${args[@]}")

  # Append user & assistant turn into project-scoped history JSON
  local tmp_h="${history_file}.tmp.$$"
  jq --arg u "$prompt" --arg a "$reply" \
    '. + [{"role":"user","content":$u},{"role":"assistant","content":$a}]' \
    "$history_file" > "$tmp_h" && mv "$tmp_h" "$history_file"

  printf '%s\n' "$reply"
}

function section_exists() {
  local marker="$1"
  [[ -f "$script" ]] && grep -qF "$marker" "$script"
}

function read_section_text() {
  local marker="$1"
  awk -v m="$marker" '
    $0 == m {found=1; next}
    found && /^# / {exit}
    found {print}
  ' "$script" | sed '/^[[:space:]]*$/d'
}

function register_segment() {
  local seg_id="$1" role="$2" title="$3" badge="$4" audio_rel="$5" raw_rel="$6" spoken_rel="$7" asker="${8:-AUDIENCE Q&A}" target="${9:-}"
  local tmp_s="${segments_json}.tmp.$$"
  jq --arg id "$seg_id" --arg role "$role" --arg title "$title" --arg badge "$badge" \
     --arg audio "$audio_rel" --arg raw "$raw_rel" --arg spoken "$spoken_rel" \
     --arg asker "$asker" --arg target "$target" \
     'map(select(.id != $id)) + [{id:$id, role:$role, title:$title, round_badge:$badge, audio:$audio, raw_text:$raw, spoken_text:$spoken, asker_label:$asker, target_name:$target}]' \
     "$segments_json" > "$tmp_s" && mv "$tmp_s" "$segments_json"
}

function speech() {
  local order_num="$1"
  local slug="$2"
  local role="$3"
  local title="$4"
  local badge="$5"
  local txt="$6"
  local voice_key="$7"
  local speed="${8:-$tts_speed}"
  local asker="${9:-AUDIENCE Q&A}"
  local target="${10:-}"

  local padded
  padded=$(lpad "$order_num")
  local seg_id="${padded}-debate-${slug}"
  local marker="# ${padded} - ${slug^^}"
  local raw_file="$cache/${seg_id}-raw.txt"
  local spoken_file="$cache/${seg_id}-spoken.txt"
  local audio_base="$projectd/${seg_id}.ogg"

  local cleaned_raw cleaned_spoken
  cleaned_raw="$(sanitize_debate_tts "$txt")"
  if ! section_exists "$marker"; then
    {
      echo "$marker"
      echo "$cleaned_raw"
      echo ""
    } >> "$script"
  else
    info "reusing existing script section: $marker"
    cleaned_raw="$(read_section_text "$marker")"
  fi
  cleaned_spoken="$(strip_tone_cues "$cleaned_raw")"
  printf '%s\n' "$cleaned_raw" > "$raw_file"
  printf '%s\n' "$cleaned_spoken" > "$spoken_file"

  local audio_final="$audio_base"
  # Reuse either -with-pause.ogg or base .ogg if already generated
  local paused_candidate="$projectd/${seg_id}-with-pause.ogg"
  if [[ -f "$paused_candidate" ]]; then
    audio_final="$paused_candidate"
  elif [[ "$script_only" != true && ! -f "$audio_base" ]]; then
    local provider tts_voice
    provider=$(cut -d'|' -f1 <<<"$voice_key")
    tts_voice=$(cut -d'|' -f2 <<<"$voice_key")
    require provider
    require tts_voice

    local -a tts_args=(
      "$cleaned_raw"
      --tts-provider "$provider"
      --voice "$tts_voice"
      --speed "$speed"
      --start "$tts_lead"
      --end "$tts_tail"
      -o "$audio_base"
    )
    if [[ "${provider,,}" == eleven* ]]; then
      tts_args+=(--tts-model "${ELEVEN_DEBATE_MODEL:-eleven_v3}")
    fi

    info "TTS [$role | $provider @ ${speed}x] $seg_id"
    audio_final=$("$TTS_BIN" "${tts_args[@]}")
    require -f audio_final
  fi

  if [[ "$script_only" != true && "$loudnorm" == true && -x "$LOUDNORM_BIN" && -f "$audio_final" ]]; then
    local norm_marker="${audio_final}.loudnorm.ok"
    if [[ ! -f "$norm_marker" ]]; then
      "$LOUDNORM_BIN" "$audio_final" --in-place --lufs -16 --tp -1.5 -ar 48000 -ac 2 >/dev/null
      touch "$norm_marker"
    fi
  fi

  local audio_rel="${audio_final#"$projectd/"}"
  local raw_rel="${raw_file#"$projectd/"}"
  local spoken_rel="${spoken_file#"$projectd/"}"
  register_segment "$seg_id" "$role" "$title" "$badge" "$audio_rel" "$raw_rel" "$spoken_rel" "$asker" "$target"
}

function ensure_background() {
  local bg_out="$projectd/bg-stage.mp4"
  if [[ -s "$bg_out" ]]; then
    info "reusing existing stage background: $bg_out"
    return 0
  fi

  info "generating topic-driven background (--bg-mode $bg_mode) ..."
  case "$bg_mode" in
    3d)
      local prompt_file="$projectd/bg-prompt.txt"
      if [[ ! -s "$prompt_file" ]]; then
        "$AI_CHAT_BIN" "Write a vivid, multi-scene low-poly 3D animated video description targeting roughly ${bg_duration} seconds total (8 to 10 distinct varied shots/scenes, ~4-6 seconds each) for a comedic AI debate about: '${topic}' featuring two consistent characters: ${persona1} (${persona1_class}, FOR) and ${persona2} (${persona2_class}, AGAINST).
Explicitly request a ${bg_duration}-second sequence with varied camera scales and lively character-focused action across the SAME reusable topic-themed arena set:
1. Wide establishing drift across the themed arena with both debaters at opposing podiums and lively background props.
2. Medium-3/4 shot of ${persona1} enthusiastically presenting with topic-themed props and expressive gestures.
3. Reaction cut to ${persona2} skeptically shaking their head, crossing arms, or scoffing from their podium.
4. Dynamic arena cutaway showing exaggerated topic-themed visual chaos/contrast in the environment.
5. Over-the-shoulder two-shot standoff as both debaters gesture back and forth across the arena.
6. Medium close-up of ${persona2} passionately arguing and leaning forward at the podium.
7. Reaction cut to ${persona1} gesturing incredulously with comedic body language.
8. Side-angle tracking shot sweeping past themed props, ambient lights, and debate podiums.
9. Elevated orbit / crane pull-back showcasing both debaters and the animated arena ambiance.
Keep rich cinematic lighting, calm readable motion, and uncluttered framing. STRICT: NO text, NO words, NO logos, NO subtitles, NO on-screen captions. Output ONLY the prompt text (one cohesive multi-sentence paragraph)." \
          ${ai_provider:+--provider "$ai_provider"} ${ai_model:+"$ai_model"} > "$prompt_file"
      fi
      local bg_prompt
      bg_prompt=$(tr '\n' ' ' < "$prompt_file" | xargs)
      require bg_prompt
      info "3D background prompt (~${bg_duration}s, multi-scene): $bg_prompt"
      FACELESS_NOTIFY_HANDLED=1 "$GEN_VIDEO_BIN" "$bg_prompt" --width "$width" --height "$height" --fps 30 --output "$bg_out"
      ;;
    3d-frames)
      local prompt_file="$projectd/bg-prompt.txt"
      if [[ ! -s "$prompt_file" ]]; then
        "$AI_CHAT_BIN" "Write a vivid sequential 3D visual story description of a topic-themed low-poly debate arena for '${topic}' featuring ${persona1} (${persona1_class}) and ${persona2} (${persona2_class}) across 10 varied shots (wide establishing, podium speeches, character reactions, dramatic props, two-shot standoff, elevated crane view). Same consistent set & characters, rich cinematic lighting, NO text or logos. Output ONLY the prompt text." \
          ${ai_provider:+--provider "$ai_provider"} ${ai_model:+"$ai_model"} > "$prompt_file"
      fi
      local bg_prompt
      bg_prompt=$(tr '\n' ' ' < "$prompt_file" | xargs)
      local frames_dir="$projectd/bg-frames"
      local pngs
      pngs=$(FACELESS_NOTIFY_HANDLED=1 "$GEN_FRAMES_BIN" "$bg_prompt" 10 --output-dir "$frames_dir" --width "$width" --height "$height")
      printf '%s\n' "$pngs" | "$IMG_ZOOM_BIN" -t "$bg_duration" --width "$width" --height "$height" --fps 30 --ken-burns --crossfade 0.6 -o "$bg_out"
      ;;
    image)
      local img1="$projectd/bg-01.png" img2="$projectd/bg-02.png" img3="$projectd/bg-03.png" img4="$projectd/bg-04.png"
      [[ -s "$img1" ]] || "$AI_IMAGE_BIN" "Wide atmospheric cinematic debate arena backdrop themed around ${topic}, dramatic stage lighting, two opposing podiums, stylized illustration, no text" -r 1536x1024 -o "$img1"
      [[ -s "$img2" ]] || "$AI_IMAGE_BIN" "Stylized editorial illustration of ${persona1_class} gesturing energetically inside a ${topic}-themed debate arena, cinematic lighting, no text" -r 1536x1024 -o "$img2"
      [[ -s "$img3" ]] || "$AI_IMAGE_BIN" "Stylized editorial illustration of ${persona2_class} reacting dramatically across a ${topic}-themed debate stage, moody glowing lights, no text" -r 1536x1024 -o "$img3"
      [[ -s "$img4" ]] || "$AI_IMAGE_BIN" "Elevated wide angle of a bustling ${topic}-themed debate arena at peak energy, rich atmospheric lighting, stylized art, no text" -r 1536x1024 -o "$img4"
      printf '%s\n%s\n%s\n%s\n' "$img1" "$img2" "$img3" "$img4" | "$IMG_ZOOM_BIN" -t "$bg_duration" --width "$width" --height "$height" --fps 30 --ken-burns --crossfade 0.6 -o "$bg_out"
      ;;
    stock)
      local vids
      vids=$("$VIDEO_SEARCH_BIN" "$topic" --min-duration 10 2>/dev/null | grep -v 'no results' | head -3 || true)
      if [[ -n "$vids" ]]; then
        local first_vid
        first_vid=$(head -1 <<<"$vids")
        "$VIDEO_DOWNLOAD_BIN" "$first_vid" --width "$width" --height "$height" -o "$bg_out" || true
      fi
      if [[ ! -s "$bg_out" ]]; then
        warn "stock video search returned nothing usable; falling back to stock images + Ken Burns"
        "$IMG_SEARCH_BIN" "$topic" --landscape --per 6 | "$IMG_ZOOM_BIN" -t "$bg_duration" --width "$width" --height "$height" --fps 30 --ken-burns --crossfade 0.6 -o "$bg_out"
      fi
      ;;
    none)
      ffmpeg <&1- -y -v 16 \
        -f lavfi -i "color=c=#0f1420:s=${width}x${height}:r=30:d=20" \
        -vf "geq=r='16+10*sin(2*PI*T/20+X/380)':g='20+10*sin(2*PI*T/20+Y/300)':b='34+16*cos(2*PI*T/20+(X+Y)/500)'" \
        -c:v libx264 -preset fast -crf 20 -pix_fmt yuv420p -an "$bg_out"
      ;;
    *)
      err "unknown --bg-mode '$bg_mode' (expected: 3d, 3d-frames, image, stock, none)"
      exit 1
      ;;
  esac
  require -f bg_out
}

function assemble_final_video() {
  local out_raw="$projectd/00-debate_cut.mp4"
  local out_music="$projectd/00-debate_cut-w_soundtrack.mp4"

  mapfile -t clips < <(jq -r '.[].id' "$segments_json" | while read -r sid; do
    [[ -s "$projectd/${sid}.mp4" ]] && echo "$projectd/${sid}.mp4"
  done)

  if [[ ${#clips[@]} -eq 0 ]]; then
    err "no rendered segment MP4s found in $projectd"
    exit 1
  fi

  local num_clips=${#clips[@]}
  if [[ "$transition" == "none" || "$num_clips" -lt 2 ]]; then
    printf '%s\n' "0" > "$projectd/.transition_dur"
    printf "file '%s'\n" "${clips[@]}" | "$FFMPEG_CONCAT_BIN" -o "$out_raw"
  else
    local -a clip_durs=()
    local min_dur="99999"
    for c in "${clips[@]}"; do
      local d
      d=$(probe_duration "$c")
      clip_durs+=("$d")
      if awk -v d="$d" -v m="$min_dur" 'BEGIN{exit !(d+0 < m+0)}'; then
        min_dur="$d"
      fi
    done

    local tdur
    tdur=$(awk -v td="$transition_dur" -v md="$min_dur" 'BEGIN{
      max_td = md / 3.0;
      if (td+0 > max_td) td = max_td;
      if (td+0 < 0.05) td = 0;
      printf "%.3f", td
    }')

    if awk -v td="$tdur" 'BEGIN{exit !(td+0 <= 0)}'; then
      printf '%s\n' "0" > "$projectd/.transition_dur"
      printf "file '%s'\n" "${clips[@]}" | "$FFMPEG_CONCAT_BIN" -o "$out_raw"
    else
      printf '%s\n' "$tdur" > "$projectd/.transition_dur"
      local -a tr_list=(smoothleft dissolve fadeblack wipeleft slidedown)
      local -a in_args=()
      local fgraph=""
      for ((i=0; i<num_clips; i++)); do
        in_args+=(-i "${clips[$i]}")
        fgraph+="[${i}:v]fps=30,scale=${width}:${height}:force_original_aspect_ratio=decrease,pad=${width}:${height}:(ow-iw)/2:(oh-ih)/2,setsar=1,format=yuv420p,settb=AVTB[v${i}];"
        fgraph+="[${i}:a]aformat=sample_rates=48000:channel_layouts=stereo[a${i}];"
      done
      local prev_v="v0" prev_a="a0" cum_dur="${clip_durs[0]}"
      for ((i=1; i<num_clips; i++)); do
        local tr="$transition"
        [[ "$transition" == "random" ]] && tr="${tr_list[$(( (i - 1) % ${#tr_list[@]} ))]}"
        local off
        off=$(awk -v c="$cum_dur" -v td="$tdur" 'BEGIN{o=c-td; if(o<0.05) o=0.05; printf "%.3f", o}')
        if [[ $i -eq $((num_clips - 1)) ]]; then
          fgraph+="[${prev_v}][v${i}]xfade=transition=${tr}:duration=${tdur}:offset=${off}[vout];"
          fgraph+="[${prev_a}][a${i}]acrossfade=d=${tdur}:c1=tri:c2=tri[aout]"
        else
          fgraph+="[${prev_v}][v${i}]xfade=transition=${tr}:duration=${tdur}:offset=${off}[xv${i}];"
          fgraph+="[${prev_a}][a${i}]acrossfade=d=${tdur}:c1=tri:c2=tri[xa${i}];"
          prev_v="xv${i}"
          prev_a="xa${i}"
        fi
        cum_dur=$(awk -v o="$off" -v d="${clip_durs[$i]}" 'BEGIN{printf "%.3f", o + d}')
      done

      info "assembling final video with xfade (${num_clips} clips, ${tdur}s $transition) ..."
      ffmpeg <&1- -y -v 16 "${in_args[@]}" -filter_complex "$fgraph" \
        -map "[vout]" -map "[aout]" \
        -c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p \
        -c:a aac -b:a 192k -ar 48000 -ac 2 "$out_raw"
    fi
  fi

  require -f out_raw
  if [[ -d "$SONG_LIBRARY" ]]; then
    info "adding ducked stereo soundtrack ..."
    "$SOUNDTRACK_BIN" "$out_raw" --volume 0.16 --lib "$SONG_LIBRARY" -o "$out_music"
    require -f out_music
    info "final debate video: $out_music"
  else
    warn "SONG_LIBRARY not found ($SONG_LIBRARY); skipping background music"
    info "final debate video: $out_raw"
  fi
}

# ─── Step 1: Personas (structured JSON) ──────────────────────────────────────
personas_json="$projectd/personas.json"
if [[ -s "$personas_json" ]]; then
  info "reusing existing personas.json"
elif [[ -f "$projectd/positive.persona" && -f "$projectd/negative.persona" ]]; then
  info "migrating legacy *.persona files into personas.json"
  p1n=$(cut -d'#' -f1 "$projectd/positive.persona" | xargs)
  p1c=$(cut -d'#' -f2 "$projectd/positive.persona" | xargs)
  p1s=$(cut -d'#' -f3 "$projectd/positive.persona" | xargs)
  p2n=$(cut -d'#' -f1 "$projectd/negative.persona" | xargs)
  p2c=$(cut -d'#' -f2 "$projectd/negative.persona" | xargs)
  p2s=$(cut -d'#' -f3 "$projectd/negative.persona" | xargs)
  jq -n --arg p1n "$p1n" --arg p1c "$p1c" --arg p1s "${p1s^^}" \
        --arg p2n "$p2n" --arg p2c "$p2c" --arg p2s "${p2s^^}" \
    '{positive:{name:$p1n,archetype:$p1c,sex:$p1s,quirk:"",bio:""}, negative:{name:$p2n,archetype:$p2c,sex:$p2s,quirk:"",bio:""}}' \
    > "$personas_json"
elif [[ "$render_only" != true ]]; then
  persona_prompt="Create two hilarious, sharply contrasting debate personas for the topic: '${topic}'.
Lean comic/absurd yet clever and entertaining. The 'positive' persona argues FOR the topic; the 'negative' persona argues AGAINST it.
Respond with ONLY valid JSON (no markdown fences, no commentary) matching this exact schema:
{
  \"positive\": {\"name\": \"First Last\", \"archetype\": \"Short comic title\", \"sex\": \"MALE or FEMALE\", \"quirk\": \"One funny verbal habit or obsession\", \"bio\": \"One-sentence backstory\"},
  \"negative\": {\"name\": \"First Last\", \"archetype\": \"Short comic title\", \"sex\": \"MALE or FEMALE\", \"quirk\": \"One funny verbal habit or obsession\", \"bio\": \"One-sentence backstory\"}
}"
  accepted=false
  while [[ "$accepted" != true ]]; do
    raw_p=$("$AI_CHAT_BIN" "$persona_prompt" --system "Output ONLY strict valid JSON." ${ai_provider:+--provider "$ai_provider"} ${ai_model:+"$ai_model"})
    if parsed_p=$(printf '%s' "$raw_p" | extract_json_object 2>/dev/null) && jq -e '.positive.name and .negative.name' <<<"$parsed_p" >/dev/null 2>&1; then
      printf '%s\n' "$parsed_p" > "$personas_json"
      p1n=$(jq -r '.positive.name' "$personas_json")
      p1c=$(jq -r '.positive.archetype' "$personas_json")
      p1s=$(jq -r '.positive.sex | ascii_upcase' "$personas_json")
      p2n=$(jq -r '.negative.name' "$personas_json")
      p2c=$(jq -r '.negative.archetype' "$personas_json")
      p2s=$(jq -r '.negative.sex | ascii_upcase' "$personas_json")
      info "positive: '$p1n' ($p1c) [$p1s]"
      info "negative: '$p2n' ($p2c) [$p2s]"
      if [[ "$yes" != true ]]; then
        read -r -p "Accept personas? [y/N] " ans
        [[ "$ans" =~ ^[Yy]$ ]] && accepted=true
      else
        accepted=true
      fi
    else
      warn "LLM returned invalid persona JSON, retrying..."
    fi
  done
fi

persona1=$(jq -r '.positive.name' "$personas_json")
persona1_class=$(jq -r '.positive.archetype' "$personas_json")
persona1_sex=$(jq -r '.positive.sex | ascii_upcase' "$personas_json")
persona1_quirk=$(jq -r '.positive.quirk // ""' "$personas_json")
persona1_bio=$(jq -r '.positive.bio // ""' "$personas_json")

persona2=$(jq -r '.negative.name' "$personas_json")
persona2_class=$(jq -r '.negative.archetype' "$personas_json")
persona2_sex=$(jq -r '.negative.sex | ascii_upcase' "$personas_json")
persona2_quirk=$(jq -r '.negative.quirk // ""' "$personas_json")
persona2_bio=$(jq -r '.negative.bio // ""' "$personas_json")

# Backwards-compatible .persona files
echo "$persona1#$persona1_class#$persona1_sex" > "$projectd/positive.persona"
echo "$persona2#$persona2_class#$persona2_sex" > "$projectd/negative.persona"

if ! section_exists "# TOPIC"; then
  cat <<EOF >> "$script"
# TOPIC
${topic} - ${persona1_class} vs. ${persona2_class}

# PERSONAS
- **${persona1}** (${persona1_class}, ${persona1_sex}) — FOR: ${persona1_bio} ${persona1_quirk}
- **${persona2}** (${persona2_class}, ${persona2_sex}) — AGAINST: ${persona2_bio} ${persona2_quirk}

EOF
fi

# ─── Step 2: Script generation with [tone] cues & TTS ────────────────────────
if [[ "$render_only" != true ]]; then
  info "resolving voices (provider_a=$tts_provider_a, provider_b=$tts_provider_b) ..."
  tts_voice_positive=$(voice positive "$persona1_sex" "$tts_provider_b")
  tts_voice_negative=$(voice negative "$persona2_sex" "$tts_provider_b")
  tts_voice_mediator=$(voice mediator random "$tts_provider_a")
  tts_voice_judge=$(voice judge random "$tts_provider_a")
  tts_voice_audience=$(voice audience random "$tts_provider_a")

  CUE_RULES="STYLE & TONE CUE RULES (CRITICAL):
- Output ONLY pure spoken dialogue. NO speaker names, NO markdown, NO asterisk actions like *laughs*.
- Naturally insert 1 to 3 inline square-bracket tone cues directly before the phrase they affect.
- Allowed tone cues: [excited] [confident] [sarcastic] [laughing] [angry] [shouting] [sighing] [surprised] [whispering] [deadpan] [gasping]
- Example: [sarcastic] Oh sure, because that worked out great in 1999. [confident] Here are the actual facts!
- Keep it punchy, conversational, funny, and fast-paced for YouTube."

  SYS_DEBATE="You are writing a high-energy comedic YouTube debate on '${topic}'.
Debater 1 (FOR): ${persona1} — ${persona1_class}. Bio: ${persona1_bio}. Quirk: ${persona1_quirk}.
Debater 2 (AGAINST): ${persona2} — ${persona2_class}. Bio: ${persona2_bio}. Quirk: ${persona2_quirk}.
${CUE_RULES}"

  gen_or_reuse() {
    local order_num="$1" slug="$2" prompt="$3" sys="${4:-$SYS_DEBATE}"
    local padded marker
    padded=$(lpad "$order_num")
    marker="# ${padded} - ${slug^^}"
    if section_exists "$marker"; then
      read_section_text "$marker"
    else
      debate_chat "$prompt" "$sys"
    fi
  }

  # 01 - Cold Open Hook
  txt=$(gen_or_reuse 1 "hook" "As the charismatic TV debate host, write a punchy 35-50 word cold-open hook for '${topic}' introducing ${persona1} (${persona1_class}, arguing FOR) vs ${persona2} (${persona2_class}, arguing AGAINST). Hype the absurd stakes and throw right to ${persona1}. Use 1-2 tone cues like [excited].")
  speech 1 "hook" "mediator" "Cold Open" "ROUND 0: HOOK" "$txt" "$tts_voice_mediator"

  # 02-03 - Rapid-Fire Comedic Intros
  txt=$(gen_or_reuse 2 "positive_intro" "Speak as ${persona1}. Give a hilarious 55-70 word intro of yourself, your absurd worldview, and drop a cheeky first jab at ${persona2}. Remember 1-3 inline [tone] cues.")
  speech 2 "positive_intro" "positive" "${persona1} Intro" "INTRO" "$txt" "$tts_voice_positive"

  txt=$(gen_or_reuse 3 "negative_intro" "Speak as ${persona2}. Give a hilarious 55-70 word intro of yourself, your absurd worldview, and clap back at ${persona1}. Remember 1-3 inline [tone] cues.")
  speech 3 "negative_intro" "negative" "${persona2} Intro" "INTRO" "$txt" "$tts_voice_negative"

  # 04-05 - Round 1: Opening Shots
  txt=$(gen_or_reuse 4 "round1_positive" "Speak as ${persona1}. Round 1 Opening Shot (~105 words): argue FOR '${topic}' using a specific real-life or historical example, plus one sharp jab at ${persona2}'s background. Remember 2-3 inline [tone] cues.")
  speech 4 "round1_positive" "positive" "Round 1: ${persona1}" "ROUND 1: OPENING" "$txt" "$tts_voice_positive"

  txt=$(gen_or_reuse 5 "round1_negative" "Speak as ${persona2}. Round 1 Opening Shot (~105 words): argue AGAINST '${topic}' using a specific real-life or historical counter-example, plus one sharp roast of ${persona1}'s argument. Remember 2-3 inline [tone] cues.")
  speech 5 "round1_negative" "negative" "Round 1: ${persona2}" "ROUND 1: OPENING" "$txt" "$tts_voice_negative"

  # 06-07 - Round 2: Crossfire / Direct Rebuttals
  txt=$(gen_or_reuse 6 "round2_positive" "Speak as ${persona1}. Round 2 Crossfire (~105 words): directly quote and demolish ${persona2}'s biggest claim with snarky wit, escalation, and a killer punchline. Use 2-3 inline [tone] cues including at least one high-energy cue like [sarcastic], [angry], or [shouting].")
  speech 6 "round2_positive" "positive" "Round 2: Crossfire" "ROUND 2: CROSSFIRE" "$txt" "$tts_voice_positive"

  txt=$(gen_or_reuse 7 "round2_negative" "Speak as ${persona2}. Round 2 Crossfire (~105 words): directly quote and dismantle ${persona1}'s rebuttal with snarky humor and comedic escalation. Use 2-3 inline [tone] cues including at least one high-energy cue like [laughing], [sarcastic], or [shouting].")
  speech 7 "round2_negative" "negative" "Round 2: Crossfire" "ROUND 2: CROSSFIRE" "$txt" "$tts_voice_negative"

  # 08-11 - Audience Wildcard Q&A
  txt=$(gen_or_reuse 8 "audience_q1" "You are a quirky audience member watching the debate. In 35-50 words, give yourself a funny short name and ask ${persona1} one sharp curveball question about a blind spot they ignored. Use 1 [tone] cue like [surprised] or [sarcastic].")
  speech 8 "audience_q1" "audience" "Audience Q1" "AUDIENCE Q&A" "$txt" "$tts_voice_audience" "$tts_speed" "AUDIENCE Q1" "$persona1"

  txt=$(gen_or_reuse 9 "audience_a1" "Speak as ${persona1}. Reply to the audience member's curveball in 50-65 words with quick confidence and humor. Use 1-2 inline [tone] cues.")
  speech 9 "audience_a1" "positive" "${persona1} Answer" "AUDIENCE Q&A" "$txt" "$tts_voice_positive"

  txt=$(gen_or_reuse 10 "audience_q2" "You are a different quirky audience member. In 35-50 words, briefly mention a funny detail about yourself and ask ${persona2} one sharp curveball question they tried to dodge. Use 1 [tone] cue.")
  speech 10 "audience_q2" "audience" "Audience Q2" "AUDIENCE Q&A" "$txt" "$tts_voice_audience" "$tts_speed" "AUDIENCE Q2" "$persona2"

  txt=$(gen_or_reuse 11 "audience_a2" "Speak as ${persona2}. Reply to the audience member's curveball in 50-65 words with quick confidence and humor. Use 1-2 inline [tone] cues.")
  speech 11 "audience_a2" "negative" "${persona2} Answer" "AUDIENCE Q&A" "$txt" "$tts_voice_negative"

  # 12-13 - Closing Mic-Drop + One Regret
  txt=$(gen_or_reuse 12 "closing_positive" "Speak as ${persona1}. Final Mic-Drop (~80 words): joke about one absurd point you regret NOT bringing up, roast ${persona2}'s worst take one last time, and deliver a memorable closing line. Use 2 inline [tone] cues.")
  speech 12 "closing_positive" "positive" "Closing: ${persona1}" "FINAL MIC-DROP" "$txt" "$tts_voice_positive"

  txt=$(gen_or_reuse 13 "closing_negative" "Speak as ${persona2}. Final Mic-Drop (~80 words): joke about one absurd point you regret NOT bringing up, roast ${persona1}'s worst take one last time, and deliver a memorable closing line. Use 2 inline [tone] cues.")
  speech 13 "closing_negative" "negative" "Closing: ${persona2}" "FINAL MIC-DROP" "$txt" "$tts_voice_negative"

  # 14 - Structured Judge Verdict & Scores JSON
  scores_json="$projectd/scores.json"
  if [[ ! -s "$scores_json" ]]; then
    judge_prompt="As the witty, impartial debate judge, score ${persona1} (positive) vs ${persona2} (negative) on the debate '${topic}'.
Respond with ONLY valid JSON (no markdown fences) matching this exact schema:
{
  \"criteria\": [
    {\"name\": \"Logic\", \"p1_score\": 8, \"p2_score\": 7, \"note\": \"Short quip\"},
    {\"name\": \"Wit & Roasts\", \"p1_score\": 7, \"p2_score\": 9, \"note\": \"Short quip\"},
    {\"name\": \"Evidence\", \"p1_score\": 8, \"p2_score\": 8, \"note\": \"Short quip\"}
  ],
  \"winner\": \"positive or negative\",
  \"spoken_verdict\": \"75-95 word spoken judge verdict announcing each score clearly, dropping a funny remark, and dramatically crowning the winner. Include 2 inline [tone] cues like [confident] [excited].\"
}"
    j_ok=false
    for attempt in 1 2 3; do
      raw_j=$(debate_chat "$judge_prompt" "You are a witty debate judge. Output ONLY valid JSON.")
      if parsed_j=$(printf '%s' "$raw_j" | extract_json_object 2>/dev/null) && jq -e '.criteria and .winner and .spoken_verdict' <<<"$parsed_j" >/dev/null 2>&1; then
        printf '%s\n' "$parsed_j" > "$scores_json"
        j_ok=true
        break
      fi
      warn "invalid judge JSON (attempt $attempt), retrying..."
    done
    if [[ "$j_ok" != true ]]; then
      err "failed to parse valid scores.json from judge"
      exit 1
    fi
  fi

  # Backwards-compatible score markdown files
  {
    echo "${persona1}'s Scores:"
    jq -r '.criteria | to_entries[] | "\(.key + 1). \(.value.name): \(.value.p1_score)/10"' "$scores_json"
  } > "$projectd/persona1-scores.md"
  {
    echo "${persona2}'s Scores:"
    jq -r '.criteria | to_entries[] | "\(.key + 1). \(.value.name): \(.value.p2_score)/10"' "$scores_json"
  } > "$projectd/persona2-scores.md"

  verdict_txt=$(jq -r '.spoken_verdict' "$scores_json")
  speech 14 "judge_verdict" "judge" "Judge Verdict" "VERDICT" "$verdict_txt" "$tts_voice_judge"

  # 15 - Snappy Outro Poll CTA
  outro_txt=$(gen_or_reuse 15 "outro" "As the debate host, write a snappy 25-35 word outro asking viewers who actually won (${persona1} or ${persona2}), to vote in the comments, and to suggest the next absurd AI debate matchup. Use 1 [excited] cue.")
  speech 15 "outro" "outro" "Outro & Poll" "OUTRO" "$outro_txt" "$tts_voice_mediator"

  tts_time=$(elapsed.sh "$start" --minutes)
  info "script + tts time: $tts_time minutes"
fi

if [[ "$script_only" == true ]]; then
  info "script generated at: $script"
  info "to render video, run: $MYDIR/ai-debate.sh \"$projectd\" --render-only --bg-mode $bg_mode"
  exit 0
fi

# ─── Step 3: Topic-driven stage background ───────────────────────────────────
ensure_background

# ─── Step 4: Render every stage segment ──────────────────────────────────────
declare -a ra_args=("$projectd" --width "$width" --height "$height" --bg-video "$projectd/bg-stage.mp4")
[[ "$subs" == false ]] && ra_args+=(--no-subs)
[[ "$sfx" == false ]] && ra_args+=(--no-sfx)
[[ "$enable_stamps" == false ]] && ra_args+=(--no-stamps)
[[ "$enable_momentum" == false ]] && ra_args+=(--no-momentum-bar)

"$MYDIR/render-audios.sh" "${ra_args[@]}"

render_time=$(elapsed.sh "$start" --minutes)
info "stage rendering time: $render_time minutes"

# ─── Step 5: Assemble final cut with xfade + ducked stereo soundtrack ────────
assemble_final_video

# ─── Step 6: Chapters & Thumbnail ────────────────────────────────────────────
"$MYDIR/video-chapters.sh" "$projectd" >/dev/null
if ! section_exists "# Video Chapters"; then
  {
    echo ""
    echo "# Video Chapters"
    cat "$projectd/chapters.md"
  } >> "$script"
else
  info "video chapters already in script"
fi

if [[ ! -s "$projectd/thumbnail.jpg" ]]; then
  "$AI_THUMB_BIN" "$topic" \
    --context "${persona1_class} vs ${persona2_class}" \
    --headline "${topic^^}" \
    --badge "AI DEBATE" \
    --accent "$COLOR_MEDIATOR" \
    -o "$projectd/thumbnail.jpg" || warn "thumbnail generation failed; continuing"
fi

total_time=$(elapsed.sh "$start" --minutes)
info "done! total time: $total_time minutes"

if [[ "$suspend" == true ]]; then
  info "suspending..."
  systemctl suspend
fi
