#!/usr/bin/env bash
# Place N random orders through the public entry point (Traefik on :8080).
#   ./scripts/load.sh [count] [base-url]
count=${1:-20}
base=${2:-http://localhost:8080}
skus=(KB-101 MS-202 MN-303)
for i in $(seq 1 "$count"); do
  sku=${skus[$((RANDOM % 3))]}
  qty=$((RANDOM % 2 + 1))
  body="{\"sku\":\"$sku\",\"quantity\":$qty,\"email\":\"customer$i@example.com\"}"
  if out=$(curl -sf -X POST -H 'Content-Type: application/json' -d "$body" "$base/api/orders"); then
    echo "order $i  $sku x$qty  $out"
  else
    echo "order $i FAILED"
  fi
done
