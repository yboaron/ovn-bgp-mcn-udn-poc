# MCS (Multi-Cluster Services) Setup Guide

## Overview

This guide explains how to setup and test Multi-Cluster Services (MCS) on top of the BGP EVPN infrastructure.

## Prerequisites

- BGP EVPN PoC environment deployed (`./deploy-all.sh` completed)
- Both Kind clusters (west and east) running with OVN-Kubernetes from mcs-broker-agent-poc branch
- Pod-to-pod L3 connectivity working via BGP EVPN

## Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│ MCS Architecture                                                 │
│                                                                   │
│  West Cluster (Broker)          East Cluster (Member)           │
│  ┌──────────────────┐           ┌──────────────────┐            │
│  │ MCS Controller   │           │ MCS Controller   │            │
│  │  ├─ Broker Agent │◄─────────►│  ├─ Broker Agent │            │
│  │  └─ MCS Handler  │   Sync    │  └─ MCS Handler  │            │
│  └──────────────────┘           └──────────────────┘            │
│          │                                  │                     │
│          ▼                                  ▼                     │
│  ┌──────────────────┐           ┌──────────────────┐            │
│  │ ServiceExport    │           │ ServiceImport    │            │
│  │ (broker NS)      │           │ (demo NS)        │            │
│  └──────────────────┘           └──────────────────┘            │
│          │                                  │                     │
│          ▼                                  ▼                     │
│  ┌──────────────────┐           ┌──────────────────┐            │
│  │ nginx Service    │           │ OVN LB           │            │
│  │ Pod: 10.50.x.x   │───BGP────►│ VIP→10.50.x.x    │            │
│  └──────────────────┘   EVPN    └──────────────────┘            │
└─────────────────────────────────────────────────────────────────┘
```

## Setup Steps

### 1. Setup MCS Broker

The broker stores and synchronizes service information between clusters. We use the West cluster as the broker.

```bash
cd /home/yboaron/prj/ovn-bgp-mcn-udn-poc
./scripts/7-setup-mcs-broker.sh
```

**What this does:**
- Installs Broker CRDs on West cluster
- Creates `ovn-kubernetes-broker` namespace
- Sets up RBAC for broker access
- Generates broker kubeconfig files with correct cluster IP (not localhost!)
- Stores generated kubeconfigs in `.mcs-temp/`

**Expected output:**
```
West control plane IP: 172.18.0.4
✓ MCS Broker setup complete!
Broker kubeconfig files generated in: .mcs-temp/
```

### 2. Setup Member Clusters

Configure both West and East clusters as MCS members.

```bash
./scripts/8-setup-mcs-members.sh
```

**What this does:**
- Installs MCS API CRDs (KEP-1645) on both clusters
- Creates member cluster RBAC
- Creates `mcs-broker-kubeconfig` secrets with correct server addresses
- Restarts ovnkube-control-plane pods to pick up new configuration
- Verifies MCS controller started in both clusters

**Expected output:**
```
✓ MCS member cluster setup complete!

West Cluster:
Pod: ovnkube-control-plane-xxx
I0217 ... Starting MCS controller
I0217 ... Starting broker agent for cluster west

East Cluster:
Pod: ovnkube-control-plane-xxx
I0217 ... Starting MCS controller
I0217 ... Starting broker agent for cluster east
```

### 3. Test MCS Service Synchronization

Deploy a test service in West cluster and verify it's exported.

```bash
./scripts/9-test-mcs-service.sh
```

**What this does:**
- Deploys nginx service in West cluster's `demo` namespace
- Creates ServiceExport for the nginx service
- Checks EndpointSlice has correct CUDN labels
- Verifies broker synchronization
- Checks if ServiceImport created in East cluster

**Expected resources:**

West cluster:
- `demo/nginx` - Pod running nginx
- `demo/nginx` - Service
- `demo/nginx` - ServiceExport (MCS API)
- EndpointSlice with `k8s.ovn.org/service-name` label

East cluster (after sync):
- `demo/nginx` - ServiceImport (auto-created)
- EndpointSlice pointing to West pod IP

### 4. Verify MCS Datapath (Hacky Manual Test)

This script manually verifies the datapath works by creating Service/EndpointSlice in East.

```bash
./scripts/10-verify-mcs-datapath-hacky.sh
```

**What this does:**
- Verifies nginx exists in West
- Creates Service with ClusterSetIP (10.96.100.100) in East
- Manually creates EndpointSlice pointing to West nginx pod
- Deploys test client pod in East
- Tests:
  1. Direct ping to West pod (BGP EVPN)
  2. HTTP via ClusterSetIP (OVN LB)
  3. Direct HTTP to West pod IP

**Expected result:**
```
✓ BGP EVPN L3 routing works (pod-to-pod)
✓ OVN LB with CUDN EndpointSlice works
✓ MCS datapath is functional!
```

## Troubleshooting

### Check MCS Controller Logs

**West cluster:**
```bash
export KUBECONFIG=kubeconfig-west
kubectl logs -n ovn-kubernetes -l name=ovnkube-control-plane -c ovnkube-cluster-manager | grep -i mcs
```

**East cluster:**
```bash
export KUBECONFIG=kubeconfig-east
kubectl logs -n ovn-kubernetes -l name=ovnkube-control-plane -c ovnkube-cluster-manager | grep -i mcs
```

### Check Broker Connection

Look for these log messages:
- ✅ `"Starting MCS controller"`
- ✅ `"Starting broker agent for cluster west/east"`
- ✅ `"Setting up local informer for multicluster.x-k8s.io/v1alpha1"`
- ❌ `"connection refused"` - Broker kubeconfig has wrong IP

### Verify Broker Kubeconfig

Check the generated kubeconfigs use the cluster IP, not localhost:

```bash
grep "server:" .mcs-temp/broker-kubeconfig-west.yaml
# Should show: server: https://172.18.0.4:6443
# NOT: server: https://127.0.0.1:42889
```

### Check ServiceExport in Broker

```bash
export KUBECONFIG=kubeconfig-west
kubectl get serviceexports,serviceimports -n ovn-kubernetes-broker -A
```

### Check OVN Load Balancer

```bash
export KUBECONFIG=kubeconfig-east
POD=$(kubectl get pods -n ovn-kubernetes -l app=ovnkube-node -o jsonpath='{.items[0].metadata.name}')
kubectl exec -n ovn-kubernetes "$POD" -- ovn-nbctl --no-leader-only lb-list
kubectl exec -n ovn-kubernetes "$POD" -- ovn-nbctl --no-leader-only find load_balancer name~nginx
```

## Cleanup

To remove all MCS configuration:

```bash
./scripts/cleanup-mcs.sh
```

This removes:
- demo namespace from both clusters
- ovn-kubernetes-broker namespace from West
- MCS secrets and configmaps
- MCS CRDs
- Generated kubeconfig files

## Generated Files

The setup scripts generate the following files:

```
ovn-bgp-mcn-udn-poc/
└── .mcs-temp/
    ├── broker-kubeconfig-west.yaml  # West cluster broker access
    └── broker-kubeconfig-east.yaml  # East cluster broker access
```

**Note:** These files contain the actual cluster IP addresses and are environment-specific. They should NOT be committed to git.

## Next Steps

1. **Verify automated sync** - Check if the MCS controller automatically creates ServiceImport in East when ServiceExport is created in West
2. **Test ClusterSetIP access** - Verify pods in East can access the service via ClusterSetIP
3. **Test bidirectional** - Export a service from East and import it in West
4. **Test on multiple CUDNs** - Verify MCS works with different CUDN networks (blue, red)

## Configuration Reference

### MCS Environment Variables

The deployment uses these environment variables (configured via secrets):

- `MCS_ENABLE=true` - Enable MCS controller
- `MCS_CLUSTER_ID=west|east` - Unique cluster identifier
- `MCS_BROKER_KUBECONFIG=/etc/mcs/broker-kubeconfig.yaml` - Path to broker kubeconfig
- `MCS_BROKER_NAMESPACE=ovn-kubernetes-broker` - Broker namespace

### Broker Kubeconfig Format

```yaml
apiVersion: v1
kind: Config
clusters:
- cluster:
    server: https://172.18.0.4:6443  # ← Must use cluster IP!
    certificate-authority-data: <base64-ca-cert>
  name: broker
contexts:
- context:
    cluster: broker
    namespace: ovn-kubernetes-broker
    user: broker-agent-<cluster-id>
  name: broker
current-context: broker
users:
- name: broker-agent-<cluster-id>
  user:
    token: <service-account-token>
```

## Key Differences from Manual Setup

**Before (Manual):**
- Broker kubeconfig had `server: https://127.0.0.1:42889` (port-forward)
- Only accessible from local machine
- Required manual editing after Kind deployment

**Now (Automated):**
- Scripts detect West control plane IP dynamically
- Generate broker kubeconfig with `server: https://172.18.0.4:6443`
- Accessible from within Kind cluster pods
- Fully automated during deployment

This enables the MCS controller running inside pods to successfully connect to the broker!
