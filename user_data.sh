#!/bin/bash
set -euo pipefail
dnf update -y
curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC="--write-kubeconfig-mode 644" sh -
curl -sfL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4 | bash
echo "export KUBECONFIG=/etc/rancher/k3s/k3s.yaml" > /etc/profile.d/k3s.sh
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
timeout 300 bash -c 'until kubectl get nodes >/dev/null 2>&1; do sleep 5; done'
kubectl wait --for=condition=Ready node --all --timeout=300s

helm install argocd oci://ghcr.io/argoproj/argo-helm/argo-cd \
  --version 10.20.2 \
  --namespace argocd --create-namespace \
  --set server.service.type=NodePort \
  --set server.service.nodePortHttp=30080 \
  --set server.service.nodePortHttps=30443 \
  --wait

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