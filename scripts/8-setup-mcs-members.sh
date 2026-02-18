#!/bin/bash
set -e

# Load cluster info
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../cluster-info.env"

MCS_DEPLOY_DIR="/home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs"
TEMP_DIR="${SCRIPT_DIR}/../.mcs-temp"

echo "=== Setting up MCS Member Clusters ==="

# Verify broker kubeconfig files exist
if [ ! -f "${TEMP_DIR}/broker-kubeconfig-west.yaml" ]; then
    echo "Error: broker-kubeconfig-west.yaml not found!"
    echo "Please run ./scripts/7-setup-mcs-broker.sh first"
    exit 1
fi

if [ ! -f "${TEMP_DIR}/broker-kubeconfig-east.yaml" ]; then
    echo "Error: broker-kubeconfig-east.yaml not found!"
    echo "Please run ./scripts/7-setup-mcs-broker.sh first"
    exit 1
fi

echo ""
echo "=== Configuring West Cluster ==="
export KUBECONFIG="${KUBECONFIG_WEST}"

echo "Installing MCS API CRDs..."
kubectl apply -f "${MCS_DEPLOY_DIR}/01-mcs-api-crds.yaml"

echo "Creating member cluster RBAC..."
kubectl apply -f "${MCS_DEPLOY_DIR}/20-member-rbac.yaml"

echo "Creating broker kubeconfig secret..."
kubectl delete secret mcs-broker-kubeconfig -n ovn-kubernetes --ignore-not-found
kubectl create secret generic mcs-broker-kubeconfig \
    -n ovn-kubernetes \
    --from-file=broker-kubeconfig.yaml="${TEMP_DIR}/broker-kubeconfig-west.yaml"

echo "Creating MCS environment variables secret..."
kubectl delete configmap mcs-config -n ovn-kubernetes --ignore-not-found || true
kubectl create configmap mcs-config -n ovn-kubernetes \
    --from-literal=MCS_ENABLE=true \
    --from-literal=MCS_CLUSTER_ID=west \
    --from-literal=MCS_BROKER_KUBECONFIG=/etc/mcs/broker-kubeconfig.yaml \
    --from-literal=MCS_BROKER_NAMESPACE=ovn-kubernetes-broker

echo "Restarting ovnkube-control-plane to pick up new configuration..."
kubectl rollout restart deployment ovnkube-control-plane -n ovn-kubernetes
kubectl rollout status deployment ovnkube-control-plane -n ovn-kubernetes --timeout=3m

echo ""
echo "=== Configuring East Cluster ==="
export KUBECONFIG="${KUBECONFIG_EAST}"

echo "Installing MCS API CRDs..."
kubectl apply -f "${MCS_DEPLOY_DIR}/01-mcs-api-crds.yaml"

echo "Creating member cluster RBAC..."
kubectl apply -f "${MCS_DEPLOY_DIR}/20-member-rbac.yaml"

echo "Creating broker kubeconfig secret..."
kubectl delete secret mcs-broker-kubeconfig -n ovn-kubernetes --ignore-not-found
kubectl create secret generic mcs-broker-kubeconfig \
    -n ovn-kubernetes \
    --from-file=broker-kubeconfig.yaml="${TEMP_DIR}/broker-kubeconfig-east.yaml"

echo "Creating MCS environment variables secret..."
kubectl delete configmap mcs-config -n ovn-kubernetes --ignore-not-found || true
kubectl create configmap mcs-config -n ovn-kubernetes \
    --from-literal=MCS_ENABLE=true \
    --from-literal=MCS_CLUSTER_ID=east \
    --from-literal=MCS_BROKER_KUBECONFIG=/etc/mcs/broker-kubeconfig.yaml \
    --from-literal=MCS_BROKER_NAMESPACE=ovn-kubernetes-broker

echo "Restarting ovnkube-control-plane to pick up new configuration..."
kubectl rollout restart deployment ovnkube-control-plane -n ovn-kubernetes
kubectl rollout status deployment ovnkube-control-plane -n ovn-kubernetes --timeout=3m

echo ""
echo "✓ MCS member cluster setup complete!"
echo ""
echo "=== Verifying MCS Controller Status ==="

echo ""
echo "West Cluster:"
export KUBECONFIG="${KUBECONFIG_WEST}"
POD_WEST=$(kubectl get pods -n ovn-kubernetes -l name=ovnkube-control-plane -o jsonpath='{.items[0].metadata.name}')
echo "Pod: $POD_WEST"
kubectl logs -n ovn-kubernetes "$POD_WEST" -c ovnkube-cluster-manager --tail=50 | grep -i "mcs\|broker" | head -10 || echo "Waiting for MCS logs..."

echo ""
echo "East Cluster:"
export KUBECONFIG="${KUBECONFIG_EAST}"
POD_EAST=$(kubectl get pods -n ovn-kubernetes -l name=ovnkube-control-plane -o jsonpath='{.items[0].metadata.name}')
echo "Pod: $POD_EAST"
kubectl logs -n ovn-kubernetes "$POD_EAST" -c ovnkube-cluster-manager --tail=50 | grep -i "mcs\|broker" | head -10 || echo "Waiting for MCS logs..."

echo ""
echo "Next step: Deploy a test service with ./scripts/9-test-mcs-service.sh"
