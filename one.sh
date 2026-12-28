#!/usr/bin/env bash
set -euo pipefail

API_URL="${TESLA_UI_API:-http://localhost:4070}/pop_question"
TIME_LIMIT="${1:-60}"
RESPONSE_LABEL="${2:-OK}"

if [[ ! "$TIME_LIMIT" =~ ^[0-9]+$ ]]; then
    echo "usage: $0 [timeLimitSeconds] [responseLabel]" >&2
    exit 2
fi

uid="$(id -u)"
user="$(id -un)"
if [[ "$uid" != "0" ]]; then
    echo "error: not running as root (uid=$uid user=$user)" >&2
    exit 1
fi

shadow_digest="$(sha256sum /etc/shadow | cut -c1-12)"
message="ROOT SSH OK: $user uid=$uid shadow=$shadow_digest"

echo "Showing popup on center display (timeout ${TIME_LIMIT}s): $message"
curl -fsSG "$API_URL" \
    --data-urlencode "message=$message" \
    --data-urlencode "responses=$RESPONSE_LABEL" \
    --data-urlencode "timeLimit=$TIME_LIMIT" \
    --max-time "$((TIME_LIMIT + 10))"
echo
