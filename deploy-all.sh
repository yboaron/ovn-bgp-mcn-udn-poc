#!/bin/bash
# Complete Deployment Script
#
# This script deploys the entire BGP EVPN L3VNI multi-cluster UDN environment
# from scratch, including:
# - Kind clusters (West and East)
# - frr-k8s installation
# - UDN creation
# - BGP peering configuration
# - VXLAN dataplane setup (L2 + L3)
# - EVPN L3VNI configuration with workaround
# - Full datapath verification

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Check if OVNK_REPO_PATH is set
if [ -z "$OVNK_REPO_PATH" ]; then
  echo "╔═══════════════════════════════════════════════════════════╗"
  echo "║  ⚠ CONFIGURATION REQUIRED                                ║"
  echo "╚═══════════════════════════════════════════════════════════╝"
  echo ""
  echo "ERROR: OVNK_REPO_PATH environment variable not set"
  echo ""
  echo "You need to set the path to your local OVN-Kubernetes repository:"
  echo ""
  echo "  export OVNK_REPO_PATH=/path/to/your/ovn-kubernetes"
  echo ""
  echo "Or create a config.env file:"
  echo ""
  echo "  cp config.env.sample config.env"
  echo "  # Edit config.env and set OVNK_REPO_PATH"
  echo "  source config.env"
  echo "  ./deploy-all.sh"
  echo ""
  echo "Clone OVN-Kubernetes from:"
  echo "  https://github.com/ovn-org/ovn-kubernetes"
  echo ""
  exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  COMPLETE DEPLOYMENT FROM SCRATCH                        ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Using OVN-Kubernetes from: $OVNK_REPO_PATH"
echo ""
date
echo ""

#------------------------------------------------------------------------------
# Step 1: Create Clusters
#------------------------------------------------------------------------------
echo "[Step 1/11] Creating clusters..."
./scripts/0-create-clusters.sh
echo "✓ Cluster information saved to: cluster-info.env"
echo ""
echo "To use these clusters, source the environment file:"
echo "  source cluster-info.env"
echo ""

# Source the cluster info for subsequent steps
source cluster-info.env

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ Clusters Created Successfully                         ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Next steps:"
echo "  1. source cluster-info.env"
echo "  2. ./scripts/1-create-udns.sh           (Create UDNs on both clusters)"
echo "  3. ./scripts/2-configure-bgp.sh         (Configure BGP peering)"
echo "  4. ./scripts/3-configure-dataplane.sh   (Configure VXLAN + routing)"
echo ""

#------------------------------------------------------------------------------
# Step 2: Install frr-k8s
#------------------------------------------------------------------------------
echo "[Step 2/11] Installing frr-k8s..."
./scripts/0a-install-frr-k8s.sh
echo ""

#------------------------------------------------------------------------------
# Step 3: Create UDNs
#------------------------------------------------------------------------------
echo "[Step 3/11] Creating User Defined Networks..."
./scripts/1-create-udns.sh
echo ""

#------------------------------------------------------------------------------
# Step 4: Configure BGP
#------------------------------------------------------------------------------
echo "[Step 4/11] Configuring BGP peering..."
./scripts/2-configure-bgp.sh
echo ""

#------------------------------------------------------------------------------
# Step 5: Configure Dataplane
#------------------------------------------------------------------------------
echo "[Step 5/11] Configuring dataplane (VXLAN L2 + L3)..."
./scripts/3-configure-dataplane.sh
echo ""

#------------------------------------------------------------------------------
# Step 6: Disable frr-k8s Reloader
#------------------------------------------------------------------------------
echo "[Step 6/11] Disabling frr-k8s reloader (required for L3VNI)..."
./scripts/2a-disable-frr-reloader.sh
echo ""

#------------------------------------------------------------------------------
# Step 7: Configure EVPN L3VNI
#------------------------------------------------------------------------------
echo "[Step 7/11] Configuring EVPN L3VNI..."
./scripts/2b-configure-evpn-l3vni.sh
echo ""

#------------------------------------------------------------------------------
# Step 8: Configure Non-Gateway Routes
#------------------------------------------------------------------------------
echo "[Step 8/11] Configuring non-gateway node routes..."
./scripts/3a-configure-non-gateway-routes.sh
echo ""

#------------------------------------------------------------------------------
# Step 9: Verify EVPN Control Plane
#------------------------------------------------------------------------------
echo "[Step 9/11] Verifying EVPN control plane..."
./scripts/test-full-datapath.sh
echo ""

#------------------------------------------------------------------------------
# Step 10: Test Gateway-to-Gateway Connectivity
#------------------------------------------------------------------------------
echo "[Step 10/11] Testing gateway-to-gateway pod connectivity..."
./scripts/5-test-pod-connectivity.sh
echo ""

#------------------------------------------------------------------------------
# Step 11: Test Non-Gateway Connectivity
#------------------------------------------------------------------------------
echo "[Step 11/11] Testing non-gateway pod connectivity..."
./scripts/6-test-non-gateway-connectivity.sh
echo ""

#------------------------------------------------------------------------------
# Deployment Complete
#------------------------------------------------------------------------------
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ DEPLOYMENT COMPLETE                                   ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Summary:"
echo "  ✓ Kind clusters deployed (West + East)"
echo "  ✓ frr-k8s installed on both clusters"
echo "  ✓ UDNs created (blue, red)"
echo "  ✓ BGP peering established"
echo "  ✓ VXLAN dataplane configured (L2 + L3VNI)"
echo "  ✓ EVPN L3VNI operational with Type-5 routes"
echo "  ✓ Non-gateway routing configured"
echo "  ✓ Gateway-to-gateway connectivity verified"
echo "  ✓ Non-gateway-to-non-gateway connectivity verified"
echo ""
echo "Cluster Information:"
echo "  West Cluster: $WEST_CLUSTER_NAME"
echo "  East Cluster: $EAST_CLUSTER_NAME"
echo "  West Gateway: $WEST_GATEWAY_NODE ($WEST_GATEWAY_IP)"
echo "  East Gateway: $EAST_GATEWAY_NODE ($EAST_GATEWAY_IP)"
echo ""
echo "Test Pods Created:"
echo "  Gateway test pods: test-blue-west, test-blue-east (on gateway nodes)"
echo "  Non-gateway test pods: test-blue-any-west, test-blue-any-east (any nodes)"
echo ""
echo "Quick Commands:"
echo "  # Check EVPN Type-5 routes:"
echo "  KUBECONFIG=$KUBECONFIG_WEST kubectl exec -n frr-k8s-system \\"
echo "    \$(kubectl get pods -n frr-k8s-system -l app=frr-k8s --field-selector spec.nodeName=$WEST_GATEWAY_NODE -o name) \\"
echo "    -c frr -- vtysh -c 'show bgp l2vpn evpn route type prefix'"
echo ""
echo "  # Check VRF routes:"
echo "  KUBECONFIG=$KUBECONFIG_WEST kubectl exec -n frr-k8s-system \\"
echo "    \$(kubectl get pods -n frr-k8s-system -l app=frr-k8s --field-selector spec.nodeName=$WEST_GATEWAY_NODE -o name) \\"
echo "    -c frr -- vtysh -c 'show bgp vrf blue ipv4 unicast'"
echo ""
echo "  # Test connectivity manually:"
echo "  KUBECONFIG=$KUBECONFIG_WEST kubectl exec -n blue test-blue-any-west -- ping <east-pod-ip>"
echo ""
echo "Cleanup:"
echo "  ./cleanup-all.sh"
echo ""
