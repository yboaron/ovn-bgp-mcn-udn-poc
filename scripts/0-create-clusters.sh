#!/bin/bash
# Create two Kind clusters for multi-cluster UDN testing
#
# This script creates West and East clusters using OVN-Kubernetes kind.sh
#
# Prerequisites:
# - Docker installed and running
# - OVN-Kubernetes repo cloned (https://github.com/ovn-org/ovn-kubernetes)
# - kind, kubectl installed
# - OVNK_REPO_PATH environment variable set to your ovn-kubernetes repo path
#
# Configuration (via environment variables):
# - OVNK_REPO_PATH: Path to ovn-kubernetes repo (REQUIRED)
# - WEST_CLUSTER_NAME: Name for west cluster (default: kind-west)
# - EAST_CLUSTER_NAME: Name for east cluster (default: kind-east)
# - NUM_WORKERS: Number of worker nodes per cluster (default: 2)

set -e

# Check if OVNK_REPO_PATH is set
if [ -z "$OVNK_REPO_PATH" ]; then
  echo "╔═══════════════════════════════════════════════════════════╗"
  echo "║  ERROR: Configuration Required                          ║"
  echo "╚═══════════════════════════════════════════════════════════╝"
  echo ""
  echo "OVNK_REPO_PATH environment variable is not set."
  echo ""
  echo "You must set the path to your local OVN-Kubernetes repository:"
  echo ""
  echo "  export OVNK_REPO_PATH=/path/to/your/ovn-kubernetes"
  echo ""
  echo "Or use the config.env file:"
  echo ""
  echo "  cp config.env.sample config.env"
  echo "  # Edit config.env and set OVNK_REPO_PATH"
  echo "  source config.env"
  echo ""
  echo "Don't have OVN-Kubernetes? Clone it:"
  echo "  git clone https://github.com/ovn-org/ovn-kubernetes"
  echo ""
  exit 1
fi

# Configuration
WEST_CLUSTER_NAME="${WEST_CLUSTER_NAME:-kind-west}"
EAST_CLUSTER_NAME="${EAST_CLUSTER_NAME:-kind-east}"
NUM_WORKERS="${NUM_WORKERS:-2}"

KIND_SH="$OVNK_REPO_PATH/contrib/kind.sh"

if [ ! -f "$KIND_SH" ]; then
  echo "╔═══════════════════════════════════════════════════════════╗"
  echo "║  ERROR: OVN-Kubernetes Not Found                        ║"
  echo "╚═══════════════════════════════════════════════════════════╝"
  echo ""
  echo "kind.sh not found at: $KIND_SH"
  echo ""
  echo "Please check that:"
  echo "  1. OVNK_REPO_PATH points to a valid ovn-kubernetes repository"
  echo "  2. The repository contains contrib/kind.sh"
  echo ""
  echo "Current OVNK_REPO_PATH: $OVNK_REPO_PATH"
  echo ""
  exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Creating Kind Clusters for Multi-Cluster UDN PoC       ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Configuration:"
echo "  OVN-K Repo: $OVNK_REPO_PATH"
echo "  West Cluster: $WEST_CLUSTER_NAME"
echo "  East Cluster: $EAST_CLUSTER_NAME"
echo "  Workers per cluster: $NUM_WORKERS"
echo ""

#------------------------------------------------------------------------------
# Create West Cluster
#------------------------------------------------------------------------------
echo "[1/2] Creating West cluster ($WEST_CLUSTER_NAME)..."
echo ""

KIND_CLUSTER_NAME="$WEST_CLUSTER_NAME" \
KIND_NUM_WORKER="$NUM_WORKERS" \
  "$KIND_SH" -wk "$NUM_WORKERS" -ic -mne -nse

# Save kubeconfig
kind export kubeconfig --name "$WEST_CLUSTER_NAME" --kubeconfig "kubeconfig-west"
echo "✓ West cluster created, kubeconfig saved to: kubeconfig-west"
echo ""

#------------------------------------------------------------------------------
# Create East Cluster
#------------------------------------------------------------------------------
echo "[2/2] Creating East cluster ($EAST_CLUSTER_NAME)..."
echo ""

KIND_CLUSTER_NAME="$EAST_CLUSTER_NAME" \
KIND_NUM_WORKER="$NUM_WORKERS" \
  "$KIND_SH" -wk "$NUM_WORKERS" -ic -mne -nse

# Save kubeconfig
kind export kubeconfig --name "$EAST_CLUSTER_NAME" --kubeconfig "kubeconfig-east"
echo "✓ East cluster created, kubeconfig saved to: kubeconfig-east"
echo ""

#------------------------------------------------------------------------------
# Extract Gateway IPs
#------------------------------------------------------------------------------
echo "Extracting gateway node IPs..."

WEST_GATEWAY_NODE="${WEST_CLUSTER_NAME}-worker"
EAST_GATEWAY_NODE="${EAST_CLUSTER_NAME}-worker"

# Get gateway IPs from docker network (get only the first IP)
WEST_GATEWAY_IP=$(docker inspect "$WEST_GATEWAY_NODE" -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{"\n"}}{{end}}' | grep -v '^$' | head -1)
EAST_GATEWAY_IP=$(docker inspect "$EAST_GATEWAY_NODE" -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{"\n"}}{{end}}' | grep -v '^$' | head -1)

echo "  West gateway IP: $WEST_GATEWAY_IP ($WEST_GATEWAY_NODE)"
echo "  East gateway IP: $EAST_GATEWAY_IP ($EAST_GATEWAY_NODE)"
echo ""

#------------------------------------------------------------------------------
# Save cluster information
#------------------------------------------------------------------------------
cat > cluster-info.env << ENVEOF
# Cluster Information (auto-generated)
export WEST_CLUSTER_NAME="$WEST_CLUSTER_NAME"
export EAST_CLUSTER_NAME="$EAST_CLUSTER_NAME"
export WEST_GATEWAY_NODE="$WEST_GATEWAY_NODE"
export EAST_GATEWAY_NODE="$EAST_GATEWAY_NODE"
export WEST_GATEWAY_IP="$WEST_GATEWAY_IP"
export EAST_GATEWAY_IP="$EAST_GATEWAY_IP"
export KUBECONFIG_WEST="$(pwd)/kubeconfig-west"
export KUBECONFIG_EAST="$(pwd)/kubeconfig-east"
ENVEOF

echo "✓ Cluster information saved to: cluster-info.env"
echo ""
echo "To use these clusters, source the environment file:"
echo "  source cluster-info.env"
echo ""

#------------------------------------------------------------------------------
# Summary
#------------------------------------------------------------------------------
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
