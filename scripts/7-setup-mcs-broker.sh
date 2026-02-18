#!/bin/bash
set -e

# Load cluster info
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../cluster-info.env"

MCS_DEPLOY_DIR="/home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs"

echo "=== Setting up MCS Broker ==="

# Get the West cluster control plane IP (this will be the broker)
WEST_CP_IP=$(docker inspect kind-west-control-plane -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' | head -c 10)
echo "West control plane IP: ${WEST_CP_IP}"

# Use West cluster as broker
export KUBECONFIG="${KUBECONFIG_WEST}"

echo ""
echo "Step 1: Installing Broker CRDs on West cluster (broker cluster)..."
kubectl apply -f "${MCS_DEPLOY_DIR}/00-broker-crds.yaml"

echo ""
echo "Step 2: Creating broker namespace and RBAC..."
kubectl apply -f "${MCS_DEPLOY_DIR}/10-broker-namespace.yaml"
kubectl apply -f "${MCS_DEPLOY_DIR}/11-broker-rbac.yaml"

echo ""
echo "Step 3: Waiting for service account to be ready..."
sleep 3

echo ""
echo "Step 4: Generating broker kubeconfig files..."

# Create temporary directory for generated kubeconfigs
TEMP_DIR="${SCRIPT_DIR}/../.mcs-temp"
mkdir -p "${TEMP_DIR}"

# Set the broker context (West cluster is the broker)
export BROKER_CONTEXT="kind-kind-west"

# Generate broker kubeconfig for West cluster
echo "  Generating broker-kubeconfig-west.yaml..."
"${MCS_DEPLOY_DIR}/create-broker-token.sh" west "${TEMP_DIR}/broker-kubeconfig-west.yaml"

# Update the server address to use the actual cluster IP instead of localhost
sed -i "s|server: https://127.0.0.1:[0-9]*|server: https://${WEST_CP_IP}:6443|g" "${TEMP_DIR}/broker-kubeconfig-west.yaml"

echo "  Generated: ${TEMP_DIR}/broker-kubeconfig-west.yaml"
echo "  Server: https://${WEST_CP_IP}:6443"

# Generate broker kubeconfig for East cluster
echo "  Generating broker-kubeconfig-east.yaml..."
"${MCS_DEPLOY_DIR}/create-broker-token.sh" east "${TEMP_DIR}/broker-kubeconfig-east.yaml"

# Update the server address to use the actual cluster IP instead of localhost
sed -i "s|server: https://127.0.0.1:[0-9]*|server: https://${WEST_CP_IP}:6443|g" "${TEMP_DIR}/broker-kubeconfig-east.yaml"

echo "  Generated: ${TEMP_DIR}/broker-kubeconfig-east.yaml"
echo "  Server: https://${WEST_CP_IP}:6443"

echo ""
echo "✓ MCS Broker setup complete!"
echo ""
echo "Broker kubeconfig files generated in: ${TEMP_DIR}/"
echo "Next step: Run ./scripts/8-setup-mcs-members.sh to configure member clusters"
