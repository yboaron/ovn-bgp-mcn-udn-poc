# Multi-Cluster User Defined Network (UDN) with BGP EVPN L3VNI + Multi-Cluster Services (MCS)

A comprehensive proof of concept demonstrating:
1. **BGP EVPN L3VNI** - Inter-cluster routing for User Defined Networks (UDN)
2. **Multi-Cluster Services (MCS)** - Cross-cluster service discovery and connectivity using standard Kubernetes MCS API

## 🚀 Quick Start - MCS (Recommended)

**Deploy everything + run all tests with ONE command:**
```bash
./deploy-mcs-e2e.sh
```

**Cleanup everything with ONE command:**
```bash
./cleanup-all.sh
```

**Duration:** ~15-20 minutes for full deployment and testing

📚 See [USAGE.md](USAGE.md) for simple two-command guide or [README-MCS.md](README-MCS.md) for complete MCS documentation.

---

## What This Repository Includes

### 1. Multi-Cluster Services (MCS) Implementation ✅ **NEW**

Complete implementation of Kubernetes Multi-Cluster Services (KEP-1645) with CUDN support:

- ✅ **ServiceExport/ServiceImport** - Standard `multicluster.x-k8s.io` API
- ✅ **Per-cluster ClusterSetIP allocation** - Each cluster allocates from its own service CIDR
- ✅ **Cross-cluster connectivity** - Pods can access services in remote clusters via ClusterIP or DNS
- ✅ **BGP/EVPN datapath** - Direct pod-to-pod routing (no proxying)
- ✅ **Broker architecture** - Central service registry for multi-cluster coordination
- ✅ **OVN load balancers** - Automatic LB creation for imported services

**Quick Deploy:**
```bash
./deploy-mcs-e2e.sh  # Deploy MCS + Base infrastructure + Run tests
```

📚 **Documentation:**
- [USAGE.md](USAGE.md) - Two-command quick start
- [README-MCS.md](README-MCS.md) - Complete MCS feature documentation
- [QUICKSTART.md](QUICKSTART.md) - Detailed deployment guide
- [MCS_DATAPATH.md](MCS_DATAPATH.md) - Complete 12-step packet flow
- [MCS_PER_CLUSTER_CLUSTERSETIP_SUCCESS.md](MCS_PER_CLUSTER_CLUSTERSETIP_SUCCESS.md) - Implementation verification

---

### 2. BGP EVPN L3VNI for UDN Connectivity

**IMPORTANT:** EVPN L3VNI is currently **NOT supported** via the FRRConfiguration Custom Resource (CR) in frr-k8s. This PoC implements a working workaround using manual FRR configuration via vtysh.

This enables:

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
- **OVN-Kubernetes with MCS changes**: Clone the fork with MCS implementation:
  ```bash
  git clone https://github.com/yboaron/ovn-kubernetes.git
  cd ovn-kubernetes
  git checkout mcs-broker-agent-poc
  ```
- 8GB+ RAM, Docker with 4+ CPUs and 6GB+ memory

---

## Installation

### Option 1: MCS + Base Infrastructure (Recommended)

Deploy everything including Multi-Cluster Services:

```bash
# 1. Clone this repository
git clone https://github.com/yboaron/ovn-bgp-mcn-udn-poc.git
cd ovn-bgp-mcn-udn-poc

# 2. Set OVN-Kubernetes path (optional - has default)
cp config.env.sample config.env
# Edit config.env if needed: export OVNK_REPO_PATH="/path/to/ovn-kubernetes"

# 3. Deploy everything + run all tests
./deploy-mcs-e2e.sh
```

This deploys:
- Kind clusters (West + East)
- BGP/EVPN L3VNI infrastructure
- MCS broker and member clusters
- Test service with E2E connectivity verification
- Enhanced datapath visualization

**Cleanup:**
```bash
./cleanup-all.sh
```

---

### Option 2: Base Infrastructure Only

Deploy just the BGP/EVPN L3VNI infrastructure without MCS:

```bash
# Set OVN-Kubernetes path
cp config.env.sample config.env
source config.env

# Deploy base infrastructure only
./deploy-all.sh
```

This creates both Kind clusters, installs frr-k8s, creates UDNs, configures BGP/EVPN, sets up VXLAN dataplane, configures L3VNI, enables non-gateway routing, and runs all connectivity tests (gateway-to-gateway and non-gateway-to-non-gateway).

---

## Verification & Testing

### MCS Testing

The `deploy-mcs-e2e.sh` script automatically runs all tests. To manually re-run:

```bash
source cluster-info.env

# Test MCS cross-cluster connectivity with datapath visualization
./scripts/test-mcs-connectivity.sh

# Check ServiceImport in East cluster
KUBECONFIG=kubeconfig-east kubectl get serviceimports,svc,endpointslices -n blue

# Test connectivity
KUBECONFIG=kubeconfig-east kubectl exec -n blue test-blue -- wget -O- http://test-service/
```

---

### Base Infrastructure Testing

The `deploy-all.sh` script automatically runs all tests. To manually re-run:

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

---

## 📁 Repository Contents

### Deployment Scripts
- **`deploy-mcs-e2e.sh`** - One-command deployment: MCS + Base infrastructure + Tests ⭐
- **`deploy-all.sh`** - Base infrastructure only (BGP/EVPN L3VNI)
- **`cleanup-all.sh`** - Remove everything (Kind clusters, kubeconfigs, files)

### MCS Scripts
- **`scripts/7-setup-mcs-broker.sh`** - Configure MCS broker
- **`scripts/8-setup-mcs-members.sh`** - Configure MCS member clusters
- **`scripts/test-mcs-blue-e2e.sh`** - E2E MCS test
- **`scripts/test-mcs-connectivity.sh`** - Enhanced connectivity test with datapath visualization

### Documentation
- **`USAGE.md`** - Two-command quick start guide ⭐
- **`README-MCS.md`** - Complete MCS documentation
- **`QUICKSTART.md`** - Detailed deployment guide
- **`MCS_DATAPATH.md`** - 12-step packet flow explanation
- **`MCS_PER_CLUSTER_CLUSTERSETIP_SUCCESS.md`** - Implementation verification report
- **`MCS_BROKER_AGENT_IMPLEMENTATION.md`** - Technical implementation details

---

## 🧹 Cleanup

Remove all Kind clusters, kubeconfigs, and generated files:

```bash
./cleanup-all.sh
```

**Time:** ~10 seconds

This deletes:
- ✅ All Kind clusters (west, east)
- ✅ Generated kubeconfig files
- ✅ cluster-info.env
- ✅ MCS temporary files

You can redeploy anytime with `./deploy-mcs-e2e.sh`

