# MCS PoC - Simple Usage

## 🎯 Two Commands - That's It!

### Deploy Everything + Run All Tests
```bash
./deploy-mcs-e2e.sh
```

**What this does:**
- Creates Kind clusters (West + East)
- Installs OVN-Kubernetes with MCS support
- Sets up BGP/EVPN for inter-cluster routing
- Configures MCS broker and member clusters
- Deploys test service
- Runs comprehensive connectivity tests
- Shows datapath visualization

**Time:** ~15-20 minutes

### Cleanup Everything
```bash
./cleanup-all.sh
```

**What this does:**
- Deletes all Kind clusters
- Removes kubeconfig files
- Cleans up generated files

**Time:** ~10 seconds

---

## That's All You Need!

No manual steps. No configuration files to edit (unless you want to change the OVN-K repo path in `config.env`).

Just run `./deploy-mcs-e2e.sh` and watch it deploy and test everything automatically.

When done, run `./cleanup-all.sh` to remove everything.

---

## What You'll See

At the end of deployment, you'll see:

```
╔═══════════════════════════════════════════════════════════╗
║  ✓ MCS E2E DEPLOYMENT COMPLETE                          ║
╚═══════════════════════════════════════════════════════════╝

Summary:
  ✓ Base infrastructure deployed (Kind clusters + BGP/EVPN)
  ✓ MCS broker configured on West cluster
  ✓ MCS member clusters configured
  ✓ End-to-end connectivity verified
  ✓ Enhanced connectivity test with datapath visualization completed

[3/3] Testing Cross-Cluster Connectivity:

Test 1: Via Service ClusterIP (10.96.13.24)
  ✓ SUCCESS!
  Response:
    <!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01//EN"...
  ✓ Cross-cluster connectivity WORKING!
  ✓ Traffic successfully routed: East pod → East GW → West GW → West pod

Test 2: Via DNS (test-service.blue.svc.cluster.local)
  ✓ SUCCESS via DNS!
```

This confirms:
- ✅ Per-cluster ClusterSetIP allocation working
- ✅ Cross-cluster connectivity verified
- ✅ BGP/EVPN datapath operational
- ✅ MCS control plane functional

---

## For More Details

- [QUICKSTART.md](QUICKSTART.md) - Quick start guide with prerequisites
- [README-MCS.md](README-MCS.md) - Complete feature documentation
- [MCS_DATAPATH.md](MCS_DATAPATH.md) - Detailed 12-step packet flow
- [MCS_PER_CLUSTER_CLUSTERSETIP_SUCCESS.md](MCS_PER_CLUSTER_CLUSTERSETIP_SUCCESS.md) - Implementation verification
