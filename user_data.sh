#!/bin/bash
# Bootstrap: k3s → Helm → Argo CD → Jenkins → Monitoring
# Runs once at first boot via cloud-init. Log: /var/log/cloud-init-output.log
set -euo pipefail

# ---------- Base system ----------
dnf update -y

# ---------- k3s (single-node Kubernetes) ----------
# -sS: quiet, but print errors. --retry: survive network hiccups at boot.
curl -sSfL --retry 5 --retry-delay 5 --retry-all-errors https://get.k3s.io \
  | INSTALL_K3S_EXEC="--write-kubeconfig-mode 644" sh -

# ---------- Helm ----------
curl -sSfL --retry 5 --retry-delay 5 --retry-all-errors \
  https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4 | bash

# ---------- kubeconfig for this script and for future SSH sessions ----------
echo "export KUBECONFIG=/etc/rancher/k3s/k3s.yaml" > /etc/profile.d/k3s.sh
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

# ---------- Wait until the API server answers and the node is Ready ----------
timeout 300 bash -c 'until kubectl get nodes >/dev/null 2>&1; do sleep 5; done'
kubectl wait --for=condition=Ready node --all --timeout=300s

# ---------- Argo CD ----------
helm upgrade --install argocd oci://ghcr.io/argoproj/argo-helm/argo-cd \
  --version 10.20.2 \
  --namespace argocd --create-namespace \
  --set server.service.type=NodePort \
  --set server.service.nodePortHttp=30080 \
  --set server.service.nodePortHttps=30443 \
  --wait

# Argo CD admin password → SSM (never printed, never in Terraform state)
ARGOCD_PW=$(kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d)
aws ssm put-parameter --name /builder/argocd/initial-admin-password \
  --type SecureString --value "$ARGOCD_PW" --overwrite \
  --region us-east-1 >/dev/null
unset ARGOCD_PW

# Argo CD Application: hello-app from the Helm chart in the GitOps repo
cat > /tmp/hello-app-application.yaml <<'EOF'
${argocd_app}
EOF
kubectl apply -f /tmp/hello-app-application.yaml

# ---------- Jenkins credentials: SSM → Kubernetes Secrets ----------
kubectl create namespace jenkins --dry-run=client -o yaml | kubectl apply -f -

# Docker Hub (push images)
DH_USER=$(aws ssm get-parameter --name /builder/dockerhub/username \
  --query Parameter.Value --output text --region us-east-1)
DH_TOKEN=$(aws ssm get-parameter --name /builder/dockerhub/token --with-decryption \
  --query Parameter.Value --output text --region us-east-1)
kubectl create secret generic dockerhub-creds -n jenkins \
  --from-literal=username="$DH_USER" \
  --from-literal=password="$DH_TOKEN" \
  --dry-run=client -o yaml | kubectl apply -f -
unset DH_USER DH_TOKEN

# GitHub (push image tags to the GitOps repo)
GIT_TOKEN=$(aws ssm get-parameter --name /builder/github/token --with-decryption \
  --query Parameter.Value --output text --region us-east-1)
GIT_USER=moshebittan
kubectl create secret generic github-creds -n jenkins \
  --from-literal=username="$GIT_USER" \
  --from-literal=password="$GIT_TOKEN" \
  --dry-run=client -o yaml | kubectl apply -f -
unset GIT_TOKEN GIT_USER

# ---------- Jenkins (JCasC: credentials, plugins, hello-app job) ----------
cat > /tmp/jenkins-values.yaml <<'EOF'
${jenkins_values}
EOF

helm repo add jenkinsci https://charts.jenkins.io
helm repo update
helm upgrade --install jenkins jenkinsci/jenkins \
  --version 5.14.8 \
  --namespace jenkins --create-namespace \
  -f /tmp/jenkins-values.yaml \
  --wait --timeout 10m

# Jenkins admin password → SSM
JENKINS_PW=$(kubectl get secret jenkins -n jenkins \
  -o jsonpath='{.data.jenkins-admin-password}' | base64 -d)
aws ssm put-parameter --name /builder/jenkins/initial-admin-password \
  --type SecureString --value "$JENKINS_PW" --overwrite \
  --region us-east-1 >/dev/null
unset JENKINS_PW

# ---------- Monitoring: Prometheus + Grafana, Loki, Alloy ----------
# Installed last: with set -e, a failure here stops the script only after CI/CD is up.
cat > /tmp/kps-values.yaml <<'EOF'
${kps_values}
EOF
cat > /tmp/loki-values.yaml <<'EOF'
${loki_values}
EOF
cat > /tmp/alloy-values.yaml <<'EOF'
${alloy_values}
EOF

helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update

# Metrics: Prometheus + Grafana
helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  --version 94.5.0 \
  --namespace monitoring --create-namespace \
  -f /tmp/kps-values.yaml \
  --wait --timeout 10m

# Logs storage
helm upgrade --install loki grafana-community/loki \
  --version 21.6.6 \
  --namespace monitoring \
  -f /tmp/loki-values.yaml \
  --wait --timeout 10m

# Logs collector (pods → Loki)
helm upgrade --install alloy grafana/alloy \
  --version 1.16.0 \
  --namespace monitoring \
  -f /tmp/alloy-values.yaml \
  --wait

# Grafana admin password → SSM
GRAFANA_PW=$(kubectl -n monitoring get secret kube-prometheus-stack-grafana \
  -o jsonpath='{.data.admin-password}' | base64 -d)
aws ssm put-parameter --name /builder/grafana/admin-password \
  --type SecureString --value "$GRAFANA_PW" --overwrite \
  --region us-east-1 >/dev/null
unset GRAFANA_PW

# ---------- Lab Overview dashboard ----------
# Too big for user_data (16 KB limit), so fetched from GitHub (main branch).
# The Grafana sidecar loads every ConfigMap labelled grafana_dashboard=1.
curl -sSfL --retry 5 --retry-delay 5 --retry-all-errors \
  https://raw.githubusercontent.com/MosheBittan/terraform-k3s-cicd-lab/main/monitoring/dashboards/lab-overview.json \
  -o /tmp/lab-overview.json
kubectl create configmap lab-overview-dashboard -n monitoring \
  --from-file=lab-overview.json=/tmp/lab-overview.json \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl label configmap lab-overview-dashboard -n monitoring grafana_dashboard=1 --overwrite