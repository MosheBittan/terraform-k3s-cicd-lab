# Terraform K3s Lab: Jenkins + ArgoCD on EC2

Provisions a single EC2 instance with Terraform, installs a lightweight
Kubernetes cluster (k3s), and deploys Jenkins and ArgoCD on top of it.

## Architecture
- EC2 (m7i-flex.large, Amazon Linux 2023), 20GB root volume
- Security Group: SSH + NodePort range, restricted to my public IP only
- IAM instance profile: least-privilege `ssm:PutParameter` on a single parameter
- Bootstrapped with `user_data.sh` (k3s + Helm)

## Usage
terraform init
terraform apply
ssh -i ~/.ssh/my-ec2-key ec2-user@<public_ip>
cloud-init status --wait
terraform destroy   # when done, to avoid costs

## Progress
- [x] Step 1: EC2 + k3s
- [x] Step 2: Helm
- [ ] Step 3: ArgoCD
- [ ] Step 4: Jenkins
- [ ] Step 5: Sync secrets to SSM
- [ ] Step 6: Outputs

## Lessons Learned

### Step 2: Helm
- **Problem:** `helm list` failed with `localhost:8080 connection refused`.
- **Cause:** Helm doesn't know where k3s stores its kubeconfig and falls back to a default.
- **Fix:** `export KUBECONFIG` inside the script, plus `/etc/profile.d/k3s.sh` for login shells.
- **Takeaway:** each part of a pipeline runs in a subshell, so `export`
  inside a pipe is lost. A child process can't change its parent's environment.