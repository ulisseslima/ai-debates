#!/bin/bash -e

if [[ $EUID -eq 0 ]]; then
    echo "this script should NOT be run as root" 1>&2
    exit 2
fi

SOURCE="${BASH_SOURCE[0]}"
while [ -h "$SOURCE" ]; do # resolve $SOURCE until the file is no longer a symlink
  DIR="$( cd -P "$( dirname "$SOURCE" )" >/dev/null 2>&1 && pwd )"
  SOURCE="$(readlink "$SOURCE")"
  [[ $SOURCE != /* ]] && SOURCE="$DIR/$SOURCE"
done
ROOT="$( cd -P "$( dirname "$SOURCE" )" >/dev/null 2>&1 && pwd )"
REPO_DIR="$ROOT"
REPO_NAME=$(basename "$ROOT")

TODAY=$(now.sh -d)

CONFD=$HOME/.${REPO_NAME}
LOCAL_ENV=$CONFD/config

if [[ ! -f $LOCAL_ENV ]]; then
    >&2 echo "creating config file: $LOCAL_ENV"
    mkdir -p "$CONFD"
    >&2 echo "# $TODAY" > "$LOCAL_ENV"
fi

# Allow FACELESS_DIR override in local config
[[ -f "$LOCAL_ENV" ]] && source "$LOCAL_ENV"

CACHE=/tmp/$REPO_NAME/cache
mkdir -p "$CACHE"

PROJECTS="${PROJECTS:-$ROOT/projects}"
mkdir -p "$ROOT/bin" "$PROJECTS"

LOGS="$CACHE/logs"
FFMPEG_TMP="$CACHE/ffmpeg"

# Shared engine in faceless-yt
FACELESS_DIR="${FACELESS_DIR:-/home/ulisses/git/faceless-yt}"
AI_CHAT_BIN="${AI_CHAT_BIN:-$FACELESS_DIR/ai/ai-chat.sh}"
AI_THUMB_BIN="${AI_THUMB_BIN:-$FACELESS_DIR/ai/ai-thumb.sh}"
AI_IMAGE_BIN="${AI_IMAGE_BIN:-$FACELESS_DIR/ai/ai-image.sh}"
TTS_BIN="${TTS_BIN:-$FACELESS_DIR/tts/tts.sh}"
GEN_VIDEO_BIN="${GEN_VIDEO_BIN:-$FACELESS_DIR/engine/generate-video.sh}"
GEN_FRAMES_BIN="${GEN_FRAMES_BIN:-$FACELESS_DIR/engine/generate-frames.sh}"
IMG_ZOOM_BIN="${IMG_ZOOM_BIN:-$FACELESS_DIR/img-video-zoom.sh}"
VIDEO_SEARCH_BIN="${VIDEO_SEARCH_BIN:-$FACELESS_DIR/video-search.sh}"
VIDEO_DOWNLOAD_BIN="${VIDEO_DOWNLOAD_BIN:-$FACELESS_DIR/video-download.sh}"
IMG_SEARCH_BIN="${IMG_SEARCH_BIN:-$FACELESS_DIR/img-search.sh}"
SFX_BIN="${SFX_BIN:-$FACELESS_DIR/sfx.sh}"
SOUNDTRACK_BIN="${SOUNDTRACK_BIN:-$FACELESS_DIR/soundtrack.sh}"
LOUDNORM_BIN="${LOUDNORM_BIN:-$FACELESS_DIR/ffmpeg/ffmpeg-loudnorm.sh}"
FFMPEG_INFO_BIN="${FFMPEG_INFO_BIN:-$FACELESS_DIR/ffmpeg/ffmpeg-info.sh}"
FFMPEG_CONCAT_BIN="${FFMPEG_CONCAT_BIN:-$FACELESS_DIR/ffmpeg/ffmpeg-concat.sh}"
MOUTH_PY="${MOUTH_PY:-$FACELESS_DIR/analysis-mouth-track.py}"
SUBS_PY="${SUBS_PY:-$FACELESS_DIR/analysis-subs.py}"
FACELESS_CARDS_PY="${FACELESS_CARDS_PY:-$FACELESS_DIR/animated-render-cards.py}"
DEBATE_CARDS_PY="${DEBATE_CARDS_PY:-$ROOT/debate-render-cards.py}"
DEBATE_SYNC_PY="${DEBATE_SYNC_PY:-$ROOT/debate-sync-cues.py}"

VENV_PYTHON="${VENV_PYTHON:-$FACELESS_DIR/.venv/bin/python3}"
[[ -x "$VENV_PYTHON" ]] || VENV_PYTHON="$(command -v python3)"

LIBRARY="${LIBRARY:-$FACELESS_DIR/library}"
SONG_LIBRARY="${SONG_LIBRARY:-$LIBRARY}"

export PATH="$FACELESS_DIR/ai:$FACELESS_DIR/tts:$FACELESS_DIR/ffmpeg:$PATH"

# Accent colors per role
COLOR_POSITIVE="#2997ff"
COLOR_NEGATIVE="#ff5a5f"
COLOR_MEDIATOR="#f0c75e"
COLOR_JUDGE="#f0c75e"
COLOR_AUDIENCE="#2dd4bf"

# logging
export verbose=off
tts_provider=fish

# common terminal colors
TCRED='\033[0;31m'
TCGREEN='\033[0;32m'
TCYELLOW='\033[0;33m'
TCBLUE='\033[0;34m'
TCPURPLE='\033[0;35m'
TCCYAN='\033[0;36m'
TCLIGHT_GRAY='\033[0;37m'
TCDARK_GRAY='\033[1;30m'
TCLIGHT_RED='\033[1;31m'
TCMAGENTA='\033[1;35m'
TCNC='\033[0m'
TCBOLD='\033[1m'

function log() {
    level="$1"
    shift

    TCindicator="$1"
    shift

    TCcolor="$1"
    shift

    if [[ "${1:-}" == '-n' ]]; then
        echo ""
        shift
    fi

    if [[ $level == DEBUG && "$verbose" == on || $level != DEBUG ]]; then
        echo -e "${TCcolor}${TCindicator} $(now.sh -t) - ${FUNCNAME[2]:-main}@${BASH_LINENO[1]:-0}/$level:${TCNC} ${TCBOLD}${TCcolor}$*${TCNC}"
    fi
    echo -e "$REPO_NAME - $TCindicator $(now.sh -dt) - ${FUNCNAME[2]:-main}@${BASH_LINENO[1]:-0}/$level: $*" >> "$LOGS"
}

function info() {
    >&2 log INFO '###' "${TCCYAN}" "$@"
}

function err() {
    >&2 log ERROR '!!!' "${TCLIGHT_RED}" "$@"
}

function debug() {
    >&2 log DEBUG '<->' "${TCLIGHT_GRAY}" "$@"
}

function warn() {
    >&2 log WARN '???' "${TCMAGENTA}" "$@"
}

for var in "$@"
do
    case "$var" in
        --verbose|--debug|-v)
            export verbose=on
        ;;
        --quiet|-q)
            export verbose=off
        ;;
    esac
done

API_REQUESTS_INTERVAL=1440

function last_response_minutes() {
    local file="$1"
    if [[ ! -f "$file" ]]; then
        echo "$API_REQUESTS_INTERVAL"
        return 0
    fi
    local secs=$(( $(date +%s) - $(stat -c %Y -- "$file") ))
    echo $(( secs / 60 ))
}

function safe_name() {
    local name
    name=$(echo "$1" | iconv -f utf8 -t ascii//TRANSLIT)
    local limit=${2:-100}
    name="${name,,}"
    local safen
    safen=$(echo "${name// /-}" | sed 's/[^a-z0-9-]//g' | tr -s '-')
    safen="${safen#-}"
    safen="${safen%-}"
    echo "${safen:0:$limit}"
}

function safe_md() {
    echo "${1}" | sed 's/[*#`]//g' | sed 's|\\/| out of |g'
}

##
# Strips inline [tone] cues so subtitles and unsupported TTS providers stay clean.
function strip_tone_cues() {
    printf '%s' "$1" \
        | sed -E 's/\[[^]]+\][[:space:]]*//g' \
        | tr '\r\n' ' ' \
        | tr -s ' ' \
        | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

##
# Cleans markdown/stage artifacts while preserving [tone] square-bracket cues,
# apostrophes (normalizing curly quotes to ASCII), and accented letters for expressive TTS.
function sanitize_debate_tts() {
    python3 -c '
import re, sys

txt = sys.stdin.read()
# Normalize newlines and typographic punctuation BEFORE any stripping
txt = txt.replace("\\n", " ").replace("\r", " ").replace("\n", " ")
txt = txt.translate(str.maketrans({
    "\u2018": "\x27",
    "\u2019": "\x27",
    "\u02bc": "\x27",
    "\u201c": "\"",
    "\u201d": "\"",
    "\u2014": ". ",
    "\u2013": ", ",
    "\u2026": "...",
    "\u00a0": " ",
}))

# Strip actual emoji/pictograph codepoints only (keeps Latin/accented chars & punctuation intact)
emoji_re = re.compile(
    "["
    "\U0001F1E6-\U0001F1FF"
    "\U0001F300-\U0001FAFF"
    "\U00002600-\U000027BF"
    "\U00002300-\U000023FF"
    "\U00002B00-\U00002BFF"
    "\U0000FE0E-\U0000FE0F"
    "\U0000200D"
    "\u00A9\u00AE\u2122"
    "]+",
    flags=re.UNICODE,
)
txt = emoji_re.sub("", txt)

# Unwrap markdown bold (**word** -> word), then remove single-asterisk stage directions like *laughs*
txt = re.sub(r"\*\*([^*]+)\*\*", r"\1", txt)
txt = re.sub(r"\*[^*]{1,40}\*", "", txt)
txt = re.sub(r"[*#`]", "", txt)
txt = re.sub(r"^\s*[-•]+\s+", "", txt)
txt = txt.replace("\\/", " out of ")

# Guard common dropped-apostrophe contractions when followed by whitespace/punctuation/end
txt = re.sub(r"\bI(?=[m]\b)", "I\x27", txt)
txt = re.sub(r"\s+", " ", txt).strip()
print(txt)
' <<<"$1"
}

function lpad() {
    local value=$1
    local length=${2:-2}
    printf "%0${length}d\n" "$value"
}

function rpad() {
    local string="$1"
    local length="$2"
    printf "%-${length}s ...\n" "${string}"
}

function op() {
    local expression="$1"
    local round=2
    local result=0.00
    while [[ $result == 0.00 ]]; do
        result=$(op.sh "$expression" --round "$round")
        round=$((round+2))
    done
    echo "$result"
}

function duration() {
    "$FFMPEG_INFO_BIN" "$1" duration | cut -d'.' -f1
}

function probe_duration() {
    local file="$1"
    local d
    d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$file" 2>/dev/null | head -1 || true)
    if [[ -z "$d" && -x "$FFMPEG_INFO_BIN" ]]; then
        d=$("$FFMPEG_INFO_BIN" "$file" duration 2>/dev/null || true)
    fi
    echo "$d"
}

function md5_body() {
    local body="$1"
    if [[ -f "$body" ]]; then
        md5sum "$body" | cut -d' ' -f1
    elif [[ -n "$body" ]]; then
        echo "$body" | md5sum | cut -d' ' -f1
    else
        echo "-"
    fi
}

function wait_all() {
    while test $# -gt 0; do
        [[ -z "$1" ]] && continue
        info "waiting pid $1..."
        wait "$1"
        shift
    done
}

function escape_ass_path() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/:/\\:/g' -e "s/'/\\\\'/g" -e 's/\[/\\[/g' -e 's/\]/\\]/g'
}

##
# Generates or restores a voice+face tuple: "provider|voice_id#name|face_png"
# Avoids duplicating the voice ID or face PNG already assigned in sibling tts_*.dat files.
function voice() {
    local name="$1"
    local sex="${2,,}"
    local provider="${3:-$tts_provider}"

    local ttscache="$projectd/tts_${name}.dat"
    if [[ -f "$ttscache" ]]; then
        local cached_provider cached_voice cached_face
        cached_provider=$(cut -d'|' -f1 "$ttscache")
        cached_voice=$(cut -d'|' -f2 "$ttscache")
        cached_face=$(cut -d'|' -f3 "$ttscache")
        local voice_key="${cached_provider}|${cached_voice}|${cached_face}"
        info "restored $name voice: ${voice_key}"
        echo "$voice_key"
        return 0
    fi

    local used_voices="" used_faces=""
    for other in "$projectd"/tts_*.dat; do
        [[ -f "$other" ]] || continue
        used_voices="${used_voices}"$'\n'"$(cut -d'|' -f2 "$other")"
        used_faces="${used_faces}"$'\n'"$(cut -d'|' -f3 "$other")"
    done

    local tts_face=""
    if [[ -n "$sex" && "$sex" != "random" && -n "${FACE_LIBRARY:-}" && -d "$FACE_LIBRARY" ]]; then
        sex="${sex/nonbinary/female}"
        sex="${sex/non-binary/female}"
        local sexf="${sex:0:1}"
        local tries=0
        while [[ $tries -lt 8 ]]; do
            tts_face=$(find "$FACE_LIBRARY" -maxdepth 2 -type f -name "${sexf}-*-p01.png" | shuf -n1 || true)
            if [[ -z "$tts_face" ]]; then
                tts_face=$(find "$FACE_LIBRARY" -maxdepth 2 -type f -name "*-p01.png" | shuf -n1 || true)
            fi
            if [[ -n "$tts_face" ]] && ! grep -qFx "$tts_face" <<<"$used_faces"; then
                break
            fi
            tries=$((tries+1))
        done
    fi

    local tts_voice=""
    local vtries=0
    local pref_arg=()
    if [[ -n "$sex" && "$sex" != "random" ]]; then
        pref_arg=(--voice-preference "$sex")
    fi
    while [[ $vtries -lt 6 ]]; do
        tts_voice=$("$TTS_BIN" --voice-only --provider "$provider" "${pref_arg[@]}")
        if [[ -n "$tts_voice" ]] && ! grep -qFx "$tts_voice" <<<"$used_voices"; then
            break
        fi
        vtries=$((vtries+1))
    done
    require tts_voice

    local voice_key="${provider}|${tts_voice}|${tts_face}"
    echo "${voice_key}" > "$ttscache"
    info "${name^^} generated voice: ${voice_key}"
    echo "$voice_key"
}
