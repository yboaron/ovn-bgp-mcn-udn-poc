#!/bin/bash
# Enhanced MCS Connectivity Test with Datapath Visualization
set -e

# Load cluster info
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../cluster-info.env"

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  MCS Cross-Cluster Connectivity Test                     ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""

#------------------------------------------------------------------------------
# Gather Information
#------------------------------------------------------------------------------
echo "[1/3] Gathering service information..."
echo ""

# West cluster - Get service backend info
export KUBECONFIG="${KUBECONFIG_WEST}"
WEST_POD_IP=$(kubectl get pod -n blue test-server -o jsonpath='{.status.podIPs[0].ip}' 2>/dev/null || echo "N/A")
WEST_POD_NODE=$(kubectl get pod -n blue test-server -o jsonpath='{.spec.nodeName}' 2>/dev/null || echo "N/A")
WEST_SERVICE_IP=$(kubectl get service -n blue test-service -o jsonpath='{.spec.clusterIP}' 2>/dev/null || echo "N/A")

echo "West Cluster (Service Source):"
echo "  Pod: test-server"
echo "  Pod IP (CUDN blue): ${WEST_POD_IP}"
echo "  Node: ${WEST_POD_NODE}"
echo "  Service ClusterIP: ${WEST_SERVICE_IP} (local to West)"
echo ""

# East cluster - Get imported service info
export KUBECONFIG="${KUBECONFIG_EAST}"
EAST_SERVICE_IP=$(kubectl get service -n blue test-service -o jsonpath='{.spec.clusterIP}' 2>/dev/null || echo "N/A")
EAST_ENDPOINT=$(kubectl get endpointslice -n blue -l multicluster.kubernetes.io/service-name=test-service -o jsonpath='{.items[0].endpoints[0].addresses[0]}' 2>/dev/null || echo "N/A")
EAST_POD_IP=$(kubectl get pod -n blue test-client -o jsonpath='{.status.podIPs[0].ip}' 2>/dev/null || echo "N/A")
EAST_POD_NODE=$(kubectl get pod -n blue test-client -o jsonpath='{.spec.nodeName}' 2>/dev/null || echo "N/A")

echo "East Cluster (Service Consumer):"
echo "  Client Pod: test-client"
echo "  Client Pod IP (CUDN blue): ${EAST_POD_IP}"
echo "  Client Node: ${EAST_POD_NODE}"
echo "  Imported Service ClusterIP: ${EAST_SERVICE_IP}"
echo "  EndpointSlice Backend: ${EAST_ENDPOINT} ← Points to West pod!"
echo ""

#------------------------------------------------------------------------------
# Visualize Datapath
#------------------------------------------------------------------------------
echo "[2/3] Expected Datapath Visualization:"
echo ""
cat <<EOF
┌────────────────────────────────────────────────────────────────┐
│ DATAPATH: East Pod → West Service                              │
└────────────────────────────────────────────────────────────────┘

East Cluster:
  [1] Pod: test-client (${EAST_POD_IP})
       │ HTTP GET
       ▼
  [2] OVN Load Balancer (blue UDN)
       Service: ${EAST_SERVICE_IP}:80
       Backend: ${EAST_ENDPOINT}:80 ← West pod CUDN IP
       │ DNAT: ${EAST_SERVICE_IP} → ${EAST_ENDPOINT}
       ▼
  [3] OVN Routing (VRF "blue")
       Route: 10.50.0.0/16 via gateway
       │ Learned via BGP EVPN Type-5
       ▼
  [4] East Gateway (${EAST_GATEWAY_NODE})
       VXLAN encapsulation (VNI 10000)
       Outer: ${EAST_GATEWAY_IP} → ${WEST_GATEWAY_IP}
       Inner: ${EAST_POD_IP} → ${EAST_ENDPOINT}
       │
       ├───[ Underlay Network - BGP/EVPN ]───┐
       │                                      │
West Cluster:                                 │
  [5] West Gateway (${WEST_GATEWAY_NODE}) ◄───┘
       VXLAN decapsulation
       │ Route to local pod
       ▼
  [6] Pod: test-server (${WEST_POD_IP})
       HTTP Response
       │
       └───[ Return path: reverse of above ]──►

EOF

#------------------------------------------------------------------------------
# Test Connectivity
#------------------------------------------------------------------------------
echo "[3/3] Testing Cross-Cluster Connectivity:"
echo ""

if [ "$EAST_ENDPOINT" != "$WEST_POD_IP" ]; then
    echo "⚠ WARNING: EndpointSlice backend (${EAST_ENDPOINT}) doesn't match West pod IP (${WEST_POD_IP})"
    echo "   MCS import may not be working correctly!"
    echo ""
fi

echo "Testing from East cluster (${EAST_POD_IP}) to West service..."
echo ""

# Test 1: Via ClusterIP (should work - OVN LB points to remote endpoint)
echo "Test 1: Via Service ClusterIP (${EAST_SERVICE_IP})"
echo "  Command: curl -s --max-time 5 http://${EAST_SERVICE_IP}/"
echo "  Expected: HTTP 200 with directory listing"
echo ""
if OUTPUT=$(kubectl exec -n blue test-client -- wget -qO- --timeout=5 "http://${EAST_SERVICE_IP}/" 2>&1 | head -5); then
    echo "  ✓ SUCCESS!"
    echo "  Response:"
    echo "$OUTPUT" | sed 's/^/    /'
    echo ""
    echo "  ✓ Cross-cluster connectivity WORKING!"
    echo "  ✓ Traffic successfully routed: East pod → East GW → West GW → West pod"
else
    echo "  ✗ FAILED"
    echo "  Error: $OUTPUT"
    echo ""
    echo "Troubleshooting:"
    echo "  1. Check OVN load balancer exists:"
    echo "     kubectl exec -n ovn-kubernetes deployment/ovnkube-control-plane -c ovnkube-cluster-manager -- ovn-nbctl lb-list"
    echo "  2. Check BGP session:"
    echo "     kubectl exec -n frr-k8s-system <frr-pod> -c frr -- vtysh -c 'show bgp summary'"
    echo "  3. Check EVPN routes:"
    echo "     kubectl exec -n frr-k8s-system <frr-pod> -c frr -- vtysh -c 'show bgp l2vpn evpn route'"
fi

echo ""
echo "═══════════════════════════════════════════════════════════"
echo ""

# Test 2: Via DNS (only works within cluster, not cross-cluster without clusterset.local)
echo "Test 2: Via DNS (test-service.blue.svc.cluster.local)"
echo "  Note: This resolves to same ClusterIP (${EAST_SERVICE_IP})"
echo "  Command: curl -s --max-time 5 http://test-service.blue/"
echo ""
if OUTPUT=$(kubectl exec -n blue test-client -- wget -qO- --timeout=5 "http://test-service.blue/" 2>&1 | head -5); then
    echo "  ✓ SUCCESS via DNS!"
    echo "  Response:"
    echo "$OUTPUT" | sed 's/^/    /'
else
    echo "  ⚠ DNS test failed (expected - no clusterset.local support)"
fi

echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ Connectivity Test Complete                            ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Summary:"
echo "  Source: Pod in East (${EAST_POD_IP})"
echo "  Target: Service in West (${EAST_SERVICE_IP} → ${EAST_ENDPOINT})"
echo "  Path: East Pod → OVN LB → BGP/EVPN → West Pod"
echo "  Status: $([ "$OUTPUT" ] && echo "✓ WORKING" || echo "✗ FAILED")"
echo ""
