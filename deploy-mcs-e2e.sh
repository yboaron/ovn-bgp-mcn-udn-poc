#!/bin/bash
# Complete MCS End-to-End Deployment Script
#
# This script deploys the complete MCS PoC environment from scratch:
# 1. Base infrastructure (Kind clusters + BGP/EVPN)
# 2. MCS broker setup
# 3. MCS member cluster setup
# 4. Deploy test service and run E2E tests
#
# Prerequisites:
# - Docker installed and running
# - OVN-Kubernetes repo with MCS changes
# - config.env configured with OVNK_REPO_PATH

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Check if config.env exists and source it
if [ ! -f "config.env" ]; then
    echo "╔═══════════════════════════════════════════════════════════╗"
    echo "║  ⚠ ERROR: config.env not found                          ║"
    echo "╚═══════════════════════════════════════════════════════════╝"
    echo ""
    echo "Please create config.env with:"
    echo "  export OVNK_REPO_PATH=/path/to/your/ovn-kubernetes"
    echo ""
    echo "Example:"
    echo "  cp config.env.sample config.env"
    echo "  # Edit config.env and set OVNK_REPO_PATH"
    echo ""
    exit 1
fi

source config.env

if [ -z "$OVNK_REPO_PATH" ]; then
    echo "Error: OVNK_REPO_PATH not set in config.env"
    exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  MCS Complete End-to-End Deployment                      ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "This will deploy:"
echo "  1. Base infrastructure (Kind clusters + BGP/EVPN)"
echo "  2. MCS broker on West cluster"
echo "  3. MCS member clusters (West + East)"
echo "  4. Test service and E2E verification"
echo "  5. Enhanced connectivity test with datapath visualization"
echo ""
echo "Using OVN-Kubernetes from: $OVNK_REPO_PATH"
echo ""
read -p "Continue? (y/n) " -n 1 -r
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 1
fi

START_TIME=$(date +%s)

#------------------------------------------------------------------------------
# Step 1: Deploy Base Infrastructure (11 sub-steps)
#------------------------------------------------------------------------------
echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  [1/4] Deploying Base Infrastructure                    ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
./deploy-all.sh

# Source cluster info for subsequent steps
source cluster-info.env

#------------------------------------------------------------------------------
# Step 2: Setup MCS Broker
#------------------------------------------------------------------------------
echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  [2/4] Setting Up MCS Broker                            ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
./scripts/7-setup-mcs-broker.sh

#------------------------------------------------------------------------------
# Step 3: Setup MCS Member Clusters
#------------------------------------------------------------------------------
echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  [3/4] Setting Up MCS Member Clusters                   ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
./scripts/8-setup-mcs-members.sh

#------------------------------------------------------------------------------
# Step 4: Run E2E Test
#------------------------------------------------------------------------------
echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  [4/5] Running MCS End-to-End Test                      ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
./scripts/test-mcs-blue-e2e.sh

#------------------------------------------------------------------------------
# Step 5: Enhanced Connectivity Test with Datapath Visualization
#------------------------------------------------------------------------------
echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  [5/5] Running Enhanced Connectivity Test                ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
./scripts/test-mcs-connectivity.sh

#------------------------------------------------------------------------------
# Deployment Complete
#------------------------------------------------------------------------------
END_TIME=$(date +%s)
DURATION=$((END_TIME - START_TIME))
MINUTES=$((DURATION / 60))
SECONDS=$((DURATION % 60))

echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ MCS E2E DEPLOYMENT COMPLETE                          ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Total deployment time: ${MINUTES}m ${SECONDS}s"
echo ""
echo "Summary:"
echo "  ✓ Base infrastructure deployed (Kind clusters + BGP/EVPN)"
echo "  ✓ MCS broker configured on West cluster"
echo "  ✓ MCS member clusters configured"
echo "  ✓ End-to-end connectivity verified"
echo "  ✓ Enhanced connectivity test with datapath visualization completed"
echo ""
echo "Environment Details:"
echo "  West Cluster: $WEST_CLUSTER_NAME"
echo "  East Cluster: $EAST_CLUSTER_NAME"
echo "  West Gateway: $WEST_GATEWAY_NODE ($WEST_GATEWAY_IP)"
echo "  East Gateway: $EAST_GATEWAY_NODE ($EAST_GATEWAY_IP)"
echo ""
echo "Kubeconfigs:"
echo "  export KUBECONFIG=$KUBECONFIG_WEST  # West cluster"
echo "  export KUBECONFIG=$KUBECONFIG_EAST  # East cluster"
echo ""
echo "Quick Test Commands:"
echo ""
echo "  # Check MCS controller logs (West):"
echo "  KUBECONFIG=$KUBECONFIG_WEST kubectl logs -n ovn-kubernetes \\"
echo "    deployment/ovnkube-control-plane -c ovnkube-cluster-manager | grep MCS"
echo ""
echo "  # Check imported service (East):"
echo "  KUBECONFIG=$KUBECONFIG_EAST kubectl get serviceimports,svc,endpointslices -n blue"
echo ""
echo "  # Test cross-cluster connectivity:"
echo "  KUBECONFIG=$KUBECONFIG_EAST kubectl exec -n blue test-client -- wget -O- http://test-service/"
echo ""
echo "  # Check BGP sessions:"
echo "  KUBECONFIG=$KUBECONFIG_WEST kubectl exec -n frr-k8s-system \\"
echo "    \$(kubectl get pods -n frr-k8s-system -l app=frr-k8s --field-selector spec.nodeName=$WEST_GATEWAY_NODE -o name) \\"
echo "    -c frr -- vtysh -c 'show bgp summary'"
echo ""
echo "Cleanup:"
echo "  ./cleanup-all.sh"
echo ""
