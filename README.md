# Inventory CI/CD on an existing kubeadm cluster

Use your existing three-node Ubuntu kubeadm cluster and Docker installation on the control-plane node. In one SSH session you create the runner user, configure access, and start the GitHub runner as a systemd service. After setup, deploys and routine checks run from **GitHub Actions**.

| Where | What runs |
| --- | --- |
| Participant's browser or laptop | Fork or copy files, configure GitHub and Docker Hub, and start workflows |
| Control-plane node | The self-hosted runner tests the app, builds and pushes the Docker image, and applies the Kubernetes manifests |
| Kubernetes cluster | Worker nodes pull the published image. A ClusterIP Service routes traffic to the Ready Pod |

Use a dedicated training cluster and a private repository with trusted writers for this runner. A Docker-enabled runner account has root-equivalent access to the control-plane host. Keep the sample Docker Hub image public and synthetic, so the workers can pull it without registry credentials. [GitHub runner guidance](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/add-runners) · [Docker daemon permissions](https://docs.docker.com/engine/install/linux-postinstall/)

## 1. Get the files and create your private deployment copy

**Trainer.** Publish this updated starter to the course repository before distributing the fork link. The updated version has the manual runner setup below and the **deploy**, **status**, and **rollback** workflow operations. If desired, enable **Settings → General → Template repository** so participants can create private copies directly.

**Participants.** Open [the trainer's repository](https://github.com/sahil7879/cicd-demo-github-actions) and click **Fork → Create fork**. Keep this fork for browsing and source exercises. A GitHub fork of a public repository stays public. The self-hosted runner uses a private deployment copy made from the same files. [GitHub fork visibility](https://docs.github.com/en/pull-requests/reference/forks)

Choose one way to create the private deployment copy:

- If **Use this template** is available on the trainer's repo, choose **Use this template → Create a new repository**, name it `inventory-cicd`, and select **Private**.
- Otherwise, create a new **Private** repository named `inventory-cicd` under your own GitHub account. Leave the README, `.gitignore`, and license options unchecked. On your laptop, use the following commands in Git Bash, PowerShell, or a terminal with Git. Replace both `YOUR_GITHUB_USERNAME` placeholders.

```bash
git clone https://github.com/YOUR_GITHUB_USERNAME/cicd-demo-github-actions.git inventory-cicd
cd inventory-cicd
git remote set-url origin https://github.com/YOUR_GITHUB_USERNAME/inventory-cicd.git
git push -u origin main
```

`clone` copies your fork. `remote set-url` points the local clone at the new private repo. `push -u` publishes `main` and records its upstream. If GitHub prompts for HTTPS credentials, use your approved Git authentication, with permissions to write contents and workflows. Confirm the destination shows **Private** and contains `.github/workflows/deploy.yml` and `k8s/`. If you downloaded the course ZIP, its root is already the repo layout. Upload all files, including `.github/`, to the private repo. [Create a repository from a template](https://docs.github.com/en/repositories/creating-and-managing-repositories/creating-a-repository-from-a-template)

## 2. Set up Docker Hub and GitHub Actions

1. Sign in to Docker Hub and create a **public** repository under your Docker Hub account, for example `inventory-cicd`.
2. In Docker Hub account settings, generate a personal access token with **Read & Write** access so the pipeline can push an image.
3. In your **private** GitHub repository, open **Settings → Secrets and variables → Actions**. Create these entries exactly as named.

| Type | Name | Value |
| --- | --- | --- |
| Repository variable | `DOCKERHUB_USERNAME` | Your lowercase Docker Hub username |
| Repository variable | `DOCKERHUB_REPOSITORY` | The repository name only, for example `inventory-cicd` |
| Repository secret | `DOCKERHUB_TOKEN` | The Docker Hub access token from step 2 |

GitHub's workflow token handles checkout. You configure Kubernetes access on the control-plane runner in Section 3, so this version uses no Kubernetes credential in GitHub. [Docker Hub access tokens](https://docs.docker.com/security/access-tokens/)

## 3. Create the runner user and verify Docker

Use this single SSH session for all of Section 3. Sign in to the control-plane node as your normal admin user, usually `ubuntu`. The cluster and Docker should already be working.

```bash
ssh -i PATH_TO_KEY.pem ubuntu@CONTROL_PLANE_ADDRESS
```

Confirm your Kubernetes context and check the nodes. Install `curl` and Python if they are missing.

```bash
kubectl config current-context
kubectl get nodes -o wide
sudo apt-get update
sudo apt-get install -y ca-certificates curl python3
```

Create the dedicated Linux user and grant access to Docker. If `id` already finds the user, skip the `useradd` command.

```bash
id gha-inventory
sudo useradd --create-home --user-group --shell /bin/bash gha-inventory
sudo usermod -aG docker gha-inventory
id gha-inventory
sudo -H -u gha-inventory docker info --format '{{.ServerVersion}}'
```

`useradd` creates the runner account and its home directory. `usermod -aG` adds the account to the `docker` group without removing its existing groups. The last command starts a fresh process as `gha-inventory`. It must print the Docker Server version before you continue. On prior installs, restart the runner service in Step 3D so it picks up the refreshed group membership. [Docker group permissions](https://docs.docker.com/engine/install/linux-postinstall/)

### 3A. Register the runner from GitHub

1. In your **private** GitHub repository, open **Settings → Actions → Runners → New self-hosted runner → Linux → x64**.
2. Back in the same SSH window, open a shell as the runner user.

```bash
sudo -iu gha-inventory
mkdir -p "$HOME/actions-runner"
cd "$HOME/actions-runner"
```

3. From GitHub's **Download** section, run the archive download, checksum, and extraction commands shown on your screen. Use the runner version and checksum GitHub displays. You already created the directory, so skip the `mkdir` and `cd` commands on that page.
4. Run GitHub's `./config.sh --url ... --token ...` command and append `--name inventory-control-plane --labels k8s-master`. When asked for a work folder, accept `_work`. The GitHub registration token is temporary. Keep it out of screenshots and shared materials.
5. Run `exit` to return to your normal Ubuntu admin shell. Start the runner as a service in Step 3D.

If the existing runner is already registered to this private repository and runs as `gha-inventory`, skip the download and registration. Confirm its custom label is `k8s-master` in GitHub and continue with Step 3B.

### 3B. Grant the runner namespace access

Paste this command block directly into the same SSH session as your normal Kubernetes admin. `kubectl apply -f -` accepts the manifest through standard input. You can run this from any directory.

```bash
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
    verbs: ["get", "list", "create", "patch"]
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list", "watch"]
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
```

This creates the `inventory-pipeline` namespace and gives the `inventory-deployer` service account access to the Deployment, Service, and the read and port-forward operations required by the workflow. The application Pods run under a separate identity with token automount disabled.

### 3C. Save the namespace kubeconfig locally

Run this block in the same admin shell. It reads your existing API address and CA certificate and writes a separate kubeconfig for `gha-inventory`. The token stays local.

```bash
(
  set -e
  umask 077
  api_server=$(kubectl config view --minify --raw \
    -o jsonpath='{.clusters[0].cluster.server}')
  ca_data=$(kubectl config view --minify --raw --flatten \
    -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
  token_data=$(kubectl -n inventory-pipeline get secret inventory-runner-token \
    -o jsonpath='{.data.token}')
  if [ -z "$api_server" ] || [ -z "$ca_data" ] || [ -z "$token_data" ]; then
    printf 'Check your admin kubeconfig and wait for the token Secret to populate.\n' >&2
    exit 1
  fi
  token=$(printf '%s' "$token_data" | base64 --decode)
  tmp=$(mktemp)
  trap 'rm -f -- "$tmp"' EXIT

  cat > "$tmp" <<EOF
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

  sudo install -d -m 0700 -o gha-inventory -g gha-inventory /home/gha-inventory/.kube
  sudo install -m 0600 -o gha-inventory -g gha-inventory "$tmp" /home/gha-inventory/.kube/config
)

sudo -H -u gha-inventory kubectl auth can-i create deployments -n inventory-pipeline
sudo -H -u gha-inventory kubectl auth can-i list services -n inventory-pipeline
```

Both checks should print `yes`. `install -m 0600` restricts access to the credential file. This training setup uses a manually generated, long-lived service-account token so you can run later deployments from GitHub without periodic SSH renewals. Deleting the `inventory-runner-token` Secret from an authorized admin context revokes that Kubernetes access. [Kubernetes service-account tokens](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/)

### 3D. Start the runner service

Run this as your normal Ubuntu admin.

```bash
sudo bash -c 'cd /home/gha-inventory/actions-runner && ./svc.sh install gha-inventory && ./svc.sh start && ./svc.sh status'
```

If the runner service already exists, use the restart block instead.

```bash
sudo bash -c 'cd /home/gha-inventory/actions-runner && ./svc.sh stop && ./svc.sh start && ./svc.sh status'
```

`svc.sh` is supplied by GitHub with the runner. Installing the service as `gha-inventory` ensures the job uses the Docker group and the namespace kubeconfig you just verified. A service restart also reloads that account's group membership. [GitHub runner service setup](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/configure-the-application)

## 4. Run everything from GitHub

1. In your private repo, open **Settings → Actions → Runners** and check the runner is **Idle** with labels `self-hosted`, `linux`, `x64`, and `k8s-master`.
2. Open **Actions → Build Docker image and deploy to Kubernetes → Run workflow**. Choose branch `main`, select **status**, and start the run. GitHub Actions checks out the repository into its runner workspace for each job. GitHub Actions checks out the repository into its runner workspace for each job.
3. Open the run and expand **Show cluster status**. Before the first deploy it should report an empty application namespace. This confirms GitHub can reach the runner and the runner can reach the Kubernetes API. You can now close SSH.
4. Run the same workflow again from `main`, this time with **deploy**. Open the single job and follow the steps below.

| Workflow step | Expected result |
| --- | --- |
| Run application tests | Python unit tests pass. |
| Build, test and push Docker image | Local Docker build passes, Docker Hub gets a commit-SHA tag, and the log prints the published digest. |
| Apply manifests and wait for rollout | The runner applies the Deployment and Service with that digest and waits for rollout. |
| Smoke test the Kubernetes Service | The log prints `PASS: inventory Service returned the adapter item`. |
| Show cluster status | Reports the Deployment, Pods, and Service. |

`docker build` packages the app. `docker push` publishes the tested image. The workflow uses `kubectl apply -k` to apply the checked-in files with that exact image digest. The smoke test uses a temporary loopback port-forward and closes it afterward. The ClusterIP Service stays inside Kubernetes.

For the next release, edit `release.json` or `app.py` in the private repo, commit to `main`, and manually run **deploy** again. Use **status** to confirm the Pod or review the logs at any time. To return to the most recent Deployment revision after a bad release, use the workflow's **rollback** option. It waits for rollout and runs the same functional smoke test. Use rollback after at least two deployed revisions exist. [Manual GitHub Actions runs](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)

## If a step fails

| Symptom | Where to check |
| --- | --- |
| **Run workflow** is missing | Confirm `deploy.yml` is present on the default branch and Actions is enabled in your private repo. |
| Job stays queued | Check **Settings → Actions → Runners** for the `k8s-master` label and an online runner. If the node is stopped, start it in EC2 and wait for the systemd runner service to reconnect. |
| Docker reports permission denied for the daemon socket | Run the Docker check in Section 3 as `gha-inventory`. If you just added that user to the `docker` group, restart the runner service in Step 3D and rerun **deploy**. |
| Docker reports permission denied for the daemon socket | Run the Docker check in Section 3 as `gha-inventory`. If you just added that user to the `docker` group, restart the runner service in Step 3D and rerun **deploy**. |
| Docker Hub denies the push | Check both repository variables, that the Docker Hub repository exists under that user, and that the secret's token has write access. Update the token from GitHub, then rerun. |
| Kubernetes reports `Forbidden` | Review the first **status** run and repeat the two namespace permission checks from Step 3C. A revoked role or replaced cluster needs admin repair. |
| Pod reports `ImagePullBackOff` | Expand **Show cluster status** and inspect events. Check the image is public in Docker Hub and the worker can reach the registry. |
| Deployment or smoke test fails | Read the first failing step and the cluster snapshot. Fix the source and redeploy, or run **rollback** from GitHub. |

## Files

| Path | Purpose |
| --- | --- |
| `.github/workflows/deploy.yml` | Manual deploy, status and rollback entry point |
| `app.py`, `release.json`, `tests/` | Sample inventory application and tests |
| `Dockerfile`, `.dockerignore` | Docker packaging |
| `k8s/` | Namespace and access reference, Deployment, Service and Kustomize base |
