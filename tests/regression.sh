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
  refresh_opkg_cache() { :; }
  pkg_version() { echo 1.0; }
  is_installed() { [ "$1" = nfqws-keenetic ] && [ -f "$sandbox/installed" ]; }
  pkg_remove() { echo "$1" >> "$sandbox/removed"; rm -f "$sandbox/installed"; }
  pkg_install() { echo "$1" >> "$sandbox/installed"; }
  pkg_install_file() { echo bad > "$conf"; return 1; }
  service_restart() { echo "$1" > "$sandbox/recovered"; }
  stage_package() { return 1; }
  echo installed > "$sandbox/installed"
  confirm_no() { return 1; }
  install_core nfqws2-keenetic example.ipk
  [ ! -e "$sandbox/removed" ]
  confirm_no() { case "$1" in *"без авто-отката"*) return 1 ;; *) return 0 ;; esac; }
  install_core nfqws2-keenetic example.ipk
  [ ! -e "$sandbox/removed" ]
  confirm_no() { return 0; }
  stage_package() { echo old.ipk; }
  reject install_core nfqws2-keenetic example.ipk
  [ "$(cat "$sandbox/installed")" = old.ipk ]
  [ "$(cat "$sandbox/recovered")" = "$INIT_BASE_DIR/nfqws" ]
  [ "$(cat "$conf")" = original ]
)
(
  rm -f "$sandbox/installed" "$sandbox/web" "$sandbox/removed" "$sandbox/web_reinstalled"
  echo installed > "$sandbox/installed"
  echo web > "$sandbox/web"
  confirm_no() { return 0; }
  refresh_opkg_cache() { :; }
  pkg_version() { echo 1.0; }
  is_installed() {
    case "$1" in
      nfqws-keenetic) [ -f "$sandbox/v1" ] ;;
      nfqws2-keenetic) [ -f "$sandbox/v2" ] ;;
      nfqws-keenetic-web) [ -f "$sandbox/web" ] ;;
      *) return 1 ;;
    esac
  }
  echo 1 > "$sandbox/v1"
  stage_package() { echo "$1.ipk"; }
  pkg_remove() {
    case "$1" in
      nfqws-keenetic) rm -f "$sandbox/v1" ;;
      nfqws-keenetic-web) rm -f "$sandbox/web" ;;
    esac
  }
  pkg_install_file() { echo 1 > "$sandbox/v2"; }
  pkg_install() {
    case "$1" in
      nfqws-keenetic-web.ipk) echo 1 > "$sandbox/web"; echo "$1" > "$sandbox/web_reinstalled" ;;
    esac
  }
  service_restart() { return 0; }
  install_core nfqws2-keenetic example.ipk
  [ -f "$sandbox/v2" ] && [ -f "$sandbox/web" ]
  [ "$(cat "$sandbox/web_reinstalled")" = nfqws-keenetic-web.ipk ]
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

echo 'v0.3.5 regression checks (A1-A4, C2, C4-C6)'
(
  mkdir -p "$MENU_PIDFILE.lock"
  ensure_single_instance
  [ -s "$MENU_PIDFILE.lock/pid" ]
  upd_cleanup
  [ ! -e "$MENU_PIDFILE.lock" ]
)
(
  # Re-source real detect_isp_interface (earlier test stubbed it at top-level)
  . ./modules/strategy.sh
  fakebin="$sandbox/fakebin"
  mkdir -p "$fakebin"
  for tool in ubus uci ip route jsonfilter; do
    printf '#!/bin/sh\nexit 1\n' > "$fakebin/$tool"
    chmod +x "$fakebin/$tool"
  done
  PATH="$fakebin:$PATH"
  ubus() { echo '{"up":false}'; }
  jsonfilter() { echo false; }
  uci() { fail "uci must not run when wan.up=false"; }
  ip() { echo 'default via 10.0.0.1 dev wwan0'; }
  [ "$(detect_isp_interface)" = wwan0 ]
  ubus() { :; }
  jsonfilter() { :; }
  uci() { return 1; }
  ip() { :; }
  route() { :; }
  [ -z "$(detect_isp_interface)" ]
)
(
  v6conf="$sandbox/v6.conf"
  printf 'ISP_INTERFACE=eth1\nIPV6_ENABLED=1\n' > "$v6conf"
  detect_isp_interface() { echo eth1; }
  ubus() { echo '{"up":false,"l3_device":"eth1.6"}'; }
  jsonfilter() {
    case "$*" in
      *@.up*) echo false ;;
      *) echo eth1.6 ;;
    esac
  }
  iface_has_global_ipv6() { case "$1" in *eth1.6*) return 0 ;; *) return 1 ;; esac; }
  fix_isp_interface "$v6conf" eth1 1 >/dev/null
  [ "$(_conf_get_kv "$v6conf" ISP_INTERFACE)" = eth1 ]
  [ "$(_conf_get_kv "$v6conf" IPV6_ENABLED)" = 0 ]
)
(
  rkn_dir=$(nfqws_lists_dir 2)
  mkdir -p "$rkn_dir" "$sandbox/s"
  printf '#!/bin/sh\nexit 0\n' > "$INIT_BASE_DIR/nfqws2"
  chmod +x "$INIT_BASE_DIR/nfqws2"
  c2=$(nfqws_conf_path 2)
  printf 'ISP_INTERFACE=wan\nNFQWS_ARGS="--filter-tcp=443"\nMODE_LIST="--hostlist=%s/rkn.list"\nTCP_PORTS=443\nUDP_PORTS=443\n' "$rkn_dir" > "$c2"
  rm -f "$rkn_dir/rkn.list"
  download_file() {
    printf 'ISP_INTERFACE=wan\nNFQWS_ARGS="--filter-tcp=443"\nTCP_PORTS=443\nUDP_PORTS=443\n' > "$2"
  }
  detect_isp_interface() { echo wan; }
  iface_has_global_ipv6() { return 1; }
  ubus() { :; }
  jsonfilter() { :; }
  check_blobs() { return 0; }
  check_lua() { return 0; }
  check_lists() { return 0; }
  strategy_running() { return 1; }
  confirm_no() { return 1; }
  reject apply_strategy 2 demo.conf
  grep -q 'rkn.list' "$c2"
  confirm_no() {
    case "$*" in
      *"без привязки rkn.list"*) return 0 ;;
      *) return 1 ;;
    esac
  }
  apply_strategy 2 demo.conf >/dev/null
  reject grep -q 'rkn.list' "$c2"

  ulist_dir="$sandbox/ulists"
  mkdir -p "$ulist_dir"
  echo old-user > "$ulist_dir/user.list"
  echo old-exclude > "$ulist_dir/exclude.list"
  printf 'A="--hostlist=%s/user.list"\nB="--hostlist-exclude=%s/exclude.list"\n' "$ulist_dir" "$ulist_dir" > "$sandbox/ul.conf"
  download_file() {
    case "$1" in
      *user.list*) echo new-user > "$2"; return 0 ;;
      *) return 1 ;;
    esac
  }
  reject update_lists 2 "$sandbox/ul.conf"
  [ "$(cat "$ulist_dir/user.list")" = old-user ]
  [ "$(cat "$ulist_dir/exclude.list")" = old-exclude ]
  set -- "$ulist_dir"/*.new.*
  [ ! -e "$1" ]
)
(
  parse_fake_blobs strategies/nfqws2/circular2.conf "$sandbox/bmap" "$sandbox/blist"
  reject grep -q '|ch_clone|' "$sandbox/blist"
  grep -q '|tls_clienthello_retext_ai|' "$sandbox/blist"
  grep -q '|tls_clienthello_5ka_ru|' "$sandbox/blist"
  parse_fake_blobs strategies/nfqws2/exp16.conf "$sandbox/bmap" "$sandbox/blist"
  grep -q '|tls_clienthello_www_sferum_ru|' "$sandbox/blist"
  printf 'NFQWS_ARGS="--lua-desync=fake_switch:mode=fake:blob=my_fs_blob:repeats=4"\n' > "$sandbox/fs.conf"
  parse_fake_blobs "$sandbox/fs.conf" "$sandbox/bmap" "$sandbox/blist"
  grep -q '|my_fs_blob|' "$sandbox/blist"
)
(
  ip1="$(nfqws_lists_dir 1)/ipset.list"
  mkdir -p "${ip1%/*}"
  echo old-ipset > "$ip1"
  echo new-ipset > "$sandbox/new-ipset"
  service_restart() { return 1; }
  reject _ipset_apply 1 "$sandbox/new-ipset"
  [ "$(cat "$ip1")" = old-ipset ]
)
(
  printf 'before\n%s\n192.0.2.1\ta.example\n' "$HOSTS_MARK_BEGIN" > "$CONF_BASE_DIR/hosts"
  reject hosts_existing_pairs >/dev/null
)
(
  for spec in '1:strategies/nfqws1/alt.conf' '2:strategies/nfqws2/circular.conf' '2:strategies/nfqws2/general.conf'; do
    ver="${spec%%:*}"
    src="${spec#*:}"
    dst="$sandbox/rkn-$(basename "$src")"
    grep -v 'rkn\.list' "$src" > "$dst"
    inject_rkn_into_mode_list "$ver" "$dst" 1 >/dev/null
    sh -n "$dst"
    [ "$_RKN_CONF_CHANGED" = 1 ]
    grep -qF -- "$(rkn_hostlist_arg "$ver")" "$dst"
    # Verify closing quote is NOT on the first MODE_LIST line when multiline
    awk -v arg="$(rkn_hostlist_arg "$ver")" '
      /^MODE_LIST="/ { inml=1; if ($0 ~ /"$/) { inml=0; found=(index($0, arg)>0) } next }
      inml { if (index($0, arg)>0) seen=1; if ($0 ~ /"$/) { inml=0; found=seen; if (index($0, arg)==0) bad=1 } }
      END { exit ((found && !bad) ? 0 : 1) }
    ' "$dst"
    cp "$dst" "$dst.once"
    inject_rkn_into_mode_list "$ver" "$dst" 1 >/dev/null
    [ "$_RKN_CONF_CHANGED" = 0 ]
    cmp "$dst" "$dst.once"
  done
  dst="$sandbox/rkn-fail.conf"
  printf 'MODE_LIST="--hostlist=/etc/nfqws2/lists/user.list\n           --hostlist-exclude=/etc/nfqws2/lists/exclude.list"\n' > "$dst"
  mv() { return 1; }
  reject inject_rkn_into_mode_list 2 "$dst" 1
  set -- "$dst".mode.* "$dst".rkn.*
  [ ! -e "$1" ] && [ ! -e "$2" ]
)

echo 'Optimization helpers (restore_backup_file, MENU_TMP_DIR, _rkn_apply_for_ver, tgws, modules manifest)'
(
  echo v1 > "$sandbox/rb.txt"
  backup_file "$sandbox/rb.txt"
  bak="$LAST_BACKUP"
  echo v2 > "$sandbox/rb.txt"
  restore_backup_file "$bak" "$sandbox/rb.txt"
  [ "$(cat "$sandbox/rb.txt")" = v1 ]
  cp() { return 1; }
  reject restore_backup_file "$bak" "$sandbox/rb.txt"
  set -- "$sandbox/rb.txt".rb.*
  [ ! -e "$1" ]
)
(
  ensure_single_instance
  [ -n "$MENU_TMP_DIR" ] && [ -d "$MENU_TMP_DIR" ]
  tmp_in=$(menu_mktemp probe)
  [ -f "$tmp_in" ]
  case "$tmp_in" in "$MENU_TMP_DIR"/*) ;; *) fail "menu_mktemp outside MENU_TMP_DIR: $tmp_in" ;; esac
  old_dir="$MENU_TMP_DIR"
  upd_cleanup
  [ ! -e "$old_dir" ]
)
(
  rkn_dir=$(nfqws_lists_dir 2)
  mkdir -p "$rkn_dir"
  echo "example.com" > "$rkn_dir/rkn.list"
  c2=$(nfqws_conf_path 2)
  rm -f "$c2".bak.*
  printf 'MODE_LIST="--hostlist=%s/user.list %s"\n' "$rkn_dir" "$(rkn_hostlist_arg 2)" > "$c2"
  _rkn_apply_for_ver 2 unused 0 1 >/dev/null
  set -- "$c2".bak.*
  [ ! -e "$1" ]
)
(
  [ "$(tg_ws_proxy_rs_bin_size aarch64-unknown-linux-musl plain)" = 3846224 ]
  [ "$(tg_ws_proxy_rs_bin_size mipsel-unknown-linux-musl upx)" = 1471168 ]
  [ "$(tg_ws_proxy_rs_ram_size mipsel-unknown-linux-musl plain)" = 2688 ]
  [ "$(tg_ws_proxy_rs_ram_size mipsel-unknown-linux-musl upx)" = 3248 ]
  TG_WS_PROXY_RS_RESULTS=$(printf '1|120|OK|one\n2||FAIL|two\n')
  TG_WS_PROXY_RS_BEST_IDX=1
  tg_ws_proxy_rs_ask_variant <<EOF >/dev/null
1
EOF
  [ "$TG_WS_PROXY_RS_PICK" = 1 ]
  row1=$(tg_ws_proxy_rs_variant 1)
  dc1=${row1%%|*}
  rest1=${row1#*|}
  args1=${rest1%%|*}
  tg_ws_proxy_rs_variant_ok_for "$dc1" "$args1"
  reject tg_ws_proxy_rs_variant_ok_for bad-dc bad-args
)
if have_sha256; then
  (
    actual_sums=$(
      for f in modules/*.sh; do
        name="${f#modules/}"; name="${name%.sh}"
        printf '%s %s\n' "$name" "$(file_sha256 "$f")"
      done | LC_ALL=C sort
    )
    actual_build=$(printf '%s\n' "$actual_sums" | sha256sum | cut -c1-16)
    [ "$actual_build" = "$MODULES_BUILD" ]
  )
fi

echo 'Memory and temp leak regression checks'
(
  echo rkn > "$sandbox/keep.txt"
  for i in 1 2 3 4; do backup_file "$sandbox/keep.txt" 2; done
  set -- "$sandbox/keep.txt".bak.*
  [ "$#" = 2 ]
)
(
  ensure_single_instance
  # list_repo_blobs with fresh cache must not leak repo-blobs.*
  echo "stun.bin" > /tmp/nfqws-repo-blobs.list
  list_repo_blobs >/dev/null
  rm -f /tmp/nfqws-repo-blobs.list
  set -- "$MENU_TMP_DIR"/repo-blobs.*
  [ ! -e "$1" ]
  # owrt_bind_domains_to_port empty args must not leak uci-*
  reject owrt_bind_domains_to_port "" ""
  set -- "$MENU_TMP_DIR"/uci-*
  [ ! -e "$1" ]
  # tg_ws_proxy_rs_install failed download must not leak tgws-install.*
  tg_ws_proxy_rs_choose_variant() { TG_WS_PROXY_RS_UPX=0; return 0; }
  download_sh_validated() { return 1; }
  reject tg_ws_proxy_rs_install
  set -- "$MENU_TMP_DIR"/tgws-install.*
  [ ! -e "$1" ]
  # update_ipset_list cancel must not leak ipset.*
  update_ipset_list <<EOF >/dev/null
0
EOF
  set -- "$MENU_TMP_DIR"/ipset.*
  [ ! -e "$1" ]
  # update_rkn_list failed clean must not leak rkn.*
  rm -f "$(rkn_list_path 2)"
  pick_nfqws_ver() { NFQWS_VER=2; }
  download_file_progress() { printf 'x' > "$2"; }
  wc() { echo 200000; }
  _clean_downloaded_list() { return 1; }
  reject update_rkn_list
  set -- "$MENU_TMP_DIR"/rkn.*
  [ ! -e "$1" ]
  upd_cleanup
)

echo 'Flow offload delayed rule, nfqws2 limits and template restore'
(
  FLOW_OFFLOAD_TEMPLATE="$sandbox/flow-ruleset.uc"
  FLOW_OFFLOAD_FIREWALL_INIT="$sandbox/flow-firewall"
  FLOW_OFFLOAD_LOG="$sandbox/flow-firewall.log"
  export FLOW_OFFLOAD_LOG
  cat > "$FLOW_OFFLOAD_TEMPLATE" <<'EOF'
{% for rule in fw4.forward_rules %}
		meta l4proto { tcp, udp } flow offload @ft;
{% endfor %}
EOF
  cat > "$FLOW_OFFLOAD_FIREWALL_INIT" <<'EOF'
#!/bin/sh
echo "$1" >> "$FLOW_OFFLOAD_LOG"
EOF
  chmod +x "$FLOW_OFFLOAD_FIREWALL_INIT"
  iptables() {
    printf '%s\n' \
      '-A nfqws_post -o wan -p tcp -m connbytes --connbytes 1:64 --connbytes-mode packets --connbytes-dir original -j NFQUEUE --queue-num 300 --queue-bypass' \
      '-A nfqws_pre -i wan -p tcp -m connbytes --connbytes 1:15 --connbytes-mode packets --connbytes-dir reply -j NFQUEUE --queue-num 300 --queue-bypass'
  }
  ip6tables() { :; }
  [ "$(flow_offload_limits)" = "64 15" ]
  [ "$(flow_offload_thresholds)" = "65 16" ]
  flow_offload_apply_rule
  grep -qF 'meta l4proto { tcp, udp } ct original packets ge 65 ct reply packets ge 16 flow offload @ft;' "$FLOW_OFFLOAD_TEMPLATE"
  flow_offload_is_patched
  [ "$(cat "$FLOW_OFFLOAD_LOG")" = restart ]
  flow_offload_remove_rule
  grep -qF 'meta l4proto { tcp, udp } flow offload @ft;' "$FLOW_OFFLOAD_TEMPLATE"
  reject flow_offload_is_patched
  [ "$(wc -l < "$FLOW_OFFLOAD_LOG")" -eq 2 ]
  iptables() { :; }
  [ "$(flow_offload_limits)" = "0 0" ]
  [ "$(flow_offload_thresholds)" = "128 128" ]
  flow_offload_apply_rule
  grep -qF 'meta l4proto { tcp, udp } ct original packets ge 128 ct reply packets ge 128 flow offload @ft;' "$FLOW_OFFLOAD_TEMPLATE"
  rm -f "$FLOW_OFFLOAD_TEMPLATE"
  reject flow_offload_apply_rule
  [ "$(resolve_menu_arg 17)" = 17 ]
  [ "$(resolve_menu_arg flow-offload)" = 17 ]
  [ "$(resolve_menu_arg offload)" = 17 ]
)
echo 'OK'
