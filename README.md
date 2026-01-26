# Multi-Cluster User Defined Network (UDN) with BGP EVPN L3VNI on Kind Clusters

A proof of concept demonstrating BGP EVPN L3VNI control plane for multi-cluster User Defined Network (UDN) connectivity using OVN-Kubernetes and FRR.

## What This Demonstrates

**frr-k8s doesn't support EVPN L3VNI configuration.** This PoC shows a workaround that enables:

- Cross-cluster route learning via BGP EVPN Type-5 routes (not traditional BGP IPv4)
- Inter-cluster datapath via single gateway node per cluster
- Per-VRF BGP isolation for each UDN
- EVPN semantics with RD/RT and RMAC
- Non-gateway routing (pods can run on any node, traffic routed via gateway)

Routes are exchanged via EVPN Type-5, enabling multi-tenant isolation with VXLAN encapsulation. All inter-cluster traffic flows through designated gateway nodes.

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

**Control Plane:** Since frr-k8s doesn't support L3VNI via CRD, the PoC uses a workaround (`scripts/2b-configure-evpn-l3vni.sh`):
- Disables frr-k8s reloader
- Configures via vtysh: VRF-to-VNI mapping, BGP L2VPN EVPN, per-VRF BGP with RD/RT, and bridge interfaces (L3-SVI) for RMAC generation
- Triggers BGP soft reset for route exchange

**Data Plane:** Packets are routed through OVN → VRF → Bridge (L3-SVI) → VXLAN tunnel → remote cluster. Non-gateway nodes route remote traffic to the gateway node first.

---

## Cleanup

Remove all resources: `./cleanup-all.sh`

