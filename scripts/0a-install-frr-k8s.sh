#!/bin/bash
# Install FRR-k8s on both clusters
#
# This script installs FRR-k8s (FRRouting for Kubernetes) which provides
# BGP routing capabilities needed for route exchange between clusters.
#
# Prerequisites:
# - Clusters created (run 0-create-clusters.sh first)
# - cluster-info.env sourced

set -e

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Installing FRR-k8s on Both Clusters                    ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""

# Configuration
FRR_K8S_VERSION="${FRR_K8S_VERSION:-v0.0.21}"
FRR_TMP_DIR=$(mktemp -d)
trap 'rm -rf $FRR_TMP_DIR' EXIT

echo "Cloning FRR-k8s repository..."
pushd "$FRR_TMP_DIR" > /dev/null

git clone --depth 1 --branch $FRR_K8S_VERSION https://github.com/metallb/frr-k8s
echo "✓ FRR-k8s repository cloned"

echo ""
echo "Downloading and applying OVN-K patches..."
curl -Ls https://github.com/jcaamano/frr-k8s/archive/refs/heads/ovnk-bgp-v0.0.21.tar.gz | tar xzvf - frr-k8s-ovnk-bgp-v0.0.21/patches --strip-components 1

pushd frr-k8s > /dev/null
git apply ../patches/*
popd > /dev/null
echo "✓ Patches applied"

popd > /dev/null

#------------------------------------------------------------------------------
# Install on West Cluster
#------------------------------------------------------------------------------
echo ""
echo "[1/2] Installing FRR-k8s on West cluster..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl apply -f "${FRR_TMP_DIR}/frr-k8s/config/all-in-one/frr-k8s.yaml"

echo "  Waiting for frr-k8s-statuscleaner deployment..."
KUBECONFIG="$KUBECONFIG_WEST" kubectl wait -n frr-k8s-system deployment frr-k8s-statuscleaner --for condition=Available --timeout 2m

echo "  Waiting for frr-k8s-daemon daemonset..."
KUBECONFIG="$KUBECONFIG_WEST" kubectl rollout status -n frr-k8s-system daemonset frr-k8s-daemon --timeout 2m

echo "✓ FRR-k8s installed on West cluster"
echo ""

#------------------------------------------------------------------------------
# Install on East Cluster
#------------------------------------------------------------------------------
echo "[2/2] Installing FRR-k8s on East cluster..."

KUBECONFIG="$KUBECONFIG_EAST" kubectl apply -f "${FRR_TMP_DIR}/frr-k8s/config/all-in-one/frr-k8s.yaml"

echo "  Waiting for frr-k8s-statuscleaner deployment..."
KUBECONFIG="$KUBECONFIG_EAST" kubectl wait -n frr-k8s-system deployment frr-k8s-statuscleaner --for condition=Available --timeout 2m

echo "  Waiting for frr-k8s-daemon daemonset..."
KUBECONFIG="$KUBECONFIG_EAST" kubectl rollout status -n frr-k8s-system daemonset frr-k8s-daemon --timeout 2m

echo "✓ FRR-k8s installed on East cluster"
echo ""

#------------------------------------------------------------------------------
# Verify Installation
#------------------------------------------------------------------------------
echo "Verifying FRR-k8s installation..."
echo ""
echo "West cluster FRR-k8s pods:"
KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n frr-k8s-system

echo ""
echo "East cluster FRR-k8s pods:"
KUBECONFIG="$KUBECONFIG_EAST" kubectl get pods -n frr-k8s-system

echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ FRR-k8s Installation Complete                        ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Next steps:"
echo "  1. ./scripts/2-configure-bgp.sh         (Configure BGP peering)"
echo "  2. ./scripts/3-configure-dataplane.sh   (Configure VXLAN + routing)"
echo ""
