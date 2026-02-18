# MCS Data Plane Status and Next Steps

## Current Status Summary

### ✅ Control Plane - FULLY WORKING

The Multi-Cluster Services (MCS) **control plane** is fully functional:

1. **Service Export** (West → Broker)
   - ServiceExport created in West cluster
   - Endpoints collected from CUDN mirrored EndpointSlices
   - Published to broker with full metadata and pod IPs
   - Status subresource correctly updated

2. **Service Import** (Broker → East)
   - ServiceImport created in East cluster
   - Derived Service created with ClusterIP `10.96.123.146`
   - EndpointSlice created with remote endpoint `10.50.1.5` from West cluster
   - All resources have correct CUDN labels and annotations

3. **OVN Load Balancer Integration**
   - Service controller successfully processed imported service
   - OVN load balancer created: `cluster_udn_blue_Service_blue/test-service`
   - VIP: `10.96.123.146:80`
   - Backend: `10.50.1.5:80` (remote pod from West cluster)
   - Load balancer attached to CUDN logical switches

4. **Routing Configuration**
   - Routes configured for remote cluster CIDR: `10.50.0.0/16 via 100.65.0.2`
   - Pod routing table includes service CIDR via CUDN gateway

### ❌ Data Plane - NOT CONFIGURED

The **data plane** (inter-cluster network connectivity) is missing:

1. **Issue**: No network path between clusters
   - Ping from East (10.51.1.9) to West pod (10.50.1.5) fails with "Destination Host Unreachable"
   - Traffic reaches local router (10.51.1.2) but can't proceed further
   - Route points to 100.65.0.2 (local transit network) with no external connectivity

2. **Root Cause**: BGP/EVPN not configured
   - FRR pods are running but have no BGP configuration
   - No BGP peering sessions established between clusters
   - Pod CIDRs not being advertised via EVPN

3. **Expected Architecture**: BGP with EVPN L3VNI
   - Based on repository name (`ovn-bgp-mcn-udn-poc`)
   - Script `10-verify-mcs-datapath-hacky.sh` expects "BGP EVPN L3 routing"
   - FRR has VRFs configured (blue, red) matching CUDN networks
   - Scripts exist: `2-configure-bgp.sh` and `2b-configure-evpn-l3vni.sh`

## Verification Commands

### Check OVN Load Balancer (East)
```bash
kubectl --context kind-kind-east exec -n ovn-kubernetes deployment/ovnkube-control-plane -c ovnkube-cluster-manager -- \
  ovn-nbctl --no-leader-only lb-list | grep -A1 "10.96.123.146"
```

Expected output:
```
2f56e1b9-f520-4659-b923-9eff7d2fd923    cluster_udn_blue    tcp        10.96.123.146:80      10.50.1.5:80
```

### Check Routing (East)
```bash
kubectl --context kind-kind-east exec -n blue test-blue -- ip route
```

Expected output includes:
```
10.96.0.0/16 via 10.51.1.1 dev ovn-udn1
10.50.0.0/16 via 10.51.1.1 dev ovn-udn1  # Route to West cluster CUDN CIDR
```

### Check OVN Router Routes (East)
```bash
kubectl --context kind-kind-east exec -n ovn-kubernetes deployment/ovnkube-control-plane -c ovnkube-cluster-manager -- \
  ovn-nbctl --no-leader-only lr-route-list cluster_udn_blue_ovn_cluster_router | grep "10.50"
```

Expected output:
```
10.50.0.0/16                100.65.0.2 dst-ip
```

### Test Connectivity (Currently Fails)
```bash
# Ping remote pod directly
kubectl --context kind-kind-east exec -n blue test-blue -- ping -c 3 10.50.1.5

# HTTP to imported service ClusterIP
kubectl --context kind-kind-east exec -n blue test-blue -- curl -s --connect-timeout 5 http://10.96.123.146/
```

## Next Steps to Complete Data Plane

### Option 1: Configure BGP/EVPN (Recommended for Production)

This is the proper solution for multi-cluster CUDN connectivity.

1. **Configure BGP Peering**
   ```bash
   cd /home/yboaron/prj/ovn-bgp-mcn-udn-poc
   ./scripts/2-configure-bgp.sh
   ```

2. **Configure EVPN L3VNI**
   ```bash
   ./scripts/2b-configure-evpn-l3vni.sh
   ```

3. **Verify BGP Sessions**
   ```bash
   kubectl --context kind-kind-east exec -n frr-k8s-system frr-k8s-daemon-<pod> -c frr -- \
     vtysh -c "show bgp summary"
   ```

4. **Verify Routes**
   ```bash
   kubectl --context kind-kind-east exec -n frr-k8s-system frr-k8s-daemon-<pod> -c frr -- \
     vtysh -c "show ip route"
   ```

Expected: Routes for West cluster's CUDN CIDR (10.50.0.0/16) learned via BGP

5. **Test Connectivity**
   ```bash
   # Should succeed after BGP is configured
   kubectl --context kind-kind-east exec -n blue test-blue -- ping -c 3 10.50.1.5
   kubectl --context kind-kind-east exec -n blue test-blue -- curl http://10.96.123.146/
   ```

### Option 2: Manual Testing with Static Routes (Quick Test)

For quick testing without full BGP setup, you could manually configure static routes on the Kind cluster nodes:

1. **Find Kind cluster node IPs**
   ```bash
   docker inspect kind-east-control-plane | jq -r '.[0].NetworkSettings.Networks.kind.IPAddress'
   docker inspect kind-west-worker | jq -r '.[0].NetworkSettings.Networks.kind.IPAddress'
   ```

2. **Add static routes** (from host)
   ```bash
   # On East Kind nodes, route West CUDN to West cluster
   docker exec kind-east-control-plane ip route add 10.50.0.0/16 via <west-node-ip>

   # On West Kind nodes, route East CUDN to East cluster
   docker exec kind-west-worker ip route add 10.51.0.0/16 via <east-node-ip>
   ```

Note: This is a hack for testing only - not suitable for production.

### Option 3: Use OVN IC (OVN Interconnect)

OVN has built-in multi-cluster support via OVN IC (Interconnect):

1. **Deploy OVN IC Database** (separate cluster or namespace)
2. **Configure Each Cluster to Connect to IC**
3. **OVN IC Handles**:
   - Transit switch creation
   - Route exchange between clusters
   - Tunnel setup (Geneve)

This would be the cleanest solution but requires additional OVN IC infrastructure.

## Architecture Diagram

```
┌─────────────────────────────────────────────────────────────────────┐
│                         Control Plane (✅ WORKING)                  │
├─────────────────────────────────────────────────────────────────────┤
│                                                                       │
│  West Cluster                  Broker                  East Cluster  │
│  ─────────────                ────────                ──────────────  │
│                                                                       │
│  ServiceExport      ──────>  ServiceExport  ──────>  ServiceImport   │
│  (blue/test-svc)              (broker NS)            (blue/test-svc) │
│                                                                       │
│  Endpoints:                   Endpoints:              Service:       │
│  - 10.50.1.5                  - 10.50.1.5             - 10.96.123.146│
│                                                                       │
│                                                       EndpointSlice: │
│                                                       - 10.50.1.5    │
│                                                                       │
│                                                       OVN LB:        │
│                                                       10.96.123.146  │
│                                                       -> 10.50.1.5   │
│                                                                       │
└─────────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────────┐
│                      Data Plane (❌ NOT CONFIGURED)                 │
├─────────────────────────────────────────────────────────────────────┤
│                                                                       │
│  West Cluster               Missing Link              East Cluster   │
│  ─────────────                                        ──────────────  │
│                                                                       │
│  Pod: 10.50.1.5                                       Pod: 10.51.1.9 │
│  (test-server)            ═══════════X                (test-blue)    │
│                         No BGP/EVPN                                  │
│  CUDN: 10.50.0.0/16      No Tunnels                  CUDN: 10.51.0.0/│
│                         No Route Adv                                 │
│                                                                       │
│  FRR (no BGP config)                                 FRR (no BGP cfg)│
│  - VRF blue                                          - VRF blue      │
│  - VRF red                                           - VRF red       │
│                                                                       │
└─────────────────────────────────────────────────────────────────────┘
```

## Current Capabilities

### What Works

1. ✅ Service discovery across clusters via MCS API
2. ✅ Automatic service export from source cluster to broker
3. ✅ Automatic service import from broker to consuming clusters
4. ✅ OVN load balancer creation with remote endpoints
5. ✅ Routing table configuration for remote CIDRs
6. ✅ CUDN-specific EndpointSlice handling
7. ✅ Status subresource updates for CRDs
8. ✅ RBAC and CRD installation

### What Doesn't Work (Yet)

1. ❌ Actual packet forwarding between clusters
2. ❌ Pod-to-pod connectivity across clusters
3. ❌ Service ClusterIP access to remote endpoints
4. ❌ BGP route advertisement
5. ❌ EVPN L3VNI configuration

## Summary

The MCS implementation is **feature-complete from a control plane perspective**. All Kubernetes resources, OVN load balancers, and routing tables are correctly configured. The only missing piece is the **data plane** - the actual network connectivity between clusters.

This is expected and correct - the MCS controller handles **service discovery and configuration**, while the **data plane** is handled by a separate networking solution (BGP/EVPN, OVN IC, Submariner, etc.).

To achieve end-to-end connectivity, proceed with **Option 1** (BGP/EVPN configuration) using the existing scripts in the repository.
