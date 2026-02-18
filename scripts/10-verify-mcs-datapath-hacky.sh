#!/bin/bash
set -e

# Load cluster info
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../cluster-info.env"

echo "=== Hacky MCS Datapath Verification ==="
echo "This script manually creates ServiceImport to verify the datapath works"
echo ""

echo "Step 1: Verify nginx service exists in West cluster..."
export KUBECONFIG="${KUBECONFIG_WEST}"

if ! kubectl get svc nginx -n demo &>/dev/null; then
    echo "Error: nginx service not found in West cluster!"
    echo "Run ./scripts/9-test-mcs-service.sh first"
    exit 1
fi

NGINX_IP=$(kubectl get pod nginx -n demo -o jsonpath='{.status.podIP}')
echo "✓ Nginx pod IP in West: ${NGINX_IP}"

# Get the CUDN network name
CUDN_NETWORK=$(kubectl get endpointslices -n demo -o jsonpath='{.items[0].metadata.annotations.k8s\.ovn\.org/endpointslice-network}')
echo "✓ CUDN network: ${CUDN_NETWORK}"

echo ""
echo "Step 2: Creating demo namespace in East cluster..."
export KUBECONFIG="${KUBECONFIG_EAST}"

kubectl create namespace demo --dry-run=client -o yaml | kubectl apply -f -
kubectl label namespace demo tenant=blue --overwrite

echo ""
echo "Step 3: Creating Service with ClusterSetIP in East cluster..."

# Create a service with a fixed ClusterSetIP
cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Service
metadata:
  name: nginx-imported
  namespace: demo
spec:
  type: ClusterIP
  clusterIP: 10.96.100.100
  ports:
  - name: http
    port: 80
    protocol: TCP
    targetPort: 80
  sessionAffinity: None
EOF

echo "✓ Service created with ClusterSetIP: 10.96.100.100"

echo ""
echo "Step 4: Creating EndpointSlice pointing to West nginx pod..."

# Create EndpointSlice with the remote pod IP
cat <<EOF | kubectl apply -f -
apiVersion: discovery.k8s.io/v1
kind: EndpointSlice
metadata:
  name: nginx-imported-remote
  namespace: demo
  labels:
    k8s.ovn.org/service-name: nginx-imported
    kubernetes.io/service-name: nginx-imported
    endpointslice.kubernetes.io/managed-by: ovn-k8s-mcs-controller
  annotations:
    k8s.ovn.org/endpointslice-network: ${CUDN_NETWORK}
addressType: IPv4
endpoints:
- addresses:
  - ${NGINX_IP}
  conditions:
    ready: true
ports:
- name: http
  port: 80
  protocol: TCP
EOF

echo "✓ EndpointSlice created pointing to ${NGINX_IP}"

echo ""
echo "Step 5: Waiting for OVN LB to be created..."
sleep 5

echo ""
echo "Step 6: Checking OVN Load Balancer..."
POD=$(kubectl get pods -n ovn-kubernetes -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}')
echo "Checking OVN LB on pod: $POD"

kubectl exec -n ovn-kubernetes "$POD" -- ovn-nbctl --no-leader-only find load_balancer name~nginx-imported || echo "LB not found yet"

echo ""
echo "Step 7: Deploying test client pod in East cluster..."

cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: test-client
  namespace: demo
  labels:
    app: test-client
  annotations:
    k8s.ovn.org/networks: '{"default":{"role":"infrastructure-locked"},"blue":{"role":"primary"}}'
spec:
  containers:
  - name: alpine
    image: alpine
    command: ["sleep", "infinity"]
  restartPolicy: Always
EOF

echo "Waiting for test client pod to be ready..."
kubectl wait --for=condition=Ready pod/test-client -n demo --timeout=60s

TEST_CLIENT_IP=$(kubectl get pod test-client -n demo -o jsonpath='{.status.podIP}')
echo "✓ Test client pod IP: ${TEST_CLIENT_IP}"

echo ""
echo "Step 8: Testing connectivity from East pod to West service..."

echo ""
echo "Test 1: Ping nginx pod directly (BGP EVPN L3 connectivity)..."
kubectl exec -n demo test-client -- ping -c 3 ${NGINX_IP} || echo "Direct ping failed"

echo ""
echo "Test 2: HTTP to ClusterSetIP (via OVN LB)..."
kubectl exec -n demo test-client -- wget -qO- --timeout=5 http://10.96.100.100 || echo "ClusterSetIP access failed"

echo ""
echo "Test 3: HTTP to nginx pod IP directly..."
kubectl exec -n demo test-client -- wget -qO- --timeout=5 http://${NGINX_IP} || echo "Direct HTTP failed"

echo ""
echo "=== Verification Summary ==="
echo "West Cluster:"
echo "  - Nginx pod IP: ${NGINX_IP}"
echo "  - CUDN network: ${CUDN_NETWORK}"
echo ""
echo "East Cluster:"
echo "  - Service ClusterSetIP: 10.96.100.100"
echo "  - EndpointSlice pointing to: ${NGINX_IP}"
echo "  - Test client pod IP: ${TEST_CLIENT_IP}"
echo ""
echo "If connectivity tests passed:"
echo "  ✓ BGP EVPN L3 routing works (pod-to-pod)"
echo "  ✓ OVN LB with CUDN EndpointSlice works"
echo "  ✓ MCS datapath is functional!"
echo ""
echo "Next: Check if MCS controller auto-syncs by checking:"
echo "  KUBECONFIG=${KUBECONFIG_WEST} kubectl logs -n ovn-kubernetes -l name=ovnkube-control-plane -c ovnkube-cluster-manager | grep -i sync"
