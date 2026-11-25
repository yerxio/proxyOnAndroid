#!/system/bin/sh
# Runs at late_start service stage. Starts the proxy if it was enabled before reboot.
MODDIR=${0%/*}
until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 2; done
sleep 5
mkdir -p /data/adb/app_proxy/run
sh "$MODDIR/scripts/proxy.sh" boot >> /data/adb/app_proxy/run/boot.log 2>&1
