#!/bin/sh
# shellcheck shell=busybox
# Mock functions are called by modules sourced at runtime.
# shellcheck disable=SC2329
# Run from repository root. No UCI, network, package manager or real service calls.
set -e
NFQWS_MENU_LIB_ONLY=1
. ./nfqws-menu.sh
for module in modules/*.sh; do
  # shellcheck source=/dev/null
  . "$module"
done
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
CONF_BASE_DIR="$sandbox/etc"
INIT_BASE_DIR="$sandbox/init"
CACHE_DIR="$sandbox/cache"
MENU_PIDFILE="$sandbox/menu.pid"
mkdir -p "$CONF_BASE_DIR/config" "$INIT_BASE_DIR"
info() { :; }
warn() { :; }
error() { echo "$*" >> "$sandbox/errors"; }
ask() { :; }
fail() { echo "FAIL $*" >&2; exit 1; }
reject() { if "$@"; then fail "unexpected success: $*"; fi; }
read_menu() { read -r "$1"; }
confirm_no() { return 1; }
reload_dns_service() { return 0; }
module_need() { return 0; }
download_file() { return 1; }
service_restart() { echo "$1" >> "$sandbox/restarts"; }

echo 'DNS first binding, repeat, selective deletion and rollback'
routes=""
echo original > "$CONF_BASE_DIR/config/dhcp"
echo proxy > "$CONF_BASE_DIR/config/https-dns-proxy"
uci() {
  [ "$1" != -q ] || shift
  case "$1" in
    changes|revert) return 0 ;;
    get) echo "$routes" ;;
    batch) cat >> "$sandbox/batch" ;;
    del_list) echo "$2" >> "$sandbox/deleted" ;;
    commit) echo changed > "$CONF_BASE_DIR/config/$2"; [ "${fail_commit:-0}" = 0 ] ;;
    *) fail "unexpected UCI command $*" ;;
  esac
}
owrt_bind_domains_to_port 'a.example b.example a.example' 5053
[ "$(grep -c ^add_list "$sandbox/batch")" = 2 ]
routes='/a.example/127.0.0.1#5053 /a.example/192.0.2.1 /a.example/127.0.0.1#5054'
owrt_bind_domains_to_port a.example 5053
[ "$(grep -c ^add_list "$sandbox/batch")" = 2 ]
owrt_unbind_menu <<EOF >/dev/null
2
EOF
[ "$(cat "$sandbox/deleted")" = 'dhcp.@dnsmasq[0].server=/a.example/127.0.0.1#5054' ]
echo original > "$CONF_BASE_DIR/config/dhcp"
fail_commit=1
reject owrt_bind_domains_to_port new.example 5053
[ "$(cat "$CONF_BASE_DIR/config/dhcp")" = original ]
fail_commit=0
(
  fail_commit=1
  mutate_both() {
    echo changed > "$CONF_BASE_DIR/config/https-dns-proxy"
    uci commit dhcp
  }
  printf '#!/bin/sh\nexit 0\n' > "$INIT_BASE_DIR/https-dns-proxy"
  chmod +x "$INIT_BASE_DIR/https-dns-proxy"
  reject dns_transaction 'dhcp https-dns-proxy' mutate_both
  [ "$(cat "$CONF_BASE_DIR/config/dhcp")" = original ]
  [ "$(cat "$CONF_BASE_DIR/config/https-dns-proxy")" = proxy ]
)

echo 'Hosts marker validation and retention'
hosts="$CONF_BASE_DIR/hosts"
printf 'before\n%s\nafter\n' "$HOSTS_MARK_BEGIN" > "$hosts"
cp "$hosts" "$sandbox/before"
reject host_entries_apply
cmp "$hosts" "$sandbox/before"
echo before > "$hosts"
printf '192.0.2.1\ta.example\n' > "$sandbox/input"
host_entries_apply "$sandbox/input"
echo after >> "$hosts"
host_entries_apply
[ "$(cat "$hosts")" = "$(printf 'before\nafter')" ]
for i in 1 2 3 4 5 6; do backup_file "$hosts"; done
set -- "$hosts".bak.*
[ "$#" = 5 ]

echo 'Hosts HTTPS selection, dual stack and confirmed cleanup'
(
  curl() {
    case "$*" in
      --version) echo curl ;;
      *192.0.2.2*|*down.example*) return 1 ;;
      *) printf 200 ;;
    esac
  }
  printf '192.0.2.1\ta.example\n192.0.2.9\tdown.example\n' > "$sandbox/base"
  host_entries_apply "$sandbox/base"
  printf '192.0.2.2\ta.example\n192.0.2.3\ta.example\n2001:db8::1\ta.example\n' > "$sandbox/hosts-in"
  hosts_checked_apply update "$sandbox/hosts-in"
  grep -q '^192.0.2.3 a.example' "$hosts"
  grep -q '^2001:db8::1 a.example' "$hosts"
  reject grep -q '^192.0.2.1 a.example' "$hosts"
  hosts_checked_apply cleanup
  grep -q down.example "$hosts"
  confirm_no() { return 0; }
  hosts_checked_apply cleanup
  reject grep -q down.example "$hosts"
  grep -q '^after$' "$hosts"
)

echo 'Package version picker, cancellation, offline fallback and downgrade'
(
  fetch_url() {
    echo '[{"tag_name":"v1.5.4"},{"tag_name":"v1.10.1"},{"tag_name":"v1.5.4"},{"tag_name":"rc"}]'
  }
  pick_package_version nfqws/nfqws2-keenetic <<EOF >/dev/null
1
EOF
  [ "$PICKED_VERSION" = 1.10.1 ]
  pick_package_version nfqws/nfqws2-keenetic <<EOF >/dev/null
3
v1.2.3
EOF
  [ "$PICKED_VERSION" = 1.2.3 ]
  pick_package_version nfqws/nfqws2-keenetic <<EOF >/dev/null
0
EOF
  [ -z "$PICKED_VERSION" ]
  fetch_url() { return 1; }
  fetch_pkg_version_file() { return 1; }
  [ "$(package_versions nfqws/nfqws2-keenetic | head -n 1)" = 1.6.1 ]
  pkg_backend() { echo opkg; }
  pkg_install_file() { echo "$*"; }
  [ "$(install_selected_file local.ipk downgrade)" = '--force-downgrade local.ipk' ]
  [ "$(install_selected_file local.ipk install)" = local.ipk ]
)

echo 'IPSet version isolation, both restart attempts, CLI status'
need_nfqws_installed() { return 0; }
pick_nfqws_ver() { NFQWS_VER=both; }
_ipset_fetch_clean() { echo "$1" > "$2"; _LIST_CLEAN_COUNT=1; }
service_restart() { echo "$1" >> "$sandbox/restarts"; [ "$1" != "$(nfqws_init_path 1)" ]; }
reject run_menu_choice 3 <<EOF >/dev/null
2
EOF
[ "$NFQWS_VER" = both ]
[ "$(cat "$(nfqws_lists_dir 1)/ipset.list")" = "$IPSET_NFQWS1_URL" ]
[ "$(cat "$(nfqws_lists_dir 2)/ipset.list")" = "$IPSET_NFQWS2_URL" ]
[ "$(wc -l < "$sandbox/restarts")" -eq 2 ]
run_menu_choice 3 <<EOF >/dev/null
0
EOF
reject _rkn_apply_for_ver 1 unused 0 1

echo 'Strategy validation, offline WAN, separate WAN6, failed restart'
conf=$(nfqws_conf_path 1)
stage="$conf.new"
echo ISP_INTERFACE=eth3 > "$stage"
reject strategy_valid "$stage"
printf 'NFQWS_ARGS="--filter-tcp=443"\nTCP_PORTS=443\nUDP_PORTS=443\nIPV6_ENABLED=0\n' >> "$stage"
detect_isp_interface() { :; }
iface_has_global_ipv6() { return 1; }
ubus() { :; }
jsonfilter() { :; }
fix_isp_interface "$stage" ppp0 1 >/dev/null
[ "$(_conf_get_kv "$stage" ISP_INTERFACE)" = ppp0 ]
[ "$(_conf_get_kv "$stage" IPV6_ENABLED)" = 1 ]
jsonfilter() { echo wan6; }
iface_has_global_ipv6() { case "$1" in *wan6*) return 0 ;; *) return 1 ;; esac; }
fix_isp_interface "$stage" ppp0 1 >/dev/null
[ "$(_conf_get_kv "$stage" ISP_INTERFACE)" = "ppp0 wan6" ]
echo "LIST=--hostlist=$sandbox/missing.list" > "$sandbox/bad"
reject verify_strategy_files "$sandbox/bad"
[ ! -e "$sandbox/missing.list" ]
echo original > "$conf"
printf '#!/bin/sh\nexit 0\n' > "$INIT_BASE_DIR/nfqws"
chmod +x "$INIT_BASE_DIR/nfqws"
strategy_running() { return 0; }
strategy_restart() { cat "$conf" >> "$sandbox/attempts"; grep -q '^original$' "$conf"; }
reject commit_strategy 1 "$stage"
[ "$(cat "$conf")" = original ]
grep -q NFQWS_ARGS "$sandbox/attempts"
grep -q original "$sandbox/attempts"

echo 'Failed copy, cache preservation, inactive service'
(
  cp() { return 1; }
  reject replace_file "$sandbox/input" "$conf"
  [ "$(cat "$conf")" = original ]
)
(
  strategy_running() { return 1; }
  strategy_restart() { fail 'stopped service was started'; }
  detect_isp_interface() { echo wan; }
  download_file() { echo 'ISP_INTERFACE=wan' > "$2"; }
  reject apply_strategy 1 demo.conf
  [ ! -e "$(cache_strategy_path 1 demo.conf)" ]
  [ "$(cat "$conf")" = original ]
  download_file() {
    printf 'ISP_INTERFACE=wan\nNFQWS_ARGS="-x"\nTCP_PORTS=443\nUDP_PORTS=443\n' > "$2"
  }
  apply_strategy 1 demo.conf >/dev/null
  grep -q 'NFQWS_ARGS=' "$conf"
  [ -s "$(cache_strategy_path 1 demo.conf)" ]
)

echo 'Package preparation, failed install and rollback'
(
  pkg_backend() { echo opkg; }
  opkg() {
    [ "$1" = download ] || return 1
    echo data > "${2}_1.0_all.ipk"
  }
  stage_package nfqws-keenetic "$sandbox/opkg" 1.0 > "$sandbox/path"
  [ -s "$(cat "$sandbox/path")" ]
  reject stage_package nfqws-keenetic "$sandbox/wrong" 2.0
  pkg_backend() { echo apk; }
  apk() {
    [ "$1" = fetch ] && [ "$2" = nfqws-keenetic=1.0 ] || return 1
    echo data > nfqws-keenetic-1.0.apk
  }
  stage_package nfqws-keenetic "$sandbox/apk" 1.0 > "$sandbox/path"
  [ -s "$(cat "$sandbox/path")" ]
)
(
  pkg_backend() { echo opkg; }
  confirm_no() { return 0; }
  opkg() { printf '%s\n' 'kernel - 1' 'foo - 1' 'kmod-net - 1' 'bar - 2'; }
  _opkg_quiet() { echo "$*" >> "$sandbox/commands"; }
  refresh_opkg_cache() { :; }
  dpi_detector_bin() { :; }
  opkg_upgrade_all >/dev/null
  [ "$(tail -1 "$sandbox/commands")" = 'opkg upgrade foo bar' ]
)
(
  echo original > "$conf"
  confirm_no() { return 0; }
  refresh_opkg_cache() { :; }
  pkg_version() { echo 1.0; }
  is_installed() { [ "$1" = nfqws-keenetic ] && [ -f "$sandbox/installed" ]; }
  pkg_remove() { echo "$1" >> "$sandbox/removed"; rm -f "$sandbox/installed"; }
  pkg_install() { echo "$1" >> "$sandbox/installed"; }
  pkg_install_file() { echo bad > "$conf"; return 1; }
  service_restart() { echo "$1" > "$sandbox/recovered"; }
  stage_package() { return 1; }
  echo installed > "$sandbox/installed"
  reject install_core nfqws2-keenetic example.ipk
  [ ! -e "$sandbox/removed" ]
  stage_package() { echo old.ipk; }
  reject install_core nfqws2-keenetic example.ipk
  [ "$(cat "$sandbox/installed")" = old.ipk ]
  [ "$(cat "$sandbox/recovered")" = "$INIT_BASE_DIR/nfqws" ]
  [ "$(cat "$conf")" = original ]
)

echo 'Remote blob aliases'
BLOBS_SHA256SUMS_CACHE=strategies/blobs/SHA256SUMS
[ "$(printf '%s\n' tls_clienthello.bin tls_clienthello_www_google_com.bin | unique_repo_blobs)" = tls_clienthello.bin ]

echo 'Lock ownership and UPX recovery'
(
  ensure_single_instance
  reject ensure_single_instance
  UPX_STOPPED="svc1 svc2"
  upd_cleanup
  [ ! -e "$MENU_PIDFILE.lock" ] && [ ! -e "$MENU_PIDFILE" ]
)
grep -q svc2 "$sandbox/restarts"
if [ "$(uname -s)" = Linux ]; then
  echo 'TERM during maintenance'
  rc=0
  sh -c '
    NFQWS_MENU_LIB_ONLY=1
    . ./nfqws-menu.sh
    . ./modules/service.sh
    MENU_PIDFILE="$1/menu.pid"
    service_restart() { echo "$1" >> "$MENU_PIDFILE.restarted"; }
    ensure_single_instance
    UPX_STOPPED="svc1 svc2"
    kill -TERM "$$"
    exit 42
  ' sh "$sandbox" || rc=$?
  [ "$rc" = 143 ]
  [ ! -e "$MENU_PIDFILE.lock" ] && [ ! -e "$MENU_PIDFILE" ]
  [ "$(cat "$MENU_PIDFILE.restarted")" = "$(printf 'svc1\nsvc2')" ]
fi

echo 'AS aggregation, order, normalization, partial download'
(
  AS_LIB_ONLY=1
  . ./strategies/lists/as.sh
  for masks in '24 16' '16 24'; do
    for mask in $masks; do echo "10.1.0.0/$mask"; done > "$sandbox/raw"
    _as_aggregate_cidrs "$sandbox/raw" "$sandbox/net"
    [ "$(cat "$sandbox/net")" = 10.1.0.0/16 ]
  done
  printf '10.1.1.0/24\n10.1.8.8/16\n' > "$sandbox/raw"
  _as_aggregate_cidrs "$sandbox/raw" "$sandbox/net"
  [ "$(cat "$sandbox/net")" = 10.1.0.0/16 ]
  for cidr in 0.0.0.0/0 255.255.255.255/32; do
    echo "$cidr" > "$sandbox/raw"
    _as_aggregate_cidrs "$sandbox/raw" "$sandbox/net"
    [ "$(cat "$sandbox/net")" = "$cidr" ]
  done
  echo 10.1.0.0/16 > "$sandbox/net"
  fetch_url() { echo 192.0.2.0/24; case "$1" in *AS2*) return 1 ;; esac; }
  reject _as_download_group "$sandbox/net" "AS1 AS2" 2>/dev/null
  [ "$(cat "$sandbox/net")" = 10.1.0.0/16 ]
)
echo 'OK'
