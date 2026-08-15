#!/usr/bin/env bash
# Omanews data helper.
#
#   helper.sh list [top|new|best] [count]   -> {"stories":[...],"seen":[...]}
#   helper.sh seen <id>...                  -> append ids to the seen file (capped)
#
# Uses only the official HN Firebase API. Prints nothing but JSON on stdout;
# exits non-zero when the story list cannot be fetched (offline).
set -o pipefail

API="https://hacker-news.firebaseio.com/v0"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/omanews"
SEEN_FILE="$STATE_DIR/seen.json"

read_seen() {
  jq -c 'if type == "array" then . else [] end' "$SEEN_FILE" 2>/dev/null || echo "[]"
}

cmd="${1:-list}"

if [ "$cmd" = "seen" ]; then
  shift
  mkdir -p "$STATE_DIR"
  new_ids=$(printf '%s\n' "$@" | jq -R 'tonumber? // empty' | jq -s -c .)
  # Newest additions kept at the tail; cap at 500 ids.
  read_seen | jq -c --argjson add "$new_ids" '(. + $add) | unique | .[-500:]' > "$SEEN_FILE.tmp" \
    && mv "$SEEN_FILE.tmp" "$SEEN_FILE"
  echo '{"ok":true}'
  exit 0
fi

tab="${2:-top}"
case "$tab" in top|new|best) ;; *) tab="top" ;; esac
count="${3:-30}"

ids_json=$(curl -sfm 10 "$API/${tab}stories.json" | jq -c ".[:$count]") || exit 1
[ -n "$ids_json" ] || exit 1

stories=$(echo "$ids_json" | jq -r '.[]' \
  | xargs -P8 -I{} curl -sfm 10 "$API/item/{}.json" \
  | jq -s -c --argjson order "$ids_json" '
      map(select(type == "object" and .id != null and .dead != true and .deleted != true)
        | {
            id,
            title: (.title // ""),
            url: (.url // ("https://news.ycombinator.com/item?id=" + (.id | tostring))),
            hnUrl: ("https://news.ycombinator.com/item?id=" + (.id | tostring)),
            domain: (if .url then (try (.url | capture("//(www\\.)?(?<d>[^/:]+)").d) catch "news.ycombinator.com") else "news.ycombinator.com" end),
            score: (.score // 0),
            comments: (.descendants // 0),
            time: (.time // 0)
          }) as $items
      | [ $order[] as $id | ($items[] | select(.id == $id)) ]') || exit 1

jq -n -c --argjson stories "$stories" --argjson seen "$(read_seen)" \
  '{stories: $stories, seen: $seen}'
