# SVD (Single VXLAN Device) Datapath Conversion

This document explains the conversion from MVD (Multiple VXLAN Devices) to SVD (Single VXLAN Device) approach, aligning with the [OVN-Kubernetes EVPN KEP](https://github.com/ovn-kubernetes/ovn-kubernetes/blob/master/docs/okeps/okep-5088-evpn.md).

## Branch Organization

- **main branch**: MVD implementation (simpler, easier to understand)
- **svd-datapath branch**: SVD implementation (production-aligned, scalable)

## Key Changes

### 1. VXLAN Device Configuration

**Before (MVD):**
```bash
# Separate VXLAN device per VNI
ip link add vxlan-blue type vxlan id 100 dstport 4789 dev breth0 nolearning
ip link add vxlan-red type vxlan id 200 dstport 4789 dev breth0 nolearning
ip link add vxlan-blue-l3 type vxlan id 10000 dstport 4789 dev breth0 nolearning
ip link add vxlan-red-l3 type vxlan id 20000 dstport 4789 dev breth0 nolearning
```

**After (SVD):**
```bash
# Single VXLAN device with vnifilter for all VNIs
ip link add vxlan0 type vxlan dstport 4789 local $IP dev breth0 nolearning external vnifilter
```

### 2. Bridge Configuration

**Before (MVD):**
```bash
# Each VXLAN device attached directly to VRF
ip link set vxlan-blue master blue
ip link set vxlan-red master red
```

**After (SVD):**
```bash
# Single bridge with VLAN filtering
ip link add br0 type bridge vlan_filtering 1 vlan_default_pvid 0
ip link set vxlan0 master br0
```

### 3. VLAN-to-VNI Mapping

**New in SVD:**
```bash
# Blue L3VNI (VNI 10000) → VLAN 11
bridge vlan add dev br0 vid 11 self
bridge vlan add dev vxlan0 vid 11
bridge vni add dev vxlan0 vni 10000
bridge vlan add dev vxlan0 vid 11 tunnel_info id 10000

# Red L3VNI (VNI 20000) → VLAN 12
bridge vlan add dev br0 vid 12 self
bridge vlan add dev vxlan0 vid 12
bridge vni add dev vxlan0 vni 20000
bridge vlan add dev vxlan0 vid 12 tunnel_info id 20000

# Blue L2VNI (VNI 100) → VLAN 21
bridge vlan add dev br0 vid 21 self
bridge vlan add dev vxlan0 vid 21
bridge vni add dev vxlan0 vni 100
bridge vlan add dev vxlan0 vid 21 tunnel_info id 100

# Red L2VNI (VNI 200) → VLAN 22
bridge vlan add dev br0 vid 22 self
bridge vlan add dev vxlan0 vid 22
bridge vni add dev vxlan0 vni 200
bridge vlan add dev vxlan0 vid 22 tunnel_info id 200
```

### 4. L3-SVI Configuration

**Before (MVD):**
```bash
# Separate bridges for L3-SVI
ip link add br-blue-l3 type bridge
ip link set br-blue-l3 master blue
ip link set vxlan-blue-l3 master br-blue-l3
```

**After (SVD):**
```bash
# VLAN sub-interfaces for L3-SVI
ip link add link br0 name br0.11 type vlan id 11
ip link set br0.11 master blue
ip link set br0.11 up

ip link add link br0 name br0.12 type vlan id 12
ip link set br0.12 master red
ip link set br0.12 up
```

### 5. L2 VLAN Sub-Interfaces

**New in SVD:**
```bash
# VLAN sub-interfaces for L2VNI (with tunnel IPs)
ip link add link br0 name br0.21 type vlan id 21
ip link set br0.21 master blue
ip addr add $tunnel_ip_local dev br0.21

ip link add link br0 name br0.22 type vlan id 22
ip link set br0.22 master red
ip addr add $tunnel_ip_local dev br0.22
```

### 6. Routing Configuration

**Before (MVD):**
```bash
ip route add $remote_cidr via $tunnel_ip dev vxlan-blue vrf blue
```

**After (SVD):**
```bash
ip route add $remote_cidr via $tunnel_ip dev br0.21 vrf blue
```

### 7. FRR L3VNI Configuration

**Before (MVD):**
- Created separate bridges `br-blue-l3` and `br-red-l3` for RMAC generation
- Attached L3 VXLAN devices to these bridges

**After (SVD):**
- VLAN sub-interfaces `br0.11` and `br0.12` provide RMAC
- Script verifies these interfaces exist (created by dataplane script)

## VLAN ID Allocation

| VNI   | Purpose      | VLAN ID | Interface | VRF  |
|-------|--------------|---------|-----------|------|
| 100   | Blue L2VNI   | 21      | br0.21    | blue |
| 10000 | Blue L3VNI   | 11      | br0.11    | blue |
| 200   | Red L2VNI    | 22      | br0.22    | red  |
| 20000 | Red L3VNI    | 12      | br0.12    | red  |

## Modified Scripts

1. **scripts/3-configure-dataplane.sh**
   - Replaced MVD device creation with SVD
   - Added VLAN-to-VNI mappings
   - Created VLAN sub-interfaces for L3-SVI and L2VNI
   - Updated routing to use VLAN sub-interfaces

2. **scripts/2b-configure-evpn-l3vni.sh**
   - Removed bridge creation for L3VNI
   - Added verification of VLAN sub-interfaces
   - Updated documentation and messages

3. **README.md**
   - Updated to explain both branches
   - Clarified MVD vs SVD trade-offs

## Traffic Flow (SVD)

**Inter-cluster packet flow:**
```
Pod → OVN → ovn-k8s-mp → VRF → VLAN sub-interface (br0.21) →
Bridge (br0) → VXLAN (vxlan0) with VNI tagging → Remote VTEP
```

**Key differences from MVD:**
- Single VXLAN device handles all VNIs using vnifilter
- VLAN tags used internally to segment traffic
- Kernel automatically maps VLAN tags to VNI for encapsulation
- More efficient use of kernel resources

## Benefits of SVD

1. **Scalability**: Fewer kernel netdevices (1 VXLAN device vs N devices)
2. **KEP Alignment**: Matches production OVN-Kubernetes design
3. **Resource Efficiency**: Single bridge, single VXLAN device
4. **Standard Approach**: Uses 802.1Q VLAN tagging, widely supported

## Limitations

1. **VLAN Limit**: Maximum 4096 UDNs per node (VLAN ID space)
2. **Complexity**: More complex initial setup
3. **Kernel Support**: Requires vnifilter support (kernel 5.7+)

## Testing Status

✅ **VERIFIED AND WORKING** (as of 2026-02-01)

The SVD implementation has been fully tested and verified with successful results:

### Connectivity Tests
- **Blue UDN**: West (10.50.1.5) ↔ East (10.51.1.5) - ✅ PASSED (0% packet loss)
- **Red UDN**: West (10.60.1.5) ↔ East (10.61.1.5) - ✅ PASSED (0% packet loss)

### BGP EVPN Type-5 Routes
- ✅ All CUDN prefixes advertised correctly via BGP EVPN
- ✅ Route Targets properly configured (RT:65001:10000, RT:65002:10000, etc.)
- ✅ Route Distinguishers using VTEP-IP:VNI format
- ✅ RMACs preserved in Type-5 routes

### FRR Datapath Programming
- ✅ Kernel VRF routing tables correctly programmed from BGP
- ✅ Blue VRF: `10.51.1.0/24 via 172.18.0.9 dev br0.11 proto bgp`
- ✅ Red VRF: `10.61.1.0/24 via 172.18.0.9 dev br0.12 proto bgp`

### SVD Configuration Verification
- ✅ Single VXLAN device (vxlan0) with external vnifilter
- ✅ VLAN tunnel enabled via `bridge link set vlan_tunnel on`
- ✅ VLAN-to-VNI mappings working (VLAN 11→VNI 10000, VLAN 12→VNI 20000)
- ✅ L3-SVI interfaces (br0.11, br0.12) properly attached to VRFs

### Testing Commands
```bash
# Deploy the SVD implementation
./deploy-all.sh

# Or manually:
source cluster-info.env
./scripts/1-create-udns.sh
./scripts/2-configure-bgp.sh
./scripts/3-configure-dataplane.sh
./scripts/2b-configure-evpn-l3vni.sh
./scripts/4-test-connectivity.sh
```

The SVD implementation matches the MVD implementation behavior while using the scalable single VXLAN device approach aligned with the OVN-Kubernetes EVPN KEP.
