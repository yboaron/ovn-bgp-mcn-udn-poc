# Multi-Cluster Services (MCS) Broker/Agent Implementation for OVN-Kubernetes

## Overview

This document describes the implementation of Multi-Cluster Services (MCS) for OVN-Kubernetes with CUDN (Cluster User Defined Networks) support. The implementation follows KEP-1645 and uses a broker/agent pattern for cross-cluster service synchronization.

## Architecture

### Components

1. **Broker**: Central control plane that stores and distributes service information across clusters
2. **Agent**: Runs in each cluster, connects to broker and syncs resources bidirectionally
3. **MCS Handler**: Implements broker.Handler interface for service export/import
4. **Exporter**: Exports local services to the broker
5. **Importer**: Imports remote services from the broker

### Resource Flow

```
Local Cluster (West)                  Broker                    Remote Cluster (East)
==================                    ======                    =====================

ServiceExport (MCS API)
  └─> MCS Handler
      └─> Exporter
          └─> Collect Endpoints
              └─> Publish ──────────> ServiceExport (Broker API)
                                            │
                                            └─────────────────> MCS Handler
                                                                └─> Importer
                                                                    └─> Create Service
                                                                        └─> Create EndpointSlices
```

## Implementation Details

### Code Structure

```
go-controller/pkg/clustermanager/
├── broker/
│   ├── agent.go              # Broker agent with bidirectional sync
│   ├── client.go             # Broker cluster client
│   ├── handler.go            # Handler interface
│   └── syncer.go             # Resource synchronization logic
└── mcs/
    ├── handler.go            # MCS handler implementation
    ├── exporter.go           # Service export logic
    ├── importer.go           # Service import logic
    └── cudn_provider.go      # CUDN network information provider
```

### Key Files Modified/Created

#### 1. MCS Handler (`go-controller/pkg/clustermanager/mcs/handler.go`)

**Purpose**: Implements broker.Handler interface for MCS operations.

**Key Features**:
- Watches local ServiceExport (multicluster.x-k8s.io/v1alpha1)
- Watches broker ServiceExport (broker.ovn.org/v1alpha1)
- Converts between unstructured and typed objects (for dynamic informers)
- Routes events to exporter/importer

**Important Implementation Details**:
```go
// Use Kubernetes client directly instead of lister for EndpointSlices
// because cluster manager doesn't have EndpointSlice informer by default
func (h *Handler) listEndpointSlices(namespace, serviceName string) ([]*discoveryv1.EndpointSlice, error) {
    // CUDN mirrored EndpointSlices use label "k8s.ovn.org/service-name"
    labelSelector := fmt.Sprintf("%s=%s", types.LabelUserDefinedServiceName, serviceName)

    sliceList, err := h.agent.LocalKubeClient().DiscoveryV1().EndpointSlices(namespace).List(
        context.TODO(),
        metav1.ListOptions{LabelSelector: labelSelector},
    )
    // ...
}
```

#### 2. Exporter (`go-controller/pkg/clustermanager/mcs/exporter.go`)

**Purpose**: Exports local services to the broker.

**Key Features**:
- Collects CUDN-specific pod IPs from mirrored EndpointSlices
- Creates broker ServiceExport with endpoints
- Updates existing exports

**Important Implementation Details**:
```go
// Mirrored EndpointSlices have network annotation (not label!)
networkAnnotation, hasAnnotation := slice.Annotations["k8s.ovn.org/endpointslice-network"]
expectedNetwork := fmt.Sprintf("cluster_udn_%s", cudnName)

if !hasAnnotation || networkAnnotation != expectedNetwork {
    continue
}
```

#### 3. Broker Client (`go-controller/pkg/clustermanager/broker/client.go`)

**Purpose**: Manages communication with broker cluster.

**Key Features**:
- Creates/updates/deletes ServiceExports in broker namespace
- Handles status subresource separately (required for CRDs with status subresource)

**Important Implementation Details**:
```go
// ServiceExport CRD has +kubebuilder:subresource:status
// Must use UpdateStatus() separately from Update()
func (c *Client) CreateOrUpdateServiceExport(ctx context.Context, export *brokerv1alpha1.ServiceExport) error {
    // ...
    if err == nil {
        // Update spec
        updated, err := c.brokerClient.BrokerV1alpha1().ServiceExports(c.namespace).Update(ctx, export, metav1.UpdateOptions{})
        // ...

        // Update status separately
        _, err = c.brokerClient.BrokerV1alpha1().ServiceExports(c.namespace).UpdateStatus(ctx, export, metav1.UpdateOptions{})
        // ...
    }

    // For create, also need to update status after creation
    created, err := c.brokerClient.BrokerV1alpha1().ServiceExports(c.namespace).Create(ctx, export, metav1.CreateOptions{})
    // ...
    _, err = c.brokerClient.BrokerV1alpha1().ServiceExports(c.namespace).UpdateStatus(ctx, export, metav1.UpdateOptions{})
}
```

### CRD Definitions

#### ServiceExport (broker.ovn.org/v1alpha1)

```go
// +kubebuilder:subresource:status
type ServiceExport struct {
    metav1.TypeMeta
    metav1.ObjectMeta

    Spec   ServiceExportSpec
    Status ServiceExportStatus
}

type ServiceExportSpec struct {
    ServiceName      string
    ServiceNamespace string
    Ports            []discoveryv1.EndpointPort
}

type ServiceExportStatus struct {
    ClusterID    string        // Source cluster identifier
    NetworkName  string        // CUDN network name
    ClusterSetIP string        // (Optional) Per-cluster allocated IP - not used in current implementation
    Endpoints    []EndpointInfo // Network-specific pod IPs
    Conditions   []metav1.Condition
}

type EndpointInfo struct {
    Address  string  // Pod IP (network-specific)
    Hostname string
    NodeName string
    Zone     string
    Ready    bool
}
```

## Issues Encountered and Fixes

### Issue 1: Type Assertion Failure - Unstructured Objects

**Problem**: Dynamic informer returns `*unstructured.Unstructured` objects, but code expected typed `*mcsv1alpha1.ServiceExport`.

**Error**:
```
MCS handler: OnLocalAdd received unexpected type *unstructured.Unstructured, expected *mcsv1alpha1.ServiceExport
```

**Root Cause**: Dynamic informers don't know the concrete type at compile time.

**Fix**: Added conversion function to handle both types:
```go
func convertToServiceExport(obj interface{}) (*mcsv1alpha1.ServiceExport, error) {
    // Try direct type assertion first
    if export, ok := obj.(*mcsv1alpha1.ServiceExport); ok {
        return export, nil
    }

    // Try unstructured conversion
    unstructuredObj, ok := obj.(*unstructured.Unstructured)
    if !ok {
        return nil, fmt.Errorf("unexpected type %T", obj)
    }

    export := &mcsv1alpha1.ServiceExport{}
    if err := runtime.DefaultUnstructuredConverter.FromUnstructured(unstructuredObj.Object, export); err != nil {
        return nil, fmt.Errorf("failed to convert: %w", err)
    }

    return export, nil
}
```

**Image**: f2

---

### Issue 2: Nil Pointer Dereference in EndpointSliceLister

**Problem**: Cluster manager doesn't have EndpointSlice informer/lister initialized.

**Error**:
```
panic: runtime error: invalid memory address or nil pointer dereference
at listEndpointSlices()
```

**Root Cause**: Cluster manager doesn't watch EndpointSlices by default.

**Fix**: Use Kubernetes client directly instead of lister:
```go
func (h *Handler) listEndpointSlices(namespace, serviceName string) ([]*discoveryv1.EndpointSlice, error) {
    sliceList, err := h.agent.LocalKubeClient().DiscoveryV1().EndpointSlices(namespace).List(
        context.TODO(),
        metav1.ListOptions{LabelSelector: labelSelector},
    )
    // ...
}
```

**Image**: f3, f4

---

### Issue 3: Wrong Label for EndpointSlice Query

**Problem**: Collecting 0 endpoints.

**Root Cause**: Query used standard Kubernetes label `kubernetes.io/service-name`, but CUDN mirrored EndpointSlices use `k8s.ovn.org/service-name`.

**Fix**: Use correct label constant:
```go
labelSelector := fmt.Sprintf("%s=%s", types.LabelUserDefinedServiceName, serviceName)
```

**Image**: f6

---

### Issue 4: Wrong Network Check - Label vs Annotation

**Problem**: Still collecting 0 endpoints after label fix.

**Root Cause**: Code checked for network in labels, but mirrored EndpointSlices use annotation `k8s.ovn.org/endpointslice-network` with format `cluster_udn_<networkname>`.

**Fix**: Check annotation instead of label:
```go
networkAnnotation, hasAnnotation := slice.Annotations["k8s.ovn.org/endpointslice-network"]
expectedNetwork := fmt.Sprintf("cluster_udn_%s", cudnName)

if !hasAnnotation || networkAnnotation != expectedNetwork {
    continue
}
```

**Image**: f5

---

### Issue 5: ServiceExport Status Not Persisted

**Problem**: ServiceExport status fields (clusterID, endpoints, networkName) were null in broker.

**Root Cause**: CRD has `+kubebuilder:subresource:status`, which means status must be updated using `UpdateStatus()` instead of `Update()`.

**Fix**: Update status separately:
```go
// Update spec
updated, err := c.brokerClient.BrokerV1alpha1().ServiceExports(c.namespace).Update(ctx, export, metav1.UpdateOptions{})

// Update status separately
export.ResourceVersion = updated.ResourceVersion
_, err = c.brokerClient.BrokerV1alpha1().ServiceExports(c.namespace).UpdateStatus(ctx, export, metav1.UpdateOptions{})
```

**Image**: f7

## Testing and Validation

### Test Environment

- **Clusters**:
  - kind-kind-west (exporting cluster)
  - kind-kind-east (importing cluster)
  - Broker namespace: `ovn-kubernetes-broker` (in West cluster for PoC)
- **Network**: CUDN network named "blue"
- **Service**: `test-service` in namespace `blue`
- **Pod**: Running on kind-west-worker with CUDN IP `10.50.1.5`

### Validation Steps

1. **Create ServiceExport in West cluster**:
```bash
kubectl --context kind-kind-west apply -f - <<EOF
apiVersion: multicluster.x-k8s.io/v1alpha1
kind: ServiceExport
metadata:
  name: test-service
  namespace: blue
EOF
```

2. **Verify ServiceExport in Broker**:
```bash
kubectl --context kind-kind-west get serviceexport -n ovn-kubernetes-broker west-blue-test-service -o yaml
```

Expected output:
```yaml
apiVersion: broker.ovn.org/v1alpha1
kind: ServiceExport
metadata:
  name: west-blue-test-service
  namespace: ovn-kubernetes-broker
  labels:
    multicluster.kubernetes.io/service-name: test-service
    multicluster.kubernetes.io/source-cluster: west
    multicluster.kubernetes.io/source-namespace: blue
    networking.k8s.ovn.org/network: blue
spec:
  ports:
  - port: 80
    protocol: TCP
  serviceName: test-service
  serviceNamespace: blue
status:
  clusterID: west
  endpoints:
  - address: 10.50.1.5
    nodeName: kind-west-worker
    ready: true
  networkName: blue
```

3. **Check MCS handler logs**:
```bash
kubectl --context kind-kind-west logs -n ovn-kubernetes deployment/ovnkube-control-plane -c ovnkube-cluster-manager --tail=50
```

Expected log entries:
```
MCS handler: ServiceExport added: blue/test-service
Exporting service blue/test-service to broker
Service blue/test-service is on CUDN network: blue
Collected 1 endpoints for service blue/test-service on network blue
Publishing ServiceExport /west-blue-test-service from cluster west to broker
Created ServiceExport west-blue-test-service
Successfully exported service blue/test-service to broker (network: blue, endpoints: 1)
```

### Key Findings

1. **CUDN Mirrored EndpointSlices**:
   - Use label: `k8s.ovn.org/service-name` (not `kubernetes.io/service-name`)
   - Use annotation: `k8s.ovn.org/endpointslice-network: cluster_udn_<networkname>`

2. **Status Subresource**:
   - CRDs with `+kubebuilder:subresource:status` require separate UpdateStatus() calls
   - Update() only updates spec fields
   - UpdateStatus() updates status fields

3. **Dynamic Informers**:
   - Return `*unstructured.Unstructured` objects
   - Require conversion using `runtime.DefaultUnstructuredConverter`

4. **Cluster Manager Limitations**:
   - Doesn't have EndpointSlice informer/lister by default
   - Must use Kubernetes client directly for EndpointSlice queries

## Build and Deployment

### Build Process

1. **Build Go binaries**:
```bash
make -C go-controller
```

2. **Copy binaries to dist/images**:
```bash
cp go-controller/_output/go/bin/* dist/images/
```

3. **Build Docker image**:
```bash
docker build -t quay.io/yboaron/ovnk:f7 -f dist/images/Dockerfile.custom dist/images/
```

4. **Push image**:
```bash
docker push quay.io/yboaron/ovnk:f7
```

5. **Deploy to clusters**:
```bash
kubectl --context kind-kind-west set image deployment/ovnkube-control-plane -n ovn-kubernetes ovnkube-cluster-manager=quay.io/yboaron/ovnk:f7
kubectl --context kind-kind-east set image deployment/ovnkube-control-plane -n ovn-kubernetes ovnkube-cluster-manager=quay.io/yboaron/ovnk:f7
```

### Custom Dockerfile

Created `dist/images/Dockerfile.custom` to simplify build process (avoids complex multi-stage builds):

```dockerfile
FROM quay.io/fedora/fedora:42

USER root
ENV PYTHONDONTWRITEBYTECODE yes

# install needed rpms
RUN INSTALL_PKGS=" \
    python3-pip python3-pyyaml bind-utils procps-ng openssl numactl-libs firewalld-filesystem \
    libpcap hostname kubernetes-client util-linux \
    ovn ovn-central ovn-host python3-openvswitch tcpdump openvswitch-test python3-pyOpenSSL \
    iptables nftables iproute iputils strace socat \
    libreswan openvswitch-ipsec \
    " && \
    dnf install --best --refresh -y --setopt=tsflags=nodocs $INSTALL_PKGS && \
    dnf clean all && rm -rf /var/cache/dnf/*

# Copy pre-built binaries
RUN mkdir -p /usr/libexec/cni/
COPY ovnkube ovn-kube-util ovndbchecker hybrid-overlay-node ovnkube-identity ovnkube-observ /usr/bin/
COPY ovn-k8s-cni-overlay /usr/libexec/cni/ovn-k8s-cni-overlay
# ...
```

## Next Steps

### 1. Service Import Implementation

- [ ] Implement importer.go to create Services and EndpointSlices from broker ServiceExports
- [ ] Handle ClusterSetIP allocation
- [ ] Sync imported services to service controller

### 2. OVN Load Balancer Integration

- [ ] Service controller should create OVN load balancers for imported services
- [ ] Use remote endpoints (from other clusters) as backends
- [ ] Handle mixed local + remote endpoints

### 3. End-to-End Testing

- [ ] Test connectivity: pod@East → ClusterSetIP → OVN LB → pod@West
- [ ] Verify routing works across cluster boundaries
- [ ] Test failover when remote endpoints change

### 4. ClusterSetIP Allocation ✅

- [x] Implement per-cluster ClusterSetIP allocation (each cluster uses its own service CIDR)
- [x] Per MCS API KEP-1645: "IPs may be used clusterset-wide or assigned on a per-cluster basis"
- [x] No centralized IP allocator needed - Kubernetes auto-assigns from local service CIDR

### 5. Multi-Cluster DNS

- [ ] Implement ServiceImport DNS records
- [ ] Format: `<service>.<namespace>.svc.clusterset.local`
- [ ] Resolve to ClusterSetIP

### 6. Testing and Validation

- [ ] Unit tests for MCS handler, exporter, importer
- [ ] Integration tests for end-to-end flow
- [ ] Scale testing with multiple services and clusters

### 7. Production Readiness

- [ ] Add proper error handling and retries
- [ ] Implement health checks and monitoring
- [ ] Add metrics for service export/import
- [ ] Document operational procedures

## Image History

| Image | Changes | Status |
|-------|---------|--------|
| f1 | Initial build with MCS handler | Type assertion failed |
| f2 | Added unstructured → typed conversion | Nil pointer crash |
| f3 | Added nil checks and logging | Still crashing |
| f4 | Use client instead of lister for EndpointSlices | 0 endpoints collected |
| f5 | Check annotation instead of label for network | 0 endpoints collected |
| f6 | Use correct service label for CUDN EndpointSlices | 1 endpoint collected, status null |
| f7 | Fix status subresource update | ✅ Working! |

## References

- [KEP-1645: Multi-Cluster Services API](https://github.com/kubernetes/enhancements/tree/master/keps/sig-multicluster/1645-multi-cluster-services-api)
- [MCS API Documentation](https://github.com/kubernetes-sigs/mcs-api)
- [OVN-Kubernetes Documentation](https://github.com/ovn-org/ovn-kubernetes)
- [CUDN Implementation](https://github.com/ovn-org/ovn-kubernetes/blob/master/docs/design/user_defined_network.md)

---

### Issue 6: RBAC Permissions Missing for Service Import

**Problem**: Service import failing with forbidden errors.

**Error**:
```
failed to create ServiceImport: serviceimports.broker.ovn.org is forbidden: User "system:serviceaccount:ovn-kubernetes:ovnkube-cluster-manager" cannot create resource "serviceimports" in API group "broker.ovn.org"
```

**Root Cause**: Cluster manager service account lacks permissions to create/update Services, EndpointSlices, and ServiceImports in local cluster.

**Fix**: Added RBAC permissions to cluster manager ClusterRole:
```bash
kubectl patch clusterrole ovnkube-cluster-manager --type='json' -p='[
  {
    "op": "add",
    "path": "/rules/-",
    "value": {
      "apiGroups": [""],
      "resources": ["services"],
      "verbs": ["create", "update", "patch", "delete"]
    }
  },
  {
    "op": "add",
    "path": "/rules/-",
    "value": {
      "apiGroups": ["discovery.k8s.io"],
      "resources": ["endpointslices"],
      "verbs": ["create", "update", "patch", "delete"]
    }
  },
  {
    "op": "add",
    "path": "/rules/-",
    "value": {
      "apiGroups": ["broker.ovn.org"],
      "resources": ["serviceimports", "serviceimports/status"],
      "verbs": ["get", "list", "watch", "create", "update", "patch", "delete"]
    }
  }
]'
```

**Image**: f8

---

### Issue 7: ServiceImport CRD Missing

**Problem**: Service import failing - CRD not found.

**Error**:
```
failed to create ServiceImport: the server could not find the requested resource (post serviceimports.broker.ovn.org)
```

**Root Cause**: broker.ovn.org CRDs not installed in local clusters.

**Fix**: Created and applied ServiceImport CRD YAML:
```yaml
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: serviceimports.broker.ovn.org
spec:
  group: broker.ovn.org
  names:
    kind: ServiceImport
    plural: serviceimports
    singular: serviceimport
  scope: Namespaced
  versions:
  - name: v1alpha1
    served: true
    storage: true
    schema:
      openAPIV3Schema:
        type: object
        properties:
          spec:
            type: object
            properties:
              type:
                type: string
                enum: [ClusterSetIP, Headless]
              ips:
                type: array
                items:
                  type: string
              ports:
                type: array
                items:
                  type: object
          status:
            type: object
            properties:
              networkName:
                type: string
              clusters:
                type: array
                items:
                  type: object
    subresources:
      status: {}
```

**Image**: f8

---

### Issue 8: Importer Using Wrong Client for ServiceImport

**Problem**: Importer trying to create ServiceImports in broker cluster instead of local cluster.

**Root Cause**: Code used `BrokerClient().BrokerClient()` which accesses the broker's clientset.

**Fix**: Added local broker clientset to agent:
```go
// In agent.go
type Agent struct {
    localBrokerClient brokerclientset.Interface
    // ...
}

func NewAgent(config *AgentConfig) (*Agent, error) {
    // ...
    localBrokerClient, err := brokerclientset.NewForConfig(config.LocalKubeConfig)
    // ...
}

func (a *Agent) LocalBrokerClient() brokerclientset.Interface {
    return a.localBrokerClient
}

// In importer.go
// Use local broker client instead of broker's client
i.handler.agent.LocalBrokerClient().BrokerV1alpha1().ServiceImports(namespace).Create(...)
```

**Image**: f8

---

## Service Import Implementation Verified

### Resources Created in East Cluster

**1. ServiceImport** (`blue/test-service`):
```yaml
apiVersion: broker.ovn.org/v1alpha1
kind: ServiceImport
metadata:
  name: test-service
  namespace: blue
  labels:
    multicluster.kubernetes.io/service-name: test-service
    networking.k8s.ovn.org/network: blue
spec:
  type: ClusterSetIP
  ports:
  - port: 80
    protocol: TCP
status:
  networkName: blue
```

**2. Service** (`blue/test-service`):
```yaml
apiVersion: v1
kind: Service
metadata:
  name: test-service
  namespace: blue
  labels:
    multicluster.kubernetes.io/imported: "true"
    multicluster.kubernetes.io/service-name: test-service
    networking.k8s.ovn.org/network: blue
  annotations:
    multicluster.kubernetes.io/source-cluster: west
spec:
  type: ClusterIP
  clusterIP: 10.96.123.146
  ports:
  - port: 80
    protocol: TCP
    targetPort: 80
```

**3. EndpointSlice** (`blue/imported-test-service-west`):
```yaml
apiVersion: discovery.k8s.io/v1
kind: EndpointSlice
metadata:
  name: imported-test-service-west
  namespace: blue
  labels:
    k8s.ovn.org/service-name: test-service
    multicluster.kubernetes.io/service-name: test-service
    multicluster.kubernetes.io/source-cluster: west
    endpointslice.kubernetes.io/managed-by: ovn-k8s-mcs-controller
  annotations:
    k8s.ovn.org/endpointslice-network: cluster_udn_blue
addressType: IPv4
endpoints:
- addresses:
  - 10.50.1.5
  conditions:
    ready: true
  nodeName: kind-west-worker
ports:
- port: 80
  protocol: TCP
```

### Verification Logs

```
I0218 08:55:56.748184 importer.go:31] Importing service test-service from cluster west (network: blue)
I0218 08:55:56.761439 importer.go:165] Created ServiceImport blue/test-service
I0218 08:55:56.769134 importer.go:239] Created Service blue/test-service for imported service (ClusterIP: 10.96.123.146)
I0218 08:55:56.805618 importer.go:322] Created EndpointSlice blue/imported-test-service-west with 1 endpoints
I0218 08:55:56.805786 importer.go:56] Successfully imported service blue/test-service from cluster west (1 endpoints)
```

## Updated Image History

| Image | Changes | Status |
|-------|---------|--------|
| f1 | Initial build with MCS handler | Type assertion failed |
| f2 | Added unstructured → typed conversion | Nil pointer crash |
| f3 | Added nil checks and logging | Still crashing |
| f4 | Use client instead of lister for EndpointSlices | 0 endpoints collected |
| f5 | Check annotation instead of label for network | 0 endpoints collected |
| f6 | Use correct service label for CUDN EndpointSlices | 1 endpoint collected, status null |
| f7 | Fix status subresource update for ServiceExport | ✅ Export working! |
| f8 | Implement service import + fix local broker client | ✅ Import working! |

## Current Status

### ✅ Completed

1. **Service Export**: Services can be exported from West cluster to broker
   - ServiceExport created with full endpoint information
   - Broker receives service metadata and CUDN-specific pod IPs
   - Status subresource correctly updated

2. **Service Import**: Services imported from broker to East cluster
   - ServiceImport created in consuming cluster
   - Derived Service created with ClusterIP
   - EndpointSlice created with remote pod IPs from source cluster
   - All resources have correct CUDN labels and annotations

3. **CUDN Support**: Full support for Cluster User Defined Networks
   - Correct EndpointSlice labeling (`k8s.ovn.org/service-name`)
   - Correct network annotation (`k8s.ovn.org/endpointslice-network: cluster_udn_<name>`)
   - Network-specific pod IP collection

### 🚧 Next Steps

1. **OVN Load Balancer Integration**
   - Verify service controller picks up imported EndpointSlices
   - Check if OVN load balancer is created with remote endpoints
   - Test mixed local + remote endpoints

2. **End-to-End Connectivity Testing**
   - Deploy test pod in East cluster
   - Test connectivity to imported Service ClusterIP
   - Verify traffic reaches pod in West cluster (10.50.1.5)
   - Check OVN load balancer configuration

3. **ClusterSetIP Allocation** ✅
   - Per-cluster allocation model (no broker involvement)
   - Each cluster allocates its own ClusterSetIP from local service CIDR
   - ServiceImport.Spec.IPs contains the local cluster's ClusterSetIP
   - No cross-cluster IP coordination needed

4. **Production Readiness**
   - Add comprehensive error handling
   - Implement proper retries with backoff
   - Add metrics and monitoring
   - Document operational procedures
   - Create proper CRD generation pipeline

