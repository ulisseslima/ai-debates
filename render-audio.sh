#!/bin/bash -e
# @installable
# Single-pass FFmpeg editorial stage renderer for ai-debates.
# Renders persistent dual debaters (active RMS lip-sync + dimmed listener),
# tone-cue-synced anime reactions, Ace-Attorney comic callout stamps,
# top momentum tug-of-war bar, stage cards (VS / Audience / Judge Scoreboard / Outro),
# word-highlighted ASS subtitles, global progress bar, and mixed SFX.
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

audio="${1:-}"
require -f audio
shift

role=""
stage_title=""
round_badge="AI DEBATE"
raw_text_file=""
spoken_text_file=""
bg_video=""
bg_offset="0"
seg_idx=0
seg_total=1
momentum=50
width=1920
height=1080
subs=true
sfx=true
enable_stamps=true
enable_momentum=true
preview=false
out_file=""
asker_label="AUDIENCE Q&A"
target_name=""
lead_sec="0.30"
topic_override=""

while test $# -gt 0; do
  case "$1" in
    --role) shift; role="$1" ;;
    --stage-title) shift; stage_title="$1" ;;
    --round-badge) shift; round_badge="$1" ;;
    --raw-text) shift; raw_text_file="$1" ;;
    --spoken-text) shift; spoken_text_file="$1" ;;
    --bg-video) shift; bg_video="$1" ;;
    --bg-offset) shift; bg_offset="$1" ;;
    --seg-index) shift; seg_idx="$1" ;;
    --seg-total) shift; seg_total="$1" ;;
    --momentum) shift; momentum="$1" ;;
    --width|-w) shift; width="$1" ;;
    --height|-h) shift; height="$1" ;;
    --subs) subs=true ;;
    --no-subs) subs=false ;;
    --sfx) sfx=true ;;
    --no-sfx) sfx=false ;;
    --stamps) enable_stamps=true ;;
    --no-stamps) enable_stamps=false ;;
    --momentum-bar) enable_momentum=true ;;
    --no-momentum-bar) enable_momentum=false ;;
    --preview) preview=true ;;
    --out|-o) shift; out_file="$1" ;;
    --asker-label) shift; asker_label="$1" ;;
    --target-name) shift; target_name="$1" ;;
    --lead) shift; lead_sec="$1" ;;
    --topic) shift; topic_override="$1" ;;
    --chapters) shift ;; # accepted for legacy compat
    -*)
      err "bad option '$1'"
      exit 1
      ;;
  esac
  shift
done

projectd="$(dirname "$(readlink -f "$audio")")"
fname=$(basename "$audio")
base_noext="${fname%.*}"

if [[ -z "$out_file" ]]; then
  out_file="$projectd/${base_noext}.mp4"
fi

if [[ -s "$out_file" && "$preview" == false ]]; then
  info "already rendered: $out_file"
  echo "$out_file"
  exit 0
fi

# Infer role from filename when omitted
if [[ -z "$role" ]]; then
  case "$base_noext" in
    *positive*) role="positive" ;;
    *negative*) role="negative" ;;
    *audience_q*|*question*) role="audience" ;;
    *judge*) role="judge" ;;
    *outro*) role="outro" ;;
    *) role="mediator" ;;
  esac
fi

# Topic title
topic_txt="$topic_override"
if [[ -z "$topic_txt" && -f "$projectd/debate.md" ]]; then
  topic_txt=$(grep -m1 -A1 '^# TOPIC' "$projectd/debate.md" | grep -v '^# TOPIC' | cut -d'-' -f1 | xargs || true)
fi
if [[ -z "$topic_txt" ]]; then
  topic_dir=$(basename "$projectd")
  topic_txt="${topic_dir//-/ }"
  topic_txt="${topic_txt^}"
fi

# Personas metadata
p1_name="Positive"; p1_class="Pro"; p1_face=""
p2_name="Negative"; p2_class="Con"; p2_face=""
if [[ -f "$projectd/personas.json" ]]; then
  p1_name=$(jq -r '.positive.name // "Positive"' "$projectd/personas.json")
  p1_class=$(jq -r '.positive.archetype // "Pro"' "$projectd/personas.json")
  p2_name=$(jq -r '.negative.name // "Negative"' "$projectd/personas.json")
  p2_class=$(jq -r '.negative.archetype // "Con"' "$projectd/personas.json")
elif [[ -f "$projectd/positive.persona" && -f "$projectd/negative.persona" ]]; then
  p1_name=$(cut -d'#' -f1 "$projectd/positive.persona" | xargs)
  p1_class=$(cut -d'#' -f2 "$projectd/positive.persona" | xargs)
  p2_name=$(cut -d'#' -f1 "$projectd/negative.persona" | xargs)
  p2_class=$(cut -d'#' -f2 "$projectd/negative.persona" | xargs)
fi
[[ -f "$projectd/tts_positive.dat" ]] && p1_face=$(cut -d'|' -f3 "$projectd/tts_positive.dat")
[[ -f "$projectd/tts_negative.dat" ]] && p2_face=$(cut -d'|' -f3 "$projectd/tts_negative.dat")
p1_face2="${p1_face/-p01/-p02}"; [[ -f "$p1_face2" ]] || p1_face2="$p1_face"
p2_face2="${p2_face/-p01/-p02}"; [[ -f "$p2_face2" ]] || p2_face2="$p2_face"

# Speaker accent color
case "$role" in
  positive) speaker_accent="$COLOR_POSITIVE" ;;
  negative) speaker_accent="$COLOR_NEGATIVE" ;;
  audience) speaker_accent="$COLOR_AUDIENCE" ;;
  judge)    speaker_accent="$COLOR_JUDGE" ;;
  *)        speaker_accent="$COLOR_MEDIATOR" ;;
esac

dur=$(probe_duration "$audio")
require dur "audio duration for $audio"

cache="$projectd/cache"
vis="$cache/visuals"
sfx_dir="$cache/sfx"
mkdir -p "$vis" "$sfx_dir"

# ─── Ensure shared visual assets ─────────────────────────────────────────────
active_sz=$((height * 295 / 1000))
[[ $active_sz -lt 190 ]] && active_sz=190
dim_sz=$((height * 255 / 1000))
[[ $dim_sz -lt 165 ]] && dim_sz=165
react_sz=$((height * 125 / 1000))
[[ $react_sz -lt 84 ]] && react_sz=84

scrim_png="$vis/scrim-${width}x${height}.png"
[[ -s "$scrim_png" ]] || "$VENV_PYTHON" "$DEBATE_CARDS_PY" scrim "$width" "$height" "$scrim_png"

ensure_portraits() {
  local tag="${p1_name}|${p2_name}|${p1_face}|${p2_face}|${active_sz}|${dim_sz}"
  local stamp="$vis/.portraits.tag"
  if [[ -f "$stamp" && "$(cat "$stamp")" == "$tag" ]] && [[ -s "$vis/pos-active-p01.png" && -s "$vis/neg-active-p01.png" ]]; then
    return 0
  fi
  "$VENV_PYTHON" "$DEBATE_CARDS_PY" portrait "$p1_face" "$active_sz" "$COLOR_POSITIVE" "$p1_name" "$p1_class" left active "$vis/pos-active-p01.png"
  "$VENV_PYTHON" "$DEBATE_CARDS_PY" portrait "$p1_face2" "$active_sz" "$COLOR_POSITIVE" "$p1_name" "$p1_class" left active "$vis/pos-active-p02.png"
  "$VENV_PYTHON" "$DEBATE_CARDS_PY" portrait "$p1_face" "$dim_sz" "$COLOR_POSITIVE" "$p1_name" "$p1_class" left dimmed "$vis/pos-dimmed-p01.png"

  "$VENV_PYTHON" "$DEBATE_CARDS_PY" portrait "$p2_face" "$active_sz" "$COLOR_NEGATIVE" "$p2_name" "$p2_class" right active "$vis/neg-active-p01.png"
  "$VENV_PYTHON" "$DEBATE_CARDS_PY" portrait "$p2_face2" "$active_sz" "$COLOR_NEGATIVE" "$p2_name" "$p2_class" right active "$vis/neg-active-p02.png"
  "$VENV_PYTHON" "$DEBATE_CARDS_PY" portrait "$p2_face" "$dim_sz" "$COLOR_NEGATIVE" "$p2_name" "$p2_class" right dimmed "$vis/neg-dimmed-p01.png"
  printf '%s' "$tag" > "$stamp"
}
ensure_portraits

ensure_reactions() {
  for rkind in anger_vein sweat_drop sparkle smug_glint shock laugh_burst gloom_lines whisper_hush question; do
    local rpng="$vis/react-${rkind}-${react_sz}.png"
    if [[ ! -s "$rpng" ]]; then
      "$VENV_PYTHON" "$DEBATE_CARDS_PY" reaction "$rkind" "$react_sz" "$COLOR_MEDIATOR" "$rpng"
    fi
  done
  [[ -s "$vis/speedlines_red-${width}x${height}.png" ]] || \
    "$VENV_PYTHON" "$DEBATE_CARDS_PY" speedlines "$width" "$height" "#ff2e43" "$vis/speedlines_red-${width}x${height}.png"
  [[ -s "$vis/speedlines_gold-${width}x${height}.png" ]] || \
    "$VENV_PYTHON" "$DEBATE_CARDS_PY" speedlines "$width" "$height" "#f0c75e" "$vis/speedlines_gold-${width}x${height}.png"
}
ensure_reactions

# ─── Ensure procedural SFX assets ────────────────────────────────────────────
sfx_whoosh="" sfx_pop="" sfx_impact="" sfx_success=""
if [[ "$sfx" == true && -x "$SFX_BIN" ]]; then
  sfx_whoosh="$sfx_dir/whoosh.wav"
  sfx_pop="$sfx_dir/pop.wav"
  sfx_impact="$sfx_dir/impact.wav"
  sfx_success="$sfx_dir/success.wav"
  [[ -s "$sfx_whoosh" ]]  || "$SFX_BIN" whoosh  --duration 0.42 --volume 0.24 --output "$sfx_whoosh"  >/dev/null 2>&1 || sfx_whoosh=""
  [[ -s "$sfx_pop" ]]     || "$SFX_BIN" pop     --freq 340      --volume 0.24 --output "$sfx_pop"     >/dev/null 2>&1 || sfx_pop=""
  [[ -s "$sfx_impact" ]]  || "$SFX_BIN" impact                  --volume 0.30 --output "$sfx_impact"  >/dev/null 2>&1 || sfx_impact=""
  [[ -s "$sfx_success" ]] || "$SFX_BIN" success --freq 523      --volume 0.24 --output "$sfx_success" >/dev/null 2>&1 || sfx_success=""
fi

# ─── Subtitles + Whisper word timings ────────────────────────────────────────
tag="${base_noext}-$$"
ass_file="$cache/subs-${tag}.ass"
words_json="$cache/words-${base_noext}.json"
cues_json="$cache/cues-${base_noext}.json"
mouth_txt=""

# Ensure spoken text file exists (stripped of [tone] cues)
if [[ -z "$spoken_text_file" || ! -f "$spoken_text_file" ]]; then
  spoken_text_file="$cache/${base_noext}-spoken.txt"
  if [[ -n "$raw_text_file" && -f "$raw_text_file" ]]; then
    strip_tone_cues "$(cat "$raw_text_file")" > "$spoken_text_file"
  else
    : > "$spoken_text_file"
  fi
fi

subs_filter=""
sub_mv=$((height * 58 / 1000))
[[ $sub_mv -lt 38 ]] && sub_mv=38
if [[ "$subs" == true ]]; then
  if "$VENV_PYTHON" "$SUBS_PY" "$audio" en 0 "$width" "$height" "$ass_file" "$spoken_text_file" \
    --highlight --accent "$speaker_accent" --margin-v "$sub_mv" --max-chars 40 --words-out "$words_json" >/dev/null 2>&1 && [[ -s "$ass_file" ]]; then
    ass_esc=$(escape_ass_path "$ass_file")
    subs_filter=",ass=filename='${ass_esc}'"
  else
    warn "subtitle generation failed for $base_noext, continuing without subs"
    ass_file=""
  fi
fi

# ─── Sync [tone] cues to Whisper word timestamps ─────────────────────────────
stamp_flag=()
[[ "$enable_stamps" == true ]] && stamp_flag=(--enable-stamps)
cue_role="$role"
[[ "$cue_role" == "outro" ]] && cue_role="mediator"
if [[ -n "$raw_text_file" && -f "$raw_text_file" ]]; then
  "$VENV_PYTHON" "$DEBATE_SYNC_PY" "$raw_text_file" "$words_json" "$dur" "$lead_sec" "$cues_json" \
    --role "$cue_role" "${stamp_flag[@]}"
else
  printf '{"role":"%s","net_momentum":0,"events":[]}\n' "$cue_role" > "$cues_json"
fi

# ─── Layout geometry ─────────────────────────────────────────────────────────
margin=$((width * 38 / 1000))
[[ $margin -lt 32 ]] && margin=32
bar_h=$((height / 180))
[[ $bar_h -lt 5 ]] && bar_h=5

# Keep debater portraits cleanly on left & right flanks above subtitle zone
active_pad=$((active_sz / 11)); [[ $active_pad -lt 22 ]] && active_pad=22
dim_pad=$((dim_sz / 11)); [[ $dim_pad -lt 22 ]] && dim_pad=22
port_active_y=$((height * 27 / 100))
port_dim_y=$((height * 30 / 100))

# Background input setup
if [[ -z "$bg_video" || ! -f "$bg_video" ]]; then
  [[ -f "$projectd/bg-stage.mp4" ]] && bg_video="$projectd/bg-stage.mp4"
fi

declare -a ff_inputs=()
fgraph=""
idx=0

if [[ -n "$bg_video" && -f "$bg_video" ]]; then
  bg_dur=$(probe_duration "$bg_video")
  seek_pos="0"
  if [[ -n "$bg_dur" ]] && awk -v o="$bg_offset" -v d="$bg_dur" 'BEGIN{exit !(d+0 > 0.1 && o+0 > 0)}'; then
    seek_pos=$(awk -v o="$bg_offset" -v d="$bg_dur" 'BEGIN{m = o % d; printf "%.3f", m}')
  fi
  ff_inputs+=(-stream_loop -1 -ss "$seek_pos" -t "$dur" -i "$bg_video")
else
  ff_inputs+=(-f lavfi -t "$dur" -i "color=c=#101521:s=${width}x${height}:r=30")
fi
bg_idx=$idx; idx=$((idx+1))

ff_inputs+=(-i "$audio")
aud_idx=$idx; idx=$((idx+1))

ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$scrim_png")
scrim_idx=$idx; idx=$((idx+1))

# Subtle ambient color wash matching active speaker
case "$role" in
  positive) tint_hex="#0c2848@0.26"; blur_s="3.5" ;;
  negative) tint_hex="#48141c@0.26"; blur_s="3.5" ;;
  audience) tint_hex="#0d3534@0.24"; blur_s="4.5" ;;
  judge)    tint_hex="#2f240c@0.28"; blur_s="5.0" ;;
  outro)    tint_hex="#0c101a@0.42"; blur_s="14.0" ;;
  *)        tint_hex="#181b28@0.24"; blur_s="3.5" ;;
esac

fgraph+="[${bg_idx}:v]fps=30,scale=${width}:${height}:force_original_aspect_ratio=increase,crop=${width}:${height},setsar=1,gblur=sigma=${blur_s},eq=brightness=-0.08:saturation=0.92,drawbox=x=0:y=0:w=iw:h=ih:color=${tint_hex}:t=fill[vbg];"
fgraph+="[${scrim_idx}:v]format=rgba[scrim];[vbg][scrim]overlay=0:0:shortest=1[vcur]"
cur_v="vcur"

# ─── Optional full-frame anime speedlines during intense cues ────────────────
declare -a cue_sfx_list=()
if [[ "$role" == "positive" || "$role" == "negative" ]]; then
  red_en=$(jq -r '[.events[] | select(.bg_fx == "speedlines_red") | "between(t,\(.time),\(.time + 1.0 | . * 100 | round / 100))"] | join("+")' "$cues_json")
  gold_en=$(jq -r '[.events[] | select(.bg_fx == "speedlines_gold") | "between(t,\(.time),\(.time + 1.0 | . * 100 | round / 100))"] | join("+")' "$cues_json")
  if [[ -n "$red_en" ]]; then
    ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$vis/speedlines_red-${width}x${height}.png")
    sl_idx=$idx; idx=$((idx+1))
    fgraph+=";[${sl_idx}:v]format=rgba[slred];[${cur_v}][slred]overlay=0:0:enable='${red_en}'[vslr]"
    cur_v="vslr"
  fi
  if [[ -n "$gold_en" ]]; then
    ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$vis/speedlines_gold-${width}x${height}.png")
    sl_idx=$idx; idx=$((idx+1))
    fgraph+=";[${sl_idx}:v]format=rgba[slgold];[${cur_v}][slgold]overlay=0:0:enable='${gold_en}'[vslg]"
    cur_v="vslg"
  fi
fi

# ─── Persistent dual debaters (not shown on outro end-screen) ───────────────
show_debaters=true
[[ "$role" == "outro" ]] && show_debaters=false

if [[ "$show_debaters" == true ]]; then
  if [[ "$role" == "positive" ]]; then
    mouth_txt="$cache/mouth-${tag}.txt"
    "$VENV_PYTHON" "$MOUTH_PY" "$audio" "$vis/pos-active-p01.png" "$vis/pos-active-p02.png" 0 0 30 "$mouth_txt"
    ff_inputs+=(-f concat -safe 0 -i "$mouth_txt")
    p1_idx=$idx; idx=$((idx+1))
    ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$vis/neg-dimmed-p01.png")
    p2_idx=$idx; idx=$((idx+1))

    # Active speaker on left with subtle slide-in + dimmed listener on right
    fgraph+=";[${p1_idx}:v]fps=30,format=rgba[p1v];"
    fgraph+="[${cur_v}][p1v]overlay=x='${margin}-24*pow(1-min(t/0.32,1),3)':y=${port_active_y}:eof_action=repeat[vp1];"
    fgraph+="[${p2_idx}:v]format=rgba[p2v];"
    fgraph+="[vp1][p2v]overlay=x='W-w-${margin}':y=${port_dim_y}:shortest=1[vp2]"
    cur_v="vp2"

    # Compact audio-reactive waveform under active speaker
    wav_w="$active_sz"
    wav_h=$((height / 26))
    [[ $wav_h -lt 26 ]] && wav_h=26
    wav_x=$((margin + active_pad))
    wav_y=$((port_active_y + active_pad + active_sz + active_pad + (active_sz * 22 / 100) + 18))
    fgraph+=";[${aud_idx}:a]aformat=channel_layouts=mono,showwaves=size=${wav_w}x${wav_h}:mode=cline:scale=sqrt:rate=30:colors=${COLOR_POSITIVE}[wav];"
    fgraph+="[${cur_v}][wav]overlay=x=${wav_x}:y=${wav_y}[vwav]"
    cur_v="vwav"

  elif [[ "$role" == "negative" ]]; then
    mouth_txt="$cache/mouth-${tag}.txt"
    "$VENV_PYTHON" "$MOUTH_PY" "$audio" "$vis/neg-active-p01.png" "$vis/neg-active-p02.png" 0 0 30 "$mouth_txt"
    ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$vis/pos-dimmed-p01.png")
    p1_idx=$idx; idx=$((idx+1))
    ff_inputs+=(-f concat -safe 0 -i "$mouth_txt")
    p2_idx=$idx; idx=$((idx+1))

    # Dimmed listener on left + active speaker on right with subtle slide-in
    fgraph+=";[${p1_idx}:v]format=rgba[p1v];"
    fgraph+="[${cur_v}][p1v]overlay=x=${margin}:y=${port_dim_y}:shortest=1[vp1];"
    fgraph+="[${p2_idx}:v]fps=30,format=rgba[p2v];"
    fgraph+="[vp1][p2v]overlay=x='W-w-${margin}+24*pow(1-min(t/0.32,1),3)':y=${port_active_y}:eof_action=repeat[vp2]"
    cur_v="vp2"

    # Compact audio-reactive waveform under active speaker
    wav_w="$active_sz"
    wav_h=$((height / 26))
    [[ $wav_h -lt 26 ]] && wav_h=26
    wav_x=$((width - margin - active_pad - active_sz))
    wav_y=$((port_active_y + active_pad + active_sz + active_pad + (active_sz * 22 / 100) + 18))
    fgraph+=";[${aud_idx}:a]aformat=channel_layouts=mono,showwaves=size=${wav_w}x${wav_h}:mode=cline:scale=sqrt:rate=30:colors=${COLOR_NEGATIVE}[wav];"
    fgraph+="[${cur_v}][wav]overlay=x=${wav_x}:y=${wav_y}[vwav]"
    cur_v="vwav"

  else
    # Mediator / Audience / Judge: both debaters dimmed on flanks
    ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$vis/pos-dimmed-p01.png")
    p1_idx=$idx; idx=$((idx+1))
    ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$vis/neg-dimmed-p01.png")
    p2_idx=$idx; idx=$((idx+1))
    fgraph+=";[${p1_idx}:v]format=rgba[p1v];[${p2_idx}:v]format=rgba[p2v];"
    fgraph+="[${cur_v}][p1v]overlay=x=${margin}:y=${port_dim_y}:shortest=1[vp1];"
    fgraph+="[vp1][p2v]overlay=x='W-w-${margin}':y=${port_dim_y}:shortest=1[vp2]"
    cur_v="vp2"
  fi
fi

# ─── Tone-cue-synced anime reactions (speaker + listener) & Ace-Attorney stamps
tmp_cards=()
if [[ "$role" == "positive" || "$role" == "negative" ]]; then
  ev_count=$(jq '.events | length' "$cues_json")
  for ((ei=0; ei<ev_count; ei++)); do
    ev_t=$(jq -r ".events[$ei].time" "$cues_json")
    ev_d=$(jq -r ".events[$ei].duration" "$cues_json")
    ev_en=$(awk -v t="$ev_t" -v d="$ev_d" 'BEGIN{printf "%.2f", t+d}')
    spk_fx=$(jq -r ".events[$ei].speaker_fx // \"\"" "$cues_json")
    lst_fx=$(jq -r ".events[$ei].listener_fx // \"\"" "$cues_json")
    lst_t=$(jq -r ".events[$ei].listener_time // 0" "$cues_json")
    lst_d=$(jq -r ".events[$ei].listener_duration // 0" "$cues_json")
    lst_en=$(awk -v t="$lst_t" -v d="$lst_d" 'BEGIN{printf "%.2f", t+d}')
    stmp=$(jq -r ".events[$ei].stamp // \"\"" "$cues_json")
    ev_sfx=$(jq -r ".events[$ei].sfx // \"\"" "$cues_json")

    if [[ -n "$ev_sfx" ]]; then
      cue_sfx_list+=("${ev_sfx}|${ev_t}")
    fi

    # Speaker anime reaction sprite anchored to active speaker upper-inner corner
    if [[ -n "$spk_fx" && -s "$vis/react-${spk_fx}-${react_sz}.png" ]]; then
      ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$vis/react-${spk_fx}-${react_sz}.png")
      r_idx=$idx; idx=$((idx+1))
      if [[ "$role" == "positive" ]]; then
        rx=$((margin + active_pad + active_sz - react_sz * 55 / 100))
      else
        rx=$((width - margin - active_pad - active_sz - react_sz * 45 / 100))
      fi
      ry=$((port_active_y + active_pad - react_sz * 35 / 100))
      [[ $ry -lt 10 ]] && ry=10
      if [[ "$spk_fx" == "anger_vein" ]]; then
        rx_expr="${rx}+sin(t*36)*4"
        ry_expr="${ry}+cos(t*42)*4"
      elif [[ "$spk_fx" == "sweat_drop" ]]; then
        rx_expr="${rx}"
        ry_expr="${ry}+min(max(t-${ev_t},0)*24,38)"
      else
        rx_expr="${rx}"
        ry_expr="${ry}-sin((t-${ev_t})*10)*7"
      fi
      fgraph+=";[${r_idx}:v]format=rgba[rsp${ei}];"
      fgraph+="[${cur_v}][rsp${ei}]overlay=x='${rx_expr}':y='${ry_expr}':enable='between(t,${ev_t},${ev_en})'[vrsp${ei}]"
      cur_v="vrsp${ei}"
    fi

    # Listening opponent counter-reaction sprite anchored to dimmed portrait corner
    if [[ -n "$lst_fx" && -s "$vis/react-${lst_fx}-${react_sz}.png" ]]; then
      ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$vis/react-${lst_fx}-${react_sz}.png")
      lr_idx=$idx; idx=$((idx+1))
      if [[ "$role" == "positive" ]]; then
        # Opponent is on the right
        lrx=$((width - margin - dim_pad - dim_sz - react_sz * 35 / 100))
      else
        # Opponent is on the left
        lrx=$((margin + dim_pad + dim_sz - react_sz * 65 / 100))
      fi
      lry=$((port_dim_y + dim_pad - react_sz * 30 / 100))
      [[ $lry -lt 10 ]] && lry=10
      if [[ "$lst_fx" == "sweat_drop" ]]; then
        lry_expr="${lry}+min(max(t-${lst_t},0)*22,36)"
      elif [[ "$lst_fx" == "anger_vein" ]]; then
        lry_expr="${lry}+sin(t*34)*4"
      else
        lry_expr="${lry}-sin((t-${lst_t})*12)*6"
      fi
      fgraph+=";[${lr_idx}:v]format=rgba[rlst${ei}];"
      fgraph+="[${cur_v}][rlst${ei}]overlay=x=${lrx}:y='${lry_expr}':enable='between(t,${lst_t},${lst_en})'[vrlst${ei}]"
      cur_v="vrlst${ei}"
    fi

    # Ace-Attorney-style comic callout stamp slamming into upper-center gap
    if [[ "$enable_stamps" == true && -n "$stmp" ]]; then
      stmp_png="$cache/stamp-${tag}-${ei}.png"
      tmp_cards+=("$stmp_png")
      "$VENV_PYTHON" "$DEBATE_CARDS_PY" stamp "$stmp" "$width" "$height" "$speaker_accent" "$stmp_png"
      st_en=$(awk -v t="$ev_t" -v d="$dur" 'BEGIN{e=t+1.65; if(e>d-0.1) e=d-0.1; printf "%.2f", e}')
      st_fo=$(awk -v t="$ev_t" -v e="$st_en" 'BEGIN{f=e-0.25; if(f<t+0.2) f=t+0.2; printf "%.2f", f}')
      ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$stmp_png")
      st_idx=$idx; idx=$((idx+1))
      fgraph+=";[${st_idx}:v]format=rgba,fade=t=in:st=${ev_t}:d=0.10:alpha=1,fade=t=out:st=${st_fo}:d=0.25:alpha=1[stmp${ei}];"
      fgraph+="[${cur_v}][stmp${ei}]overlay=x='(W-w)/2':y='H*0.23-28*pow(1-min(max(t-${ev_t},0)/0.16,1),3)':enable='between(t,${ev_t},${st_en})'[vstmp${ei}]"
      cur_v="vstmp${ei}"
    fi
  done
fi

# ─── Stage-specific center cards ─────────────────────────────────────────────
if [[ "$role" == "mediator" && "$seg_idx" == "0" ]]; then
  vs_png="$cache/vs-${tag}.png"
  tmp_cards+=("$vs_png")
  "$VENV_PYTHON" "$DEBATE_CARDS_PY" vs-card "$width" "$height" "$topic_txt" \
    "$p1_face" "$p1_name" "$p1_class" "$COLOR_POSITIVE" \
    "$p2_face" "$p2_name" "$p2_class" "$COLOR_NEGATIVE" \
    "$vs_png"
  vs_end=$(awk -v d="$dur" 'BEGIN{e=(d>5.4)?4.6:d*0.78; printf "%.2f", e}')
  vs_fo=$(awk -v e="$vs_end" 'BEGIN{f=e-0.4; if(f<0.5) f=0.5; printf "%.2f", f}')
  ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$vs_png")
  vs_idx=$idx; idx=$((idx+1))
  fgraph+=";[${vs_idx}:v]format=rgba,fade=t=in:st=0.10:d=0.35:alpha=1,fade=t=out:st=${vs_fo}:d=0.40:alpha=1[vsc];"
  fgraph+="[${cur_v}][vsc]overlay=0:0:enable='between(t,0.10,${vs_end})'[vvsc]"
  cur_v="vvsc"

elif [[ "$role" == "audience" ]]; then
  aud_png="$cache/aud-${tag}.png"
  tmp_cards+=("$aud_png")
  q_txt=""
  [[ -f "$spoken_text_file" ]] && q_txt="$(cat "$spoken_text_file")"
  [[ -z "$q_txt" ]] && q_txt="$stage_title"
  tgt="${target_name:-$p1_name}"
  "$VENV_PYTHON" "$DEBATE_CARDS_PY" audience-card "$width" "$height" "$asker_label" "$q_txt" "$tgt" "$COLOR_AUDIENCE" "$aud_png"
  ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$aud_png")
  ac_idx=$idx; idx=$((idx+1))
  fgraph+=";[${ac_idx}:v]format=rgba,fade=t=in:st=0.18:d=0.32:alpha=1[audc];"
  fgraph+="[${cur_v}][audc]overlay=x='(W-w)/2':y='H*0.26+20*pow(1-min(t/0.35,1),3)':shortest=1[vaudc]"
  cur_v="vaudc"

elif [[ "$role" == "judge" && -f "$projectd/scores.json" ]]; then
  ncrit=$(jq '.criteria | length' "$projectd/scores.json")
  total_steps=$((ncrit + 1)) # criteria steps + winner reveal
  step_dur=$(awk -v d="$dur" -v n="$total_steps" 'BEGIN{s=(d-0.8)/n; if(s<1.2) s=1.2; printf "%.2f", s}')
  for ((si=1; si<=total_steps; si++)); do
    step_arg="$si"
    [[ $si -eq $total_steps ]] && step_arg="winner"
    sb_png="$cache/sb-${tag}-${step_arg}.png"
    tmp_cards+=("$sb_png")
    "$VENV_PYTHON" "$DEBATE_CARDS_PY" scoreboard "$width" "$height" "$projectd/scores.json" \
      "$p1_name" "$COLOR_POSITIVE" "$p2_name" "$COLOR_NEGATIVE" "$step_arg" "$sb_png"
    st_t=$(awk -v i="$si" -v sd="$step_dur" 'BEGIN{printf "%.2f", 0.35 + (i-1)*sd}')
    en_t=$(awk -v i="$si" -v sd="$step_dur" -v n="$total_steps" -v d="$dur" 'BEGIN{if(i==n) printf "%.2f", d; else printf "%.2f", 0.35 + i*sd}')
    ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$sb_png")
    sb_idx=$idx; idx=$((idx+1))
    fgraph+=";[${sb_idx}:v]format=rgba[sb${si}];"
    fgraph+="[${cur_v}][sb${si}]overlay=x='(W-w)/2':y='H*0.18':enable='between(t,${st_t},${en_t})'[vsb${si}]"
    cur_v="vsb${si}"
    if [[ "$step_arg" == "winner" && -n "$sfx_success" ]]; then
      cue_sfx_list+=("success|${st_t}")
    elif [[ -n "$sfx_pop" ]]; then
      cue_sfx_list+=("pop|${st_t}")
    fi
  done

elif [[ "$role" == "outro" ]]; then
  outro_png="$cache/outro-${tag}.png"
  tmp_cards+=("$outro_png")
  cta_txt="Vote in the comments & suggest our next absurd debate!"
  [[ -f "$spoken_text_file" ]] && {
    last_q=$(grep -oE '[^.!?]*\?' "$spoken_text_file" | tail -1 | xargs || true)
    [[ ${#last_q} -ge 25 ]] && cta_txt="$last_q"
  }
  "$VENV_PYTHON" "$DEBATE_CARDS_PY" outro-card "$width" "$height" "WHO WON THE DEBATE?" "$cta_txt" "$COLOR_MEDIATOR" "$outro_png"
  ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$outro_png")
  oc_idx=$idx; idx=$((idx+1))
  fgraph+=";[${oc_idx}:v]format=rgba,fade=t=in:st=0.20:d=0.40:alpha=1[oc];"
  fgraph+="[${cur_v}][oc]overlay=0:0:shortest=1[voc]"
  cur_v="voc"
fi

# ─── Top Momentum / Hype Tug-of-War Bar ──────────────────────────────────────
if [[ "$enable_momentum" == true && "$role" != "outro" ]]; then
  mom_png="$cache/mom-${tag}.png"
  tmp_cards+=("$mom_png")
  "$VENV_PYTHON" "$DEBATE_CARDS_PY" momentum-bar "$width" "$height" \
    "$p1_name" "$COLOR_POSITIVE" "$p2_name" "$COLOR_NEGATIVE" "$momentum" "$round_badge" "$mom_png"
  ff_inputs+=(-loop 1 -framerate 30 -t "$dur" -i "$mom_png")
  m_idx=$idx; idx=$((idx+1))
  if [[ "$role" == "mediator" && "$seg_idx" == "0" ]]; then
    mom_in=$(awk -v d="$dur" 'BEGIN{e=(d>5.4)?4.4:d*0.75; printf "%.2f", e}')
    fgraph+=";[${m_idx}:v]format=rgba,fade=t=in:st=${mom_in}:d=0.35:alpha=1[mbar];"
    fgraph+="[${cur_v}][mbar]overlay=x='(W-w)/2':y=$((height * 22 / 1000)):enable='gte(t,${mom_in})'[vmbar]"
  else
    fgraph+=";[${m_idx}:v]format=rgba[mbar];"
    fgraph+="[${cur_v}][mbar]overlay=x='(W-w)/2':y=$((height * 22 / 1000)):shortest=1[vmbar]"
  fi
  cur_v="vmbar"
fi

# ─── Global bottom progress bar + ASS subtitles ──────────────────────────────
read -r seg_start seg_span < <(awk -v si="$seg_idx" -v st="$seg_total" 'BEGIN{
  if (st < 1) st = 1;
  printf "%.6f %.6f\n", si / st, 1.0 / st
}')
fgraph+=";[${cur_v}]drawbox=x=0:y=ih-${bar_h}:w=iw:h=${bar_h}:color=#ffffff@0.18:t=fill,"
fgraph+="drawbox=x=0:y=ih-${bar_h}:w='iw*(${seg_start}+${seg_span}*min(t/${dur},1))':h=${bar_h}:color=${speaker_accent}@0.94:t=fill"
fgraph+="${subs_filter}[vout]"

# ─── Audio graph: stereo voice + synced SFX cues + limiter ───────────────────
audio_graph="[${aud_idx}:a]aformat=sample_rates=48000:channel_layouts=stereo[vbase_a]"
declare -a amix_inputs=("[vbase_a]")

if [[ "$sfx" == true && "$role" != "outro" && -n "$sfx_whoosh" && -f "$sfx_whoosh" ]]; then
  ff_inputs+=(-i "$sfx_whoosh")
  w_idx=$idx; idx=$((idx+1))
  audio_graph+=";[${w_idx}:a]aformat=sample_rates=48000:channel_layouts=stereo,adelay=40:all=1,volume=0.26[sfx_w]"
  amix_inputs+=("[sfx_w]")
fi

if [[ "$sfx" == true && ${#cue_sfx_list[@]} -gt 0 ]]; then
  s_n=0
  for entry in "${cue_sfx_list[@]}"; do
    sname="${entry%%|*}"
    st_sec="${entry#*|}"
    sfile=""
    case "$sname" in
      pop)     sfile="$sfx_pop" ;;
      impact)  sfile="$sfx_impact" ;;
      whoosh)  sfile="$sfx_whoosh" ;;
      success) sfile="$sfx_success" ;;
    esac
    [[ -n "$sfile" && -f "$sfile" ]] || continue
    delay_ms=$(awk -v s="$st_sec" 'BEGIN{ms=int(s*1000); if(ms<0) ms=0; print ms}')
    ff_inputs+=(-i "$sfile")
    sf_idx=$idx; idx=$((idx+1))
    audio_graph+=";[${sf_idx}:a]aformat=sample_rates=48000:channel_layouts=stereo,adelay=${delay_ms}:all=1,volume=0.30[sfx_c${s_n}]"
    amix_inputs+=("[sfx_c${s_n}]")
    s_n=$((s_n+1))
  done
fi

num_ain=${#amix_inputs[@]}
if [[ $num_ain -gt 1 ]]; then
  mix_str=$(printf '%s' "${amix_inputs[@]}")
  audio_graph+=";${mix_str}amix=inputs=${num_ain}:duration=first:dropout_transition=0:normalize=0,alimiter=limit=0.95[aout]"
else
  audio_graph+=";[vbase_a]alimiter=limit=0.95[aout]"
fi

fgraph="${fgraph};${audio_graph}"

if [[ "$preview" == true ]]; then
  info "previewing $base_noext ..."
  ffplay -v 16 -i "$audio" || true
else
  tmp_out="${out_file}.tmp.$$.mp4"
  info "rendering stage [$role] '$base_noext' (${dur}s, mom=${momentum}) -> $(basename "$out_file")"
  if ! ffmpeg <&1- -y -v 16 "${ff_inputs[@]}" \
    -filter_complex "$fgraph" \
    -map "[vout]" -map "[aout]" -t "$dur" \
    -c:v libx264 -preset medium -crf 18 -pix_fmt yuv420p \
    -c:a aac -b:a 192k -ar 48000 -ac 2 "$tmp_out"; then
    rm -f "$tmp_out" "${tmp_cards[@]}" "$ass_file" "${ass_file:+$ass_file.timing.json}" "$mouth_txt"
    err "ffmpeg render failed for $base_noext"
    exit 1
  fi
  mv "$tmp_out" "$out_file"
  echo "$out_file"
fi

rm -f "${tmp_cards[@]}" "$ass_file" "${ass_file:+$ass_file.timing.json}" "$mouth_txt"
