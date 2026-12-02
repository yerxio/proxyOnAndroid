#!/system/bin/sh
# App Proxy control script.
# Usage: proxy.sh start|stop|restart|boot|status|switch <id>|test <id>|check <file>|uids|rules|migrate
#
# Proxy profiles: each one is a complete sing-box config at profiles/<id>.json; the WebUI keeps
# their names/metadata in profiles.json. Only the profile named by ACTIVE_PROFILE runs.
#
# Traffic of the target apps' UIDs is redirected (iptables nat REDIRECT) to the
# sing-box "redirect" inbound on 127.0.0.1:$REDIR_PORT. sing-box runs as root
# (UID 0), so its own outgoing traffic is never matched -> no loop.

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
MODDIR=$(dirname "$SCRIPT_DIR")
DATA=/data/adb/app_proxy
BIN=$MODDIR/bin/sing-box
LEGACY_CFG=$DATA/config.json
PROFILES=$DATA/profiles
PROFILES_IDX=$DATA/profiles.json
CFG=
SETTINGS=$DATA/settings.conf
RUN=$DATA/run
LOG=$RUN/sing-box.log
PIDF=$RUN/sing-box.pid
UIDF=$RUN/uids
WDPID=$RUN/watchdog.pid
WDLOG=$RUN/watchdog.log

IPT="iptables -w 5"
IP6T="ip6tables -w 5"
CH_NAT=AP_NAT
CH_FLT=AP_FLT
CH_FLT6=AP_FLT6

LAN4="0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4"

log() { echo "[app_proxy] $*"; }
die() { echo "[app_proxy] ERROR: $*" >&2; exit 1; }

# Commands run from the KernelSU manager's WebUI inherit the manager app's cgroup
# (/apps/uid_X/pid_Y). Android kills every process in that cgroup when the manager app is
# swiped away or reclaimed, which would take sing-box down with it. Move this shell to the
# root cgroups first so everything it spawns is independent of the manager app.
detach_cgroup() {
  for f in /sys/fs/cgroup/cgroup.procs /dev/memcg/cgroup.procs /dev/cpuset/cgroup.procs \
           /dev/cpuctl/cgroup.procs /dev/blkio/cgroup.procs; do
    [ -w "$f" ] && echo $$ > "$f" 2>/dev/null
  done
}

load_settings() {
  ENABLED=0; PACKAGES=""; REDIR_PORT=7893; BYPASS_LAN=1; BLOCK_QUIC=1; BLOCK_IPV6=1; ACTIVE_PROFILE=""
  [ -f "$SETTINGS" ] && . "$SETTINGS"
  case "$REDIR_PORT" in ''|*[!0-9]*) die "invalid REDIR_PORT: $REDIR_PORT";; esac
  valid_id "$ACTIVE_PROFILE" || ACTIVE_PROFILE=""
}

set_setting() { # $1=key $2=value (value must not contain '/', '&' or newlines)
  [ -f "$SETTINGS" ] || return
  if grep -q "^$1=" "$SETTINGS"; then
    sed -i "s/^$1=.*/$1=$2/" "$SETTINGS"
  else
    echo "$1=$2" >> "$SETTINGS"
  fi
}
set_enabled() { set_setting ENABLED "$1"; }

# Profile ids are used in file paths and shell commands: allow only [a-z0-9_], 1-64 chars.
valid_id() {
  case "$1" in ''|*[!a-z0-9_]*) return 1 ;; esac
  [ ${#1} -le 64 ]
}

profile_file() { echo "$PROFILES/$1.json"; }

# Sets CFG to the config of the active profile (or the pre-profiles config.json).
resolve_cfg() {
  if [ -n "$ACTIVE_PROFILE" ]; then
    CFG=$(profile_file "$ACTIVE_PROFILE")
    [ -f "$CFG" ] && return 0
    echo "[app_proxy] ERROR: active profile '$ACTIVE_PROFILE' not found: $CFG" >&2
  elif [ -f "$LEGACY_CFG" ]; then
    CFG=$LEGACY_CFG; return 0
  else
    echo "[app_proxy] ERROR: no proxy profile selected (add one in the WebUI first)" >&2
  fi
  return 1
}

# One-time move from the single config.json to profiles/. Safe to run repeatedly.
do_migrate() {
  [ -d "$PROFILES" ] && return 0
  mkdir -p "$PROFILES" || return 1
  chmod 700 "$PROFILES"
  if [ -f "$LEGACY_CFG" ]; then
    mv -f "$LEGACY_CFG" "$PROFILES/default.json"
    now=$(date +%s)
    printf '{"version":1,"profiles":[{"id":"default","name":"默认配置","kind":"raw","updated":%s}]}\n' "$now" > "$PROFILES_IDX"
    set_setting ACTIVE_PROFILE default
    log "migrated config.json to profile 'default'"
  elif [ ! -f "$PROFILES_IDX" ]; then
    echo '{"version":1,"profiles":[]}' > "$PROFILES_IDX"
  fi
  chmod 600 "$PROFILES_IDX" "$PROFILES"/*.json 2>/dev/null
  return 0
}

# PACKAGES entries: "com.example.app" (all users' UIDs) or "uid:12345"
resolve_uids() {
  for p in $PACKAGES; do
    case "$p" in
      uid:*) echo "${p#uid:}" ;;
      *) pm list packages -U "$p" 2>/dev/null | awk -v want="package:$p" '
           $1 == want { for (i = 2; i <= NF; i++) if ($i ~ /^uid:/) { s = substr($i, 5); n = split(s, a, ","); for (j = 1; j <= n; j++) print a[j] } }' ;;
    esac
  done | grep -E '^[0-9]+$' | sort -un
}

pid_alive() {
  [ -f "$PIDF" ] || return 1
  pid=$(cat "$PIDF")
  [ -n "$pid" ] && [ -d "/proc/$pid" ] && grep -q sing-box "/proc/$pid/cmdline" 2>/dev/null
}

port_listening() {
  hex=$(printf '%04X' "$1")
  grep -q ":$hex 00000000:0000 0A" /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

del_jumps() { # $1=cmd $2=table $3=chain
  $1 -t "$2" -S OUTPUT 2>/dev/null | grep -- "-j $3\$" | sed 's/^-A /-D /' | while read -r rule; do
    eval "$1 -t $2 $rule"
  done
  $1 -t "$2" -F "$3" 2>/dev/null
  $1 -t "$2" -X "$3" 2>/dev/null
}

del_rules() {
  del_jumps "$IPT" nat "$CH_NAT"
  del_jumps "$IPT" filter "$CH_FLT"
  del_jumps "$IP6T" filter "$CH_FLT6"
  return 0
}

add_rules() { # $@ = uids
  $IPT -t nat -N $CH_NAT || return 1
  if [ "$BYPASS_LAN" = "1" ]; then
    for net in $LAN4; do $IPT -t nat -A $CH_NAT -d "$net" -j RETURN; done
  else
    $IPT -t nat -A $CH_NAT -d 127.0.0.0/8 -j RETURN
  fi
  $IPT -t nat -A $CH_NAT -p tcp -j REDIRECT --to-ports "$REDIR_PORT" || return 1

  $IPT -t filter -N $CH_FLT || return 1
  [ "$BLOCK_QUIC" = "1" ] && $IPT -t filter -A $CH_FLT -p udp --dport 443 -j REJECT

  if [ "$BLOCK_IPV6" = "1" ]; then
    $IP6T -t filter -N $CH_FLT6 || return 1
    $IP6T -t filter -A $CH_FLT6 -o lo -j RETURN
    $IP6T -t filter -A $CH_FLT6 -j REJECT
  fi

  for uid in "$@"; do
    $IPT -t nat -I OUTPUT 1 -p tcp -m owner --uid-owner "$uid" -j $CH_NAT || return 1
    $IPT -t filter -I OUTPUT 1 -m owner --uid-owner "$uid" -j $CH_FLT || return 1
    if [ "$BLOCK_IPV6" = "1" ]; then
      $IP6T -t filter -I OUTPUT 1 -m owner --uid-owner "$uid" -j $CH_FLT6 || return 1
    fi
  done
}

kill_core() {
  if pid_alive; then
    pid=$(cat "$PIDF")
    kill "$pid" 2>/dev/null
    i=0
    while [ -d "/proc/$pid" ] && [ $i -lt 20 ]; do sleep 0.2; i=$((i + 1)); done
    [ -d "/proc/$pid" ] && kill -9 "$pid" 2>/dev/null
  fi
  rm -f "$PIDF"
}

kill_watchdog() {
  if [ -f "$WDPID" ]; then
    wpid=$(cat "$WDPID")
    rm -f "$WDPID"   # the watchdog also exits on its own once its pid file is gone
    [ -n "$wpid" ] && grep -q watchdog "/proc/$wpid/cmdline" 2>/dev/null && kill "$wpid" 2>/dev/null
  fi
}

watchdog_alive() {
  [ -f "$WDPID" ] && wpid=$(cat "$WDPID") && [ -n "$wpid" ] && grep -q watchdog "/proc/$wpid/cmdline" 2>/dev/null
}

do_stop() {
  kill_watchdog
  del_rules
  kill_core
  rm -f "$UIDF"
}

# Start sing-box and wait until the redirect inbound is listening. Returns 1 on failure.
spawn_core() {
  # keep the log from growing without bound
  if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 2097152 ]; then
    mv -f "$LOG" "$LOG.old"
  fi
  echo "===== start $(date '+%F %T') =====" >> "$LOG"
  nohup "$BIN" run -c "$CFG" -D "$RUN" < /dev/null >> "$LOG" 2>&1 &
  echo $! > "$PIDF"

  i=0
  until port_listening "$REDIR_PORT"; do
    if ! pid_alive; then echo "[app_proxy] ERROR: sing-box exited, see $LOG" >&2; return 1; fi
    i=$((i + 1))
    if [ $i -ge 25 ]; then
      kill_core
      echo "[app_proxy] ERROR: sing-box is not listening on port $REDIR_PORT (does config.json have a redirect inbound on that port?)" >&2
      return 1
    fi
    sleep 0.2
  done
}

do_start() {
  detach_cgroup
  load_settings
  mkdir -p "$RUN"
  [ -x "$BIN" ] || die "sing-box binary not found: $BIN"
  resolve_cfg || exit 1
  "$BIN" check -c "$CFG" || die "sing-box config check failed ($CFG)"
  uids=$(resolve_uids)
  [ -n "$uids" ] || die "no target UID resolved from PACKAGES='$PACKAGES'"

  do_stop
  spawn_core || exit 1

  # shellcheck disable=SC2086
  if ! add_rules $uids; then
    do_stop
    die "failed to install iptables rules"
  fi
  echo "$uids" > "$UIDF"
  set_enabled 1
  nohup sh "$SCRIPT_DIR/proxy.sh" watchdog < /dev/null >> "$WDLOG" 2>&1 &
  log "started, profile=${ACTIVE_PROFILE:-config.json}, pid=$(cat "$PIDF"), uids=$(echo $uids)"
}

# Make <id> the active profile; restarts the proxy if it is running.
do_switch() {
  id=$1
  valid_id "$id" || die "invalid profile id: $id"
  f=$(profile_file "$id")
  [ -f "$f" ] || die "profile not found: $f"
  [ -x "$BIN" ] || die "sing-box binary not found: $BIN"
  "$BIN" check -c "$f" || die "sing-box config check failed ($f)"
  load_settings
  set_setting ACTIVE_PROFILE "$id"
  if [ "$ENABLED" = "1" ] || pid_alive; then
    log "switched to profile '$id', restarting"
    do_start
  else
    log "switched to profile '$id'"
  fi
}

# Fetch a URL through the profile's default outbound. Prints ok=1|0, ms=<elapsed>, err=<text>.
# This runs a separate, short-lived sing-box that does not start the inbounds, so it works
# while the proxy is running.
do_test() {
  id=$1
  valid_id "$id" || die "invalid profile id: $id"
  f=$(profile_file "$id")
  [ -f "$f" ] || die "profile not found: $f"
  url=${2:-http://connect.rom.miui.com/generate_204}   # reachable from mainland China too
  mkdir -p "$RUN/test"
  t0=$(date +%s.%N)
  out=$(timeout 10 "$BIN" tools fetch -c "$f" -D "$RUN/test" --disable-color "$url" 2>&1 >/dev/null)
  rc=$?
  t1=$(date +%s.%N)
  # mksh arithmetic is 32-bit: let awk (doubles) do the subtraction
  ms=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%d", (b - a) * 1000 }')
  if [ $rc -eq 0 ]; then
    echo "ok=1"; echo "ms=$ms"
  else
    [ $rc -eq 124 ] && out="timeout after 10s"
    echo "ok=0"; echo "ms=$ms"
    echo "err=$(echo "$out" | grep -iE 'error|fatal|timeout' | tail -n 1 | sed -E 's/^.*(ERROR|FATAL)[^ ]* *//; s/^Get "[^"]*": //')"
  fi
}

# Restarts sing-box if it dies while the proxy is enabled. If it keeps dying, removes the
# iptables rules so the target apps are not left pointing at a dead port (= no network).
do_watchdog() {
  detach_cgroup
  echo $$ > "$WDPID"
  fails=0
  while :; do
    sleep 5
    [ "$(cat "$WDPID" 2>/dev/null)" = "$$" ] || exit 0   # stopped or replaced
    load_settings
    [ "$ENABLED" = "1" ] || exit 0
    if pid_alive; then fails=0; continue; fi
    fails=$((fails + 1))
    resolve_cfg || fails=99   # profile gone: nothing to restart
    log "$(date '+%F %T') sing-box is not running, restart attempt $fails"
    if [ $fails -gt 5 ]; then
      log "$(date '+%F %T') giving up: removing iptables rules so target apps keep their network"
      del_rules
      rm -f "$WDPID" "$UIDF"
      set_enabled 0
      exit 1
    fi
    spawn_core && log "$(date '+%F %T') sing-box restarted, pid=$(cat "$PIDF")"
  done
}

do_status() {
  load_settings
  if pid_alive; then echo "running=1"; echo "pid=$(cat "$PIDF")"; else echo "running=0"; echo "pid="; fi
  if $IPT -t nat -S $CH_NAT >/dev/null 2>&1; then echo "rules=1"; else echo "rules=0"; fi
  if watchdog_alive; then echo "watchdog=1"; else echo "watchdog=0"; fi
  echo "enabled=$ENABLED"
  echo "profile=$ACTIVE_PROFILE"
  echo "port=$REDIR_PORT"
  echo "packages=$PACKAGES"
  echo "uids=$( [ -f "$UIDF" ] && echo $(cat "$UIDF"))"
  echo "redirect_pkts=$($IPT -t nat -nvxL $CH_NAT 2>/dev/null | awk '/REDIRECT/ { print $1 }')"
  echo "redirect_bytes=$($IPT -t nat -nvxL $CH_NAT 2>/dev/null | awk '/REDIRECT/ { print $2 }')"
  echo "quic_rejected=$($IPT -t filter -nvxL $CH_FLT 2>/dev/null | awk '/REJECT/ { print $1 }')"
  echo "ipv6_rejected=$($IP6T -t filter -nvxL $CH_FLT6 2>/dev/null | awk '/REJECT/ { print $1 }')"
  echo "version=$("$BIN" version 2>/dev/null | head -n 1)"
}

case "$1" in
  start) do_start ;;
  stop) load_settings; do_stop; set_enabled 0; log "stopped" ;;
  restart) do_start ;;
  boot)
    # Restore the state from before the reboot: start again if the proxy was on (ENABLED=1,
    # set by start, cleared by stop). Leftover pid files are stale; iptables rules are gone.
    do_migrate
    rm -f "$PIDF" "$UIDF" "$WDPID"
    load_settings
    if [ "$ENABLED" = "1" ]; then
      log "$(date '+%F %T') boot: proxy was on before reboot, starting"
      do_start
    else
      log "$(date '+%F %T') boot: proxy was off before reboot, not starting"
    fi ;;
  status) do_status ;;
  watchdog) do_watchdog ;;
  switch) [ -n "$2" ] || die "usage: $0 switch <id>"; do_switch "$2" ;;
  test) [ -n "$2" ] || die "usage: $0 test <id> [url]"; do_test "$2" "$3" ;;
  migrate) do_migrate ;;
  check)
    [ -n "$2" ] || die "usage: $0 check <file>"
    "$BIN" check -c "$2" && echo "config ok" ;;
  uids) load_settings; resolve_uids ;;
  rules)
    echo "== nat OUTPUT =="; $IPT -t nat -S OUTPUT | grep -- "-j $CH_NAT"
    echo "== nat $CH_NAT =="; $IPT -t nat -nvxL $CH_NAT 2>&1
    echo "== filter $CH_FLT =="; $IPT -t filter -nvxL $CH_FLT 2>&1
    echo "== ip6 filter $CH_FLT6 =="; $IP6T -t filter -nvxL $CH_FLT6 2>&1 ;;
  *) echo "usage: $0 start|stop|restart|boot|status|switch <id>|test <id> [url]|check <file>|uids|rules|migrate|watchdog"; exit 1 ;;
esac
