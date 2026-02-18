# MCS Testing Quick Start

## ✅ Infrastructure Ready

The BGP EVPN PoC deployment completed successfully with your **mcs-broker-agent-poc** OVN-Kubernetes branch.

### Cluster Information

```bash
# Source cluster environment
source /home/yboaron/prj/ovn-bgp-mcn-udn-poc/cluster-info.env
```

**West Cluster:** kind-west
- Kubeconfig: `/home/yboaron/prj/ovn-bgp-mcn-udn-poc/kubeconfig-west`
- Gateway: kind-west-worker (172.18.0.3)
- CUDNs: blue (10.50.0.0/16), red (10.60.0.0/16)

**East Cluster:** kind-east
- Kubeconfig: `/home/yboaron/prj/ovn-bgp-mcn-udn-poc/kubeconfig-east`
- Gateway: kind-east-worker (172.18.0.8)
- CUDNs: blue (10.51.0.0/16), red (10.61.0.0/16)

### OVN-Kubernetes Build

Both clusters are running images built from:
- Branch: **mcs-broker-agent-poc**
- Commit: **2acb055f0** (EndpointSlice labels fix)
- Image: `localhost/ovn-daemonset-fedora:dev`

### Verified Connectivity

✅ BGP EVPN L3VNI operational
✅ Pod-to-pod connectivity across clusters (blue CUDN)
✅ Gateway routing working
✅ Non-gateway routing working

**Test Pods:**
```bash
# West cluster (blue CUDN)
export KUBECONFIG=$KUBECONFIG_WEST
kubectl get pods -n blue

# East cluster (blue CUDN)
export KUBECONFIG=$KUBECONFIG_EAST
kubectl get pods -n blue
```

## 🎯 MCS Testing - Manual Setup

Follow these steps to test Multi-Cluster Service discovery:

### Step 1: Setup MCS Broker

Use **West cluster as broker**:

```bash
export BROKER_CONTEXT=kind-west
export BROKER_KUBECONFIG=$KUBECONFIG_WEST

# Apply broker CRDs and RBAC
kubectl --kubeconfig=$BROKER_KUBECONFIG apply -f /home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs/00-broker-crds.yaml
kubectl --kubeconfig=$BROKER_KUBECONFIG apply -f /home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs/10-broker-namespace.yaml
kubectl --kubeconfig=$BROKER_KUBECONFIG apply -f /home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs/11-broker-rbac.yaml

# Verify
kubectl --kubeconfig=$BROKER_KUBECONFIG get namespace ovn-kubernetes-broker
kubectl --kubeconfig=$BROKER_KUBECONFIG get crd | grep broker.ovn.org
```

### Step 2: Create Broker Tokens

```bash
cd /home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs

# Create tokens for both clusters
./create-broker-token.sh west broker-kubeconfig-west.yaml
./create-broker-token.sh east broker-kubeconfig-east.yaml

# Verify tokens created
ls -l broker-kubeconfig-*.yaml
```

### Step 3: Setup Member Clusters

```bash
# Apply MCS CRDs and configure broker access
./setup-member.sh kind-west broker-kubeconfig-west.yaml
./setup-member.sh kind-east broker-kubeconfig-east.yaml

# Verify MCS CRDs installed
kubectl --kubeconfig=$KUBECONFIG_WEST get crd | grep multicluster
kubectl --kubeconfig=$KUBECONFIG_EAST get crd | grep multicluster
```

### Step 4: Create CUDN for Demo Namespace

We'll use the existing `blue` CUDN, but we need to add a label selector for `tenant: demo`:

**Option A: Modify existing blue CUDN**

```bash
# Patch blue CUDN in West cluster to accept demo namespace
kubectl --kubeconfig=$KUBECONFIG_WEST patch clusteruserdefinednetwork blue --type=json -p='[
  {"op": "replace", "path": "/spec/namespaceSelector/matchLabels", "value": {"tenant": "demo"}}
]'

# Patch blue CUDN in East cluster
kubectl --kubeconfig=$KUBECONFIG_EAST patch clusteruserdefinednetwork blue --type=json -p='[
  {"op": "replace", "path": "/spec/namespaceSelector/matchLabels", "value": {"tenant": "demo"}}
]'
```

**Option B: Create new cudn_green** (recommended for testing)

```bash
# Create cudn_green in West cluster
kubectl --kubeconfig=$KUBECONFIG_WEST apply -f - <<EOF
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn_green
spec:
  namespaceSelector:
    matchLabels:
      tenant: green
  network:
    topology: Layer3
    transport: EVPN
    layer3:
      role: Primary
      subnets:
      - cidr: 10.70.0.0/16
        hostSubnet: /24
    evpn:
      vtep: vtep-external
      ipVRF:
        vni: 30000
        routeTarget: "65000:300"
EOF

# Create cudn_green in East cluster (different subnet!)
kubectl --kubeconfig=$KUBECONFIG_EAST apply -f - <<EOF
apiVersion: k8s.ovn.org/v1
kind: ClusterUserDefinedNetwork
metadata:
  name: cudn_green
spec:
  namespaceSelector:
    matchLabels:
      tenant: green
  network:
    topology: Layer3
    transport: EVPN
    layer3:
      role: Primary
      subnets:
      - cidr: 10.71.0.0/16
        hostSubnet: /24
    evpn:
      vtep: vtep-external
      ipVRF:
        vni: 30000
        routeTarget: "65000:300"
EOF

# Verify CUDN created
kubectl --kubeconfig=$KUBECONFIG_WEST get clusteruserdefinednetwork cudn_green
kubectl --kubeconfig=$KUBECONFIG_EAST get clusteruserdefinednetwork cudn_green
```

### Step 5: Deploy Test Service in West Cluster

```bash
# Deploy nginx service with ServiceExport
kubectl --kubeconfig=$KUBECONFIG_WEST apply -f /home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs/examples/nginx-service-export.yaml

# Wait for pod to be ready
kubectl --kubeconfig=$KUBECONFIG_WEST wait --for=condition=Ready pod/nginx -n demo --timeout=60s

# Verify service is running
kubectl --kubeconfig=$KUBECONFIG_WEST get pods,svc,serviceexport -n demo
```

### Step 6: Verify Service and Endpoints

```bash
# Get nginx pod IP (should be from cudn_green subnet: 10.70.x.x)
NGINX_IP=$(kubectl --kubeconfig=$KUBECONFIG_WEST get pod nginx -n demo -o jsonpath='{.status.podIP}')
echo "Nginx pod IP: $NGINX_IP"

# Check service endpoints
kubectl --kubeconfig=$KUBECONFIG_WEST get endpoints nginx -n demo -o yaml

# Check EndpointSlice (should have correct labels/annotations)
kubectl --kubeconfig=$KUBECONFIG_WEST get endpointslices -n demo -o yaml | grep -A 10 "labels:"
kubectl --kubeconfig=$KUBECONFIG_WEST get endpointslices -n demo -o yaml | grep -A 3 "annotations:"
```

**Expected EndpointSlice labels/annotations:**
- Label: `k8s.ovn.org/service-name: nginx`
- Annotation: `k8s.ovn.org/endpointslice-network: cudn_green`

### Step 7: Test Cross-Cluster Pod Connectivity (BGP EVPN)

Before testing MCS, verify BGP EVPN provides pod-to-pod connectivity:

```bash
# Deploy test pod in East cluster
kubectl --kubeconfig=$KUBECONFIG_EAST apply -f /home/yboaron/prj/ovn-kubernetes/go-controller/deploy/mcs/examples/test-client.yaml

# Wait for pod
kubectl --kubeconfig=$KUBECONFIG_EAST wait --for=condition=Ready pod/test-client -n demo --timeout=60s

# Test direct pod-to-pod connectivity via BGP EVPN
kubectl --kubeconfig=$KUBECONFIG_EAST exec -n demo test-client -- ping -c 3 $NGINX_IP
kubectl --kubeconfig=$KUBECONFIG_EAST exec -n demo test-client -- curl -s http://$NGINX_IP
```

**This should work!** It proves BGP EVPN provides L3 reachability between pods on the same CUDN.

## 📊 What Works Now vs TODO

### ✅ Works Now (Without Controller)

1. **Infrastructure**: Both clusters running with MCS-enabled OVN-K build
2. **BGP EVPN**: Pod-to-pod L3 connectivity on same CUDN
3. **MCS CRDs**: Broker and member cluster CRDs installed
4. **Services datapath**: Local services work, EndpointSlice mirroring for CUDN
5. **Manual verification**: Can verify all components are in place

### 🔧 TODO (Requires Controller Integration)

1. **Automated sync**: ServiceExport → Broker → ServiceImport
2. **ClusterInfo publishing**: CUDN network information to broker
3. **Remote EndpointSlice creation**: Automated creation in importing cluster
4. **Multi-cluster service access**: Via ClusterSetIP

## 🐛 Troubleshooting

### Check OVN-K Logs

```bash
# Check ovnkube-cluster-manager logs (where MCS controller will run)
kubectl --kubeconfig=$KUBECONFIG_WEST logs -n ovn-kubernetes \
  -l name=ovnkube-cluster-manager --tail=100

# Check for MCS-related messages (when controller is integrated)
kubectl --kubeconfig=$KUBECONFIG_WEST logs -n ovn-kubernetes \
  -l name=ovnkube-cluster-manager --tail=100 | grep -i mcs
```

### Verify CUDNs

```bash
# List CUDNs
kubectl --kubeconfig=$KUBECONFIG_WEST get clusteruserdefinednetwork

# Check CUDN details
kubectl --kubeconfig=$KUBECONFIG_WEST get clusteruserdefinednetwork cudn_green -o yaml
```

### Check BGP EVPN Status

```bash
# Get FRR pod on gateway node
FRR_POD=$(kubectl --kubeconfig=$KUBECONFIG_WEST get pods -n frr-k8s-system \
  -l app=frr-k8s --field-selector spec.nodeName=$WEST_GATEWAY_NODE -o name | head -1)

# Check BGP session
kubectl --kubeconfig=$KUBECONFIG_WEST exec -n frr-k8s-system $FRR_POD \
  -c frr -- vtysh -c 'show bgp summary'

# Check EVPN routes
kubectl --kubeconfig=$KUBECONFIG_WEST exec -n frr-k8s-system $FRR_POD \
  -c frr -- vtysh -c 'show bgp l2vpn evpn route type prefix'
```

## 📚 Documentation

- **Full Setup Guide**: `/home/yboaron/prj/ovn-kubernetes/go-controller/MCS_POC_SETUP.md`
- **Architecture Doc**: `/home/yboaron/prj/ovn-kubernetes/go-controller/MCS_POC_ARCHITECTURE.md`
- **BGP PoC README**: `/home/yboaron/prj/ovn-bgp-mcn-udn-poc/README.md`

## 🧹 Cleanup

To tear down the environment:

```bash
cd /home/yboaron/prj/ovn-bgp-mcn-udn-poc
./cleanup-all.sh
```

## 🚀 Next Steps

1. **Verify infrastructure** - Complete steps 1-7 above
2. **Integrate MCS controller** - Wire MCS handler into ovnkube-cluster-manager
3. **Test automated sync** - Verify ServiceExport → Broker → ServiceImport flow
4. **Fix bugs** - Debug any issues discovered during testing
5. **Automate tests** - Create scripts for automated E2E testing in PoC repo
