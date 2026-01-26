#!/bin/bash
# Create UDNs (User Defined Networks) on both clusters
#
# This script creates UDN network definitions on West and East clusters
#
# Prerequisites:
# - Both clusters created (run 0-create-clusters.sh first)
# - cluster-info.env sourced
#
# Configuration (via environment variables):
# - BLUE_WEST_CIDR: Blue network CIDR for West (default: 10.50.0.0/16)
# - BLUE_EAST_CIDR: Blue network CIDR for East (default: 10.51.0.0/16)
# - RED_WEST_CIDR: Red network CIDR for West (default: 10.60.0.0/16)
# - RED_EAST_CIDR: Red network CIDR for East (default: 10.61.0.0/16)

set -e

# Configuration
BLUE_WEST_CIDR="${BLUE_WEST_CIDR:-10.50.0.0/16}"
BLUE_EAST_CIDR="${BLUE_EAST_CIDR:-10.51.0.0/16}"
RED_WEST_CIDR="${RED_WEST_CIDR:-10.60.0.0/16}"
RED_EAST_CIDR="${RED_EAST_CIDR:-10.61.0.0/16}"

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Creating UDNs on Both Clusters                          ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""

#------------------------------------------------------------------------------
# Create UDNs on West Cluster
#------------------------------------------------------------------------------
echo "[1/4] Creating UDNs on West cluster..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl apply -f - << YAML
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: blue
spec:
  namespaceSelector:
    matchLabels:
      udn: blue
  network:
    topology: Layer3
    layer3:
      role: Primary
      subnets:
      - cidr: $BLUE_WEST_CIDR
        hostSubnet: 24
---
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: red
spec:
  namespaceSelector:
    matchLabels:
      udn: red
  network:
    topology: Layer3
    layer3:
      role: Primary
      subnets:
      - cidr: $RED_WEST_CIDR
        hostSubnet: 24
YAML

echo "✓ West UDNs created (blue: $BLUE_WEST_CIDR, red: $RED_WEST_CIDR)"
echo ""

#------------------------------------------------------------------------------
# Create UDNs on East Cluster
#------------------------------------------------------------------------------
echo "[2/4] Creating UDNs on East cluster..."

KUBECONFIG="$KUBECONFIG_EAST" kubectl apply -f - << YAML
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: blue
spec:
  namespaceSelector:
    matchLabels:
      udn: blue
  network:
    topology: Layer3
    layer3:
      role: Primary
      subnets:
      - cidr: $BLUE_EAST_CIDR
        hostSubnet: 24
---
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: red
spec:
  namespaceSelector:
    matchLabels:
      udn: red
  network:
    topology: Layer3
    layer3:
      role: Primary
      subnets:
      - cidr: $RED_EAST_CIDR
        hostSubnet: 24
YAML

echo "✓ East UDNs created (blue: $BLUE_EAST_CIDR, red: $RED_EAST_CIDR)"
echo ""

#------------------------------------------------------------------------------
# Create test namespaces
#------------------------------------------------------------------------------
echo "[3/4] Creating test namespaces..."

# West namespaces with required UDN labels
KUBECONFIG="$KUBECONFIG_WEST" kubectl apply -f - << NS_YAML
apiVersion: v1
kind: Namespace
metadata:
  name: blue
  labels:
    udn: blue
    k8s.ovn.org/primary-user-defined-network: blue
---
apiVersion: v1
kind: Namespace
metadata:
  name: red
  labels:
    udn: red
    k8s.ovn.org/primary-user-defined-network: red
NS_YAML

# East namespaces with required UDN labels
KUBECONFIG="$KUBECONFIG_EAST" kubectl apply -f - << NS_YAML
apiVersion: v1
kind: Namespace
metadata:
  name: blue
  labels:
    udn: blue
    k8s.ovn.org/primary-user-defined-network: blue
---
apiVersion: v1
kind: Namespace
metadata:
  name: red
  labels:
    udn: red
    k8s.ovn.org/primary-user-defined-network: red
NS_YAML

echo "✓ Test namespaces created with UDN labels"
echo ""

#------------------------------------------------------------------------------
# Label gateway nodes
#------------------------------------------------------------------------------
echo "[4/4] Labeling gateway nodes..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl label node "$WEST_GATEWAY_NODE" ovn-k8s.io/udn-gateway=true --overwrite
KUBECONFIG="$KUBECONFIG_EAST" kubectl label node "$EAST_GATEWAY_NODE" ovn-k8s.io/udn-gateway=true --overwrite

echo "✓ Gateway nodes labeled"
echo ""

#------------------------------------------------------------------------------
# Wait for UDNs to be ready
#------------------------------------------------------------------------------
echo "Waiting for UDNs to be ready..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl wait --for=condition=NetworkCreated clusteruserdefinednetwork/blue --timeout=60s
KUBECONFIG="$KUBECONFIG_WEST" kubectl wait --for=condition=NetworkCreated clusteruserdefinednetwork/red --timeout=60s
KUBECONFIG="$KUBECONFIG_EAST" kubectl wait --for=condition=NetworkCreated clusteruserdefinednetwork/blue --timeout=60s
KUBECONFIG="$KUBECONFIG_EAST" kubectl wait --for=condition=NetworkCreated clusteruserdefinednetwork/red --timeout=60s

echo "✓ All UDNs are ready"
echo ""

#------------------------------------------------------------------------------
# Summary
#------------------------------------------------------------------------------
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ UDNs Created Successfully                             ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Verification:"
echo "  KUBECONFIG=\$KUBECONFIG_WEST kubectl get clusteruserdefinednetwork"
echo "  KUBECONFIG=\$KUBECONFIG_EAST kubectl get clusteruserdefinednetwork"
echo ""
echo "Next step:"
echo "  ./scripts/2-configure-bgp.sh"
echo ""
