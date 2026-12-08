# Terraform k3s CI/CD Lab

A portfolio lab that provisions a complete CI/CD + GitOps + Observability platform with a single `terraform apply`.

Terraform creates an EC2 instance, and its `user_data` script bootstraps a single-node **k3s** cluster running **Jenkins**, **ArgoCD**, and a full monitoring stack (**Prometheus, Grafana, Loki, Alloy**). A push to the application repo is built, pushed to Docker Hub, and deployed by ArgoCD through a generic Helm chart — with no manual steps.

---

## Repositories

| Repo | Purpose |
|---|---|
| [terraform-k3s-cicd-lab](https://github.com/MosheBittan/terraform-k3s-cicd-lab) | Infrastructure (this repo): EC2, IAM, SSM, and the cluster bootstrap |
| [hello-app](https://github.com/MosheBittan/hello-app) | Application source: `index.html`, `Dockerfile`, `Jenkinsfile` |
| [hello-app-gitops](https://github.com/MosheBittan/hello-app-gitops) | Desired state: a generic Helm chart + one values file per app, watched by ArgoCD |

**Why three repos?** Jenkins commits the new image tag to the GitOps repo. If the manifests lived in the app repo, every Jenkins commit would trigger another build — an infinite CI loop. Separating them also separates permissions: Jenkins has write access only to the GitOps repo.

---

## Architecture

![Architecture](docs/architecture.svg)

**AWS resources:** EC2 (`m7i-flex.large`, 20 GB), Security Group (SSH + NodePorts from my IP only), Key Pair, IAM Role + Instance Profile, SSM Parameters.

---

## Project Structure

```
terraform-k3s-cicd-lab/
├── provider.tf          # AWS provider ~> 6.0, region us-east-1
├── compute.tf           # EC2 instance, key pair, user_data via templatefile()
├── network.tf           # Security Group (my IP only)
├── IAM.tf               # EC2 role: read tokens, write admin passwords to SSM
├── provisioners.tf      # SSM parameters for the admin passwords
├── output.tf            # IP, SSH command, URLs, password commands
├── variable.tf
├── user_data.sh         # Bootstrap: k3s → Helm → ArgoCD → Jenkins → Monitoring
├── docs/
│   └── architecture.svg                 # Architecture diagram
├── argocd/
│   └── hello-app-application.yaml       # ArgoCD Application: Helm chart + app values
├── jenkins/
│   └── jenkins-values.yaml              # Jenkins Helm values + JCasC
└── monitoring/
    ├── kube-prometheus-stack-values.yaml  # Prometheus + Grafana
    ├── loki-values.yaml                   # Loki (Monolithic mode)
    ├── alloy-values.yaml                  # Alloy log collector
    └── dashboards/
        └── lab-overview.json              # Custom troubleshooting dashboard
```

The root contains only Terraform code and the bootstrap script. Everything installed **inside** the cluster lives in a folder per component.

---

## Installed Components

| Component | Install method | Chart version | Namespace | Access |
|---|---|---|---|---|
| k3s | `get.k3s.io` script | latest stable | — | — |
| ArgoCD | Helm (OCI) `argo/argo-cd` | 10.20.2 | `argocd` | NodePort 30443 (HTTPS) |
| Jenkins | Helm `jenkinsci/jenkins` | 5.14.8 | `jenkins` | NodePort 30081 |
| kube-prometheus-stack | Helm `prometheus-community` | 94.5.0 | `monitoring` | Grafana NodePort 30083 |
| Loki | Helm `grafana-community/loki` | 21.6.6 | `monitoring` | internal: `loki:3100` |
| Alloy | Helm `grafana/alloy` | 1.16.0 | `monitoring` | internal |
| hello-app | ArgoCD (generic Helm chart `web-app`) | — | `hello-app` | NodePort 30082 |

All chart versions are pinned for reproducible builds.

---

## Prerequisites

1. **Terraform** and **AWS CLI v2**, logged in with `aws login` (the AWS provider 6.x reads the session directly).
2. **SSH key** at `~/.ssh/my-ec2-key` / `~/.ssh/my-ec2-key.pub`.
3. **SSM parameters created once, manually** (not managed by Terraform, so tokens never enter the state file):

```bash
# Docker Hub username (not secret)
aws ssm put-parameter --name /builder/dockerhub/username \
  --type String --value "<dockerhub-user>" --region us-east-1

# Docker Hub access token (secret) — read -s hides the input
read -s DH_TOKEN
aws ssm put-parameter --name /builder/dockerhub/token \
  --type SecureString --value "$DH_TOKEN" --region us-east-1
unset DH_TOKEN

# GitHub fine-grained token: hello-app-gitops only, Contents: Read and write
read -s GH_TOKEN
aws ssm put-parameter --name /builder/github/token \
  --type SecureString --value "$GH_TOKEN" --region us-east-1
unset GH_TOKEN
```

---

## Usage

```bash
terraform init
terraform validate
terraform plan
terraform apply
```

Bootstrap takes about **15 minutes** after the instance is created. To follow it:

```bash
ssh -i ~/.ssh/my-ec2-key ec2-user@<ec2_public_ip>
sudo cloud-init status --wait          # should end with: status: done
sudo tail -f /var/log/cloud-init-output.log
```

Destroy at the end of the day:

```bash
terraform destroy
```

---

## Terraform Outputs

```bash
terraform output ec2_connection   # SSH command
terraform output urls             # ArgoCD, Jenkins, hello-app, Grafana
terraform output get_passwords    # AWS CLI command per admin password

# All three passwords in one table (run after cloud-init is done)
eval "$(terraform output -raw show_passwords)"
```

Passwords are read from SSM at run time, never through Terraform: a `data "aws_ssm_parameter"` would store them in the state file.

---

## Access

| Service | URL | User | Password |
|---|---|---|---|
| ArgoCD | `https://<IP>:30443` | `admin` | `/builder/argocd/initial-admin-password` |
| Jenkins | `http://<IP>:30081` | `admin` | `/builder/jenkins/initial-admin-password` |
| Grafana | `http://<IP>:30083` | `admin` | `/builder/grafana/admin-password` |
| hello-app | `http://<IP>:30082` | — | — |

The Security Group allows these ports **only from my public IP**.

---

## CI/CD Flow

1. Push to `hello-app` (`main`).
2. Jenkins detects the change with **pollSCM** (`H/2 * * * *`). A webhook is not possible because GitHub cannot reach the Security Group.
3. Jenkins starts an **ephemeral agent pod** (`jnlp` + `buildkit` containers).
4. **BuildKit rootless** builds the image and pushes `docker.io/moshebittan/$APP_NAME:<short-git-sha>`.
5. Jenkins clones `hello-app-gitops`, updates `image.tag` in `apps/$APP_NAME/values.yaml`, **verifies the change**, commits, and pushes.
6. **ArgoCD** renders the Helm chart (`helm template` with the app's values file) and syncs (automated, `prune`, `selfHeal`, `CreateNamespace`).
7. The new version is live on port 30082.

**Why the git SHA as the tag?** `BUILD_NUMBER` resets to 1 after every `terraform destroy`, which would overwrite old tags. The SHA is unique and links each image to its exact commit.

**Why BuildKit rootless?** k3s uses containerd (no Docker daemon). Kaniko was archived in June 2025, and Docker-in-Docker requires a privileged container.

**Why a generic Helm chart?** Adding an app means one values file, one Application, and one `APP_NAME` — the chart is shared. Security settings live in the template, so no app can weaken them. Details in the [hello-app-gitops README](https://github.com/MosheBittan/hello-app-gitops).

---

## Secrets Flow

```
Laptop (read -s) ──► SSM Parameter Store (SecureString)
                          │
                          │  EC2 IAM role: ssm:GetParameter (tokens only)
                          ▼
                     user_data.sh ──► Kubernetes Secrets (namespace jenkins)
                                          │
                                          │  additionalExistingSecrets
                                          ▼
                                     JCasC credentials: dockerhub, github-gitops
                                          │
                                          ▼
                                     Jenkinsfile: withCredentials + set +x
```

Admin passwords flow the other way: after each Helm install, `user_data.sh` reads the generated password from the Kubernetes Secret and writes it to SSM (`ssm:PutParameter`, limited to those three parameters).

- Terraform creates the password parameters with `value = "placeholder"` and `ignore_changes = [value]`, so the real value never enters the Terraform state.
- Secrets are never written to disk or printed in logs (`set +x`, `unset` after use, `>/dev/null`).

---

## Monitoring

### Metrics vs Logs

| | Metrics | Logs |
|---|---|---|
| What | Numbers over time (CPU, memory, requests/sec) | Text lines an application writes |
| Question it answers | *How much? Is something wrong?* | *What exactly happened?* |
| Collected by | Prometheus (pull / scrape) | Alloy (reads pod logs, pushes to Loki) |
| Stored in | Prometheus (retention: 1 day) | Loki (filesystem, 2 GB PVC) |
| Query language | PromQL | LogQL |

Grafana displays both: Prometheus is the default datasource, and Loki is added via `additionalDataSources`.

### Design decisions

- **Loki in Monolithic mode:** one pod handles reads and writes. Enough for a single node. `SingleBinary` is the deprecated name for the same mode.
- **Loki caches disabled** (`chunksCache`, `resultsCache`): the memcached pods request several GB of memory.
- **Alloy as a Deployment** with one replica, instead of the default DaemonSet. There is only one node.
- **Alloy instead of Promtail:** Promtail reached end of life on 2026-03-02.
- **Loki chart from `grafana-community`:** the chart moved there on 2026-03-16.
- **k3s embedded components disabled** in kube-prometheus-stack (`kubeEtcd`, `kubeScheduler`, `kubeControllerManager`, `kubeProxy`). In k3s they run inside a single binary and are not exposed as separate targets, so they would only appear as permanently "down".
- **Alertmanager disabled** for now, to save memory.
- **Monitoring is installed last** in `user_data.sh`. Because of `set -euo pipefail`, a failure here stops the script only after the CI/CD platform is already running.

### Lab Overview dashboard

A custom dashboard that answers one question first: **is anything broken, and where?** The built-in Kubernetes dashboards are for drilling down afterwards.

| Row | Shows |
|---|---|
| Node health | CPU, memory, disk gauges · running pods · problem pods · restarts (1h) |
| What's broken right now | Pods not Running · waiting containers (CrashLoopBackOff, ImagePullBackOff) · recent restarts · last termination reason · memory used vs limit |
| Resources over time | Memory and CPU per namespace |
| hello-app | Available replicas · deployed image tag (git SHA) · HTTP requests by status code, parsed from nginx logs with LogQL |
| Logs | Error lines per namespace + the lines themselves |

**Provisioned as code:** the JSON is 26 KB, and EC2 `user_data` is limited to 16 KB, so `user_data.sh` downloads it from this repo (`main` branch) and stores it in a ConfigMap labelled `grafana_dashboard=1`. The Grafana sidecar (`sc-dashboard`) loads every ConfigMap with that label. Push dashboard changes before `terraform apply`.

### Verification

```bash
kubectl get pods -n monitoring    # all Running
kubectl top nodes
```

In Grafana:

1. **Connections → Data sources:** Prometheus and Loki → `Save & test`.
2. **Explore → Loki:**
   ```
   {namespace="hello-app"}                       # all hello-app logs
   {namespace="hello-app"} != "kube-probe"       # without the health checks
   ```
3. **Dashboards →** `Kubernetes / Compute Resources / Namespace (Pods)`.
4. **Dashboards →** `Lab Overview` — everything green means the lab is healthy.

### Experiment: HTTP caching in the logs

```bash
curl -sI http://<IP>:30082/                                   # 200 + ETag
curl -sI -H 'If-None-Match: "<etag>"' http://<IP>:30082/      # 304 Not Modified
```

Both requests appear in Loki. A `304` is still a request: the browser asks *"has it changed since this ETag?"*, and the server answers *"no"* without sending the body. Only a fresh cache (`Cache-Control: max-age`) avoids the request entirely.

---

## Resource Tuning

| Pod | Requests (memory) | Limit (memory) | Observed usage |
|---|---|---|---|
| Jenkins controller | 1Gi | 2Gi | ~840 MiB |
| Grafana | 256Mi | 512Mi | OOMKilled at 256Mi on first start |
| Prometheus | 400Mi | 800Mi | — |
| Loki | 256Mi | 512Mi | — |
| Alloy | 128Mi | 256Mi | — |

- **Requests** should be close to the real usage, so the scheduler sees the true free capacity.
- **Limits** are the hard ceiling. Above it, the kernel kills the container (`OOMKilled`).

Node: `m7i-flex.large` (2 vCPU, 8 GB). With everything running: about 35–60% memory and 6 GB of the 20 GB disk.

---

## Troubleshooting

| Symptom | Check |
|---|---|
| Services not reachable after `apply` | `terraform output urls` (a new instance has a new IP); `sudo cloud-init status` |
| `cloud-init status: error` | `sudo tail -100 /var/log/cloud-init-output.log` |
| `cloud-init status: error` with no error message | A silent `curl -s` failed (network hiccup at boot). All downloads now use `curl -sSfL --retry` |
| `kubectl: command not found` right after `apply` | cloud-init has not installed k3s yet — wait for `cloud-init status --wait` |
| Pod in `CrashLoopBackOff` | `kubectl describe pod <pod> \| grep -A6 "Last State"` |
| `OOMKilled`, exit code 137 | Raise `limits.memory`. The app logs look healthy because the kernel kills it from outside |
| Logs of the crashed run | `kubectl logs <pod> -c <container> --previous` |
| `kubectl`: connection to localhost:8080 refused | `export KUBECONFIG=/etc/rancher/k3s/k3s.yaml` |
| Jenkins push to the GitOps repo rejected | Run `git pull --rebase` locally — Jenkins also commits to that repo |
| ArgoCD sync error: values file not found | `valueFiles` is relative to `path`: `../../apps/<app>/values.yaml` |
| `Lab Overview` dashboard missing | Was the JSON pushed to `main`? `kubectl get cm -n monitoring -l grafana_dashboard=1` |
| A dashboard value looks wrong | Check the query before reacting: run it in Explore and compare with `kubectl top pod --containers` |

---

## Progress

- [x] **1.** EC2, Security Group, and key pair with Terraform
- [x] **2.** k3s and Helm installed by `user_data`
- [x] **3.** ArgoCD with the official Helm chart, password saved to SSM
- [x] **4.** Jenkins with Helm values and JCasC
- [x] **5.** Jenkins pipeline: BuildKit rootless → Docker Hub
- [x] **6.** GitOps repo + ArgoCD Application (automated sync)
- [x] **7.** Fully automated loop: credentials, plugins, Job DSL, pollSCM, and the Application created on `apply`
- [x] **8.** Monitoring: Prometheus, Grafana, Loki, Alloy + Lab Overview dashboard as code
- [x] **9.** Generic Helm chart with per-app values + `APP_NAME`-parameterized Jenkinsfile
- [ ] **10.** Ingress with Traefik (host-based routing)
- [ ] **11.** ALB in front of the cluster + HTTPS
- [ ] **12.** Hardening: close the NodePort range, no direct exposure of the EC2
- [ ] **13.** Remote state in S3 + a `bootstrap/` stack (SSM tokens, hosted zone, certificate)
- [ ] **14.** Stop using the AWS root user (IAM Identity Center + MFA)

---

## Lessons Learned

**Terraform**
- `templatefile()` injects files into `user_data`. Shell variables must be written as `$VAR` or `$${VAR}`, because `${...}` is Terraform syntax — even inside comments.
- `user_data_replace_on_change = true`: any change to the script or the files it includes replaces the instance.
- Moving a file and only updating its path in `file()` gives `No changes` — Terraform compares content, not paths.
- Secrets stay out of the state with `placeholder` + `ignore_changes`.
- Reading a secret with a `data` source writes it to the state, even with `sensitive = true`.
- EC2 `user_data` is limited to 16 KB. Large files (a 26 KB dashboard) are fetched at boot instead of embedded. Check the size: `cat user_data.sh <values files> | wc -c`.

**Bash and cloud-init**
- The shebang must be the first line — a blank line before it means cloud-init does not run the script.
- `set -euo pipefail` stops on the first failure, so order matters: core services first, optional ones last.
- A pipeline runs in a subshell; it cannot change the parent's environment (`export` vs `source` vs `/etc/profile.d`).
- A quoted heredoc (`<<'EOF'`) writes the content as-is, without shell expansion.
- `curl -s` hides errors too. Scripts use `-sS`: quiet on success, loud on failure.
- Every download in a boot script needs `--retry`: a one-second network hiccup should not fail a 15-minute install.
- A command that can "succeed without doing anything" needs a check after it (`sed` + `grep -q || exit 1`) — otherwise the result is a green build that deploys nothing.

**Kubernetes**
- `OOMKilled` with exit code 137 = 128 + SIGKILL. The application log ends normally, so always check `describe` → `Last State` first.
- Requests below the real usage give the scheduler a false picture of free memory.
- `kubectl create ... --dry-run=client -o yaml | kubectl apply -f -` makes object creation idempotent.
- A Deployment's `selector` must match the labels of its Pod `template`; the API rejects a mismatch.
- A rollout keeps the previous ReplicaSet (0 pods) for fast rollback (`revisionHistoryLimit`).
- ArgoCD is built as microservices (server, repo-server, application-controller, redis, dex...). Jenkins is a monolith with ephemeral agents.

**Jenkins**
- Declarative `triggers {}` are registered only after the first run. Defining pollSCM in the Job DSL removes the need for a manual first build.
- Jenkins runs `sh` with `set -x` by default, which can leak values derived from secrets. Use `set +x`.
- `queue()` in Job DSL during startup is discarded by `Queue#init` — another reason to use pollSCM.
- Never use Groovy `"..."` interpolation with secrets. `sh '''...'''` lets the shell read them from the environment.
- After a refactor, search for what should have disappeared (`grep -n "hello-app" Jenkinsfile`) — a hard-coded name left behind made the log say one image while pushing another.

**Helm**
- Always verify keys against the pinned chart version: `helm show values <chart> --version <v>`. Charts rename and deprecate keys (Loki: `SingleBinary` → `Monolithic`).
- `helm upgrade --install` is idempotent, unlike `helm install`.
- `helm template` only renders text — nothing is deployed and no cluster is needed. ArgoCD uses it, so `helm ls` shows no release.
- `required` turns a missing value into a clear render error instead of a broken pod.
- In YAML, values are case-sensitive: field names are camelCase (`nodePort`), enum values are PascalCase (`NodePort`, `IfNotPresent`).
- Quote image tags: an unquoted short SHA can be parsed as a number.
- Before a refactor is merged, `diff` the rendered output against the old manifests: the structure changes, the behaviour must not.

**Observability**
- A dashboard is code and can have bugs. "Memory vs limit" first showed Grafana at 98% with zero restarts: the query divided the memory of 3 containers by the limit of only one (the sidecars have no limit). Fixed by computing the ratio per container.
- A single old `Error` in *last termination reason* is history (k3s retries `helm-install-traefik` on boot). Repeated restarts are an active problem.

**Git**
- `git status` compares to the *last known* state of GitHub. Run `git fetch` first — especially in the GitOps repo, where Jenkins also commits.
- End files with a newline. Without it, tools like `cat` and `diff` glue or flag the last line.

**Security**
- Least privilege: the EC2 role can read only the tokens it needs and write only the three password parameters.
- The GitHub token is fine-grained, limited to one repo, with an expiration date.
- Secure by default: the Helm chart fixes the `securityContext` in the template and defaults to `ClusterIP` and resource limits.
- A secret pasted into a chat, ticket, or log is considered leaked and should be rotated.