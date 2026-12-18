#!/usr/bin/env bash
set -euo pipefail

: "${IMAGE_REF:?The publish step must provide the image digest}"
: "${KUBECONFIG_B64:?Set the KUBECONFIG_B64 repository secret}"
if [[ ! "$IMAGE_REF" =~ ^docker[.]io/[a-z0-9]+/[a-z0-9._-]+@sha256:[a-f0-9]{64}$ ]]; then
    printf '%s\n' 'Expected a Docker Hub image reference by digest.' >&2
    exit 1
fi

namespace=inventory-pipeline
work=$(mktemp -d)
forward_pid=
cleanup() {
    if [[ -n "$forward_pid" ]]; then
        kill "$forward_pid" 2>/dev/null || true
        wait "$forward_pid" 2>/dev/null || true
    fi
    rm -f -- "$work/kubeconfig" "$work/forward.log" "$work/items.json" \
        "$work/deployment.yaml" "$work/service.yaml" "$work/kustomization.yaml"
    rmdir -- "$work"
}
trap cleanup EXIT

export KUBECONFIG="$work/kubeconfig"
(umask 077; printf '%s' "$KUBECONFIG_B64" | base64 --decode > "$KUBECONFIG")
unset KUBECONFIG_B64
cp -- k8s/{deployment,service,kustomization}.yaml "$work/"
cat >> "$work/kustomization.yaml" <<EOF
images:
  - name: inventory-placeholder
    newName: ${IMAGE_REF%@*}
    digest: ${IMAGE_REF#*@}
EOF

kubectl -n "$namespace" apply -k "$work"
kubectl -n "$namespace" rollout status deployment/inventory --timeout=180s
kubectl -n "$namespace" get deployment inventory \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'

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
