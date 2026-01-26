#!/bin/bash
# Complete Cleanup Script
#
# This script removes all resources created by the deployment:
# - Kind clusters (West and East)
# - Generated kubeconfig files
# - Generated cluster-info.env file

set -e

echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  CLEANUP - Remove All Resources                         ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""

# Check if cluster-info.env exists to get cluster names
if [ -f cluster-info.env ]; then
  source cluster-info.env
  WEST_NAME="${WEST_CLUSTER_NAME:-kind-west}"
  EAST_NAME="${EAST_CLUSTER_NAME:-kind-east}"
else
  # Use default names if cluster-info.env doesn't exist
  WEST_NAME="kind-west"
  EAST_NAME="kind-east"
fi

#------------------------------------------------------------------------------
# Step 1: Delete Kind Clusters
#------------------------------------------------------------------------------
echo "[1/3] Deleting Kind clusters..."
echo ""

if kind get clusters 2>/dev/null | grep -q "^${WEST_NAME}$"; then
  echo "  Deleting West cluster ($WEST_NAME)..."
  kind delete cluster --name "$WEST_NAME"
  echo "  ✓ West cluster deleted"
else
  echo "  ⚠ West cluster not found (already deleted or never created)"
fi

echo ""

if kind get clusters 2>/dev/null | grep -q "^${EAST_NAME}$"; then
  echo "  Deleting East cluster ($EAST_NAME)..."
  kind delete cluster --name "$EAST_NAME"
  echo "  ✓ East cluster deleted"
else
  echo "  ⚠ East cluster not found (already deleted or never created)"
fi

echo ""

#------------------------------------------------------------------------------
# Step 2: Remove Generated Files
#------------------------------------------------------------------------------
echo "[2/3] Removing generated files..."
echo ""

FILES_TO_REMOVE=(
  "cluster-info.env"
  "kubeconfig-west"
  "kubeconfig-east"
)

for file in "${FILES_TO_REMOVE[@]}"; do
  if [ -f "$file" ]; then
    rm -f "$file"
    echo "  ✓ Removed: $file"
  else
    echo "  ⚠ Not found: $file (already removed)"
  fi
done

echo ""

#------------------------------------------------------------------------------
# Step 3: Clean Up Docker Network (if needed)
#------------------------------------------------------------------------------
echo "[3/3] Checking Docker networks..."
echo ""

# Check if kind network exists
if docker network ls | grep -q "kind"; then
  echo "  Kind Docker network still exists (may be used by other clusters)"
  echo "  To remove manually: docker network rm kind"
else
  echo "  ✓ No kind Docker network found"
fi

echo ""

#------------------------------------------------------------------------------
# Cleanup Complete
#------------------------------------------------------------------------------
echo "╔═══════════════════════════════════════════════════════════╗"
echo "║  ✓ CLEANUP COMPLETE                                      ║"
echo "╚═══════════════════════════════════════════════════════════╝"
echo ""
echo "Summary:"
echo "  ✓ Kind clusters deleted (west, east)"
echo "  ✓ Generated files removed"
echo "  ✓ Environment cleaned up"
echo ""
echo "You can now run './deploy-all.sh' to redeploy from scratch."
echo ""
echo "To verify cleanup:"
echo "  kind get clusters          # Should not show west or east"
echo "  docker ps                  # Should not show kind containers"
echo ""
