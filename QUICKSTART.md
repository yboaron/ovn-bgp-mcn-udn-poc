# MCS PoC - Quick Start Guide

## One-Command Deployment

**Deploy everything AND run all tests:**
```bash
./deploy-mcs-e2e.sh
```

This single command will:
1. ✅ Create Kind clusters (West + East) with custom OVN-Kubernetes
2. ✅ Setup BGP/EVPN L3VNI for inter-cluster routing
3. ✅ Configure MCS broker on West cluster
4. ✅ Setup MCS member clusters
5. ✅ Deploy test service and verify E2E connectivity
6. ✅ Run enhanced connectivity test with datapath visualization

**Duration:** ~15-20 minutes (depending on your machine)

**Cleanup everything:**
```bash
./cleanup-all.sh
```

This removes all Kind clusters, kubeconfigs, and generated files.

## Prerequisites

1. **Docker** installed and running
2. **OVN-Kubernetes** repository with MCS changes at `/home/yboaron/prj/ovn-kubernetes/`
3. **config.env** configured:
   ```bash
   export OVNK_REPO_PATH="/home/yboaron/prj/ovn-kubernetes"
   ```

## What You'll Get

After successful deployment:

### Infrastructure
- **2 Kind clusters**: `kind-west` and `kind-east`
- **BGP/EVPN**: Inter-cluster L3 routing with FRR
- **UDNs**: Blue and Red user-defined networks
- **Pod-to-pod connectivity**: Cross-cluster via EVPN Type-5 routes

### MCS Components
- **Broker**: West cluster acts as service registry
- **ServiceExport**: West exports services to broker
- **ServiceImport**: East imports services from broker
- **Cross-cluster services**: Access West services from East via ClusterIP
- **Per-cluster ClusterSetIP**: Each cluster allocates its own ClusterSetIP from local service CIDR

### How ClusterSetIP Works

**Per-cluster allocation model** (simpler, no centralized IP management):
1. East imports a service from West
2. East creates a "mirror service" (Service without selector)
3. Kubernetes auto-assigns ClusterIP from East's service CIDR (e.g., 10.96.221.201)
4. This ClusterIP becomes East's ClusterSetIP (stored in ServiceImport.Spec.IPs)
5. OVN load balancer: VIP=ClusterSetIP, Backend=remote pod IP (from EndpointSlice)
6. Traffic: `East Pod → 10.96.221.201 → OVN LB DNAT → 10.50.2.4 (West pod) → BGP/EVPN → West`

See [README-MCS.md](README-MCS.md) for architecture details and [MCS_DATAPATH.md](MCS_DATAPATH.md) for complete packet flow.

## Quick Tests

### 1. Check MCS is working
```bash
# Check ServiceExport in West
KUBECONFIG=kubeconfig-west kubectl get serviceexports -n blue

# Check ServiceImport in East
KUBECONFIG=kubeconfig-east kubectl get serviceimports -n blue
```

### 2. Test cross-cluster connectivity
```bash
# Access West service from East cluster
KUBECONFIG=kubeconfig-east kubectl exec -n blue test-client -- wget -O- http://test-service/
```

### 3. Check BGP sessions
```bash
# West cluster
KUBECONFIG=kubeconfig-west kubectl exec -n frr-k8s-system \
  $(kubectl get pods -n frr-k8s-system -l app=frr-k8s -o name | head -1) \
  -c frr -- vtysh -c 'show bgp summary'
```

## Manual Step-by-Step Deployment

If you prefer to run steps individually:

```bash
# 1. Base infrastructure (11 steps)
./deploy-all.sh

# 2. MCS broker
./scripts/7-setup-mcs-broker.sh

# 3. MCS member clusters
./scripts/8-setup-mcs-members.sh

# 4. E2E test
./scripts/test-mcs-blue-e2e.sh
```

## Cleanup

Remove everything:
```bash
./cleanup-all.sh
```

This will delete:
- Kind clusters
- Generated kubeconfig files
- MCS temporary files

## Troubleshooting

### Check MCS Controller Logs

**West cluster (exporter):**
```bash
KUBECONFIG=kubeconfig-west kubectl logs -n ovn-kubernetes \
  deployment/ovnkube-control-plane -c ovnkube-cluster-manager | grep MCS
```

**East cluster (importer):**
```bash
KUBECONFIG=kubeconfig-east kubectl logs -n ovn-kubernetes \
  deployment/ovnkube-control-plane -c ovnkube-cluster-manager | grep MCS
```

### Check Broker Resources

```bash
KUBECONFIG=kubeconfig-west kubectl get serviceexports -n ovn-kubernetes-broker
```

### Verify OVN Load Balancers

```bash
KUBECONFIG=kubeconfig-east kubectl exec -n ovn-kubernetes \
  deployment/ovnkube-control-plane -c ovnkube-cluster-manager -- \
  ovn-nbctl --no-leader-only lb-list
```

### Check BGP/EVPN Status

```bash
# BGP sessions
KUBECONFIG=kubeconfig-west kubectl exec -n frr-k8s-system \
  $(kubectl get pods -n frr-k8s-system -l app=frr-k8s --field-selector spec.nodeName=kind-west-worker -o name) \
  -c frr -- vtysh -c 'show bgp l2vpn evpn summary'

# VRF routes
KUBECONFIG=kubeconfig-west kubectl exec -n frr-k8s-system \
  $(kubectl get pods -n frr-k8s-system -l app=frr-k8s --field-selector spec.nodeName=kind-west-worker -o name) \
  -c frr -- vtysh -c 'show bgp vrf blue ipv4 unicast'
```

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                    CONTROL PLANE                             │
├─────────────────────────────────────────────────────────────┤
│                                                               │
│  West Cluster        Broker           East Cluster           │
│  (Exporter)       (Registry)          (Importer)             │
│                                                               │
│  ServiceExport ──> ServiceExport ──> ServiceImport           │
│  blue/test-svc    (broker NS)       blue/test-svc           │
│                                                               │
│  Pod: 10.50.x.x                      Service: 10.96.x.x      │
│                                      EndpointSlice:          │
│                                        - 10.50.x.x           │
│                                                               │
└─────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────┐
│                      DATA PLANE                              │
├─────────────────────────────────────────────────────────────┤
│                                                               │
│  West Cluster     BGP/EVPN L3VNI      East Cluster           │
│  ─────────────   ═════════════════   ──────────────          │
│                                                               │
│  Pod: 10.50.x.x    BGP AS 65001       Pod: 10.51.x.x         │
│  (CUDN blue)       EVPN Type-5        (CUDN blue)            │
│                    L3VNI: 10000                              │
│  FRR Gateway   ◄──────────────────►   FRR Gateway            │
│  kind-west-worker                     kind-east-worker       │
│                                                               │
└─────────────────────────────────────────────────────────────┘
```

## Next Steps

- **Add more services**: Export additional services from either cluster
- **Test failover**: Scale down pods and watch MCS adjust
- **Multi-cluster**: Add a third cluster to the setup
- **Custom networks**: Export services on different UDNs (red network)

## References

- [MCS Setup Guide](MCS_SETUP_GUIDE.md) - Detailed manual setup
- [MCS E2E Success](MCS_E2E_SUCCESS.md) - Implementation details
- [Submariner MCS](https://github.com/submariner-io/submariner) - Reference implementation
- [KEP-1645](https://github.com/kubernetes/enhancements/tree/master/keps/sig-multicluster/1645-multi-cluster-services-api) - Multi-Cluster Services API
