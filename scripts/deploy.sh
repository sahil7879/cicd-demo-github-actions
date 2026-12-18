#!/usr/bin/env bash
set -euo pipefail

: "${IMAGE_REF:?The publish step must provide the image digest}"
if [[ ! "$IMAGE_REF" =~ ^docker[.]io/[a-z0-9]+/[a-z0-9._-]+@sha256:[a-f0-9]{64}$ ]]; then
    printf '%s\n' 'Expected a Docker Hub image reference by digest.' >&2
    exit 1
fi

namespace=inventory-pipeline
work=$(mktemp -d)
cleanup() {
    rm -f -- "$work/deployment.yaml" "$work/service.yaml" "$work/kustomization.yaml"
    rmdir -- "$work"
}
trap cleanup EXIT

test -r "${KUBECONFIG:?Set the runner kubeconfig path}"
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

bash scripts/check-service.sh
