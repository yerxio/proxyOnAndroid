#!/system/bin/sh
# KernelSU "Action" button: toggle the proxy.
MODDIR=${0%/*}
if sh "$MODDIR/scripts/proxy.sh" status | grep -q '^running=1'; then
  sh "$MODDIR/scripts/proxy.sh" stop
else
  sh "$MODDIR/scripts/proxy.sh" start
fi
