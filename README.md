# Inventory CI/CD on an existing kubeadm cluster

Use your existing three-node Ubuntu kubeadm cluster and Docker installation on the control-plane node. The **one-time installer** registers the GitHub runner as a systemd service and prepares its Kubernetes credentials. After setup, deploys and routine checks run from **GitHub Actions**.

| Where | What runs |
| --- | --- |
| Participant's browser or laptop | Fork or copy files, configure GitHub and Docker Hub, and start workflows |
| Control-plane node | The self-hosted runner tests the app, builds and pushes the Docker image, and applies the Kubernetes manifests |
| Kubernetes cluster | Worker nodes pull the published image. A ClusterIP Service routes traffic to the Ready Pod |

Use a dedicated training cluster and a private repository with trusted writers for this runner. A Docker-enabled runner account has root-equivalent access to the control-plane host. Keep the sample Docker Hub image public and synthetic, so the workers can pull it without registry credentials. [GitHub runner guidance](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/add-runners) · [Docker daemon permissions](https://docs.docker.com/engine/install/linux-postinstall/)

## 1. Get the files and create your private deployment copy

**Trainer.** Publish this updated starter to the course repository before distributing the fork link. The updated version has `scripts/setup-runner.sh` and the manual workflow with **deploy** and **status** options. If desired, enable **Settings → General → Template repository** so participants can create private copies directly.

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

`clone` copies your fork. `remote set-url` points the local clone at the new private repo. `push -u` publishes `main` and records its upstream. If GitHub prompts for HTTPS credentials, use your approved Git authentication, with permissions to write contents and workflows. Confirm the destination shows **Private** and contains `.github/workflows/deploy.yml`, `scripts/setup-runner.sh`, and `k8s/`. If you downloaded the course ZIP, its root is already the repo layout. Upload all files, including `.github/`, to the private repo. [Create a repository from a template](https://docs.github.com/en/repositories/creating-and-managing-repositories/creating-a-repository-from-a-template)

## 2. Set up Docker Hub and GitHub Actions

1. Sign in to Docker Hub and create a **public** repository under your Docker Hub account, for example `inventory-cicd`.
2. In Docker Hub account settings, generate a personal access token with **Read & Write** access so the pipeline can push an image.
3. In your **private** GitHub repository, open **Settings → Secrets and variables → Actions**. Create these entries exactly as named.

| Type | Name | Value |
| --- | --- | --- |
| Repository variable | `DOCKERHUB_USERNAME` | Your lowercase Docker Hub username |
| Repository variable | `DOCKERHUB_REPOSITORY` | The repository name only, for example `inventory-cicd` |
| Repository secret | `DOCKERHUB_TOKEN` | The Docker Hub access token from step 2 |

GitHub's workflow token handles checkout. The one-time installer stores Kubernetes access on the control-plane runner, so this version uses no Kubernetes credential in GitHub. [Docker Hub access tokens](https://docs.docker.com/security/access-tokens/)

## 3. Use your one SSH session to install the runner

Complete Module 7 first. The three nodes should be Ready, Docker should already work on the Ubuntu x86-64 control-plane node, and your normal Ubuntu SSH user should have `sudo` plus the admin `kubectl` context. Run the installer on that node.

1. In the **private** GitHub repo open **Settings → Actions → Runners → New self-hosted runner → Linux → x64**. Leave the page open. The registration command contains `--token` followed by a temporary runner registration token.
2. Open `scripts/setup-runner.sh` from the ZIP or the private repository and copy the **raw file contents**, including the first line and all indentation.
3. Open your single SSH session to the control-plane node using the same method as the Kubernetes lab.

```bash
ssh -i PATH_TO_KEY.pem ubuntu@CONTROL_PLANE_ADDRESS
```

4. In that terminal, type this line and press Enter.

```bash
cat > "$HOME/setup-runner.sh" <<'INVENTORY_RUNNER_INSTALL'
```

5. Paste the full raw script. On a new line, type `INVENTORY_RUNNER_INSTALL` by itself and press Enter. The quoted delimiter keeps the shell from expanding the pasted script.
6. Run the following, with your private repository URL. Paste the token from step 1 at the hidden prompt. Keep the same session open until installation and the first **status** run succeed. If the registration token expired, refresh the GitHub runner setup page to get a new one.

```bash
bash "$HOME/setup-runner.sh" https://github.com/YOUR_GITHUB_USERNAME/inventory-cicd
```

The script checks the current cluster, provisions the dedicated `gha-inventory` OS account, installs the verified Linux x64 runner package, and registers it with label `k8s-lab`. It then creates the `inventory-pipeline` namespace and a scoped service account, writes the local kubeconfig, and starts the runner as a systemd service. Rerun the same script in this first session if setup is interrupted. Its installer embeds the RBAC manifest so you only have to copy one file.

The runner kubeconfig lives at `/home/gha-inventory/.kube/config` with mode `0600`. It uses a manually created, long-lived service account token for this training setup. This avoids recurring SSH sessions to refresh a short-lived token. Treat that file as a credential. Revoking the `inventory-runner-token` Secret or deleting the lab namespace from any authorized admin context revokes the lab access. [Kubernetes service account token guidance](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/) · [Runner as a service](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/configure-the-application)

## 4. Run everything from GitHub

1. In your private repo, open **Settings → Actions → Runners** and check the runner is **Idle** with labels `self-hosted`, `linux`, `x64`, and `k8s-lab`.
2. Open **Actions → Build Docker image and deploy to Kubernetes → Run workflow**. Choose branch `main`, select **status**, and start the run.
3. Open the run and expand **Show cluster status**. Before the first deploy it should report an empty application namespace. This confirms GitHub can reach the runner and the runner can reach the Kubernetes API. You can now close SSH.
4. Run the same workflow again from `main`, this time with **deploy**. Open the single job and follow the steps below.

| Workflow step | Expected result |
| --- | --- |
| Run application tests | Python unit tests pass. |
| Build, test and push Docker image | Local Docker build passes, Docker Hub gets a commit-SHA tag, and the log prints the published digest. |
| Apply manifests and smoke test | The runner applies the Deployment and Service with that digest, waits for rollout, and prints `PASS: inventory Service returned the adapter item`. |
| Show cluster status | Reports the Deployment, Pods, and Service. |

`docker build` packages the app. `docker push` publishes the tested image. The deployment script uses `kubectl apply -k` to apply the checked-in files with that exact image digest. The smoke test uses a temporary loopback port-forward and closes it afterward. The ClusterIP Service stays inside Kubernetes.

For the next release, edit `release.json` or `app.py` in the private repo, commit to `main`, and manually run **deploy** again. Use **status** to confirm the Pod or review the logs at any time. To return to the most recent Deployment revision after a bad release, use the workflow's **rollback** option. It waits for rollout and runs the same functional smoke test. Use rollback after at least two deployed revisions exist. [Manual GitHub Actions runs](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)

## If a step fails

| Symptom | Where to check |
| --- | --- |
| **Run workflow** is missing | Confirm `deploy.yml` is present on the default branch and Actions is enabled in your private repo. |
| Job stays queued | Check **Settings → Actions → Runners** for the `k8s-lab` label and an online runner. If the node is stopped, start it in EC2 and wait for the systemd runner service to reconnect. |
| Docker Hub denies the push | Check both repository variables, that the Docker Hub repository exists under that user, and that the secret's token has write access. Update the token from GitHub, then rerun. |
| Kubernetes reports `Forbidden` | Review the first **status** run and verify the installer reached its permission checks. A revoked role or replaced cluster needs admin repair. |
| Pod reports `ImagePullBackOff` | Expand **Show cluster status** and inspect events. Check the image is public in Docker Hub and the worker can reach the registry. |
| Deployment or smoke test fails | Read the first failing step and the cluster snapshot. Fix the source and redeploy, or run **rollback** from GitHub. |

## Files

| Path | Purpose |
| --- | --- |
| `.github/workflows/deploy.yml` | Manual deploy, status and rollback entry point |
| `scripts/setup-runner.sh` | One-time installer and Kubernetes access bootstrap |
| `app.py`, `release.json`, `tests/` | Sample inventory application and tests |
| `Dockerfile`, `.dockerignore` | Docker packaging |
| `k8s/` | Namespace and access reference, Deployment, Service and Kustomize base |
| `scripts/build-and-push.sh`, `scripts/deploy.sh`, `scripts/check-service.sh` | Image publication, deployment and smoke testing |
