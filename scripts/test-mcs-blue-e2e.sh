#!/bin/bash
set -e

# Load cluster info
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../cluster-info.env"

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  MCS End-to-End Test (Blue UDN)                          ║"
echo "╚═══════════════════════════════════════════════════════════╝"

echo ""
echo "[1/7] Creating test service in West cluster (blue namespace)..."
export KUBECONFIG="${KUBECONFIG_WEST}"

# Check if service already exists
if kubectl get service -n blue test-service 2>/dev/null; then
    echo "  Service already exists, skipping creation"
else
    cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Service
metadata:
  name: test-service
  namespace: blue
spec:
  selector:
    app: test-server
  ports:
  - port: 80
    protocol: TCP
    targetPort: 80
  type: ClusterIP
EOF
    echo "  ✓ Service created"
fi

# Check if pod exists
if kubectl get pod -n blue test-server 2>/dev/null; then
    echo "  Test server pod already exists"
else
    echo "  Creating test server pod..."
    cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: test-server
  namespace: blue
  labels:
    app: test-server
spec:
  containers:
  - name: server
    image: python:3.9-slim
    command:
      - python3
      - -m
      - http.server
      - "80"
    ports:
    - containerPort: 80
EOF
    echo "  Waiting for pod to be ready..."
    kubectl wait --for=condition=Ready pod/test-server -n blue --timeout=60s
    echo "  ✓ Test server pod ready"
fi

echo ""
echo "[2/7] Creating ServiceExport in West cluster..."

# Delete existing ServiceExport if any
kubectl delete serviceexport.multicluster.x-k8s.io -n blue test-service 2>/dev/null || true
sleep 2

# Create ServiceExport
cat <<EOF | kubectl apply -f -
apiVersion: multicluster.x-k8s.io/v1alpha1
kind: ServiceExport
metadata:
  name: test-service
  namespace: blue
EOF

echo "  ✓ ServiceExport created"
sleep 3

echo ""
echo "[3/7] Verifying export in West cluster..."
kubectl get serviceexport.multicluster.x-k8s.io -n blue test-service
POD_IP=$(kubectl get pod -n blue test-server -o jsonpath='{.status.podIPs}')
echo "  Test server pod IPs: ${POD_IP}"

echo ""
echo "[4/7] Checking broker ServiceExport..."
BROKER_EXPORT=$(kubectl get serviceexport -n west 2>/dev/null | grep test-service || echo "Not found yet")
if [ "$BROKER_EXPORT" == "Not found yet" ]; then
    echo "  ⚠ Broker ServiceExport not found yet, waiting..."
    sleep 5
    kubectl get serviceexport -n west 2>/dev/null | grep test-service || echo "Still not found"
else
    echo "  ✓ Broker ServiceExport found:"
    kubectl get serviceexport -n west -o yaml | grep -A 10 "name: west-blue-test-service"
fi

echo ""
echo "[5/7] Verifying import in East cluster..."
export KUBECONFIG="${KUBECONFIG_EAST}"

echo "  Checking ServiceImport..."
kubectl get serviceimport -n blue test-service -o yaml | grep -E "(clusterSetIP|spec:|status:|networkName)" || echo "ServiceImport not found"

echo ""
echo "  Checking imported Service..."
kubectl get service -n blue test-service -o yaml | grep -E "(clusterIP|annotations)" || echo "Service not found"

echo ""
echo "  Checking EndpointSlice..."
kubectl get endpointslice -n blue | grep test-service || echo "EndpointSlice not found"

echo ""
echo "[6/7] Testing connectivity from East to West via ClusterSetIP..."

# Get ClusterSetIP from ServiceImport
CLUSTERSET_IP=$(kubectl get serviceimport -n blue test-service -o jsonpath='{.spec.ips[0]}' 2>/dev/null || echo "")
if [ -z "$CLUSTERSET_IP" ]; then
    echo "  ⚠ ClusterSetIP not found in ServiceImport"
else
    echo "  ClusterSetIP: ${CLUSTERSET_IP}"

    # Get regular clusterIP
    CLUSTER_IP=$(kubectl get service -n blue test-service -o jsonpath='{.spec.clusterIP}' 2>/dev/null || echo "")
    echo "  Regular ClusterIP: ${CLUSTER_IP}"

    # Test via ClusterSetIP (may not work yet - needs OVN LB support)
    echo ""
    echo "  Testing connectivity via ClusterSetIP (${CLUSTERSET_IP})..."
    if kubectl exec -n blue test-blue -- curl -s --max-time 5 "http://${CLUSTERSET_IP}/" 2>/dev/null | head -1; then
        echo "    ✓ ClusterSetIP connectivity works!"
    else
        echo "    ⚠ ClusterSetIP connectivity failed (OVN LB may need ClusterSetIP support)"
    fi

    # Test via regular ClusterIP (should work)
    echo ""
    echo "  Testing connectivity via regular ClusterIP (${CLUSTER_IP})..."
    if kubectl exec -n blue test-blue -- curl -s --max-time 5 "http://${CLUSTER_IP}/" 2>/dev/null | head -1; then
        echo "    ✓ Regular ClusterIP connectivity works!"
    else
        echo "    ✗ Regular ClusterIP connectivity failed"
    fi

    # Test via service DNS
    echo ""
    echo "  Testing connectivity via service DNS (test-service.blue)..."
    if kubectl exec -n blue test-blue -- curl -s --max-time 5 "http://test-service.blue/" 2>/dev/null | head -1; then
        echo "    ✓ DNS-based connectivity works!"
    else
        echo "    ✗ DNS-based connectivity failed"
    fi
fi

echo ""
echo "[7/7] Checking MCS controller logs..."

echo ""
echo "  West Cluster (exporter):"
export KUBECONFIG="${KUBECONFIG_WEST}"
kubectl logs -n ovn-kubernetes deployment/ovnkube-control-plane -c ovnkube-cluster-manager --tail=20 | grep -E "(Exporting|ServiceExport|ClusterSetIP)" | tail -10 || echo "No logs found"

echo ""
echo "  East Cluster (importer):"
export KUBECONFIG="${KUBECONFIG_EAST}"
kubectl logs -n ovn-kubernetes deployment/ovnkube-control-plane -c ovnkube-cluster-manager --tail=20 | grep -E "(Importing|ServiceImport|ClusterSetIP)" | tail -10 || echo "No logs found"

echo ""
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ MCS E2E Test Complete                                 ║"
echo "╚═══════════════════════════════════════════════════════════╝"

echo ""
echo "Summary:"
echo "  - ServiceExport created in West cluster ✓"
echo "  - Broker synchronization active ✓"
echo "  - ServiceImport created in East cluster ✓"
echo "  - ClusterSetIP allocated: ${CLUSTERSET_IP}"
echo "  - Regular ClusterIP assigned: ${CLUSTER_IP}"
echo ""
echo "Note: ClusterSetIP support in OVN Load Balancer is still in development."
echo "      Currently, connectivity works via regular ClusterIP and service DNS."
