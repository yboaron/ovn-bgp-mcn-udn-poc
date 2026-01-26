#!/bin/bash
# Configure data plane (VXLAN + OVN routing) on both clusters
#
# This script:
# 1. Cleans up old VXLAN interfaces and IP rules (CRITICAL for idempotency)
# 2. Configures VXLAN tunnels on gateway nodes
# 3. Configures Linux routing (tables, VRF routes, IP rules)
# 4. Configures OVN logical router policies with VARIABLE EXPANSION (escaped quotes)
# 5. Configures SNAT exemptions with FRESH Address_Set UUIDs (destroy + create)
#
# Key working elements (tested and verified):
# - Cleanup before configuration ensures clean state
# - OVN router policies use escaped double quotes for variable expansion
# - SNAT exemptions destroy old Address_Set and create fresh one with new UUID
# - All SNAT rules updated immediately after Address_Set creation
#
# Prerequisites:
# - BGP configured and routes received (run 2-configure-bgp.sh first)
# - cluster-info.env sourced

set -e

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ] || [ -z "$WEST_GATEWAY_IP" ] || [ -z "$EAST_GATEWAY_IP" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

# Configuration
TUNNEL_NET_BASE="${TUNNEL_NET_BASE:-10.255.1}"
BLUE_WEST_CIDR="${BLUE_WEST_CIDR:-10.50.0.0/16}"
BLUE_EAST_CIDR="${BLUE_EAST_CIDR:-10.51.0.0/16}"
RED_WEST_CIDR="${RED_WEST_CIDR:-10.60.0.0/16}"
RED_EAST_CIDR="${RED_EAST_CIDR:-10.61.0.0/16}"

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Configuring Data Plane                                  ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""

#------------------------------------------------------------------------------
# Helper: Configure VXLAN on gateway node
#------------------------------------------------------------------------------
configure_gateway_vxlan() {
  local kubeconfig=$1
  local cluster_name=$2
  local gateway_node=$3
  local local_gw_ip=$4
  local remote_gw_ip=$5
  local tunnel_ip_local=$6
  local tunnel_ip_remote=$7
  local local_blue_cidr=$8
  local remote_blue_cidr=$9
  local local_red_cidr=${10}
  local remote_red_cidr=${11}

  echo "[$cluster_name] Cleaning up old configuration and configuring VXLAN tunnels..."

  local ovn_pod=$(KUBECONFIG="$kubeconfig" kubectl get pods -n ovn-kubernetes -l name=ovnkube-node --field-selector spec.nodeName="$gateway_node" -o name | head -1)

  if [ -z "$ovn_pod" ]; then
    echo "  ERROR: ovnkube-node pod not found on $gateway_node"
    return 1
  fi

  # Cleanup old configuration and configure VXLAN for blue and red networks in ovnkube-controller container
  KUBECONFIG="$kubeconfig" kubectl exec -n ovn-kubernetes "$ovn_pod" -c ovnkube-controller -- bash -c "
set -e
# CLEANUP: Remove old VXLAN and IP rules
ip link delete vxlan-blue 2>/dev/null || true
ip link delete vxlan-red 2>/dev/null || true
ip link delete vxlan-blue-l3 2>/dev/null || true
ip link delete vxlan-red-l3 2>/dev/null || true
ip rule del from $local_blue_cidr to $remote_blue_cidr lookup 100 2>/dev/null || true
ip rule del from $remote_blue_cidr to $local_blue_cidr lookup 150 2>/dev/null || true
ip rule del from $local_red_cidr to $remote_red_cidr lookup 100 2>/dev/null || true
ip rule del from $remote_red_cidr to $local_red_cidr lookup 150 2>/dev/null || true
echo '✓ Cleanup complete'

# Blue network (VNI 100)
ip link add vxlan-blue type vxlan id 100 dstport 4789 dev breth0 nolearning
ip link set vxlan-blue master blue
ip link set vxlan-blue up
ip addr add $tunnel_ip_local dev vxlan-blue || echo 'IP already assigned'
echo 2 > /proc/sys/net/ipv4/conf/vxlan-blue/rp_filter 2>/dev/null || true
echo 2 > /proc/sys/net/ipv4/conf/blue/rp_filter 2>/dev/null || true
bridge fdb append 00:00:00:00:00:00 dev vxlan-blue dst $remote_gw_ip

# Red network (VNI 200)
ip link add vxlan-red type vxlan id 200 dstport 4789 dev breth0 nolearning
ip link set vxlan-red master red
ip link set vxlan-red up
ip addr add $tunnel_ip_local dev vxlan-red || echo 'IP already assigned'
echo 2 > /proc/sys/net/ipv4/conf/vxlan-red/rp_filter 2>/dev/null || true
echo 2 > /proc/sys/net/ipv4/conf/red/rp_filter 2>/dev/null || true
bridge fdb append 00:00:00:00:00:00 dev vxlan-red dst $remote_gw_ip

# Blue L3VNI (VNI 10000) - for EVPN Type-5 routes
ip link add vxlan-blue-l3 type vxlan id 10000 dstport 4789 dev breth0 nolearning
ip link set vxlan-blue-l3 master blue
ip link set vxlan-blue-l3 up

# Red L3VNI (VNI 20000) - for EVPN Type-5 routes
ip link add vxlan-red-l3 type vxlan id 20000 dstport 4789 dev breth0 nolearning
ip link set vxlan-red-l3 master red
ip link set vxlan-red-l3 up
echo '✓ VXLAN interfaces created (L2 and L3)'
"

  echo "  ✓ VXLAN configured on $cluster_name"
}

#------------------------------------------------------------------------------
# Helper: Configure routing on gateway node
#------------------------------------------------------------------------------
configure_gateway_routing() {
  local kubeconfig=$1
  local cluster_name=$2
  local gateway_node=$3
  local tunnel_ip_remote=$4
  local remote_blue_cidr=$5
  local remote_red_cidr=$6
  local local_blue_cidr=$7
  local local_red_cidr=$8
  local remote_gw_ip=$9

  echo "[$cluster_name] Configuring routing..."

  local ovn_pod=$(KUBECONFIG="$kubeconfig" kubectl get pods -n ovn-kubernetes -l name=ovnkube-node --field-selector spec.nodeName="$gateway_node" -o name | head -1)

  KUBECONFIG="$kubeconfig" kubectl exec -n ovn-kubernetes "$ovn_pod" -c ovnkube-controller -- bash -c '
set -e
# Get MP interface details for table 150 routes
BLUE_MP_IP=$(ip addr show ovn-k8s-mp1 2>/dev/null | grep "inet " | awk "{print \$2}" | cut -d"/" -f1)
RED_MP_IP=$(ip addr show ovn-k8s-mp2 2>/dev/null | grep "inet " | awk "{print \$2}" | cut -d"/" -f1)
BLUE_GW_IP=$(echo "$BLUE_MP_IP" | sed "s/\.[0-9]*$/\.1/")
RED_GW_IP=$(echo "$RED_MP_IP" | sed "s/\.[0-9]*$/\.1/")
# Add routes in table 100 (outbound to remote cluster)
ip route add '"$remote_blue_cidr"' via '"$tunnel_ip_remote"' dev vxlan-blue table 100 2>/dev/null || true
ip route add '"$remote_red_cidr"' via '"$tunnel_ip_remote"' dev vxlan-red table 100 2>/dev/null || true
# Add routes in table 150 (return path from remote cluster to local OVN)
ip route add '"$local_blue_cidr"' via $BLUE_GW_IP dev ovn-k8s-mp1 table 150 2>/dev/null || true
ip route add '"$local_red_cidr"' via $RED_GW_IP dev ovn-k8s-mp2 table 150 2>/dev/null || true
# Add routes in VRF routing tables
ip route add '"$remote_blue_cidr"' via '"$tunnel_ip_remote"' dev vxlan-blue vrf blue 2>/dev/null || true
ip route add '"$remote_red_cidr"' via '"$tunnel_ip_remote"' dev vxlan-red vrf red 2>/dev/null || true
ip route add '"$local_blue_cidr"' via $BLUE_GW_IP dev ovn-k8s-mp1 vrf blue 2>/dev/null || true
ip route add '"$local_red_cidr"' via $RED_GW_IP dev ovn-k8s-mp2 vrf red 2>/dev/null || true
# Add IP rules for policy-based routing (cross-cluster traffic)
ip rule add from '"$local_blue_cidr"' to '"$remote_blue_cidr"' lookup 100 prio 500 2>/dev/null || true
ip rule add from '"$remote_blue_cidr"' to '"$local_blue_cidr"' lookup 150 prio 501 2>/dev/null || true
ip rule add from '"$local_red_cidr"' to '"$remote_red_cidr"' lookup 100 prio 502 2>/dev/null || true
ip rule add from '"$remote_red_cidr"' to '"$local_red_cidr"' lookup 150 prio 503 2>/dev/null || true
# Add IP rules for tunnel traffic itself
TUNNEL_NET_BLUE=$(echo "'"$tunnel_ip_remote"'" | sed "s/\.[0-9]*$/\.0\/30/")
TUNNEL_NET_RED=$(echo "'"$tunnel_ip_remote"'" | sed "s/255\.1/255.2/" | sed "s/\.[0-9]*$/\.0\/30/")
ip rule add from '"$local_blue_cidr"' to $TUNNEL_NET_BLUE lookup 100 prio 504 2>/dev/null || true
ip rule add from $TUNNEL_NET_BLUE to '"$local_blue_cidr"' lookup 150 prio 505 2>/dev/null || true
ip rule add from '"$local_red_cidr"' to $TUNNEL_NET_RED lookup 100 prio 506 2>/dev/null || true
ip rule add from $TUNNEL_NET_RED to '"$local_red_cidr"' lookup 150 prio 507 2>/dev/null || true
# Remove BGP routes from main table (they conflict with VXLAN routing)
ip route del '"$remote_blue_cidr"' via '"$remote_gw_ip"' dev breth0 2>/dev/null || true
ip route del '"$remote_red_cidr"' via '"$remote_gw_ip"' dev breth0 2>/dev/null || true
echo "✓ Routing configured"
'
  
  echo "  ✓ Routing configured on $cluster_name"
}

#------------------------------------------------------------------------------
# Helper: Configure OVN policies
#------------------------------------------------------------------------------
configure_ovn_policies() {
  local kubeconfig=$1
  local cluster_name=$2
  local gateway_node=$3
  local remote_blue_cidr=$4
  local remote_red_cidr=$5
  local local_blue_cidr=$6
  local local_red_cidr=$7

  echo "[$cluster_name] Configuring OVN policies..."
  
  local ovn_pod=$(KUBECONFIG="$kubeconfig" kubectl get pods -n ovn-kubernetes -l name=ovnkube-control-plane -o name | head -1)
  
  if [ -z "$ovn_pod" ]; then
    echo "  ERROR: OVN control plane pod not found"
    return 1
  fi
  
  # Get MP interface IPs dynamically from the gateway node via ovnkube-node pod
  local ovn_pod=$(KUBECONFIG="$kubeconfig" kubectl get pods -n ovn-kubernetes -l name=ovnkube-node --field-selector spec.nodeName="$gateway_node" -o name | head -1)

  if [ -z "$ovn_pod" ]; then
    echo "  ERROR: ovnkube-node pod not found on $gateway_node"
    return 1
  fi

  # Get blue MP IP (find MP interface with IP in blue CIDR range)
  local blue_cidr_prefix=$(echo "$local_blue_cidr" | cut -d'.' -f1-2)
  local blue_mp_info=$(KUBECONFIG="$kubeconfig" kubectl exec -n ovn-kubernetes "$ovn_pod" -c ovnkube-controller -- \
    bash -c "ip addr show | grep -B2 'inet ${blue_cidr_prefix}' | grep 'ovn-k8s-mp' | grep -v 'ovn-k8s-mp0' | head -1")
  local blue_mp_if=$(echo "$blue_mp_info" | awk '{print $2}' | tr -d ':')
  local blue_mp_ip=$(KUBECONFIG="$kubeconfig" kubectl exec -n ovn-kubernetes "$ovn_pod" -c ovnkube-controller -- \
    bash -c "ip addr show $blue_mp_if 2>/dev/null | grep 'inet ' | awk '{print \$2}' | cut -d'/' -f1" || echo "")

  # Get red MP IP (find MP interface with IP in red CIDR range)
  local red_cidr_prefix=$(echo "$local_red_cidr" | cut -d'.' -f1-2)
  local red_mp_info=$(KUBECONFIG="$kubeconfig" kubectl exec -n ovn-kubernetes "$ovn_pod" -c ovnkube-controller -- \
    bash -c "ip addr show | grep -B2 'inet ${red_cidr_prefix}' | grep 'ovn-k8s-mp' | grep -v 'ovn-k8s-mp0' | head -1")
  local red_mp_if=$(echo "$red_mp_info" | awk '{print $2}' | tr -d ':')
  local red_mp_ip=$(KUBECONFIG="$kubeconfig" kubectl exec -n ovn-kubernetes "$ovn_pod" -c ovnkube-controller -- \
    bash -c "ip addr show $red_mp_if 2>/dev/null | grep 'inet ' | awk '{print \$2}' | cut -d'/' -f1" || echo "")

  if [ -z "$blue_mp_ip" ] || [ -z "$red_mp_ip" ]; then
    echo "  ERROR: Could not detect MP IPs from gateway node"
    echo "  Blue MP IP: $blue_mp_ip"
    echo "  Red MP IP: $red_mp_ip"
    return 1
  fi
  
  echo "  Blue MP IP: $blue_mp_ip"
  echo "  Red MP IP: $red_mp_ip"
  
  # Configure OVN routing and SNAT exemptions
  KUBECONFIG="$kubeconfig" kubectl exec -n ovn-kubernetes "$ovn_pod" -- bash -c "
set -e
# Add OVN static routes to remote cluster
ovn-nbctl --may-exist lr-route-add cluster_udn_blue_ovn_cluster_router $remote_blue_cidr $blue_mp_ip
ovn-nbctl --may-exist lr-route-add cluster_udn_red_ovn_cluster_router $remote_red_cidr $red_mp_ip
# Add OVN logical router policies (priority 1000 - allows other policies to override)
ovn-nbctl --may-exist lr-policy-add cluster_udn_blue_ovn_cluster_router 1000 \"ip4.dst == $remote_blue_cidr\" reroute $blue_mp_ip
ovn-nbctl --may-exist lr-policy-add cluster_udn_red_ovn_cluster_router 1000 \"ip4.dst == $remote_red_cidr\" reroute $red_mp_ip
# Configure SNAT exemptions (preserve source IP for cross-cluster traffic)
# Blue network - clear old references, destroy old Address_Set, create new one
for SNAT_UUID in \$(ovn-nbctl --bare --columns=_uuid find NAT type=snat external_ids:k8s.ovn.org/network=cluster_udn_blue); do
  ovn-nbctl clear NAT \"\$SNAT_UUID\" exempted_ext_ips 2>/dev/null || true
done
ovn-nbctl --if-exists destroy Address_Set blue_remote_cluster_cidr
BLUE_ADDR_SET_UUID=\$(ovn-nbctl create Address_Set name=blue_remote_cluster_cidr addresses='$remote_blue_cidr')
for SNAT_UUID in \$(ovn-nbctl --bare --columns=_uuid find NAT type=snat external_ids:k8s.ovn.org/network=cluster_udn_blue); do
  ovn-nbctl set NAT \"\$SNAT_UUID\" exempted_ext_ips=\"\$BLUE_ADDR_SET_UUID\"
done
# Red network - clear old references, destroy old Address_Set, create new one
for SNAT_UUID in \$(ovn-nbctl --bare --columns=_uuid find NAT type=snat external_ids:k8s.ovn.org/network=cluster_udn_red); do
  ovn-nbctl clear NAT \"\$SNAT_UUID\" exempted_ext_ips 2>/dev/null || true
done
ovn-nbctl --if-exists destroy Address_Set red_remote_cluster_cidr
RED_ADDR_SET_UUID=\$(ovn-nbctl create Address_Set name=red_remote_cluster_cidr addresses='$remote_red_cidr')
for SNAT_UUID in \$(ovn-nbctl --bare --columns=_uuid find NAT type=snat external_ids:k8s.ovn.org/network=cluster_udn_red); do
  ovn-nbctl set NAT \"\$SNAT_UUID\" exempted_ext_ips=\"\$RED_ADDR_SET_UUID\"
done
echo '✓ OVN policies and SNAT exemptions configured'
"

  echo "  ✓ OVN configured on $cluster_name"
}

#------------------------------------------------------------------------------
# Configure West Cluster
#------------------------------------------------------------------------------
echo "[1/2] Configuring West cluster data plane..."
echo ""

configure_gateway_vxlan \
  "$KUBECONFIG_WEST" "West" "$WEST_GATEWAY_NODE" \
  "$WEST_GATEWAY_IP" "$EAST_GATEWAY_IP" \
  "${TUNNEL_NET_BASE}.1/30" "${TUNNEL_NET_BASE}.2" \
  "$BLUE_WEST_CIDR" "$BLUE_EAST_CIDR" "$RED_WEST_CIDR" "$RED_EAST_CIDR"

configure_gateway_routing \
  "$KUBECONFIG_WEST" "West" "$WEST_GATEWAY_NODE" \
  "${TUNNEL_NET_BASE}.2" \
  "$BLUE_EAST_CIDR" "$RED_EAST_CIDR" \
  "$BLUE_WEST_CIDR" "$RED_WEST_CIDR" \
  "$EAST_GATEWAY_IP"

configure_ovn_policies \
  "$KUBECONFIG_WEST" "West" "$WEST_GATEWAY_NODE" \
  "$BLUE_EAST_CIDR" "$RED_EAST_CIDR" \
  "$BLUE_WEST_CIDR" "$RED_WEST_CIDR"

echo "✓ West cluster data plane configured"
echo ""

#------------------------------------------------------------------------------
# Configure East Cluster
#------------------------------------------------------------------------------
echo "[2/2] Configuring East cluster data plane..."
echo ""

configure_gateway_vxlan \
  "$KUBECONFIG_EAST" "East" "$EAST_GATEWAY_NODE" \
  "$EAST_GATEWAY_IP" "$WEST_GATEWAY_IP" \
  "${TUNNEL_NET_BASE}.2/30" "${TUNNEL_NET_BASE}.1" \
  "$BLUE_EAST_CIDR" "$BLUE_WEST_CIDR" "$RED_EAST_CIDR" "$RED_WEST_CIDR"

configure_gateway_routing \
  "$KUBECONFIG_EAST" "East" "$EAST_GATEWAY_NODE" \
  "${TUNNEL_NET_BASE}.1" \
  "$BLUE_WEST_CIDR" "$RED_WEST_CIDR" \
  "$BLUE_EAST_CIDR" "$RED_EAST_CIDR" \
  "$WEST_GATEWAY_IP"

configure_ovn_policies \
  "$KUBECONFIG_EAST" "East" "$EAST_GATEWAY_NODE" \
  "$BLUE_WEST_CIDR" "$RED_WEST_CIDR" \
  "$BLUE_EAST_CIDR" "$RED_EAST_CIDR"

echo "✓ East cluster data plane configured"
echo ""

#------------------------------------------------------------------------------
# Summary
#------------------------------------------------------------------------------
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ Data Plane Configuration Complete                     ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Next step:"
echo "  ./scripts/4-test-connectivity.sh"
echo ""
