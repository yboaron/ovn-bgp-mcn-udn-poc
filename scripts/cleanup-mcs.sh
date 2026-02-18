#!/bin/bash
set -e

# Load cluster info
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../cluster-info.env"

echo "=== Cleaning up MCS Configuration ==="

echo ""
echo "Cleaning up West cluster..."
export KUBECONFIG="${KUBECONFIG_WEST}"

kubectl delete namespace demo --ignore-not-found || true
kubectl delete namespace ovn-kubernetes-broker --ignore-not-found || true
kubectl delete secret mcs-broker-kubeconfig -n ovn-kubernetes --ignore-not-found || true
kubectl delete configmap mcs-config -n ovn-kubernetes --ignore-not-found || true

echo "Deleting MCS CRDs from West..."
kubectl delete -f /home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs/01-mcs-api-crds.yaml --ignore-not-found || true
kubectl delete -f /home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs/00-broker-crds.yaml --ignore-not-found || true

echo ""
echo "Cleaning up East cluster..."
export KUBECONFIG="${KUBECONFIG_EAST}"

kubectl delete namespace demo --ignore-not-found || true
kubectl delete secret mcs-broker-kubeconfig -n ovn-kubernetes --ignore-not-found || true
kubectl delete configmap mcs-config -n ovn-kubernetes --ignore-not-found || true

echo "Deleting MCS CRDs from East..."
kubectl delete -f /home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs/01-mcs-api-crds.yaml --ignore-not-found || true

echo ""
echo "Removing temporary files..."
rm -rf "${SCRIPT_DIR}/../.mcs-temp"

echo ""
echo "✓ MCS cleanup complete!"
