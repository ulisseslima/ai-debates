#!/bin/bash -e
MYSELF="$(readlink -f "$0")"
MYDIR="${MYSELF%/*}"
ME=$(basename "$MYSELF")

source "$MYDIR/_env.sh"
[[ -f "$LOCAL_ENV" ]] && source "$LOCAL_ENV"
source "$(real require.sh)"

topic="${1:-}"
require topic "Please provide a topic for debate suggestions."

"$AI_CHAT_BIN" "suggest a few hot topics (on the comic/absurd side) for debates on '$topic' in the format of 'X vs Y' where X and Y are two opposing views on the topic, so generate the title in a way that makes it clear it's one side vs the other. Make sure the topics are engaging and relevant to current events. Keep the theme short and catchy."
