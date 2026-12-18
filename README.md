# Inventory CI/CD on an existing kubeadm cluster

Push these files to a dedicated **private GitHub repository**. The GitHub Actions runner on your Ubuntu control-plane node runs the tests, builds and pushes a Docker image, then applies the Deployment and Service to your existing three-node cluster. Kubernetes pulls the tested image by digest and can schedule its Pods on the workers.

This lab uses a public Docker Hub image repository under your account. Use only the sample data here. GitHub recommends private repositories for self-hosted runners because trusted workflows execute on the runner machine. Standard Docker socket access grants root-level privileges on that node, so use this arrangement on the training cluster with trusted repository writers. [GitHub runner setup](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/add-runners) · [Docker group privileges](https://docs.docker.com/engine/install/linux-postinstall/)

## 1. Prepare your self-hosted runner

Confirm the dedicated runner in **Settings → Actions → Runners** is online and has the custom label *k8s-lab*. The workflow also expects the default labels *self-hosted*, *linux*, and *x64*. Use the current Linux x64 installation instructions from that screen.

Run these checks as the OS account that runs the runner service.

```bash
docker info
kubectl version --client
python3 --version
curl --version
```

If the runner account was just added to the Docker group, restart its runner service before retesting. Give the cluster nodes egress to Docker Hub. The control-plane runner uses the existing Docker daemon for builds. Your Kubernetes container runtime still pulls the image from Docker Hub using its own network connection.

## 2. Prepare Docker Hub and GitHub settings

Create a **public** Docker Hub repository under your Docker Hub username and generate a Docker Hub access token with write permissions. In the private GitHub repository, open **Settings → Secrets and variables → Actions**.

| Type | Name | Value |
| --- | --- | --- |
| Variable | DOCKERHUB_USERNAME | Your Docker Hub username in lowercase. |
| Variable | DOCKERHUB_REPOSITORY | The Docker Hub repository name only, for example inventory-cicd. |
| Secret | DOCKERHUB_TOKEN | Your Docker Hub access token. |
| Secret | KUBECONFIG_B64 | Base64 of the dedicated Kubernetes kubeconfig generated below. |

The package name is assembled as `docker.io/USERNAME/REPOSITORY`. Kubernetes workers pull this public image without an image pull secret. [Docker Hub access tokens](https://docs.docker.com/security/access-tokens/)

## 3. Create the deployment credentials once

On the control-plane node, use your existing admin context to apply the bootstrap manifest. This assumes you have a copy of these files on the node in your current directory. Apply it once.

```bash
kubectl config current-context
kubectl get nodes -o wide
kubectl apply -f k8s/bootstrap.yaml
```

The bootstrap creates the `inventory-pipeline` namespace, the `inventory-deployer` service account and its scoped permissions. It does not deploy the application. The workflow applies the application files on each run.

In the same admin shell, run the following block to create the GitHub secret value. Keep tracing off and copy the final Base64 line directly into the GitHub secret. Base64 encodes the credentials and must be handled as a secret. The token requests a four-hour lifetime. Renew the secret if the token expires.

```bash
(
    set -euo pipefail
    api_server=$(kubectl config view --minify --raw \
        -o jsonpath='{.clusters[0].cluster.server}')
    ca_data=$(kubectl config view --minify --raw --flatten \
        -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
    token=$(kubectl -n inventory-pipeline create token inventory-deployer --duration=4h)
    test -n "$api_server" && test -n "$ca_data" && test -n "$token" || exit 1

    work=$(mktemp -d)
    trap 'rm -f -- "$work/config"; rmdir -- "$work"' EXIT
    umask 077
    cat > "$work/config" <<EOF
apiVersion: v1
kind: Config
clusters:
  - name: lab
    cluster:
      server: $api_server
      certificate-authority-data: $ca_data
users:
  - name: inventory-deployer
    user:
      token: $token
contexts:
  - name: inventory-pipeline
    context:
      cluster: lab
      user: inventory-deployer
      namespace: inventory-pipeline
current-context: inventory-pipeline
EOF
    kubectl --kubeconfig "$work/config" auth can-i create deployments -n inventory-pipeline
    kubectl --kubeconfig "$work/config" auth can-i create services -n inventory-pipeline
    base64 -w 0 "$work/config"
    printf '\n'
)
```

`config view --minify --flatten` reads the active cluster's server and embedded CA. `create token` issues a credential for the namespace's deployment account. `auth can-i` should print `yes` for both permissions before the encoded line. The generated kubeconfig uses the active API address, which must be reachable from the runner. [Kubernetes service account tokens](https://kubernetes.io/docs/reference/kubectl/generated/kubectl_create/kubectl_create_token/)

## 4. Push and verify

Commit the files at your repository root, including the hidden `.github/` directory, and push `main`. Or open **Actions → Build Docker image and deploy to Kubernetes → Run workflow** to rerun `main` after fixing settings. The workflow runs only for this trusted branch. On the first successful run, expect:

1. The Python tests pass and Docker builds the image.
2. Docker Hub receives an image tag named with the commit SHA. The run logs its published digest.
3. The deployment script substitutes that digest into the checked-in Kubernetes manifests and runs `kubectl apply -k`. `kubectl rollout status` waits for the Deployment to be ready.
4. A temporary local Service port-forward returns the sample adapter item and the job reports `PASS`.

From the control-plane shell, check the result.

```bash
kubectl -n inventory-pipeline get deployment,pods,svc -o wide
kubectl -n inventory-pipeline get deployment inventory \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
kubectl -n inventory-pipeline port-forward --address 127.0.0.1 service/inventory 18080:80
```

In a second SSH session, run `curl -fsS http://127.0.0.1:18080/items`. Stop the foreground port-forward with `Ctrl+C`. `-n` targets the namespace, `-o wide` shows placement details, and `port-forward` lets you test the ClusterIP Service locally through the API.

To change the app, edit `release.json` or `app.py` and push a reviewed change to `main`. For a quick update demonstration, change the sample release message and check it at `/readyz` after the next run.

## Repository layout

| Path | Purpose |
| --- | --- |
| app.py, release.json, tests/ | Sample inventory API, release settings and tests |
| Dockerfile, .dockerignore | Application image and build context |
| k8s/bootstrap.yaml | One-time namespace and scoped deployment account |
| k8s/deployment.yaml, k8s/service.yaml | Application and in-cluster Service |
| k8s/kustomization.yaml | Base resources used to inject the image digest |
| scripts/ | Image publication and Kubernetes deployment logic |
| .github/workflows/deploy.yml | GitHub Actions entry point |

## If a step fails

| Symptom | First check |
| --- | --- |
| Runner job stays queued | Check runner service status and confirm the k8s-lab label. |
| Docker socket permission denied | Run `docker info` as the runner service account and verify its group membership. |
| Docker Hub denies a push | Check the two repository variables, repository existence and token write permission. |
| Kubernetes returns Unauthorized | Renew the service account token and replace KUBECONFIG_B64. |
| Kubernetes returns Forbidden | Confirm the bootstrap was applied to the selected cluster and namespace. |
| Pods show ImagePullBackOff | Confirm the Docker Hub image is public and visible, then inspect Pod events and worker egress. |
| Rollout times out | Run `kubectl -n inventory-pipeline describe deployment inventory` and describe the affected Pod. |

The CI job reports a rollout or smoke failure. If a previous Deployment revision exists and you need to roll back during the lab, use `kubectl -n inventory-pipeline rollout undo deployment/inventory`, then verify with `rollout status` and the Service check.
#   c i c d - d e m o - g i t h u b - a c t i o n s  
 