#!/system/bin/sh
# KernelSU / Magisk install script (sourced by the installer).
SKIPUNZIP=0
DATA=/data/adb/app_proxy

ui_print "- App Proxy: setting permissions"
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm_recursive "$MODPATH/scripts" 0 0 0755 0755
set_perm "$MODPATH/bin/sing-box" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755

mkdir -p "$DATA/run"
if [ ! -f "$DATA/settings.conf" ]; then
  ui_print "- Creating default settings: $DATA/settings.conf"
  cat > "$DATA/settings.conf" <<'EOF'
ENABLED=0
PACKAGES=""
REDIR_PORT=7893
BYPASS_LAN=1
BLOCK_QUIC=1
BLOCK_IPV6=1
EOF
fi
chmod 700 "$DATA"
ui_print "- Data dir: $DATA (kept across module updates)"
ui_print "- Open the WebUI to pick apps and write config.json"
