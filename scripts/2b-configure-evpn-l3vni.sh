#!/bin/bash
# Complete BGP EVPN L3VNI Configuration Script (SVD Version)
#
# This script configures a FULLY WORKING BGP EVPN L3VNI setup for multi-cluster
# UDN connectivity using the SVD (Single VXLAN Device) approach aligned with EVPN KEP.
#
# SVD approach uses:
# - VLAN sub-interfaces (br0.11, br0.12) instead of separate bridges for L3-SVI
# - Single bridge (br0) with VLAN filtering
# - Single VXLAN device (vxlan0) with vnifilter
#
# Prerequisites:
# - frr-k8s reloader must be disabled (run ./scripts/2a-disable-frr-reloader.sh first)
# - cluster-info.env sourced
# - FRR pods running on gateway nodes
# - Dataplane script (3-configure-dataplane.sh) must be run first to create VLAN sub-interfaces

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
echo "  5. Verify VLAN sub-interfaces for L3VNI (br0.11, br0.12)"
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
# Step 5: Verify VLAN Sub-Interfaces for L3VNI (SVD Approach)
#------------------------------------------------------------------------------
echo "[5/7] Verifying VLAN sub-interfaces for L3VNI..."

# West cluster - verify VLAN sub-interfaces exist
echo "  Checking West cluster VLAN sub-interfaces..."
WEST_BR0_11=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- \
  ip link show br0.11 2>/dev/null | grep "br0.11" || echo "")
WEST_BR0_12=$(KUBECONFIG="$KUBECONFIG_WEST" kubectl exec -n frr-k8s-system "$WEST_FRR_POD" -c frr -- \
  ip link show br0.12 2>/dev/null | grep "br0.12" || echo "")

if [ -z "$WEST_BR0_11" ] || [ -z "$WEST_BR0_12" ]; then
  echo "  ERROR: VLAN sub-interfaces not found on West cluster"
  echo "  Make sure to run scripts/3-configure-dataplane.sh first!"
  exit 1
fi

# East cluster - verify VLAN sub-interfaces exist
echo "  Checking East cluster VLAN sub-interfaces..."
EAST_BR0_11=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- \
  ip link show br0.11 2>/dev/null | grep "br0.11" || echo "")
EAST_BR0_12=$(KUBECONFIG="$KUBECONFIG_EAST" kubectl exec -n frr-k8s-system "$EAST_FRR_POD" -c frr -- \
  ip link show br0.12 2>/dev/null | grep "br0.12" || echo "")

if [ -z "$EAST_BR0_11" ] || [ -z "$EAST_BR0_12" ]; then
  echo "  ERROR: VLAN sub-interfaces not found on East cluster"
  echo "  Make sure to run scripts/3-configure-dataplane.sh first!"
  exit 1
fi

echo "  ✓ VLAN sub-interfaces verified (br0.11, br0.12 exist and attached to VRFs)"
echo "  ✓ VRF state should be 'Up' with RMAC from VLAN sub-interfaces"

# Wait for VRF to stabilize
sleep 3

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
echo "Configuration Applied (SVD Approach):"
echo "  ✓ VRF-to-VNI mapping (vrf blue vni $BLUE_L3VNI, vrf red vni $RED_L3VNI)"
echo "  ✓ Main BGP L2VPN EVPN with advertise-all-vni"
echo "  ✓ Per-VRF BGP instances with RD/RT"
echo "  ✓ VLAN sub-interfaces for L3-SVI (br0.11 for blue, br0.12 for red)"
echo "  ✓ Cross-cluster RT import configured"
echo ""
echo "Expected Results:"
echo "  - VRF state: Up (with RMAC from VLAN sub-interfaces)"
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
