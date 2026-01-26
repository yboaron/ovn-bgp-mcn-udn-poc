#!/bin/bash
# Complete BGP EVPN L3VNI Configuration Script
#
# This script configures a FULLY WORKING BGP EVPN L3VNI setup for multi-cluster
# UDN connectivity. It includes all the critical steps discovered through testing.
#
# Prerequisites:
# - frr-k8s reloader must be disabled (run ./scripts/2a-disable-frr-reloader.sh first)
# - cluster-info.env sourced
# - FRR pods running on gateway nodes

set -e

# Check if cluster info is loaded
if [ -z "$KUBECONFIG_WEST" ] || [ -z "$KUBECONFIG_EAST" ]; then
  echo "ERROR: Cluster information not loaded"
  echo "Run: source cluster-info.env"
  exit 1
fi

# Configuration
WEST_ASN="${WEST_ASN:-65001}"
EAST_ASN="${EAST_ASN:-65002}"
BLUE_L3VNI="10000"
RED_L3VNI="20000"

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  Complete BGP EVPN L3VNI Configuration                   ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "L3VNI Configuration:"
echo "  Blue VRF: L3VNI $BLUE_L3VNI"
echo "  Red VRF:  L3VNI $RED_L3VNI"
echo ""
echo "This script will:"
echo "  1. Configure VRF-to-VNI mapping"
echo "  2. Configure BGP neighbors (eBGP peering)"
echo "  3. Configure main BGP L2VPN EVPN with advertise-all-vni"
echo "  4. Configure per-VRF BGP instances with RD/RT"
echo "  5. Create bridge interfaces for L3VNI (CRITICAL!)"
echo "  6. Configure cross-cluster RT import"
echo ""

# Get FRR pod names
WEST_FRR_POD=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl get pods -n frr-k8s-system -l app=frr-k8s \
  --field-selector spec.nodeName="$WEST_GATEWAY_NODE" -o jsonpath='{.items[0].metadata.name}')
EAST_FRR_POD=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl get pods -n frr-k8s-system -l app=frr-k8s \
  --field-selector spec.nodeName="$EAST_GATEWAY_NODE" -o jsonpath='{.items[0].metadata.name}')

echo "West FRR Pod: $WEST_FRR_POD"
echo "East FRR Pod: $EAST_FRR_POD"
echo ""

#------------------------------------------------------------------------------
# Step 1: Configure VRF-to-VNI Mapping
#------------------------------------------------------------------------------
echo "[1/6] Configuring VRF-to-VNI mapping..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
vrf blue
 vni $BLUE_L3VNI
exit-vrf
vrf red
 vni $RED_L3VNI
exit-vrf
exit' | vtysh
" > /dev/null 2>&1

KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
vrf blue
 vni $BLUE_L3VNI
exit-vrf
vrf red
 vni $RED_L3VNI
exit-vrf
exit' | vtysh
" > /dev/null 2>&1

echo "  ✓ VRF-to-VNI mapping configured on both clusters"

#------------------------------------------------------------------------------
# Step 2: Configure BGP Neighbors
#------------------------------------------------------------------------------
echo "[2/7] Configuring BGP neighbors..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
router bgp $WEST_ASN
 no bgp ebgp-requires-policy
 neighbor $EAST_GATEWAY_IP remote-as $EAST_ASN
 neighbor $EAST_GATEWAY_IP ebgp-multihop
exit
exit' | vtysh
" > /dev/null 2>&1

KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
router bgp $EAST_ASN
 no bgp ebgp-requires-policy
 neighbor $WEST_GATEWAY_IP remote-as $WEST_ASN
 neighbor $WEST_GATEWAY_IP ebgp-multihop
exit
exit' | vtysh
" > /dev/null 2>&1

echo "  ✓ BGP neighbors configured on both clusters"

#------------------------------------------------------------------------------
# Step 3: Configure Main BGP L2VPN EVPN
#------------------------------------------------------------------------------
echo "[3/7] Configuring main BGP L2VPN EVPN..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
router bgp $WEST_ASN
 address-family l2vpn evpn
  neighbor $EAST_GATEWAY_IP activate
  advertise-all-vni
 exit-address-family
exit
exit' | vtysh
" > /dev/null 2>&1

KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
router bgp $EAST_ASN
 address-family l2vpn evpn
  neighbor $WEST_GATEWAY_IP activate
  advertise-all-vni
 exit-address-family
exit
exit' | vtysh
" > /dev/null 2>&1

echo "  ✓ Main BGP L2VPN EVPN configured on both clusters"

#------------------------------------------------------------------------------
# Step 4: Configure Per-VRF BGP Instances with RD/RT
#------------------------------------------------------------------------------
echo "[4/7] Configuring per-VRF BGP instances with RD/RT..."

# West cluster
KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
router bgp $WEST_ASN vrf blue
 bgp router-id $WEST_GATEWAY_IP
 address-family ipv4 unicast
  redistribute connected
 exit-address-family
 address-family l2vpn evpn
  rd $WEST_GATEWAY_IP:$BLUE_L3VNI
  route-target both $WEST_ASN:$BLUE_L3VNI
  advertise ipv4 unicast
 exit-address-family
exit
router bgp $WEST_ASN vrf red
 bgp router-id $WEST_GATEWAY_IP
 address-family ipv4 unicast
  redistribute connected
 exit-address-family
 address-family l2vpn evpn
  rd $WEST_GATEWAY_IP:$RED_L3VNI
  route-target both $WEST_ASN:$RED_L3VNI
  advertise ipv4 unicast
 exit-address-family
exit
exit' | vtysh
" > /dev/null 2>&1

# East cluster
KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
router bgp $EAST_ASN vrf blue
 bgp router-id $EAST_GATEWAY_IP
 address-family ipv4 unicast
  redistribute connected
 exit-address-family
 address-family l2vpn evpn
  rd $EAST_GATEWAY_IP:$BLUE_L3VNI
  route-target both $EAST_ASN:$BLUE_L3VNI
  advertise ipv4 unicast
 exit-address-family
exit
router bgp $EAST_ASN vrf red
 bgp router-id $EAST_GATEWAY_IP
 address-family ipv4 unicast
  redistribute connected
 exit-address-family
 address-family l2vpn evpn
  rd $EAST_GATEWAY_IP:$RED_L3VNI
  route-target both $EAST_ASN:$RED_L3VNI
  advertise ipv4 unicast
 exit-address-family
exit
exit' | vtysh
" > /dev/null 2>&1

echo "  ✓ Per-VRF BGP configured on both clusters"

#------------------------------------------------------------------------------
# Step 5: Create Bridge Interfaces for L3VNI (CRITICAL!)
#------------------------------------------------------------------------------
echo "[5/7] Creating bridge interfaces for L3VNI..."

# West cluster bridges
KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- sh -c "
  ip link add br-blue-l3 type bridge 2>/dev/null || true
  ip link set br-blue-l3 master blue
  ip link set br-blue-l3 up
  ip link set vxlan-blue-l3 master br-blue-l3
  ip link add br-red-l3 type bridge 2>/dev/null || true
  ip link set br-red-l3 master red
  ip link set br-red-l3 up
  ip link set vxlan-red-l3 master br-red-l3
"

# East cluster bridges
KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- sh -c "
  ip link add br-blue-l3 type bridge 2>/dev/null || true
  ip link set br-blue-l3 master blue
  ip link set br-blue-l3 up
  ip link set vxlan-blue-l3 master br-blue-l3
  ip link add br-red-l3 type bridge 2>/dev/null || true
  ip link set br-red-l3 master red
  ip link set br-red-l3 up
  ip link set vxlan-red-l3 master br-red-l3
"

echo "  ✓ Bridge interfaces created (VRF state should now be 'Up')"

# Wait for VRF to come up
sleep 5

#------------------------------------------------------------------------------
# Step 6: Configure Cross-Cluster RT Import
#------------------------------------------------------------------------------
echo "[6/7] Configuring cross-cluster RT import..."

# West imports East's RTs
KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
router bgp $WEST_ASN vrf blue
 address-family l2vpn evpn
  route-target import $EAST_ASN:$BLUE_L3VNI
 exit-address-family
exit
router bgp $WEST_ASN vrf red
 address-family l2vpn evpn
  route-target import $EAST_ASN:$RED_L3VNI
 exit-address-family
exit
exit' | vtysh
" > /dev/null 2>&1

# East imports West's RTs
KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- sh -c "
echo -e 'configure
router bgp $EAST_ASN vrf blue
 address-family l2vpn evpn
  route-target import $WEST_ASN:$BLUE_L3VNI
 exit-address-family
exit
router bgp $EAST_ASN vrf red
 address-family l2vpn evpn
  route-target import $WEST_ASN:$RED_L3VNI
 exit-address-family
exit
exit' | vtysh
" > /dev/null 2>&1

echo "  ✓ Cross-cluster RT import configured"

#------------------------------------------------------------------------------
# Trigger BGP soft reset to exchange routes
#------------------------------------------------------------------------------
echo ""
echo "Triggering BGP soft reset to exchange routes..."

KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- \
  vtysh -c 'clear bgp l2vpn evpn * soft' > /dev/null 2>&1

KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- \
  vtysh -c 'clear bgp l2vpn evpn * soft' > /dev/null 2>&1

# Wait for routes to be exchanged
sleep 10

#------------------------------------------------------------------------------
# Step 7: Verification
#------------------------------------------------------------------------------
echo "[7/7] Verifying EVPN L3VNI configuration..."
echo ""

echo "West Cluster - VRF Status:"
KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- \
  vtysh -c "show vrf vni" 2>/dev/null

echo ""
echo "West Cluster - BGP L2VPN EVPN Summary:"
KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- \
  vtysh -c "show bgp l2vpn evpn summary" 2>/dev/null | tail -5

echo ""
echo "West Cluster - VRF blue routes (should include East routes):"
KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- \
  vtysh -c "show bgp vrf blue ipv4 unicast" 2>/dev/null | grep ">" || echo "  (No routes yet)"

echo ""

#------------------------------------------------------------------------------
# Summary
#------------------------------------------------------------------------------
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ BGP EVPN L3VNI Configuration Complete                 ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Configuration Applied:"
echo "  ✓ VRF-to-VNI mapping (vrf blue vni $BLUE_L3VNI, vrf red vni $RED_L3VNI)"
echo "  ✓ Main BGP L2VPN EVPN with advertise-all-vni"
echo "  ✓ Per-VRF BGP instances with RD/RT"
echo "  ✓ Bridge interfaces for L3VNI (br-blue-l3, br-red-l3)"
echo "  ✓ Cross-cluster RT import configured"
echo ""
echo "Expected Results:"
echo "  - VRF state: Up (with RMAC populated)"
echo "  - EVPN routes: Being exchanged between clusters"
echo "  - Cross-cluster routes: Visible in VRF routing tables"
echo ""
echo "Verification Commands:"
echo "  # Check EVPN Type-5 routes:"
echo "  kubectl exec -n frr-k8s-system <frr-pod> -c frr -- vtysh -c 'show bgp l2vpn evpn'"
echo ""
echo "  # Check VRF routes:"
echo "  kubectl exec -n frr-k8s-system <frr-pod> -c frr -- vtysh -c 'show bgp vrf blue ipv4 unicast'"
echo ""
echo "  # Check VRF status:"
echo "  kubectl exec -n frr-k8s-system <frr-pod> -c frr -- vtysh -c 'show vrf vni'"
echo ""
echo "IMPORTANT: This configuration will be lost on pod restart unless persisted."
echo "Consider implementing a ConfigMap-based persistence mechanism."
echo ""
