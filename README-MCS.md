# Multi-Cluster Services (MCS) PoC

Complete implementation of Multi-Cluster Services with CUDN support for OVN-Kubernetes.

## 🚀 Quick Start

Deploy everything with one command:
```bash
./deploy-mcs-e2e.sh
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

**Broker Cluster:**
- Acts as central service registry (can be same as member cluster)
- Uses internal `broker.ovn.org` API for aggregation
- Stores ServiceExports from all clusters

**Data Plane:**
- BGP peering between cluster gateways
- EVPN Type-5 routes for pod CIDR advertisement
- VRF per UDN network (L3VNI isolation)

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
efd779d Fix MCS importer to use standard multicluster.x-k8s.io API
8dd7b17 Add ClusterSetIP allocation for Multi-Cluster Services
135ac1b Fix EndpointSlice labels/annotations for CUDN services
```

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
