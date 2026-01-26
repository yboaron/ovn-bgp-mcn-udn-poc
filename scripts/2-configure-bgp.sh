#!/bin/bash
# Configure BGP peering between clusters
#
# This script:
# 1. Patches FRR ConfigMap to enable BGP on port 179
# 2. Creates FRRConfiguration CRDs for BGP peering
# 3. Creates RouteAdvertisement CRDs for UDN route advertisement
#
# Prerequisites:
# - UDNs created (run 1-create-udns.sh first)
# - cluster-info.env sourced

set -e

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ] || [ -z "$WEST_GATEWAY_IP" ] || [ -z "$EAST_GATEWAY_IP" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

# Configuration
WEST_ASN="${WEST_ASN:-65001}"
EAST_ASN="${EAST_ASN:-65002}"
BLUE_WEST_CIDR="${BLUE_WEST_CIDR:-10.50.0.0/16}"
BLUE_EAST_CIDR="${BLUE_EAST_CIDR:-10.51.0.0/16}"
RED_WEST_CIDR="${RED_WEST_CIDR:-10.60.0.0/16}"
RED_EAST_CIDR="${RED_EAST_CIDR:-10.61.0.0/16}"

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Configuring BGP Peering                                 ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "BGP Configuration:"
echo "  West: AS $WEST_ASN, Gateway $WEST_GATEWAY_IP"
echo "  East: AS $EAST_ASN, Gateway $EAST_GATEWAY_IP"
echo ""

#------------------------------------------------------------------------------
# Step 1: Patch FRR startup ConfigMap to enable BGP on port 179
#------------------------------------------------------------------------------
echo "[1/4] Patching FRR startup ConfigMap to enable BGP..."

patch_frr_startup() {
  local kubeconfig=$1
  local cluster=$2

  echo "  Patching $cluster cluster..."

  KUBECONFIG="$kubeconfig" kubectl get configmap -n frr-k8s-system frr-k8s-frr-startup -o yaml | \
    sed 's/bgpd_options="   -A 127.0.0.1 -p 0 --limit-fds 100000"/bgpd_options="   -A 0.0.0.0 -p 179 --limit-fds 100000"/' | \
    KUBECONFIG="$kubeconfig" kubectl apply -f -

  # Restart FRR pods to apply changes
  KUBECONFIG="$kubeconfig" kubectl rollout restart daemonset/frr-k8s-daemon -n frr-k8s-system
  echo "  ✓ $cluster ConfigMap patched and FRR pods restarting"
}

patch_frr_startup "$KUBECONFIG_WEST" "West"
patch_frr_startup "$KUBECONFIG_EAST" "East"

echo "  Waiting for FRR pods to be ready..."
KUBECONFIG="$KUBECONFIG_WEST" kubectl rollout status daemonset/frr-k8s-daemon -n frr-k8s-system --timeout=120s
KUBECONFIG="$KUBECONFIG_EAST" kubectl rollout status daemonset/frr-k8s-daemon -n frr-k8s-system --timeout=120s
echo "✓ FRR startup ConfigMap patched"
echo ""

#------------------------------------------------------------------------------
# Step 1.5: Delete default receive-all FRRConfiguration (conflicts with our ASN)
#------------------------------------------------------------------------------
echo "[1.5/4] Deleting default receive-all FRRConfiguration..."
KUBECONFIG="$KUBECONFIG_WEST" kubectl delete frrconfiguration -n frr-k8s-system receive-all --ignore-not-found=true
KUBECONFIG="$KUBECONFIG_EAST" kubectl delete frrconfiguration -n frr-k8s-system receive-all --ignore-not-found=true
echo "✓ Default FRRConfiguration deleted"
echo ""

#------------------------------------------------------------------------------
# Step 2: Create FRRConfiguration for West cluster
#------------------------------------------------------------------------------
echo "[2/4] Creating FRRConfiguration for West cluster..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl apply -f - << YAML
apiVersion: frrk8s.metallb.io/v1beta1
kind: FRRConfiguration
metadata:
  name: multicluster-bgp
  namespace: frr-k8s-system
  labels:
    name: multicluster-bgp
spec:
  bgp:
    routers:
      - asn: $WEST_ASN
        neighbors:
          - address: $EAST_GATEWAY_IP
            asn: $EAST_ASN
            ebgpMultiHop: true
            toAdvertise:
              allowed:
                mode: all
            toReceive:
              allowed:
                mode: all
        prefixes:
          - $BLUE_WEST_CIDR
          - $RED_WEST_CIDR
  nodeSelector:
    matchLabels:
      ovn-k8s.io/udn-gateway: "true"
YAML

echo "✓ West FRRConfiguration created"
echo ""

#------------------------------------------------------------------------------
# Step 3: Create FRRConfiguration for East cluster
#------------------------------------------------------------------------------
echo "[3/4] Creating FRRConfiguration for East cluster..."

KUBECONFIG="$KUBECONFIG_EAST" kubectl apply -f - << YAML
apiVersion: frrk8s.metallb.io/v1beta1
kind: FRRConfiguration
metadata:
  name: multicluster-bgp
  namespace: frr-k8s-system
  labels:
    name: multicluster-bgp
spec:
  bgp:
    routers:
      - asn: $EAST_ASN
        neighbors:
          - address: $WEST_GATEWAY_IP
            asn: $WEST_ASN
            ebgpMultiHop: true
            toAdvertise:
              allowed:
                mode: all
            toReceive:
              allowed:
                mode: all
        prefixes:
          - $BLUE_EAST_CIDR
          - $RED_EAST_CIDR
  nodeSelector:
    matchLabels:
      ovn-k8s.io/udn-gateway: "true"
YAML

echo "✓ East FRRConfiguration created"
echo ""

#------------------------------------------------------------------------------
# NOTE: RouteAdvertisements are not needed for manual BGP peering
# Prefixes are already specified directly in FRRConfiguration
#------------------------------------------------------------------------------
# Step 4: RouteAdvertisements (currently not used)
echo "[4/4] Skipping RouteAdvertisements (using manual prefixes in FRRConfiguration)..."
echo ""

#------------------------------------------------------------------------------
# Wait for BGP sessions
#------------------------------------------------------------------------------
echo "Waiting for BGP sessions to establish (30s)..."
sleep 30

#------------------------------------------------------------------------------
# Verification
#------------------------------------------------------------------------------
echo "Verifying BGP routes..."
echo ""

echo "West cluster BGP routes:"
WEST_FRR_POD=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n frr-k8s-system -l app=frr-k8s --field-selector spec.nodeName="$WEST_GATEWAY_NODE" -o name | head -1)
if [ -n "$WEST_FRR_POD" ]; then
  KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- ip route show proto bgp || echo "No BGP routes yet"
fi

echo ""
echo "East cluster BGP routes:"
EAST_FRR_POD=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pods -n frr-k8s-system -l app=frr-k8s --field-selector spec.nodeName="$EAST_GATEWAY_NODE" -o name | head -1)
if [ -n "$EAST_FRR_POD" ]; then
  KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- ip route show proto bgp || echo "No BGP routes yet"
fi

echo ""

#------------------------------------------------------------------------------
# Summary
#------------------------------------------------------------------------------
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ BGP Configuration Complete                            ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Next step:"
echo "  ./scripts/3-configure-dataplane.sh"
echo ""
