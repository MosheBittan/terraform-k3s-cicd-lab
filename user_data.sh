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

ARGOCD_PW=$(kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d)
aws ssm put-parameter --name /builder/argocd/initial-admin-password \
  --type SecureString --value "$ARGOCD_PW" --overwrite \
  --region us-east-1 >/dev/null
unset ARGOCD_PW

cat > /tmp/hello-app-application.yaml <<'EOF'
${argocd_app}
EOF
kubectl apply -f /tmp/hello-app-application.yaml

kubectl create namespace jenkins --dry-run=client -o yaml | kubectl apply -f -

DH_USER=$(aws ssm get-parameter --name /builder/dockerhub/username \
  --query Parameter.Value --output text --region us-east-1)
DH_TOKEN=$(aws ssm get-parameter --name /builder/dockerhub/token --with-decryption \
  --query Parameter.Value --output text --region us-east-1)

kubectl create secret generic dockerhub-creds -n jenkins \
  --from-literal=username="$DH_USER" \
  --from-literal=password="$DH_TOKEN" \
  --dry-run=client -o yaml | kubectl apply -f -

unset DH_USER DH_TOKEN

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

JENKINS_PW=$(kubectl get secret jenkins -n jenkins \
  -o jsonpath='{.data.jenkins-admin-password}' | base64 -d)
aws ssm put-parameter --name /builder/jenkins/initial-admin-password \
  --type SecureString --value "$JENKINS_PW" --overwrite \
  --region us-east-1 >/dev/null
unset JENKINS_PW