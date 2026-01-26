#!/bin/bash
# Disable frr-k8s Reloader for L3VNI Manual Configuration
#
# The frr-k8s reloader continuously reconciles FRR configuration and has
# parser limitations that prevent main BGP L2VPN EVPN configuration from
# being applied via the raw.rawConfig field. This script disables the
# reloader to allow manual FRR configuration.
#
# Prerequisites:
# - cluster-info.env sourced
# - frr-k8s running on both clusters

set -e

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Disabling frr-k8s Reloader for L3VNI Configuration      ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Why disable the reloader?"
echo "  - frr-k8s reloader has parser limitations"
echo "  - Cannot merge raw.rawConfig with controller-generated config"
echo "  - Prevents main BGP L2VPN EVPN from being applied"
echo "  - Required for manual L3VNI configuration"
echo ""
echo "Trade-off:"
echo "  - Allows full FRR EVPN capabilities"
echo "  - Configuration requires manual application"
echo ""

#------------------------------------------------------------------------------
# Create patch for disabling reloader
#------------------------------------------------------------------------------
cat > /tmp/disable-reloader-patch.yaml <<'EOF'
spec:
  template:
    spec:
      containers:
      - name: reloader
        command:
        - /bin/sh
        - -c
        - |
          echo "Reloader disabled for L3VNI manual configuration"
          sleep infinity
EOF

echo "[1/3] Patching West cluster frr-k8s DaemonSet..."
KUBECONFIG="$KUBECONFIG_WEST" kubectl patch daemonset frr-k8s-daemon \
  -n frr-k8s-system \
  --patch-file /tmp/disable-reloader-patch.yaml

echo "  ✓ West cluster DaemonSet patched"
echo ""

echo "[2/3] Patching East cluster frr-k8s DaemonSet..."
KUBECONFIG="$KUBECONFIG_EAST" kubectl patch daemonset frr-k8s-daemon \
  -n frr-k8s-system \
  --patch-file /tmp/disable-reloader-patch.yaml

echo "  ✓ East cluster DaemonSet patched"
echo ""

echo "[3/3] Waiting for pods to restart..."
echo ""

# Wait for West pod restart
echo "Waiting for West FRR pod to restart..."
KUBECONFIG="$KUBECONFIG_WEST" kubectl rollout status daemonset/frr-k8s-daemon \
  -n frr-k8s-system --timeout=60s

# Wait for East pod restart
echo "Waiting for East FRR pod to restart..."
KUBECONFIG="$KUBECONFIG_EAST" kubectl rollout status daemonset/frr-k8s-daemon \
  -n frr-k8s-system --timeout=60s

# Additional wait for pods to be fully ready
sleep 10

#------------------------------------------------------------------------------
# Verify reloader is disabled
#------------------------------------------------------------------------------
echo ""
echo "Verifying reloader is disabled..."
echo ""

WEST_FRR_POD=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n frr-k8s-system -l app=frr-k8s \
  --field-selector spec.nodeName="$WEST_GATEWAY_NODE" -o jsonpath='{.items[0].metadata.name}')

echo "West FRR Pod: $WEST_FRR_POD"
WEST_RELOADER_LOG=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl logs -n frr-k8s-system "$WEST_FRR_POD" \
  -c reloader --tail=5 2>&1 || echo "")

if echo "$WEST_RELOADER_LOG" | grep -q "Reloader disabled for L3VNI"; then
  echo "  ✓ West reloader is disabled"
else
  echo "  ⚠ West reloader status unclear: $WEST_RELOADER_LOG"
fi

EAST_FRR_POD=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pods -n frr-k8s-system -l app=frr-k8s \
  --field-selector spec.nodeName="$EAST_GATEWAY_NODE" -o jsonpath='{.items[0].metadata.name}')

echo "East FRR Pod: $EAST_FRR_POD"
EAST_RELOADER_LOG=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl logs -n frr-k8s-system "$EAST_FRR_POD" \
  -c reloader --tail=5 2>&1 || echo "")

if echo "$EAST_RELOADER_LOG" | grep -q "Reloader disabled for L3VNI"; then
  echo "  ✓ East reloader is disabled"
else
  echo "  ⚠ East reloader status unclear: $EAST_RELOADER_LOG"
fi

echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ Reloader Disabled Successfully                        ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Next step:"
echo "  ./scripts/2b-configure-evpn-l3vni.sh"
echo ""
echo "Note: Configuration will need to be manually applied after pod restarts"
echo ""
