# Multi-Cluster User Defined Network (UDN) with BGP EVPN L3VNI on Kind Clusters

A proof of concept demonstrating BGP EVPN L3VNI control plane for multi-cluster User Defined Network (UDN) connectivity using OVN-Kubernetes and FRR.

## What This Demonstrates

**IMPORTANT:** EVPN L3VNI is currently **NOT supported** via the FRRConfiguration Custom Resource (CR) in frr-k8s. This PoC implements a working workaround using manual FRR configuration via vtysh.

This workaround enables:

- Cross-cluster route learning via BGP EVPN Type-5 routes (not traditional BGP IPv4)
- Inter-cluster datapath via single gateway node per cluster
- Per-VRF BGP isolation for each UDN
- EVPN semantics with RD/RT and RMAC
- Non-gateway routing (pods can run on any node, traffic routed via gateway)

Routes are exchanged via EVPN Type-5, enabling multi-tenant isolation with VXLAN encapsulation. All inter-cluster traffic flows through designated gateway nodes.

**Note:** The L3VNI configuration is applied manually and will be lost if FRR pods restart. For production use, L3VNI support should be added to the FRRConfiguration CRD.

## Architecture

```
┌─────────────────────────────────┐          ┌─────────────────────────────────┐
│     West Cluster (AS 65001)     │          │     East Cluster (AS 65002)     │
│                                 │          │                                 │
│  ┌───────────────────────────┐  │          │  ┌───────────────────────────┐  │
│  │  UDN "blue" (10.50.0.0/16) │  │          │  │  UDN "blue" (10.51.0.0/16) │  │
│  │  L3VNI: 10000              │  │          │  │  L3VNI: 10000              │  │
│  │                            │  │          │  │                            │  │
│  │  ┌──────────────────────┐  │  │          │  │  ┌──────────────────────┐  │  │
│  │  │  Gateway Node        │  │  │          │  │  │  Gateway Node        │  │  │
│  │  │  (kind-west-worker)  │  │  │          │  │  │  (kind-east-worker)  │  │  │
│  │  │                      │  │  │          │  │  │                      │  │  │
│  │  │  - VRF "blue"        │  │  │          │  │  │  - VRF "blue"        │  │  │
│  │  │  - FRR (BGP/EVPN)    │◄─┼──┼──────────┼──┼──┼► - FRR (BGP/EVPN)    │  │  │
│  │  │  - VXLAN L3 tunnel   │  │  │   BGP    │  │  │  - VXLAN L3 tunnel   │  │  │
│  │  │  - Bridge (L3-SVI)   │  │  │   EVPN   │  │  │  - Bridge (L3-SVI)   │  │  │
│  │  │                      │  │  │          │  │  │                      │  │  │
│  │  │  IP: 172.18.0.x      │  │  │          │  │  │  IP: 172.18.0.x      │  │  │
│  │  └──────────────────────┘  │  │          │  │  └──────────────────────┘  │  │
│  │                            │  │          │  │                            │  │
│  │  Worker Nodes (non-GW)     │  │          │  │  Worker Nodes (non-GW)     │  │
│  │  Route remote via GW       │  │          │  │  Route remote via GW       │  │
│  └───────────────────────────┘  │          │  └───────────────────────────┘  │
│                                 │          │                                 │
└─────────────────────────────────┘          └─────────────────────────────────┘

        Routes learned via EVPN Type-5:
        West learns: 10.51.0.0/16 via East GW
        East learns: 10.50.0.0/16 via West GW
```

---

## Prerequisites

- Docker, kind, kubectl, git
- OVN-Kubernetes repo cloned locally: `git clone https://github.com/ovn-org/ovn-kubernetes`
- 8GB+ RAM, Docker with 4+ CPUs and 6GB+ memory

---

## Installation

```bash
# 1. Clone this repository
git clone <this-repo-url>
cd ovn-bgp-mcn-udn-poc

# 2. Set OVN-Kubernetes path
cp config.env.sample config.env
# Edit config.env and set: export OVNK_REPO_PATH="/path/to/ovn-kubernetes"
source config.env

# 3. Deploy everything
./deploy-all.sh
```

This creates both Kind clusters, installs frr-k8s, creates UDNs, configures BGP/EVPN, sets up VXLAN dataplane, configures L3VNI, enables non-gateway routing, and runs all connectivity tests (gateway-to-gateway and non-gateway-to-non-gateway).

---

## Verification & Testing

The `deploy-all.sh` script automatically runs all tests. To manually re-run tests:

```bash
source cluster-info.env

# Verify EVPN control plane
./scripts/test-full-datapath.sh

# Test gateway-to-gateway connectivity
./scripts/5-test-pod-connectivity.sh

# Test non-gateway connectivity
./scripts/6-test-non-gateway-connectivity.sh
```

---

## How It Works

**Control Plane:** EVPN L3VNI configuration is **NOT available via FRRConfiguration CR**. The PoC uses a manual workaround (`scripts/2b-configure-evpn-l3vni.sh`):
- Disables frr-k8s reloader to prevent configuration overwrites
- Manually configures L3VNI via vtysh commands:
  - VRF-to-VNI mapping (e.g., `vrf blue vni 10000`)
  - BGP L2VPN EVPN address family with `advertise-all-vni`
  - Per-VRF BGP instances with Route Distinguisher (RD) and Route Target (RT)
  - Bridge interfaces (L3-SVI) for RMAC generation (required by FRR for EVPN Type-5)
- Triggers BGP soft reset for route exchange

**Data Plane:** Packets are routed through OVN → VRF → Bridge (L3-SVI) → VXLAN tunnel → remote cluster. Non-gateway nodes route remote traffic to the gateway node first.

### Datapath Comparison with EVPN KEP

This PoC has **two branches** demonstrating different datapath approaches:

**Main Branch (MVD - Multiple VXLAN Devices):**
- Separate VXLAN device per VNI (e.g., `vxlan-blue-l3` for VNI 10000)
- Multiple bridges for L3-SVI (e.g., `br-blue-l3`, `br-red-l3`)
- Simpler configuration, easier to understand and debug
- Less scalable (N UDNs = 2N VXLAN devices)

**svd-datapath Branch (SVD - Single VXLAN Device):**
- Aligned with [OVN-Kubernetes EVPN KEP](https://github.com/ovn-kubernetes/ovn-kubernetes/blob/master/docs/okeps/okep-5088-evpn.md)
- Single VXLAN device (`vxlan0`) with `vnifilter` for all UDNs
- Single bridge (`br0`) with VLAN filtering enabled
- VLAN sub-interfaces as L3-SVI (e.g., `br0.11` for blue L3VNI)
- VLAN-to-VNI mapping via bridge commands (e.g., VLAN 11 → VNI 10000)
- Better scalability, but limited to 4096 VNIs per node (VLAN limit)

Both approaches achieve the same EVPN L3VNI functionality. The main branch uses MVD for simplicity and ease of demonstration, while the svd-datapath branch prioritizes production scalability with fewer kernel resources as specified in the KEP.

---

## Cleanup

Remove all resources: `./cleanup-all.sh`

