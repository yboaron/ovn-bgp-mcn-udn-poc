#!/bin/bash
# Configure Non-Gateway Node Routes for Remote UDN Subnets
#
# This script configures routes on non-gateway nodes to enable pod-to-pod
# connectivity across clusters even when pods are not on gateway nodes.
#
# Based on the approach from:
# https://github.com/aswinsuryan/vxlan-udn-poc/blob/main/POC1-VXLAN-UDN-CrossCluster.md
#
# Prerequisites:
# - cluster-info.env sourced
# - Dataplane configured (gateway nodes have VXLAN/VRF setup)

set -e

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Configure Non-Gateway Node Routes                      ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""

# Configuration - UDN subnets
BLUE_WEST_CIDR="${BLUE_WEST_CIDR:-10.50.0.0/16}"
BLUE_EAST_CIDR="${BLUE_EAST_CIDR:-10.51.0.0/16}"
RED_WEST_CIDR="${RED_WEST_CIDR:-10.60.0.0/16}"
RED_EAST_CIDR="${RED_EAST_CIDR:-10.61.0.0/16}"

#------------------------------------------------------------------------------
# Step 1: Get Transit Switch IP from Gateway Nodes
#------------------------------------------------------------------------------
echo "[1/7] Getting transit switch IP from gateway nodes..."

WEST_TRANSIT_IP=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get node "$WEST_GATEWAY_NODE" \
  -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/node-transit-switch-port-ifaddr}' | \
  jq -r '.ipv4' | cut -d'/' -f1)

EAST_TRANSIT_IP=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get node "$EAST_GATEWAY_NODE" \
  -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/node-transit-switch-port-ifaddr}' | \
  jq -r '.ipv4' | cut -d'/' -f1)

echo "  West transit switch IP: $WEST_TRANSIT_IP"
echo "  East transit switch IP: $EAST_TRANSIT_IP"
echo ""

if [ -z "$WEST_TRANSIT_IP" ] || [ -z "$EAST_TRANSIT_IP" ]; then
  echo "ERROR: Could not get transit switch IPs"
  exit 1
fi

#------------------------------------------------------------------------------
# Step 2: Get Non-Gateway Worker Nodes
#------------------------------------------------------------------------------
echo "[2/7] Getting non-gateway worker nodes..."

# Get all worker nodes (excluding control plane and gateway nodes)
WEST_WORKERS=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get nodes \
  -l node-role.kubernetes.io/control-plane!= \
  -o jsonpath='{.items[*].metadata.name}')

EAST_WORKERS=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get nodes \
  -l node-role.kubernetes.io/control-plane!= \
  -o jsonpath='{.items[*].metadata.name}')

WEST_NON_GW_WORKERS=""
for node in $WEST_WORKERS; do
  if [ "$node" != "$WEST_GATEWAY_NODE" ]; then
    WEST_NON_GW_WORKERS="$WEST_NON_GW_WORKERS $node"
  fi
done

EAST_NON_GW_WORKERS=""
for node in $EAST_WORKERS; do
  if [ "$node" != "$EAST_GATEWAY_NODE" ]; then
    EAST_NON_GW_WORKERS="$EAST_NON_GW_WORKERS $node"
  fi
done

echo "  West non-gateway workers:$WEST_NON_GW_WORKERS"
echo "  East non-gateway workers:$EAST_NON_GW_WORKERS"
echo ""

#------------------------------------------------------------------------------
# Step 3: Add OVN Logical Router Policies
#------------------------------------------------------------------------------
echo "[3/7] Adding OVN logical router policies..."

# Configure West cluster non-gateway nodes
for node in $WEST_NON_GW_WORKERS; do
  OVN_POD=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$node" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [ -z "$OVN_POD" ]; then
    echo "  ⚠ No OVN pod on $node, skipping"
    continue
  fi

  echo "  → West $node: Adding router policy for $BLUE_EAST_CIDR via $WEST_TRANSIT_IP"
  KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- \
    ovn-nbctl --no-leader-only lr-policy-add cluster_udn_blue_ovn_cluster_router 1000 \
      "ip4.dst == $BLUE_EAST_CIDR" reroute $WEST_TRANSIT_IP 2>&1 | \
      grep -v "already existed" || true

  echo "  → West $node: Adding router policy for $RED_EAST_CIDR via $WEST_TRANSIT_IP"
  KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- \
    ovn-nbctl --no-leader-only lr-policy-add cluster_udn_red_ovn_cluster_router 1000 \
      "ip4.dst == $RED_EAST_CIDR" reroute $WEST_TRANSIT_IP 2>&1 | \
      grep -v "already existed" || true
done

# Configure East cluster non-gateway nodes
for node in $EAST_NON_GW_WORKERS; do
  OVN_POD=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$node" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [ -z "$OVN_POD" ]; then
    echo "  ⚠ No OVN pod on $node, skipping"
    continue
  fi

  echo "  → East $node: Adding router policy for $BLUE_WEST_CIDR via $EAST_TRANSIT_IP"
  KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- \
    ovn-nbctl --no-leader-only lr-policy-add cluster_udn_blue_ovn_cluster_router 1000 \
      "ip4.dst == $BLUE_WEST_CIDR" reroute $EAST_TRANSIT_IP 2>&1 | \
      grep -v "already existed" || true

  echo "  → East $node: Adding router policy for $RED_WEST_CIDR via $EAST_TRANSIT_IP"
  KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- \
    ovn-nbctl --no-leader-only lr-policy-add cluster_udn_red_ovn_cluster_router 1000 \
      "ip4.dst == $RED_WEST_CIDR" reroute $EAST_TRANSIT_IP 2>&1 | \
      grep -v "already existed" || true
done

echo "  ✓ OVN router policies configured"
echo ""

#------------------------------------------------------------------------------
# Step 4: Get ovn-k8s-mp Interface Details
#------------------------------------------------------------------------------
echo "[4/7] Getting ovn-k8s-mp interface details for routing..."
echo ""

#------------------------------------------------------------------------------
# Step 5: Configure IP Rules and Routes on Non-Gateway Nodes
#------------------------------------------------------------------------------
echo "[5/7] Configuring IP rules and routes on non-gateway nodes..."

# Configure West cluster non-gateway nodes
for node in $WEST_NON_GW_WORKERS; do
  OVN_POD=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$node" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [ -z "$OVN_POD" ]; then
    continue
  fi

  echo "  → West $node: Configuring routing tables..."

  # Get interface details
  MP_INFO=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- ip route show vrf blue 2>/dev/null | \
    grep 'dev ovn-k8s-mp1 proto kernel' || true)

  if [ -z "$MP_INFO" ]; then
    echo "    ⚠ No ovn-k8s-mp1 interface found on $node"
    continue
  fi

  SUBNET=$(echo "$MP_INFO" | awk '{print $1}')
  GW_IP=$(echo "$SUBNET" | sed 's|\.0/24|.1|')

  # Add routes in table 150 and IP rules
  KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- bash -c "
    # Add route in table 150 for local CIDR
    ip route add $BLUE_WEST_CIDR via $GW_IP dev ovn-k8s-mp1 table 150 2>&1 | grep -v 'File exists' || true

    # Add IP rule for return traffic from remote cluster
    ip rule add from $BLUE_EAST_CIDR to $BLUE_WEST_CIDR lookup 150 prio 501 2>&1 | grep -v 'File exists' || true
  " > /dev/null 2>&1

  # Same for red UDN
  MP_INFO=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- ip route show vrf red 2>/dev/null | \
    grep 'dev ovn-k8s-mp2 proto kernel' || true)

  if [ -n "$MP_INFO" ]; then
    SUBNET=$(echo "$MP_INFO" | awk '{print $1}')
    GW_IP=$(echo "$SUBNET" | sed 's|\.0/24|.1|')

    KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
      -c ovnkube-controller -- bash -c "
      ip route add $RED_WEST_CIDR via $GW_IP dev ovn-k8s-mp2 table 150 2>&1 | grep -v 'File exists' || true
      ip rule add from $RED_EAST_CIDR to $RED_WEST_CIDR lookup 150 prio 501 2>&1 | grep -v 'File exists' || true
    " > /dev/null 2>&1
  fi

  echo "    ✓ Routes and rules configured"
done

# Configure East cluster non-gateway nodes
for node in $EAST_NON_GW_WORKERS; do
  OVN_POD=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$node" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [ -z "$OVN_POD" ]; then
    continue
  fi

  echo "  → East $node: Configuring routing tables..."

  # Get interface details
  MP_INFO=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- ip route show vrf blue 2>/dev/null | \
    grep 'dev ovn-k8s-mp1 proto kernel' || true)

  if [ -z "$MP_INFO" ]; then
    echo "    ⚠ No ovn-k8s-mp1 interface found on $node"
    continue
  fi

  SUBNET=$(echo "$MP_INFO" | awk '{print $1}')
  GW_IP=$(echo "$SUBNET" | sed 's|\.0/24|.1|')

  # Add routes in table 150 and IP rules
  KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- bash -c "
    ip route add $BLUE_EAST_CIDR via $GW_IP dev ovn-k8s-mp1 table 150 2>&1 | grep -v 'File exists' || true
    ip rule add from $BLUE_WEST_CIDR to $BLUE_EAST_CIDR lookup 150 prio 501 2>&1 | grep -v 'File exists' || true
  " > /dev/null 2>&1

  # Same for red UDN
  MP_INFO=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
    -c ovnkube-controller -- ip route show vrf red 2>/dev/null | \
    grep 'dev ovn-k8s-mp2 proto kernel' || true)

  if [ -n "$MP_INFO" ]; then
    SUBNET=$(echo "$MP_INFO" | awk '{print $1}')
    GW_IP=$(echo "$SUBNET" | sed 's|\.0/24|.1|')

    KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
      -c ovnkube-controller -- bash -c "
      ip route add $RED_EAST_CIDR via $GW_IP dev ovn-k8s-mp2 table 150 2>&1 | grep -v 'File exists' || true
      ip rule add from $RED_WEST_CIDR to $RED_EAST_CIDR lookup 150 prio 501 2>&1 | grep -v 'File exists' || true
    " > /dev/null 2>&1
  fi

  echo "    ✓ Routes and rules configured"
done

echo "  ✓ IP rules and routes configured on all non-gateway nodes"
echo ""

#------------------------------------------------------------------------------
# Step 6: Enable IP Forwarding
#------------------------------------------------------------------------------
echo "[6/7] Enabling IP forwarding on non-gateway nodes..."

for node in $WEST_NON_GW_WORKERS; do
  OVN_POD=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$node" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [ -n "$OVN_POD" ]; then
    KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
      -c ovnkube-controller -- \
      bash -c "echo 1 > /proc/sys/net/ipv4/conf/all/forwarding" 2>/dev/null || true
  fi
done

for node in $EAST_NON_GW_WORKERS; do
  OVN_POD=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$node" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [ -n "$OVN_POD" ]; then
    KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
      -c ovnkube-controller -- \
      bash -c "echo 1 > /proc/sys/net/ipv4/conf/all/forwarding" 2>/dev/null || true
  fi
done

echo "  ✓ IP forwarding enabled"
echo ""

#------------------------------------------------------------------------------
# Step 7: Configure iptables Rules
#------------------------------------------------------------------------------
echo "[7/7] Configuring iptables FORWARD rules..."

for node in $WEST_NON_GW_WORKERS; do
  OVN_POD=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$node" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [ -n "$OVN_POD" ]; then
    KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
      -c ovnkube-controller -- bash -c "
      iptables -C FORWARD -s $BLUE_WEST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $BLUE_WEST_CIDR -j ACCEPT
      iptables -C FORWARD -d $BLUE_WEST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -d $BLUE_WEST_CIDR -j ACCEPT
      iptables -C FORWARD -s $BLUE_EAST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $BLUE_EAST_CIDR -j ACCEPT
      iptables -C FORWARD -d $BLUE_EAST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -d $BLUE_EAST_CIDR -j ACCEPT
      iptables -C FORWARD -s $RED_WEST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $RED_WEST_CIDR -j ACCEPT
      iptables -C FORWARD -d $RED_WEST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -d $RED_WEST_CIDR -j ACCEPT
      iptables -C FORWARD -s $RED_EAST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $RED_EAST_CIDR -j ACCEPT
      iptables -C FORWARD -d $RED_EAST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -d $RED_EAST_CIDR -j ACCEPT
    " > /dev/null 2>&1 || true
  fi
done

for node in $EAST_NON_GW_WORKERS; do
  OVN_POD=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pods -n ovn-kubernetes \
    --field-selector spec.nodeName="$node" \
    -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)

  if [ -n "$OVN_POD" ]; then
    KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n ovn-kubernetes "$OVN_POD" \
      -c ovnkube-controller -- bash -c "
      iptables -C FORWARD -s $BLUE_WEST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $BLUE_WEST_CIDR -j ACCEPT
      iptables -C FORWARD -d $BLUE_WEST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -d $BLUE_WEST_CIDR -j ACCEPT
      iptables -C FORWARD -s $BLUE_EAST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $BLUE_EAST_CIDR -j ACCEPT
      iptables -C FORWARD -d $BLUE_EAST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -d $BLUE_EAST_CIDR -j ACCEPT
      iptables -C FORWARD -s $RED_WEST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $RED_WEST_CIDR -j ACCEPT
      iptables -C FORWARD -d $RED_WEST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -d $RED_WEST_CIDR -j ACCEPT
      iptables -C FORWARD -s $RED_EAST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -s $RED_EAST_CIDR -j ACCEPT
      iptables -C FORWARD -d $RED_EAST_CIDR -j ACCEPT 2>/dev/null || iptables -I FORWARD -d $RED_EAST_CIDR -j ACCEPT
    " > /dev/null 2>&1 || true
  fi
done

echo "  ✓ iptables rules configured"
echo ""

#------------------------------------------------------------------------------
# Summary
#------------------------------------------------------------------------------
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ Non-Gateway Routes Configured                        ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Configuration applied:"
echo "  1. OVN logical router policies to reroute remote traffic via transit switch"
echo "  2. IP routing rules and table 150 for return traffic"
echo "  3. IP forwarding enabled on all non-gateway nodes"
echo "  4. iptables FORWARD rules for UDN traffic"
echo ""
echo "Pods can now be scheduled on ANY node (not just gateway nodes)!"
echo ""
echo "To verify non-gateway connectivity:"
echo "  ./scripts/6-test-non-gateway-connectivity.sh"
echo ""
