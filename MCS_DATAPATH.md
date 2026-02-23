# MCS Cross-Cluster Datapath Explained

This document explains the complete datapath for Multi-Cluster Services (MCS) traffic from a pod in East cluster accessing a service exported from West cluster.

## ClusterSetIP Allocation Model

**Per-Cluster Allocation** (per MCS API KEP-1645):
- Each cluster allocates its own ClusterSetIP from its local service CIDR
- No centralized IP allocator or cross-cluster coordination needed
- East's ClusterSetIP for `test-service`: `10.96.221.201` (from East's service CIDR)
- West's ClusterSetIP for `test-service`: Could be different (e.g., `10.97.x.x` from West's service CIDR)

**How it works:**
1. When East imports a service from West, it creates a "mirror service" (Service without selector)
2. Kubernetes auto-assigns a ClusterIP from East's service CIDR (10.96.0.0/16)
3. This ClusterIP becomes the ClusterSetIP stored in ServiceImport.Spec.IPs
4. OVN creates a load balancer: VIP=ClusterSetIP, Backend=remote pod IP (from EndpointSlice)

## Overview

```
East Pod (10.51.3.5) → Service ClusterIP/ClusterSetIP (10.96.221.201)
  → OVN LB DNAT to Backend (10.50.2.4 - West pod CUDN IP)
    → BGP/EVPN L3VNI Routing (VNI 10000)
      → West Pod (10.50.2.4)
```

**Key Insight:** EndpointSlice in East contains the West pod's **CUDN IP** (10.50.2.4), enabling direct pod-to-pod routing via BGP/EVPN without any proxying.

## Detailed Datapath

### Initial State

**West Cluster:**
- Service: `test-service` in namespace `blue`
- Pod: `test-server` with IP `10.50.2.4` (CUDN blue network)
- ServiceExport: Created to export the service
- Node: `kind-west-worker` (gateway node)

**Broker:**
- ServiceExport: `west-blue-test-service` aggregated from West

**East Cluster:**
- ServiceImport: Auto-created from broker with ClusterSetIP `10.96.221.201`
- Service: `test-service` (mirror service, no selector) with ClusterIP `10.96.221.201`
  - ClusterIP auto-assigned from East's service CIDR (10.96.0.0/16)
  - This ClusterIP **IS** the ClusterSetIP (per-cluster allocation)
- EndpointSlice: Points to `10.50.2.4` (West pod's CUDN IP!)
- Client Pod: `test-client` with IP `10.51.3.5` (CUDN blue network)
- Node: `kind-east-worker2` (any node, not necessarily gateway)

---

## Traffic Flow (East → West)

### Step 1: Client Initiates Request

```
Pod: test-client
IP: 10.51.3.5 (CUDN blue in East)
Node: kind-east-worker2
Action: HTTP GET http://10.96.221.201/
```

The pod makes an HTTP request to the service's ClusterIP. This IP is local to the East cluster's service CIDR (10.96.0.0/16).

---

### Step 2: OVN Logical Switch Processing

The packet enters the OVN logical switch for the blue UDN in East cluster.

**OVN Components:**
```
Logical Switch: blue_network_east
Port: test-client_port
ACLs: Allow traffic within blue UDN
```

The packet is subject to OVN's network policy and forwarding rules.

---

### Step 3: OVN Load Balancer DNAT

East cluster has an OVN load balancer created by the MCS importer:

```yaml
Load Balancer: service-test-service-blue
  VIP: 10.96.221.201:80
  Backends:
    - 10.50.2.4:80  # ← West pod's CUDN IP!
```

**DNAT Transformation:**
```
Before: 10.51.3.5 → 10.96.221.201:80
After:  10.51.3.5 → 10.50.2.4:80
```

**Why this works:**
- The EndpointSlice in East contains the **CUDN IP** of the West pod
- OVN's load balancer rewrites the destination to the remote pod's IP
- No need for service proxying - direct pod-to-pod routing

---

### Step 4: OVN Routing Table Lookup

After DNAT, the destination is `10.50.2.4`, which is in the West cluster's CUDN range.

**OVN Routing (VRF "blue" in East):**
```
Route Table for VRF "blue":
  10.51.0.0/16  dev ovn-blue local     # East CUDN
  10.50.0.0/16  via gateway nexthop    # West CUDN (learned via BGP)
  10.96.0.0/16  dev service-cidr       # Service CIDR
```

**Match:**
- Destination: 10.50.2.4
- Route: 10.50.0.0/16 via gateway
- Next hop: Forward to East gateway node

The route for `10.50.0.0/16` was learned via **BGP EVPN Type-5** from West cluster.

---

### Step 5: Forward to East Gateway Node

The packet is forwarded to the East gateway node (`kind-east-worker`).

**If client pod is on gateway node:**
- Packet stays on same node

**If client pod is on non-gateway node:**
- Packet forwarded via OVN geneve tunnel to gateway node
- Route in pod's network namespace points to gateway:
  ```
  10.50.0.0/16 via 10.51.0.1 dev eth0
  ```

---

### Step 6: East Gateway FRR Processing

The packet reaches FRR on the East gateway node.

**FRR VRF "blue" Routing Table:**
```bash
# show ip route vrf blue
10.50.0.0/16 [200/0] via 172.18.0.4, vxlan0
  # Learned via BGP from West
  # Next hop: 172.18.0.4 (West gateway underlay IP)
  # Interface: vxlan0 (VNI 10000)
```

**BGP EVPN Information:**
```bash
# show bgp l2vpn evpn route type prefix
*> [5]:[0]:[24]:[10.50.0.0]
    172.18.0.4 (West gateway)
    RT: 65001:10000 (ASN:L3VNI)
    VNI: 10000
```

---

### Step 7: VXLAN Encapsulation

FRR encapsulates the packet in VXLAN:

**Inner Packet (Overlay):**
```
Source IP: 10.51.3.5 (East pod CUDN)
Dest IP: 10.50.2.4 (West pod CUDN)
Protocol: TCP
Dest Port: 80
```

**VXLAN Header:**
```
VNI: 10000 (L3VNI for blue network)
```

**Outer Packet (Underlay):**
```
Source IP: 172.18.0.6 (East gateway underlay IP)
Dest IP: 172.18.0.4 (West gateway underlay IP)
Protocol: UDP
Dest Port: 4789 (VXLAN)
```

**Interface:**
```
Output Interface: eth1 (underlay network)
```

---

### Step 8: Underlay Network Transit

The VXLAN packet traverses the underlay network (Docker bridge "underlay").

```
East Gateway (172.18.0.6)
  │
  ├─── Docker Network: underlay
  │    - Bridge: br-<hash>
  │    - All cluster nodes connected
  │
  └──> West Gateway (172.18.0.4)
```

This is Layer 2 connectivity in the Kind environment. In production, this would be routed IP connectivity between data centers.

---

### Step 9: West Gateway Receives Packet

The West gateway node (`kind-west-worker`) receives the VXLAN packet.

**FRR on West Gateway:**
```
Interface: vxlan0
VNI: 10000
Action: Decapsulate VXLAN
```

**After Decapsulation:**
```
Source IP: 10.51.3.5
Dest IP: 10.50.2.4
Interface: vrf-blue (VRF device)
```

---

### Step 10: West Gateway Routing

FRR looks up the destination in VRF "blue":

**VRF "blue" Routing Table:**
```bash
# show ip route vrf blue
10.50.0.0/16 dev ovn-blue local
  # Local CUDN range
10.51.0.0/16 [200/0] via 172.18.0.6, vxlan0
  # Remote CUDN (East)
```

**Match:**
- Destination: 10.50.2.4
- Route: 10.50.0.0/16 local
- Action: Forward to OVN

---

### Step 11: OVN Delivers to West Pod

The packet enters OVN in West cluster:

```
VRF "blue" → OVN Logical Switch "blue_network_west"
  → Lookup port for 10.50.2.4
    → Port: test-server_port
      → Deliver to pod
```

**OVN Logical Switch Processing:**
- MAC learning: Associate 10.50.2.4 with test-server's MAC
- Port binding: Forward to port on kind-west-worker2
- Deliver via geneve tunnel (if pod on different node)

---

### Step 12: West Pod Receives Request

```
Pod: test-server
IP: 10.50.2.4
Process: Python HTTP server on port 80
Action: Process HTTP GET /
```

The pod receives the HTTP request and generates a response.

---

## Return Path (West → East)

The return path is exactly the reverse:

```
West Pod (10.50.2.4)
  → OVN Logical Switch
    → West Gateway
      → VXLAN (VNI 10000)
        → Underlay Network
          → East Gateway
            → VXLAN Decap
              → OVN Logical Switch
                → East Pod (10.51.3.5)
```

**Key Difference:**
- No DNAT on return (stateful connection tracking)
- Source NAT reverse: `10.50.2.4` → already correct
- Destination: `10.51.3.5` (known via BGP EVPN)

---

## Key Technologies

### 1. OVN Load Balancer
- **Purpose:** Service ClusterIP to Pod IP mapping
- **Type:** DNAT (Destination NAT)
- **Backend Selection:** Currently single backend (West pod)
- **Location:** East cluster OVN northbound database

### 2. BGP EVPN Type-5 Routes
- **Purpose:** Advertise pod CIDR prefixes between clusters
- **Protocol:** BGP with EVPN address family
- **Route Type:** Type-5 (IP Prefix Route)
- **VNI:** L3VNI 10000 for blue network
- **RT:** Route Target for VRF import/export

### 3. VXLAN L3VNI
- **Purpose:** Overlay network tunneling
- **VNI:** 10000 (blue network)
- **Encapsulation:** UDP port 4789
- **Scope:** Per-UDN VRF isolation

### 4. VRF (Virtual Routing and Forwarding)
- **Purpose:** Network isolation per UDN
- **Name:** "blue" (matches UDN name)
- **Routing:** Independent routing table per VRF
- **Interfaces:** vxlan0 attached to VRF

---

## Packet Capture Points

To debug, capture at these points:

### East Cluster
```bash
# 1. Pod network interface
kubectl exec -n blue test-client -- tcpdump -i eth0 -n host 10.96.221.201

# 2. Gateway node - before VXLAN
docker exec kind-east-worker tcpdump -i vrf-blue -n host 10.50.2.4

# 3. Gateway node - after VXLAN (underlay)
docker exec kind-east-worker tcpdump -i eth1 -n udp port 4789
```

### West Cluster
```bash
# 4. Gateway node - underlay
docker exec kind-west-worker tcpdump -i eth1 -n udp port 4789

# 5. Gateway node - after decap
docker exec kind-west-worker tcpdump -i vrf-blue -n host 10.51.3.5

# 6. Pod network interface
kubectl exec -n blue test-server -- tcpdump -i ovn-udn1 -n
```

---

## Performance Considerations

### Latency Components

1. **OVN LB lookup:** ~50µs (in-kernel eBPF)
2. **OVN routing:** ~100µs (logical routing)
3. **VXLAN encap:** ~20µs
4. **Underlay transit:** Variable (network dependent)
5. **VXLAN decap:** ~20µs
6. **OVN delivery:** ~100µs

**Total overlay overhead:** ~300µs (sub-millisecond)

### MTU Considerations

**Path MTU:**
```
Default: 1500 bytes
- Outer IP: 20 bytes
- Outer UDP: 8 bytes
- VXLAN: 8 bytes
- Inner IP: 20 bytes
- TCP: 20 bytes
= MSS: 1424 bytes
```

**Current configuration:** MTU 1400 (safe for VXLAN)

---

## Comparison: Local vs Remote Service

### Local Service (both pods in same cluster)

```
Pod → OVN LB → Local Pod
  (2 hops, ~150µs)
```

### Remote Service (MCS cross-cluster)

```
Pod → OVN LB → Gateway → VXLAN → Remote Gateway → Remote Pod
  (5 hops, ~300µs + network latency)
```

**Overhead:** ~150µs + underlay RTT

---

## Testing

Use the enhanced test script:
```bash
./scripts/test-mcs-connectivity.sh
```

This script:
1. Shows all IPs (pod, service, endpoint)
2. Visualizes the complete datapath
3. Tests actual connectivity with ClusterIP
4. Validates EndpointSlice points to correct remote pod

---

## References

- [RFC 7432: BGP MPLS-Based Ethernet VPN](https://datatracker.ietf.org/doc/html/rfc7432)
- [RFC 8365: EVPN Overlay for VXLAN](https://datatracker.ietf.org/doc/html/rfc8365)
- [OVN Architecture](http://www.openvswitch.org/support/dist-docs/ovn-architecture.7.html)
- [Kubernetes Multi-Cluster Services KEP-1645](https://github.com/kubernetes/enhancements/tree/master/keps/sig-multicluster/1645-multi-cluster-services-api)
