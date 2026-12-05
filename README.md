# Terraform K3s Lab: Jenkins + ArgoCD on EC2

Provisions a single EC2 instance with Terraform, installs a lightweight
Kubernetes cluster (k3s), and deploys Jenkins and ArgoCD on top of it.
Jenkins builds the [hello-app](https://github.com/MosheBittan/hello-app) image
inside Kubernetes, pushes it to Docker Hub, and commits the new tag to
[hello-app-gitops](https://github.com/MosheBittan/hello-app-gitops). ArgoCD deploys it.

One `terraform apply` brings up everything: infrastructure, CI, CD and the running app.
After that, a `git push` to `hello-app` reaches production with no manual step.

## Repositories
| Repo | Purpose | Changes |
|---|---|---|
| [terraform-k3s-cicd-lab](https://github.com/MosheBittan/terraform-k3s-cicd-lab) | Infrastructure: EC2, k3s, Jenkins, ArgoCD | Rarely |
| [hello-app](https://github.com/MosheBittan/hello-app) | App source, Dockerfile, Jenkinsfile (CI) | Every feature |
| [hello-app-gitops](https://github.com/MosheBittan/hello-app-gitops) | Kubernetes manifests that ArgoCD deploys (CD) | Every release (by Jenkins) |

Keeping them separate avoids CI loops (Jenkins commits image tags to the GitOps repo,
which Jenkins does not watch), allows different permissions per repo,
and makes the GitOps history a log of every deployment.

## Project Structure
```
.
├── provider.tf                         # AWS provider (~> 6.0)
├── compute.tf                          # EC2 instance, key pair, user_data via templatefile()
├── network.tf                          # Security Group (my IP only)
├── IAM.tf                              # Instance role, least-privilege SSM access
├── provisioners.tf                     # SSM parameters for the admin passwords
├── output.tf                           # IP, SSH command, URLs, password commands
├── variable.tf
├── user_data.sh                        # Boot script: k3s, Helm, secrets, ArgoCD, Jenkins, app
├── jenkins-values.yaml                 # Jenkins Helm values: NodePort, plugins, JCasC, Job DSL
└── argocd/
    └── hello-app-application.yaml      # ArgoCD Application pointing to hello-app-gitops
```

## Architecture
- EC2 (m7i-flex.large, Amazon Linux 2023), 20GB root volume
- Security Group: SSH + NodePort range, restricted to my public IP only
- IAM instance profile, least privilege:
  - `ssm:PutParameter` on the Jenkins and ArgoCD admin password parameters only
  - `ssm:GetParameter` on the Docker Hub and GitHub token parameters only
- Bootstrapped with `user_data.sh` (k3s + Helm + secrets + ArgoCD + Jenkins + the app's ArgoCD Application)
- Jenkins configured as code: `jenkins-values.yaml` (plugins, credentials, job and trigger via JCasC + Job DSL),
  injected via Terraform `templatefile()`
- CI: Jenkins polls `hello-app`, builds the image with rootless BuildKit inside an ephemeral agent pod,
  pushes it to Docker Hub, and commits the new tag to `hello-app-gitops`
- CD: an ArgoCD `Application` watches `hello-app-gitops` and keeps the cluster in sync with Git

## Prerequisites
- Terraform >= 1.5 and AWS CLI v2 (sign in with `aws login`)
- `jq` (to read Terraform outputs as JSON)
- An SSH key pair at `~/.ssh/my-ec2-key`:
```bash
  ssh-keygen -t ed25519 -f ~/.ssh/my-ec2-key -N ""
```
- Tokens stored once in SSM. These parameters are **not** managed by Terraform,
  so the tokens never reach the state file and survive `terraform destroy`:
  - **Docker Hub** access token (Read & Write)
  - **GitHub** fine-grained token: only `hello-app-gitops`, `Contents: Read and write`, 90-day expiration

```bash
  read -s -p "Docker Hub token: " DH_TOKEN; echo
  aws ssm put-parameter --name /builder/dockerhub/token \
    --type SecureString --value "$DH_TOKEN" --region us-east-1
  unset DH_TOKEN

  aws ssm put-parameter --name /builder/dockerhub/username \
    --type String --value "<your-dockerhub-username>" --region us-east-1

  read -s -p "GitHub token: " GITHUB_TOKEN; echo
  aws ssm put-parameter --name /builder/github/token \
    --type SecureString --value "$GITHUB_TOKEN" --region us-east-1
  unset GITHUB_TOKEN
```
  To rotate a token, run the same command with `--overwrite`.

## Usage
```bash
aws login
terraform init
terraform apply
terraform output urls            # ArgoCD, Jenkins and hello-app URLs
terraform output get_passwords   # commands to read the admin passwords from SSM
ssh -i ~/.ssh/my-ec2-key ec2-user@<public_ip>
cloud-init status --wait         # wait until the whole stack is up
terraform destroy                # when done, to avoid costs
```

Check that ArgoCD deployed the app (on the instance):
```bash
kubectl get applications -n argocd
kubectl get pods -n hello-app
```

## Terraform Outputs
| Output | Content |
|---|---|
| `ec2_public_ip` | Public IP of the instance (changes on every new instance) |
| `ec2_connection` | Ready-to-paste SSH command |
| `urls` | ArgoCD, Jenkins and hello-app URLs |
| `get_passwords` | AWS CLI commands that read the admin passwords from SSM |

Outputs contain **commands, not passwords**: a password in an output would be printed on every
`apply` and stored in the state file. Run a password command directly:
```bash
eval "$(terraform output -json get_passwords | jq -r .argocd)"
```

## Access
Admin passwords are generated on every boot and copied to SSM by `user_data`.

### ArgoCD
- **URL:** `https://<public_ip>:30443` (self-signed certificate)
- **User:** `admin`
- **Password:** SSM `/builder/argocd/initial-admin-password`
- **Application:** `hello-app`, created on boot from `argocd/hello-app-application.yaml`

### Jenkins
- **URL:** `http://<public_ip>:30081`
- **User:** `admin`
- **Password:** SSM `/builder/jenkins/initial-admin-password`
- **Pipeline job:** `hello-app`, created by JCasC + Job DSL, polling GitHub from the moment it's created
- **Credentials** (from JCasC, backed by Kubernetes Secrets):
  - `dockerhub`: from Secret `dockerhub-creds`
  - `github-gitops`: from Secret `github-creds`
- **Extra plugins:** `job-dsl`, `junit`, `pipeline-graph-view`

### hello-app
- **URL:** `http://<public_ip>:30082`

## CI/CD Flow
1. `git push` to `hello-app`
2. Jenkins polls GitHub every 2 minutes (`pollSCM`)
3. An agent pod (`jnlp` + `buildkit`) builds the image from the Dockerfile
4. The image is pushed to Docker Hub, tagged with the short git commit SHA
5. Jenkins commits the new tag to `hello-app-gitops` (as "Jenkins CI")
6. ArgoCD detects the commit (~3 min) and rolls out new pods in the `hello-app` namespace

End to end: about 5-7 minutes from `git push` to the new version in the browser.

## Secrets Flow
| Secret | Source of truth | Reaches its consumer via |
|---|---|---|
| Docker Hub token | SSM `/builder/dockerhub/token` (created manually) | `user_data` → K8s Secret `dockerhub-creds` → JCasC credential `dockerhub` |
| GitHub token | SSM `/builder/github/token` (created manually) | `user_data` → K8s Secret `github-creds` → JCasC credential `github-gitops` |
| Jenkins admin password | Generated by the Jenkins Helm chart | K8s Secret `jenkins` → copied to SSM by `user_data` |
| ArgoCD admin password | Generated by the ArgoCD Helm chart | K8s Secret `argocd-initial-admin-secret` → copied to SSM by `user_data` |

The two admin password parameters are created by Terraform with a `placeholder` value and
`ignore_changes = [value]`, so the real password is written only by the instance and never enters Terraform state.

## Progress
- [x] Step 1: EC2 + k3s
- [x] Step 2: Helm
- [x] Step 3: ArgoCD
- [x] Step 4: Jenkins (values.yaml + plugins + JCasC + Job DSL)
- [x] Step 4b: CI trigger (pollSCM)
- [x] Step 4c: Build image in a pod (rootless BuildKit) and push to Docker Hub
- [x] Step 5a: Docker Hub token: SSM → K8s Secret → Jenkins credential
- [x] Step 5b: Jenkins and ArgoCD admin passwords synced to SSM
- [x] Step 6a: GitOps repo (Deployment + Service) and ArgoCD Application
- [x] Step 6b: ArgoCD Application created automatically in `user_data`
- [x] Step 6c: Jenkins updates the image tag in `hello-app-gitops` (full CI/CD loop)
- [x] Step 7: Outputs (URLs and password commands)
- [ ] Step 8: Remote state (S3 backend) + `bootstrap/` stack for long-lived secrets
- [ ] Step 9: Stop using the AWS root user (IAM Identity Center + MFA)

## Lessons Learned

### Step 1: EC2 + k3s
- **Problem:** `user_data` script did not run at all.
- **Cause:** an empty line before `#!/bin/bash`. cloud-init detects the script type
  by the first bytes of the file.
- **Fix:** the shebang must be on the very first line.
- **Takeaway:** with `set -e`, any failing command (like an invalid `usermod`)
  silently stops the rest of the script. Always check `/var/log/cloud-init-output.log`.

- **Problem:** `t3.medium` was rejected with `InvalidParameterCombination`.
- **Cause:** the account is on the AWS Free Tier plan, which allows only eligible instance types.
- **Fix:** listed eligible types with `aws ec2 describe-instance-types --filters Name=free-tier-eligible,Values=true`
  and chose `m7i-flex.large` (8GB RAM, x86_64 to match the AMI).
- **Takeaway:** k3s alone uses ~1.6GB RAM; size the instance for the full stack.

### Step 2: Helm
- **Problem:** `helm list` failed with `localhost:8080 connection refused`.
- **Cause:** Helm doesn't know where k3s stores its kubeconfig and falls back to a default.
- **Fix:** `export KUBECONFIG` inside the script, plus `/etc/profile.d/k3s.sh` for login shells.
- **Takeaway:** each part of a pipeline runs in a subshell, so `export`
  inside a pipe is lost. A child process can't change its parent's environment.

### Step 3: ArgoCD
- **Problem:** the first chart I found was published by a personal GitHub account.
- **Fix:** switched to the official chart `oci://ghcr.io/argoproj/argo-helm/argo-cd` with a pinned `--version`.
- **Takeaway:** Helm charts are part of the supply chain; verify the publisher before installing.

- **Problem:** `helm install` could run before the cluster was ready.
- **Fix:** wait for the API (`timeout` + `until` loop), then `kubectl wait --for=condition=Ready node`,
  and only then `helm install ... --wait`.
- **Takeaway:** in automation, order matters and every wait needs a timeout,
  so failures are loud instead of hanging forever.

### Step 4: Jenkins
- **Problem:** `helm install -f jenkins-values.yaml` failed with `no such file or directory`.
- **Cause:** the values file exists on my machine, but `user_data` runs on the EC2 instance.
- **Fix:** Terraform `templatefile()` embeds the file content into `user_data`,
  and a quoted heredoc (`<<'EOF'`) writes it to `/tmp/jenkins-values.yaml` on boot.
- **Takeaway:** always ask *where* a command runs and *which files exist there*.

- **Problem:** `helm upgrade` worked in the lab but would fail on a fresh instance.
- **Fix:** `helm upgrade --install --create-namespace` is idempotent: it installs or upgrades.

- **Problem:** could not find `initialAdminPassword` in the Jenkins pod.
- **Cause:** the Helm chart skips the setup wizard and stores the admin password in a Kubernetes Secret.
- **Takeaway:** Secrets are base64-encoded, not encrypted. Access to them must be restricted (RBAC).

- **Rule:** plugins and credentials are defined in `jenkins-values.yaml`, never through the UI.
  Anything changed in the UI lives only on the PVC and disappears on the next `terraform destroy`.
- **Note:** `additionalPlugins` takes plugin **IDs** (`pipeline-graph-view`), not display names.

### Step 4b: CI trigger
- **Choice:** `pollSCM('H/2 * * * *')` instead of a GitHub webhook.
- **Why:** the Security Group allows only my IP, so GitHub can't reach Jenkins.
  Polling needs only outbound access and opens nothing to the internet.
- **How it works:** every 2 minutes Jenkins runs `git ls-remote` and builds only
  if the head commit changed. `H` spreads jobs across the minute to avoid load spikes.

- **Problem:** on a fresh Jenkins, polling didn't start until someone clicked "Build Now".
- **Cause:** `triggers {}` lives in the Jenkinsfile, and Jenkins reads it only when the job runs.
- **First attempt:** Job DSL `queue('hello-app')` scheduled a build, but 67ms later
  `Queue#init` reloaded the saved queue and discarded it (a startup race).
- **Fix:** define `pollSCM` in Job DSL too (`properties { pipelineTriggers { ... } }`).
  Polling starts when the job is created, and with no previous build it triggers the first build itself.
- **Note:** the cron spec is in two places (Job DSL and Jenkinsfile) and must stay identical.

- **Problem:** with YAML `script: >` (folded), lines at the same indentation are joined into one line,
  which can turn two Groovy statements into one.
- **Fix:** `script: |` (literal) keeps every line break. Use `|` for code in YAML.

### Step 4c: Building images inside Kubernetes
- **Problem:** there is no Docker daemon inside a pod (and k3s uses containerd, not Docker).
- **Options considered:**
  - Mount `docker.sock`: whoever holds it controls the node.
  - Docker-in-Docker: requires a privileged container.
  - Kaniko: the original project was archived in June 2025.
- **Choice:** rootless BuildKit (`moby/buildkit:v0.35.1-rootless`), running as UID 1000, not privileged.
- **Controller vs agent:** `jenkins-0` (StatefulSet) holds config, history and secrets and runs no builds.
  Each build gets a fresh agent pod (`jnlp` + `buildkit`) that shares a workspace and is deleted afterwards.

### Step 5: Secrets
- **Rule:** no secret in Git, in `values.yaml`, in Terraform state, or in Terraform outputs.
- **Why not `aws_ssm_parameter` with a value:** Terraform stores that value in plain text in the state file,
  even for `SecureString`. Tokens are created once with the CLI (`read -s`, so they never hit shell history).
- **Problem:** with `set -x` (Jenkins' default), a value derived from a secret (base64 of `user:token`)
  was printed to the build log. Jenkins masks only the strings it knows.
- **Fix:** `set +x` before handling secrets, and `sh '''...'''` (single quotes) so Groovy never interpolates them.
- **Pattern for generated passwords:** Terraform creates the SSM parameter with a `placeholder`
  and `ignore_changes`; the instance overwrites it with the real value.
- **GitHub token:** fine-grained, one repo, `Contents: Read and write`, 90-day expiration.
  A leaked token that can write to the GitOps repo can make ArgoCD deploy anything, so scope and expiry matter.

### Step 6: GitOps with ArgoCD
- **The `Application` lives outside the GitOps repo:** it tells ArgoCD *where* the repo is,
  so it can't be inside it. It lives in this repo, under `argocd/`.
- **`selfHeal` + `prune`:** manual changes in the cluster are reverted, and resources removed
  from Git are removed from the cluster. Git is the single source of truth.
- **Order matters:** `Application` is a CRD installed by the ArgoCD chart. Applying it before ArgoCD
  fails with `no matches for kind "Application"`, so it runs only after `helm install argocd --wait`.

### Step 6c: Closing the loop
- **How:** a second pipeline stage clones `hello-app-gitops`, updates the image tag with `sed`,
  commits as "Jenkins CI", and pushes.
- **Token handling:** a `credential.helper` function reads the token from environment variables
  at runtime, so it is never written into the URL or `.git/config`.
- **Idempotent:** `git diff --quiet` skips the commit when the tag is already there,
  so rebuilding the same commit creates no empty commits.
- **No CI loop:** the commit goes to `hello-app-gitops`, which Jenkins does not watch.

### Step 7: Outputs
- **Choice:** one `urls` map instead of separate outputs.
- **Rule:** outputs hold the *command* that fetches a password, never the password itself.

### Image tagging
- **Problem:** `BUILD_NUMBER` resets to 1 after `terraform destroy` (Jenkins' PVC is gone),
  so new images would silently overwrite old tags in Docker Hub.
- **Fix:** tag with the short git commit SHA. It never resets, and every image traces back to its exact source.

### AWS credentials
- **Problem:** `ExpiredToken` errors after a while.
- **Cause:** `eval "$(aws configure export-credentials --format env)"` froze short-lived credentials
  into environment variables, which take priority over the profile and never refresh.
- **Fix:** AWS provider v6 reads the `aws login` session directly. Now `aws login` is the only step,
  and the session is stored in `~/.aws/`, so it works from any folder and any terminal.