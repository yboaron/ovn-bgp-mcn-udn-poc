#!/bin/bash
# Test inter-cluster connectivity
#
# This script:
# 1. Creates test pods on both clusters
# 2. Tests bidirectional connectivity
#
# Prerequisites:
# - Data plane configured (run 3-configure-dataplane.sh first)
# - cluster-info.env sourced

set -e

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Testing Inter-Cluster Connectivity                     ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""

#------------------------------------------------------------------------------
# Create test pods
#------------------------------------------------------------------------------
echo "[1/3] Creating test pods..."

# West blue pod (on gateway node)
KUBECONFIG="$KUBECONFIG_WEST" kubectl apply -f - << YAML
apiVersion: v1
kind: Pod
metadata:
  name: test-blue
  namespace: blue
spec:
  nodeName: $WEST_GATEWAY_NODE
  containers:
  - name: netshoot
    image: nicolaka/netshoot:latest
    command: ["sleep", "infinity"]
YAML

# East blue pod (on gateway node)
KUBECONFIG="$KUBECONFIG_EAST" kubectl apply -f - << YAML
apiVersion: v1
kind: Pod
metadata:
  name: test-blue
  namespace: blue
spec:
  nodeName: $EAST_GATEWAY_NODE
  containers:
  - name: netshoot
    image: nicolaka/netshoot:latest
    command: ["sleep", "infinity"]
YAML

echo "  Waiting for pods to be ready..."
KUBECONFIG="$KUBECONFIG_WEST" kubectl wait --for=condition=Ready pod/test-blue -n blue --timeout=120s
KUBECONFIG="$KUBECONFIG_EAST" kubectl wait --for=condition=Ready pod/test-blue -n blue --timeout=120s

echo "✓ Test pods created and ready"
echo ""

#------------------------------------------------------------------------------
# Get pod IPs
#------------------------------------------------------------------------------
echo "[2/3] Getting pod IPs..."

WEST_POD_IP=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pod -n blue test-blue -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/pod-networks}' | jq -r '.["blue/blue"].ip_address' 2>/dev/null | cut -d'/' -f1 || echo "")

EAST_POD_IP=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pod -n blue test-blue -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/pod-networks}' | jq -r '.["blue/blue"].ip_address' 2>/dev/null | cut -d'/' -f1 || echo "")

if [ -z "$WEST_POD_IP" ] || [ -z "$EAST_POD_IP" ]; then
  echo "  ERROR: Could not get pod IPs"
  echo "  West IP: $WEST_POD_IP"
  echo "  East IP: $EAST_POD_IP"
  exit 1
fi

echo "  West pod (blue): $WEST_POD_IP"
echo "  East pod (blue): $EAST_POD_IP"
echo ""

#------------------------------------------------------------------------------
# Test connectivity
#------------------------------------------------------------------------------
echo "[3/3] Testing connectivity..."
echo ""

echo "West -> East ($WEST_POD_IP -> $EAST_POD_IP):"
KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n blue test-blue -- ping -c 5 -W 2 "$EAST_POD_IP" || {
  echo "  ✗ Connectivity test FAILED"
  exit 1
}

echo ""
echo "East -> West ($EAST_POD_IP -> $WEST_POD_IP):"
KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n blue test-blue -- ping -c 5 -W 2 "$WEST_POD_IP" || {
  echo "  ✗ Connectivity test FAILED"
  exit 1
}

echo ""

#------------------------------------------------------------------------------
# Summary
#------------------------------------------------------------------------------
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ Connectivity Test PASSED                             ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Bidirectional pod-to-pod connectivity is working!"
echo ""
