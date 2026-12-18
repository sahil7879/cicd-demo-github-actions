#!/usr/bin/env bash
set -euo pipefail

namespace=inventory-pipeline
work=$(mktemp -d)
forward_pid=
cleanup() {
    if [[ -n "$forward_pid" ]]; then
        kill "$forward_pid" 2>/dev/null || true
        wait "$forward_pid" 2>/dev/null || true
    fi
    rm -f -- "$work/forward.log" "$work/items.json"
    rmdir -- "$work"
}
trap cleanup EXIT

kubectl -n "$namespace" port-forward --address 127.0.0.1 \
  service/inventory :80 > "$work/forward.log" 2>&1 &
forward_pid=$!

port=
for attempt in {1..20}; do
    port=$(sed -n 's|^Forwarding from 127[.]0[.]0[.]1:\([0-9][0-9]*\) -> .*|\1|p' \
        "$work/forward.log" | head -n 1)
    [[ -n "$port" ]] && break
    kill -0 "$forward_pid" 2>/dev/null || break
    sleep 1
done
if [[ -z "$port" ]]; then
    cat "$work/forward.log" >&2
    exit 1
fi

curl --fail --silent --show-error --max-time 5 \
    "http://127.0.0.1:$port/items" --output "$work/items.json"
python3 - "$work/items.json" <<'PY'
import json
import sys
from pathlib import Path

payload = json.loads(Path(sys.argv[1]).read_text())
assert any(item["sku"] == "adapter" for item in payload["items"])
print("PASS: inventory Service returned the adapter item")
PY
