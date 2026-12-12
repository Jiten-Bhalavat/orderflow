#!/usr/bin/env bash
# Sends ~10 requests/second to the API and counts which version answered and how many failed.
# Run it in a second terminal during a rolling update to prove there was no downtime.
#   ./scripts/traffic.sh [seconds] [url]
seconds=${1:-60}
url=${2:-http://localhost:8080/api/orders/version}

log=$(mktemp)
trap 'rm -f "$log"' EXIT
total=0
failed=0
end=$((SECONDS + seconds))
while [ "$SECONDS" -lt "$end" ]; do
  total=$((total + 1))
  if body=$(curl -sf -m 2 "$url"); then
    echo "$body" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p' >> "$log"
  else
    failed=$((failed + 1))
    echo "request $total FAILED"
  fi
  if [ $((total % 20)) -eq 0 ]; then
    summary=$(sort "$log" | uniq -c | awk '{printf "%s=%s  ", $2, $1}')
    printf '%5d requests   %s failed=%d\n' "$total" "$summary" "$failed"
  fi
  sleep 0.1
done
echo
echo "RESULT: $total requests, $failed failed"
