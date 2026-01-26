#!/bin/bash
# Test Pod-to-Pod Connectivity Across Clusters
#
# This script:
# 1. Deploys test pods on gateway nodes (where VXLAN/VRF exists)
# 2. Waits for pods to be ready
# 3. Tests ping connectivity between West and East pods
# 4. Shows routing information

set -e

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Test Pod-to-Pod Connectivity                            ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Gateway Nodes:"
echo "  West: $WEST_GATEWAY_NODE"
echo "  East: $EAST_GATEWAY_NODE"
echo ""

#------------------------------------------------------------------------------
# Step 1: Deploy Test Pods
#------------------------------------------------------------------------------
echo "[1/5] Deploying test pods on gateway nodes..."

# Clean up existing pods if any
KUBECONFIG="$KUBECONFIG_WEST" kubectl delete pod -n blue test-blue --ignore-not-found=true
KUBECONFIG="$KUBECONFIG_EAST" kubectl delete pod -n blue test-blue --ignore-not-found=true

echo "Waiting for deletion..."
sleep 5

# Deploy new pods
KUBECONFIG="$KUBECONFIG_WEST" kubectl apply -f examples/test-pod-blue-west.yaml
KUBECONFIG="$KUBECONFIG_EAST" kubectl apply -f examples/test-pod-blue-east.yaml

echo "✓ Test pods deployed"
echo ""

#------------------------------------------------------------------------------
# Step 2: Wait for Pods to be Ready
#------------------------------------------------------------------------------
echo "[2/5] Waiting for pods to be ready..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl wait --for=condition=ready pod/test-blue -n blue --timeout=120s
KUBECONFIG="$KUBECONFIG_EAST" kubectl wait --for=condition=ready pod/test-blue -n blue --timeout=120s

echo "✓ Pods are ready"
echo ""

#------------------------------------------------------------------------------
# Step 3: Get Pod IPs
#------------------------------------------------------------------------------
echo "[3/5] Getting pod IP addresses..."

# Get UDN network IPs from OVN annotations
WEST_POD_IP=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pod -n blue test-blue \
  -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/pod-networks}' | \
  grep -o '"blue/blue":{"ip_addresses":\["[^"]*"' | cut -d'"' -f6 | cut -d'/' -f1)
EAST_POD_IP=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pod -n blue test-blue \
  -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/pod-networks}' | \
  grep -o '"blue/blue":{"ip_addresses":\["[^"]*"' | cut -d'"' -f6 | cut -d'/' -f1)

echo "  West pod IP: $WEST_POD_IP"
echo "  East pod IP: $EAST_POD_IP"
echo ""

if [ -z "$WEST_POD_IP" ] || [ -z "$EAST_POD_IP" ]; then
  echo "ERROR: Could not get pod IPs"
  echo "  West IP: ${WEST_POD_IP:-not found}"
  echo "  East IP: ${EAST_POD_IP:-not found}"
  exit 1
fi

#------------------------------------------------------------------------------
# Step 4: Verify Pod Placement
#------------------------------------------------------------------------------
echo "[4/5] Verifying pod placement on gateway nodes..."

WEST_NODE=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pod -n blue test-blue -o jsonpath='{.spec.nodeName}')
EAST_NODE=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pod -n blue test-blue -o jsonpath='{.spec.nodeName}')

echo "  West pod on: $WEST_NODE (expected: $WEST_GATEWAY_NODE)"
echo "  East pod on: $EAST_NODE (expected: $EAST_GATEWAY_NODE)"

if [ "$WEST_NODE" != "$WEST_GATEWAY_NODE" ] || [ "$EAST_NODE" != "$EAST_GATEWAY_NODE" ]; then
  echo ""
  echo "⚠ WARNING: Pods not on gateway nodes!"
  echo "  This will fail because VXLAN/VRF only exists on gateway nodes"
  exit 1
fi

echo "✓ Pods correctly placed on gateway nodes"
echo ""

#------------------------------------------------------------------------------
# Step 5: Test Connectivity
#------------------------------------------------------------------------------
echo "[5/5] Testing connectivity..."
echo ""

echo "Testing West → East (${WEST_POD_IP} → ${EAST_POD_IP}):"
if KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n blue test-blue -- ping -c 3 -W 2 "$EAST_POD_IP" > /dev/null 2>&1; then
  echo "  ✓ West → East: SUCCESS"
else
  echo "  ✗ West → East: FAILED"
  echo ""
  echo "Debugging information:"
  echo "  Checking routing on West pod..."
  KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n blue test-blue -- ip route
  echo ""
  echo "  Checking VRF routes on West gateway..."
  WEST_FRR_POD=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n frr-k8s-system -l app=frr-k8s \
    --field-selector spec.nodeName="$WEST_GATEWAY_NODE" -o jsonpath='{.items[0].metadata.name}')
  KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- \
    vtysh -c "show bgp vrf blue ipv4 unicast"
  exit 1
fi

echo ""
echo "Testing East → West (${EAST_POD_IP} → ${WEST_POD_IP}):"
if KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n blue test-blue -- ping -c 3 -W 2 "$WEST_POD_IP" > /dev/null 2>&1; then
  echo "  ✓ East → West: SUCCESS"
else
  echo "  ✗ East → West: FAILED"
  exit 1
fi

echo ""

#------------------------------------------------------------------------------
# Success Summary
#------------------------------------------------------------------------------
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ Pod-to-Pod Connectivity Working!                     ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Summary:"
echo "  ✓ Test pods deployed on gateway nodes"
echo "  ✓ West pod: $WEST_POD_IP on $WEST_GATEWAY_NODE"
echo "  ✓ East pod: $EAST_POD_IP on $EAST_GATEWAY_NODE"
echo "  ✓ Bidirectional connectivity verified"
echo ""
echo "Data path:"
echo "  West pod → VRF blue → VXLAN (VNI 10000) → BGP EVPN → East gateway → East pod"
echo ""
echo "Manual test commands:"
echo "  # Ping from West to East:"
echo "  KUBECONFIG=$KUBECONFIG_WEST kubectl exec -n blue test-blue -- ping $EAST_POD_IP"
echo ""
echo "  # Ping from East to West:"
echo "  KUBECONFIG=$KUBECONFIG_EAST kubectl exec -n blue test-blue -- ping $WEST_POD_IP"
echo ""
