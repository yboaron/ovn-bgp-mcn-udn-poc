# Multi-Cluster Services (MCS) PoC

Complete implementation of Multi-Cluster Services with CUDN support for OVN-Kubernetes.

## 🚀 Quick Start

**Deploy everything AND run all tests with one command:**
```bash
./deploy-mcs-e2e.sh
```

This single command deploys:
- Base infrastructure (Kind clusters + BGP/EVPN)
- MCS broker and member clusters
- Test service
- Runs E2E tests with connectivity verification

**Duration:** ~15-20 minutes

**Cleanup with one command:**
```bash
./cleanup-all.sh
```

See [QUICKSTART.md](QUICKSTART.md) for details.

## 📋 What This PoC Includes

### Control Plane ✅
- **Service Export**: Automatic export from source cluster to broker
- **Service Import**: Automatic import from broker to consuming clusters  
- **Broker Synchronization**: Real-time service discovery across clusters
- **OVN Load Balancers**: Automatic LB creation for imported services

### Data Plane ✅
- **BGP/EVPN L3VNI**: Inter-cluster routing with FRR
- **CUDN Support**: User-defined network isolation
- **Cross-cluster connectivity**: Pod-to-pod and service access

### Standard APIs ✅
- Uses **multicluster.x-k8s.io/v1alpha1** (KEP-1645)
- Compatible with Submariner and other MCS implementations
- Follows Kubernetes Multi-Cluster Services API specification

## 🏗️ Architecture

**Member Clusters:**
- Use standard `multicluster.x-k8s.io` API for ServiceExport/ServiceImport
- MCS controller watches local services and syncs with broker
- OVN creates load balancers for imported services
- **Per-cluster ClusterSetIP allocation**: Each cluster allocates its own ClusterSetIP from local service CIDR

**Broker Cluster:**
- Acts as central service registry (can be same as member cluster)
- Uses internal `broker.ovn.org` API for aggregation
- Stores ServiceExports from all clusters
- No IP allocation - each member cluster manages its own ClusterSetIPs

**Data Plane:**
- BGP peering between cluster gateways
- EVPN Type-5 routes for pod CIDR advertisement
- VRF per UDN network (L3VNI isolation)
- Direct pod-to-pod routing via BGP/EVPN (no proxying)

## 📁 Repository Structure

```
ovn-bgp-mcn-udn-poc/
├── deploy-mcs-e2e.sh          # One-command deployment ⭐
├── deploy-all.sh              # Base infrastructure only
├── cleanup-all.sh             # Remove everything
├── QUICKSTART.md              # Quick start guide
├── config.env                 # Configuration (OVNK_REPO_PATH)
├── scripts/
│   ├── 7-setup-mcs-broker.sh      # MCS broker setup
│   ├── 8-setup-mcs-members.sh     # MCS member clusters
│   └── test-mcs-blue-e2e.sh       # E2E test
└── docs/
    ├── MCS_SETUP_GUIDE.md         # Detailed setup
    ├── MCS_E2E_SUCCESS.md         # Implementation summary
    └── MCS_BROKER_AGENT_IMPLEMENTATION.md
```

## 🔧 Code Changes (ovn-kubernetes repo)

### Fixed Files
- `go-controller/pkg/clustermanager/mcs/importer.go` - Uses standard MCS API ✅
- `go-controller/pkg/clustermanager/broker/agent.go` - Added LocalMCSClient() ✅

### Key Commits
```
f3245fb Implement per-cluster ClusterSetIP allocation for MCS
efd779d Fix MCS importer to use standard multicluster.x-k8s.io API
135ac1b Fix EndpointSlice labels/annotations for CUDN services
```

## 🔑 Key Concepts

### ClusterSetIP Allocation

Per [MCS API KEP-1645](https://github.com/kubernetes/enhancements/tree/master/keps/sig-multicluster/1645-multi-cluster-services-api), ClusterSetIPs can be allocated either **clusterset-wide** (same IP everywhere) or **per-cluster** (different IP per cluster).

**This implementation uses per-cluster allocation:**

```
East Cluster:
  Service: test-service
  ClusterIP: 10.96.221.201 (auto-assigned from East's service CIDR)
  → This becomes East's ClusterSetIP

West Cluster:
  Service: test-service (if imported)
  ClusterIP: 10.97.105.33 (auto-assigned from West's service CIDR)
  → This becomes West's ClusterSetIP
```

**Benefits:**
- ✅ No centralized IP allocator needed
- ✅ No cross-cluster IP coordination
- ✅ Each cluster uses its existing service CIDR
- ✅ No ClusterIP validation issues
- ✅ Simpler implementation

**How it works:**
1. When importing a service, create a "mirror service" WITHOUT specifying `spec.clusterIP`
2. Kubernetes auto-assigns a ClusterIP from the local service CIDR (e.g., 10.96.0.0/16)
3. This ClusterIP is stored in `ServiceImport.Spec.IPs[]` as the ClusterSetIP
4. OVN load balancer uses this ClusterIP as the VIP, backends point to remote pod IPs

### Cross-Cluster Datapath (High Level)

```
┌─────────────────────────────────────────────────────────────┐
│ East Pod → West Service (Cross-Cluster Traffic Flow)       │
└─────────────────────────────────────────────────────────────┘

[East Cluster]
  Pod (10.51.3.5)
    │ HTTP GET http://10.96.221.201/
    ▼
  OVN Load Balancer
    VIP: 10.96.221.201 (ClusterSetIP)
    Backend: 10.50.2.4 (West pod IP from EndpointSlice)
    │ DNAT: 10.96.221.201 → 10.50.2.4
    ▼
  OVN Routing (VRF "blue")
    Route: 10.50.0.0/16 via gateway (learned via BGP EVPN)
    │
    ▼
  East Gateway Node
    VXLAN Encap (VNI 10000, L3VNI for blue network)
    Outer: 172.18.0.6 → 172.18.0.4 (underlay)
    Inner: 10.51.3.5 → 10.50.2.4 (overlay)
    │
    └──► [ Underlay Network - BGP/EVPN ] ──►

[West Cluster]
  West Gateway Node ◄───┘
    VXLAN Decap
    │
    ▼
  OVN Routing
    Local route: 10.50.0.0/16
    │
    ▼
  Pod (10.50.2.4)
    HTTP Response
```

**Key Points:**
- EndpointSlice contains **remote pod's CUDN IP** (10.50.2.4)
- OVN LB performs DNAT directly to remote pod IP
- No service proxying - direct pod-to-pod routing via BGP/EVPN
- BGP Type-5 routes advertise pod CIDR prefixes
- VRF isolation per UDN network (L3VNI)

See [MCS_DATAPATH.md](MCS_DATAPATH.md) for detailed 12-step packet flow.

## 🧪 Testing

### Automated E2E Test
```bash
./scripts/test-mcs-blue-e2e.sh
```

Tests:
- ✅ ServiceExport creation in West
- ✅ Broker synchronization
- ✅ ServiceImport creation in East  
- ✅ Service and EndpointSlice creation
- ✅ Cross-cluster HTTP connectivity

### Manual Testing
```bash
# Export a service from West
KUBECONFIG=kubeconfig-west kubectl apply -f - <<EOF
apiVersion: multicluster.x-k8s.io/v1alpha1
kind: ServiceExport
metadata:
  name: my-service
  namespace: blue
