#!/usr/bin/env bash
set -euo pipefail

repo_url="${1:-}"
if [[ ! "$repo_url" =~ ^https://github[.]com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    printf 'Usage: bash setup-runner.sh https://github.com/OWNER/PRIVATE_REPO\n' >&2
    exit 2
fi
if [[ $(id -u) == 0 || $(uname -m) != x86_64 ]]; then
    printf 'Run as the regular Ubuntu admin SSH user on the x86-64 control-plane node.\n' >&2
    exit 2
fi
for cmd in sudo curl kubectl docker python3 sha256sum systemctl; do
    command -v "$cmd" >/dev/null || { printf 'Missing command: %s\n' "$cmd" >&2; exit 1; }
done

repo_slug=${repo_url#https://github.com/}
status=$(curl -sSL -o /dev/null -w '%{http_code}' "https://api.github.com/repos/$repo_slug")
case "$status" in
    404) ;;
    200) printf 'The repository is public. Use your private deployment copy.\n' >&2; exit 1 ;;
    *) printf 'GitHub repository preflight returned HTTP %s. Check connectivity and retry.\n' "$status" >&2; exit 1 ;;
esac

namespace=inventory-pipeline
runner_user=gha-inventory
runner_home="/home/$runner_user"
runner_dir="$runner_home/actions-runner"
kubeconfig="$runner_home/.kube/config"
work=$(mktemp -d)
cleanup() {
    rm -f -- "$work"/{assets.json,runner.tar.gz,kubeconfig}
    rmdir -- "$work"
}
trap cleanup EXIT
umask 077

kubectl config current-context
kubectl get nodes -o wide
kubectl wait --for=condition=Ready node --all --timeout=30s
api_server=$(kubectl config view --minify --raw -o jsonpath='{.clusters[0].cluster.server}')
ca_data=$(kubectl config view --minify --raw --flatten -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
[[ "$api_server" == https://* && -n "$ca_data" ]]
sudo -v

if ! id "$runner_user" >/dev/null 2>&1; then
    sudo useradd --create-home --user-group --shell /bin/bash "$runner_user"
fi
sudo usermod -aG docker "$runner_user"
sudo install -d -m 0750 -o "$runner_user" -g "$runner_user" "$runner_dir"
sudo install -d -m 0700 -o "$runner_user" -g "$runner_user" "$runner_home/.kube"
sudo -H -u "$runner_user" docker info >/dev/null

if sudo test -f "$runner_dir/.runner"; then
    saved_url=$(sudo python3 - "$runner_dir/.runner" <<'PY'
import json
import sys
from pathlib import Path
data = json.loads(Path(sys.argv[1]).read_text())
print(data.get("gitHubUrl", "").rstrip("/"))
PY
)
    if [[ "$saved_url" != "$repo_url" ]]; then
        printf 'The existing runner belongs to another repository or cannot be identified.\n' >&2
        exit 1
    fi
else
    curl -fsSL https://api.github.com/repos/actions/runner/releases/latest -o "$work/assets.json"
    asset=$(python3 - "$work/assets.json" <<'PY'
import json
import re
import sys
from pathlib import Path

data = json.loads(Path(sys.argv[1]).read_text())
version = data["tag_name"].removeprefix("v")
if not re.fullmatch(r"\d+\.\d+\.\d+", version):
    raise SystemExit("Unexpected runner version")
name = f"actions-runner-linux-x64-{version}.tar.gz"
release_url = f"https://github.com/actions/runner/releases/download/v{version}/{name}"
for item in data["assets"]:
    if item["name"] == name and item["browser_download_url"] == release_url:
        digest = item.get("digest", "") or ""
        if re.fullmatch(r"sha256:[a-f0-9]{64}", digest):
            print(release_url, digest.split(":")[1])
            break
else:
    raise SystemExit("Cannot verify the runner archive from GitHub release metadata")
PY
)
    read -r runner_url runner_sha <<< "$asset"
    curl -fsSL "$runner_url" -o "$work/runner.tar.gz"
    printf '%s  %s\n' "$runner_sha" "$work/runner.tar.gz" | sha256sum --check
    sudo tar -xzf "$work/runner.tar.gz" -C "$runner_dir" \
        --no-same-owner
    sudo chown -R "$runner_user:$runner_user" "$runner_dir"

    read -rsp 'Paste the runner registration token from GitHub: ' registration_token
    printf '\n'
    test -n "$registration_token"
    sudo -H -u "$runner_user" bash -c \
        'cd "$1" && ./config.sh --unattended --url "$2" --token "$3" --name inventory-control-plane --labels k8s-lab --work _work' \
        _ "$runner_dir" "$repo_url" "$registration_token"
    unset registration_token
fi

kubectl apply -f - <<'BOOTSTRAP'
apiVersion: v1
kind: Namespace
metadata:
  name: inventory-pipeline
  labels:
    pod-security.kubernetes.io/enforce: restricted
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: inventory-deployer
  namespace: inventory-pipeline
automountServiceAccountToken: false
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: inventory-deployer
  namespace: inventory-pipeline
rules:
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch", "create", "patch"]
  - apiGroups: [""]
    resources: ["services"]
    verbs: ["get", "create", "patch"]
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list"]
  - apiGroups: ["apps"]
    resources: ["replicasets"]
    verbs: ["get", "list"]
  - apiGroups: [""]
    resources: ["events"]
    verbs: ["get", "list"]
  - apiGroups: [""]
    resources: ["pods/portforward"]
    verbs: ["get", "create"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: inventory-deployer
  namespace: inventory-pipeline
subjects:
  - kind: ServiceAccount
    name: inventory-deployer
    namespace: inventory-pipeline
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: inventory-deployer
---
apiVersion: v1
kind: Secret
metadata:
  name: inventory-runner-token
  namespace: inventory-pipeline
  annotations:
    kubernetes.io/service-account.name: inventory-deployer
type: kubernetes.io/service-account-token
BOOTSTRAP

token_encoded=
for attempt in {1..30}; do
    token_encoded=$(kubectl -n "$namespace" get secret inventory-runner-token \
        -o jsonpath='{.data.token}')
    [[ -n "$token_encoded" ]] && break
    sleep 1
done
test -n "$token_encoded" || { printf 'The API did not populate the runner token.\n' >&2; exit 1; }
token=$(printf '%s' "$token_encoded" | base64 --decode)
cat > "$work/kubeconfig" <<EOF
apiVersion: v1
kind: Config
clusters:
  - name: training
    cluster:
      server: "$api_server"
      certificate-authority-data: "$ca_data"
users:
  - name: inventory-deployer
    user:
      token: "$token"
contexts:
  - name: inventory-pipeline
    context:
      cluster: training
      user: inventory-deployer
      namespace: inventory-pipeline
current-context: inventory-pipeline
EOF
unset token token_encoded
sudo install -m 0600 -o "$runner_user" -g "$runner_user" "$work/kubeconfig" "$kubeconfig"
sudo -H -u "$runner_user" kubectl --kubeconfig "$kubeconfig" \
    auth can-i create deployments -n "$namespace"
sudo -H -u "$runner_user" kubectl --kubeconfig "$kubeconfig" \
    auth can-i create services -n "$namespace"

if ! sudo test -f "$runner_dir/.service"; then
    sudo bash -c 'cd "$1" && ./svc.sh install "$2"' _ "$runner_dir" "$runner_user"
fi
sudo bash -c 'cd "$1" && ./svc.sh start && ./svc.sh status' _ "$runner_dir"
printf 'Setup complete. Confirm the runner shows Idle with label k8s-lab in GitHub.\n'
