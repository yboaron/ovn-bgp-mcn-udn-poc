#!/bin/bash
set -e

# Load cluster info
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../cluster-info.env"

MCS_DEPLOY_DIR="/home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs"

echo "=== Testing MCS Service Export/Import ==="

echo ""
echo "Step 1: Deploying nginx service in West cluster..."
export KUBECONFIG="${KUBECONFIG_WEST}"

kubectl apply -f "${MCS_DEPLOY_DIR}/examples/nginx-service-export.yaml"

echo "Waiting for nginx pod to be ready..."
kubectl wait --for=condition=Ready pod/nginx -n demo --timeout=60s

echo ""
echo "Step 2: Verifying service and endpoints in West cluster..."
kubectl get pods,svc,serviceexport -n demo

NGINX_IP=$(kubectl get pod nginx -n demo -o jsonpath='{.status.podIP}')
echo ""
echo "Nginx pod IP: ${NGINX_IP}"

echo ""
echo "Step 3: Checking EndpointSlice labels/annotations..."
kubectl get endpointslices -n demo -o yaml | grep -A 5 "labels:" | head -10
kubectl get endpointslices -n demo -o yaml | grep -A 3 "annotations:" | head -10

echo ""
echo "Step 4: Checking broker ServiceExport..."
kubectl get serviceexports -n ovn-kubernetes-broker -A || echo "No ServiceExports found in broker yet"

echo ""
echo "Step 5: Checking if ServiceImport created in East cluster..."
export KUBECONFIG="${KUBECONFIG_EAST}"
kubectl get serviceimports -n demo || echo "No ServiceImports found yet"

echo ""
echo "Step 6: Checking MCS controller logs for sync activity..."

echo ""
echo "West Cluster MCS logs:"
export KUBECONFIG="${KUBECONFIG_WEST}"
POD_WEST=$(kubectl get pods -n ovn-kubernetes -l name=ovnkube-control-plane -o jsonpath='{.items[0].metadata.name}')
kubectl logs -n ovn-kubernetes "$POD_WEST" -c ovnkube-cluster-manager --tail=100 | grep -i "serviceexport\|syncing\|handler" | tail -20 || echo "No sync activity yet"

echo ""
echo "East Cluster MCS logs:"
export KUBECONFIG="${KUBECONFIG_EAST}"
POD_EAST=$(kubectl get pods -n ovn-kubernetes -l name=ovnkube-control-plane -o jsonpath='{.items[0].metadata.name}')
kubectl logs -n ovn-kubernetes "$POD_EAST" -c ovnkube-cluster-manager --tail=100 | grep -i "serviceimport\|syncing\|handler" | tail -20 || echo "No sync activity yet"

echo ""
echo "=== Test Summary ==="
echo "West Cluster:"
echo "  - Nginx service deployed: ✓"
echo "  - ServiceExport created: ✓"
echo "  - Pod IP: ${NGINX_IP}"
echo ""
echo "To check broker synchronization:"
echo "  KUBECONFIG=${KUBECONFIG_WEST} kubectl get serviceexports,serviceimports -n ovn-kubernetes-broker -A"
echo ""
echo "To check East cluster imports:"
echo "  KUBECONFIG=${KUBECONFIG_EAST} kubectl get serviceimports -n demo"
echo ""
echo "To test cross-cluster connectivity (once ServiceImport is created):"
echo "  ./scripts/10-test-mcs-connectivity.sh"
