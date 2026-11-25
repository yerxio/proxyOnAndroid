#!/system/bin/sh
# Runs on the boot after the module is removed. iptables rules are already gone after reboot.
rm -rf /data/adb/app_proxy
