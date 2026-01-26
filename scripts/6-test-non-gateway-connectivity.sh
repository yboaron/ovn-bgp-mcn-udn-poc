#!/bin/bash
# Test Non-Gateway Pod-to-Pod Connectivity
#
# This script tests pod-to-pod connectivity when pods are scheduled on
# non-gateway nodes. Requires non-gateway routes to be configured first.
#
# Prerequisites:
# - cluster-info.env sourced
# - Non-gateway routes configured (scripts/3a-configure-non-gateway-routes.sh)

set -e

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Test Non-Gateway Pod-to-Pod Connectivity               ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "This test verifies that pods can communicate across clusters"
echo "even when NOT running on gateway nodes."
echo ""

#------------------------------------------------------------------------------
# Step 1: Deploy Test Pods (without nodeSelector)
#------------------------------------------------------------------------------
echo "[1/5] Deploying test pods on ANY nodes (not restricted to gateway)..."

# Clean up existing pods if any
KUBECONFIG="$KUBECONFIG_WEST" kubectl delete pod -n blue test-blue --ignore-not-found=true
KUBECONFIG="$KUBECONFIG_EAST" kubectl delete pod -n blue test-blue --ignore-not-found=true

echo "Waiting for deletion..."
sleep 5

# Deploy new pods (no nodeSelector - can run anywhere)
KUBECONFIG="$KUBECONFIG_WEST" kubectl apply -f examples/test-pod-blue-any-west.yaml
KUBECONFIG="$KUBECONFIG_EAST" kubectl apply -f examples/test-pod-blue-any-east.yaml

echo "✓ Test pods deployed (can be scheduled on any node)"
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
# Step 3: Get Pod IPs and Node Placement
#------------------------------------------------------------------------------
echo "[3/5] Getting pod placement and IP addresses..."

# Get UDN network IPs from OVN annotations
WEST_POD_IP=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pod -n blue test-blue \
  -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/pod-networks}' | \
  grep -o '"blue/blue":{"ip_addresses":\["[^"]*"' | cut -d'"' -f6 | cut -d'/' -f1)
EAST_POD_IP=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pod -n blue test-blue \
  -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/pod-networks}' | \
  grep -o '"blue/blue":{"ip_addresses":\["[^"]*"' | cut -d'"' -f6 | cut -d'/' -f1)

WEST_NODE=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pod -n blue test-blue -o jsonpath='{.spec.nodeName}')
EAST_NODE=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pod -n blue test-blue -o jsonpath='{.spec.nodeName}')

echo "  West pod:"
echo "    IP: $WEST_POD_IP"
echo "    Node: $WEST_NODE"
if [ "$WEST_NODE" = "$WEST_GATEWAY_NODE" ]; then
  echo "    Type: GATEWAY NODE"
else
  echo "    Type: NON-GATEWAY NODE ✓"
fi

echo ""
echo "  East pod:"
echo "    IP: $EAST_POD_IP"
echo "    Node: $EAST_NODE"
if [ "$EAST_NODE" = "$EAST_GATEWAY_NODE" ]; then
  echo "    Type: GATEWAY NODE"
else
  echo "    Type: NON-GATEWAY NODE ✓"
fi

echo ""

if [ -z "$WEST_POD_IP" ] || [ -z "$EAST_POD_IP" ]; then
  echo "ERROR: Could not get pod IPs"
  exit 1
fi

#------------------------------------------------------------------------------
# Step 4: Verify Non-Gateway Routing (if applicable)
#------------------------------------------------------------------------------
echo "[4/5] Verifying routing configuration..."
echo ""

HAS_NON_GATEWAY=false

if [ "$WEST_NODE" != "$WEST_GATEWAY_NODE" ]; then
  echo "  Checking routes on West non-gateway node ($WEST_NODE)..."
  WEST_OVN_POD=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$WEST_NODE" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}')

  echo "    OVN pod: $WEST_OVN_POD"
  KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n ovn-kubernetes "$WEST_OVN_POD" \
    -c ovnkube-controller -- ip route | grep "10.51" || echo "    ⚠ No route for East subnets found"
  HAS_NON_GATEWAY=true
fi

if [ "$EAST_NODE" != "$EAST_GATEWAY_NODE" ]; then
  echo "  Checking routes on East non-gateway node ($EAST_NODE)..."
  EAST_OVN_POD=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$EAST_NODE" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}')

  echo "    OVN pod: $EAST_OVN_POD"
  KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n ovn-kubernetes "$EAST_OVN_POD" \
    -c ovnkube-controller -- ip route | grep "10.50" || echo "    ⚠ No route for West subnets found"
  HAS_NON_GATEWAY=true
fi

if [ "$HAS_NON_GATEWAY" = "false" ]; then
  echo "  ⚠ Both pods are on gateway nodes - this test is most meaningful"
  echo "    when at least one pod is on a non-gateway node."
fi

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
  echo "  Pod routing:"
  KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n blue test-blue -- ip route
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
echo "║  ✓ Non-Gateway Pod Connectivity Working!                ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Summary:"
echo "  ✓ West pod: $WEST_POD_IP on $WEST_NODE"
echo "  ✓ East pod: $EAST_POD_IP on $EAST_NODE"
echo "  ✓ Bidirectional connectivity verified"
echo ""

if [ "$HAS_NON_GATEWAY" = "true" ]; then
  echo "🎉 NON-GATEWAY ROUTING CONFIRMED!"
  echo "   At least one pod is on a non-gateway node and can communicate"
  echo "   across clusters via the gateway node routing."
  echo ""
fi

echo "Data path (when pod is on non-gateway node):"
echo "  Pod (non-gateway) → Node route to gateway → Gateway VRF → VXLAN → Remote"
echo ""
