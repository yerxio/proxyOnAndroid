#!/system/bin/sh
# Runs at late_start service stage. Does NOT start the proxy: it only resets the
# state so the proxy is off after every reboot.
MODDIR=${0%/*}
until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 2; done
sleep 5
mkdir -p /data/adb/app_proxy/run
sh "$MODDIR/scripts/proxy.sh" boot >> /data/adb/app_proxy/run/boot.log 2>&1
