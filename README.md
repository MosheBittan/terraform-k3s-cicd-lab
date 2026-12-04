# Terraform K3s Lab: Jenkins + ArgoCD on EC2

Provisions a single EC2 instance with Terraform, installs a lightweight
Kubernetes cluster (k3s), and deploys Jenkins and ArgoCD on top of it.

## Architecture
- EC2 (m7i-flex.large, Amazon Linux 2023), 20GB root volume
- Security Group: SSH + NodePort range, restricted to my public IP only
- IAM instance profile: least-privilege `ssm:PutParameter` on a single parameter
- Bootstrapped with `user_data.sh` (k3s + Helm + ArgoCD + Jenkins)
- Jenkins configured as code: `jenkins-values.yaml` (JCasC + Job DSL), injected via Terraform `templatefile()`

## Prerequisites
- Terraform >= 1.5 and AWS CLI configured with valid credentials
- An SSH key pair at `~/.ssh/my-ec2-key`:
```bash
  ssh-keygen -t ed25519 -f ~/.ssh/my-ec2-key -N ""
```

## Usage
```bash
terraform init
terraform apply
ssh -i ~/.ssh/my-ec2-key ec2-user@<public_ip>
cloud-init status --wait
terraform destroy   # when done, to avoid costs
```

## Access

### ArgoCD
- **URL:** `https://<public_ip>:30443` (self-signed certificate)
- **User:** `admin`
- **Password** (run on the instance):
```bash
  kubectl -n argocd get secret argocd-initial-admin-secret \
    -o jsonpath="{.data.password}" | base64 -d; echo
```

### Jenkins
- **URL:** `http://<public_ip>:30081`
- **User:** `admin`
- **Password** (run on the instance):
```bash
  kubectl -n jenkins get secret jenkins \
    -o jsonpath="{.data.jenkins-admin-password}" | base64 -d; echo
```
- **Pipeline job:** `hello-app`, created by JCasC from
  [hello-app](https://github.com/MosheBittan/hello-app)

## Progress
- [x] Step 1: EC2 + k3s
- [x] Step 2: Helm
- [x] Step 3: ArgoCD
- [x] Step 4: Jenkins
- [ ] Step 5: Sync secrets to SSM
- [ ] Step 6: Outputs
- [ ] Step 7: Remote state (S3 backend)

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
- **Cause:** not every Helm chart on the internet is official.
- **Fix:** switched to the official chart `oci://ghcr.io/argoproj/argo-helm/argo-cd`
  with a pinned `--version`.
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