#!/bin/sh
# shellcheck shell=busybox
# modules/dns.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# ---------------------------------------------------------------------------
# Управление DoT/DoH — OpenWrt: https-dns-proxy (DoH) + dnsmasq per-domain.
# Сервер = uci-секция https-dns-proxy (listen_port задаём всегда явно),
# привязка домена = list dhcp.@dnsmasq[0].server «/domain/127.0.0.1#PORT».
# dnsmasq_config_update='' — не подменять все upstream'ы dnsmasq на прокси.
# DoT (ndmc dns-proxy) на OpenWrt не реализован — только DoH.
# Зависимости: нет (для п.5 DoT/DoH лениво подгружается strategy)
# ---------------------------------------------------------------------------
HDP_PORT_BASE=5053

# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/dns.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# Snapshot only clean UCI packages. Avoid committing somebody else's pending changes.
# ash can discard function locals before EXIT. Keep cleanup state in this subshell.
dns_transaction() (
  tx_packages="$1" tx_root="$CONF_BASE_DIR/config"
  shift
  tx_dir=$(mktemp -d /tmp/nfqws-dns.XXXXXX) || return 1
  trap 'rm -rf "$tx_dir"' EXIT
  for pkg in $tx_packages; do
    pending=$(uci changes "$pkg") || return 1
    [ -z "$pending" ] || { error "Сначала сохраните изменения UCI в $pkg"; return 1; }
    cp -p "$tx_root/$pkg" "$tx_dir/$pkg" || return 1
  done
  trap 'exit 1' HUP INT TERM
  trap 'dns_rollback "$tx_dir" "$tx_packages" "$tx_root"' EXIT
  "$@" || return 1
  trap - EXIT HUP INT TERM
  rm -rf "$tx_dir"
)

dns_rollback() {
  local dir="$1" packages="$2" root="$3" pkg failed=0
  trap '' HUP INT TERM
  for pkg in $packages; do
    uci -q revert "$pkg" || true
    cp -p "$dir/$pkg" "$root/$pkg.restore.$$" &&
      mv -f "$root/$pkg.restore.$$" "$root/$pkg" || failed=1
  done
  case " $packages " in
    *" https-dns-proxy "*) "$INIT_BASE_DIR/https-dns-proxy" restart || failed=1 ;;
  esac
  reload_dns_service || failed=1
  if [ "$failed" = 0 ]; then
    rm -rf "$dir"
    warn "Изменения DNS отменены."
  else
    error "Проверьте DNS вручную. Резервные копии в $dir"
  fi
}

dns_batch() {
  uci -q batch < "$1" && uci commit dhcp && reload_dns_service
}

hdp_ensure() {
  command -v uci >/dev/null 2>&1 || { error "uci не найден."; return 1; }
  local was_installed=0 cur
  hdp_installed && was_installed=1
  if [ "$was_installed" -eq 0 ]; then
    info "Установка https-dns-proxy (DoH-прокси для dnsmasq)..."
    pkg_update >/dev/null 2>&1 || true
    pkg_install https-dns-proxy || { error "Не удалось установить https-dns-proxy."; return 1; }
  fi
  if ! uci -q get https-dns-proxy.config >/dev/null 2>&1; then
    error "Конфиг /etc/config/https-dns-proxy не найден."
    return 1
  fi
  # режим выборочных доменов: прокси не должен забирать весь DNS dnsmasq.
  # Имя опции в разных версиях пакета: dnsmasq_config_update / update_dnsmasq_config.
  cur=$(uci -q get https-dns-proxy.config.dnsmasq_config_update 2>/dev/null)
  [ -z "$cur" ] && cur=$(uci -q get https-dns-proxy.config.update_dnsmasq_config 2>/dev/null)
  if [ "$cur" = "*" ]; then
    dns_transaction "https-dns-proxy dhcp" hdp_selective "$was_installed" || return 1
  fi
  return 0
}

hdp_selective() {
    local was_installed="$1" srv_list r doh_cleaned=0
    if uci -q get https-dns-proxy.config.dnsmasq_config_update >/dev/null 2>&1; then
      uci set https-dns-proxy.config.dnsmasq_config_update='' || return 1
    elif uci -q get https-dns-proxy.config.update_dnsmasq_config >/dev/null 2>&1; then
      uci set https-dns-proxy.config.update_dnsmasq_config='' || return 1
    fi
    uci commit https-dns-proxy || return 1
    # Снять глобальный перехват 127.0.0.1#PORT, который postinst успел прописать в dnsmasq
    if [ "$was_installed" -eq 0 ]; then
      srv_list=$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null || true)
      for r in $srv_list; do
        case "$r" in
          /*) ;; # выборочная привязка /domain/... остаётся
          127.0.0.1\#*|::1\#*|::ffff:127.0.0.1\#*)
            uci -q del_list "dhcp.@dnsmasq[0].server=$r" || return 1
            doh_cleaned=1
            ;;
        esac
      done
      if [ "$doh_cleaned" -eq 1 ]; then
        uci commit dhcp || return 1
      fi
    fi
    "$INIT_BASE_DIR/https-dns-proxy" restart && reload_dns_service || return 1
    info "https-dns-proxy переведён в режим выборочных доменов."
}

# Список инстансов: «uci-секция|эффективный порт|URI» (1 проход awk по uci show).
hdp_instances() {
  local out
  out=$(uci -q show https-dns-proxy 2>/dev/null) || return 0
  printf '%s\n' "$out" | awk -v base="$HDP_PORT_BASE" '
    function unquote(v) {
      if ((v ~ /^".*"$/) || (v ~ /^\047.*\047$/)) return substr(v, 2, length(v) - 2)
      return v
    }
    /^https-dns-proxy\.[^.=]+=https-dns-proxy$/ {
      id = $0
      sub(/^https-dns-proxy\./, "", id)
      sub(/=https-dns-proxy$/, "", id)
      if (id != "" && !seen[id]++) order[++n] = id
      next
    }
    /^https-dns-proxy\.[^.=]+\.resolver_url=/ {
      k = $0; sub(/^https-dns-proxy\./, "", k)
      id = k; sub(/\.resolver_url=.*/, "", id)
      v = $0; sub(/^[^=]*=/, "", v)
      uri[id] = unquote(v)
      next
    }
    /^https-dns-proxy\.[^.=]+\.listen_port=/ {
      k = $0; sub(/^https-dns-proxy\./, "", k)
      id = k; sub(/\.listen_port=.*/, "", id)
      v = $0; sub(/^[^=]*=/, "", v)
      port[id] = unquote(v)
      next
    }
    END {
      auto = base + 0
      for (i = 1; i <= n; i++) {
        id = order[i]
        p = port[id]
        if (p !~ /^[0-9]+$/) p = auto
        auto++
        u = (uri[id] != "") ? uri[id] : "?"
        printf "%s|%s|%s\n", id, p, u
      }
    }
  '
}

hdp_next_port() {
  local max=$((HDP_PORT_BASE - 1)) port _id _uri
  while IFS='|' read -r _id port _uri; do
    case "$port" in *[!0-9]*) continue ;; esac
    [ "$port" -gt "$max" ] 2>/dev/null && max=$port
  done <<EOF
$(hdp_instances)
EOF
  echo $((max + 1))
}

# Привязки доменов: «домен|порт»
owrt_dns_routes() {
  local list r d
  list=$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null) || return 0
  for r in $list; do
    case "$r" in
      /*/127.0.0.1\#*) ;;
      *) continue ;;
    esac
    d=${r#/}
    case "${d%%/*}" in '') continue ;; esac
    [ "$r" = "/${d%%/*}/127.0.0.1#${d##*#}" ] || continue
    printf '%s|%s\n' "${d%%/*}" "${d##*#}"
  done
}

show_dns_servers_openwrt() {
  echo
  printf '%s\n' "${BOLD}DoH-серверы (https-dns-proxy):${NC}"
  local any=0 id port uri all_routes=""
  while IFS='|' read -r id port uri; do
    [ -n "$id" ] || continue
    any=1
    printf '  %s%s%s %s➔ 127.0.0.1#%s%s\n' "$CYAN" "$uri" "$NC" "$DIM" "$port" "$NC"
  done <<EOF
$(hdp_instances)
EOF
  [ "$any" -eq 0 ] && printf '  %s— серверов нет —%s\n' "$DIM" "$NC"
  echo
  printf '%s\n' "${BOLD}Привязки доменов (dnsmasq):${NC}"
  all_routes=$(owrt_dns_routes)
  if [ -n "$all_routes" ]; then
    printf '%s\n' "$all_routes" | awk -F'|' -v c="$CYAN" -v d="$DIM" -v n="$NC" '
      NF >= 2 && $1 != "" {
        tot++
        if (tot <= 10) printf "  %s%-40s%s %s➔ 127.0.0.1#%s%s\n", c, $1, n, d, $2, n
      }
      END {
        if (tot > 10) printf "  %s... и ещё %d домен(ов) (всего %d)%s\n", d, tot - 10, tot, n
        else if (tot == 0) printf "  %s— привязок нет —%s\n", d, n
      }
    '
  else
    printf '  %s— привязок нет —%s\n' "$DIM" "$NC"
  fi
}

# Найти порт существующего инстанса https-dns-proxy по URI
hdp_port_by_uri() {
  local target_uri="$1" id port uri
  while IFS='|' read -r id port uri; do
    [ -n "$id" ] || continue
    if [ "$uri" = "$target_uri" ]; then
      printf '%s\n' "$port"
      return 0
    fi
  done <<EOF
$(hdp_instances)
EOF
  return 1
}

# Получить порт инстанса по URI или создать новый
owrt_doh_get_or_add_port() {
  local target_uri="$1" port
  port=$(hdp_port_by_uri "$target_uri") && { printf '%s\n' "$port"; return 0; }
  if owrt_doh_add "$target_uri" >/dev/null 2>&1; then
    hdp_port_by_uri "$target_uri" && return 0
  fi
  return 1
}

owrt_doh_add() {
  # $1 = URI DoH
  local uri="$1" host bootstrap="" port id u
  case "$uri" in
    https://*) ;;
    *) error "URI должен начинаться с https:// — получено: $uri"; return 1 ;;
  esac
  host=${uri#https://}
  host=${host%%/*}
  host=${host%%:*}
  # bootstrap — IPv4-адрес или резолв домена DoH для предотвращения DNS deadlock
  case "$host" in
    *[!0-9.]*)
      case "$host" in
        dns.google) bootstrap="8.8.8.8,8.8.4.4" ;;
        cloudflare-dns.com|one.one.one.one|mozilla.cloudflare-dns.com) bootstrap="1.1.1.1,1.0.0.1" ;;
        dns.quad9.net|dns9.quad9.net|dns10.quad9.net|dns11.quad9.net) bootstrap="9.9.9.9,149.112.112.112" ;;
        dns.adguard-dns.com|unfiltered.adguard-dns.com) bootstrap="94.140.14.14,94.140.15.15" ;;
        common.dot.dns.yandex.net|dns.yandex.net) bootstrap="77.88.8.8,77.88.8.1" ;;
        *)
          if command -v resolveip >/dev/null 2>&1; then
            bootstrap=$(resolveip -4 -t 3 "$host" 2>/dev/null | head -n 2 | tr '\n' ',' | sed 's/,$//')
          fi
          ;;
      esac
      ;;
    *)
      case "$host" in
        *.*.*.*.*) ;;
        *.*.*.*) bootstrap="$host" ;;
      esac
      ;;
  esac

  if ! hdp_ensure; then return 1; fi

  # не плодить дубликаты
  while IFS='|' read -r id port u; do
    [ -n "$id" ] || continue
    [ "$u" = "$uri" ] && { warn "Такой сервер уже добавлен."; return 0; }
  done <<EOF
$(hdp_instances)
EOF

  dns_transaction "https-dns-proxy dhcp" hdp_add_server "$uri" "$bootstrap"
}

hdp_add_server() {
  local uri="$1" bootstrap="$2" sid port
  port=$(hdp_next_port) || return 1
  sid=$(uci add https-dns-proxy https-dns-proxy) || return 1
  uci set "https-dns-proxy.$sid.resolver_url=$uri" || return 1
  if [ -n "$bootstrap" ]; then
    uci set "https-dns-proxy.$sid.bootstrap_dns=$bootstrap" || return 1
  fi
  uci set "https-dns-proxy.$sid.listen_port=$port" &&
    uci commit https-dns-proxy &&
    "$INIT_BASE_DIR/https-dns-proxy" restart &&
    "$INIT_BASE_DIR/https-dns-proxy" enable || return 1
  info "Сервер добавлен: $uri ➔ 127.0.0.1#$port"
}

owrt_pick_doh_port() {
  local n=0 ports="" id port uri pick idx p
  # Меню — в stderr: функция вызывается через $(...) и обязана вернуть в stdout только порт
  echo >&2
  printf '%s\n' "${BOLD}Выберите DoH-сервер:${NC}" >&2
  while IFS='|' read -r id port uri; do
    [ -n "$id" ] || continue
    n=$((n + 1))
    printf ' %s) %s %s(127.0.0.1#%s)%s\n' "$n" "$uri" "$DIM" "$port" "$NC" >&2
    ports="$ports $port"
  done <<EOF
$(hdp_instances)
EOF
  if [ "$n" -eq 0 ]; then
    warn "Настроенных DoH-серверов нет. Сначала добавьте сервер (пункт 1)." >&2
    return 1
  fi
  echo " 0) Отмена" >&2
  ask "${LBL_YOUR_CHOICE} [0]: " >&2
  read_menu pick || return 1
  case "$pick" in 0|"") return 1 ;; esac
  case "$pick" in *[!0-9]*) warn "${LBL_INVALID}" >&2; return 1 ;; esac
  if [ "$pick" -ge 1 ] && [ "$pick" -le "$n" ]; then
    idx=0
    for p in $ports; do
      idx=$((idx + 1))
      if [ "$idx" -eq "$pick" ]; then
        printf '%s\n' "$p"
        return 0
      fi
    done
  fi
  warn "${LBL_INVALID}" >&2
  return 1
}

_fetch_geohide_domains() {
  local cache_dir="$RUNTIME_CACHE_DIR"
  if [ -f "./domains_geohide" ]; then
    awk '!/^[[:space:]]*(#|$)/ { print $1 }' "./domains_geohide"
    return 0
  fi
  if [ -f "${cache_dir}/domains_geohide" ]; then
    awk '!/^[[:space:]]*(#|$)/ { print $1 }' "${cache_dir}/domains_geohide"
    return 0
  fi
  local tmp
  tmp=$(menu_mktemp geohide) || return 1
  if download_file "${RAW_BASE}/domains_geohide" "$tmp"; then
    mkdir -p "$cache_dir" 2>/dev/null || true
    cp -f "$tmp" "${cache_dir}/domains_geohide" 2>/dev/null || true
    awk '!/^[[:space:]]*(#|$)/ { print $1 }' "$tmp"
    rm -f "$tmp"
    return 0
  fi
  rm -f "$tmp"
  return 1
}

owrt_bind_domains_to_port() {
  local doms="$1" port="$2" count=0 rtmp ctmp
  [ -n "$doms" ] && [ -n "$port" ] || return 1
  rtmp=$(menu_mktemp uci-routes) || return 1
  ctmp=$(menu_mktemp uci-batch) || { rm -f "$rtmp"; return 1; }
  owrt_dns_routes > "$rtmp" || { rm -f "$rtmp"; return 1; }
  count=$(printf '%s\n' "$doms" | tr '[:space:]' '\n' | awk -F'|' -v port="$port" -v cmdf="$ctmp" '
    FILENAME == ARGV[1] {
      if (NF >= 2 && $1 != "") {
        routes[$1 "|" $2] = 1
        oldp[$1] = (oldp[$1] == "" ? $2 : oldp[$1] "|" $2)
      }
      next
    }
    {
      d = $0
      if (d == "" || d ~ /^#/ || d ~ /^\/\// || d ~ /[\047"[:space:]]/) next
      if ((d "|" port) in routes) next
      if (seen_add[d]++) next
      if (d in oldp) {
        n = split(oldp[d], ps, "|")
        for (i = 1; i <= n; i++) {
          if (ps[i] != "" && !del_seen[d "|" ps[i]]++) {
            printf "del_list \047dhcp.@dnsmasq[0].server=/%s/127.0.0.1#%s\047\n", d, ps[i] > cmdf
          }
        }
      }
      printf "add_list \047dhcp.@dnsmasq[0].server=/%s/127.0.0.1#%s\047\n", d, port > cmdf
      cnt++
    }
    END {
      close(cmdf)
      print cnt + 0
    }
  ' "$rtmp" -) || { rm -f "$rtmp" "$ctmp"; return 1; }
  rm -f "$rtmp"
  if [ "${count:-0}" -gt 0 ] && [ -s "$ctmp" ]; then
    if dns_transaction dhcp dns_bind_batch "$ctmp"; then
      rm -f "$ctmp"
      info "Привязано доменов: $count ➔ 127.0.0.1#$port"
    else
      rm -f "$ctmp"
      error "Не удалось применить пакетный uci batch."
      return 1
    fi
  else
    rm -f "$ctmp"
    info "Все выбранные домены уже привязаны к 127.0.0.1#$port (без изменений)."
  fi
  return 0
}

dns_bind_batch() {
  if ! uci -q get 'dhcp.@dnsmasq[0]' >/dev/null; then
    uci add dhcp dnsmasq >/dev/null || return 1
  fi
  dns_batch "$1"
}

owrt_bind_domain_menu() {
  if ! hdp_ensure; then return 1; fi
  local pchoice doms="" rec_uri="" rec_name=""

  echo
  printf '%s\n' "${BOLD}Привязка доменов к DoH-серверу (dnsmasq):${NC}"
  echo "  1) Яндекс DoH (77.88.8.8) ➔ .ru / .su / .рф"
  echo "  2) Instagram & CDN (instagram.com, cdninstagram.com...)"
  echo "  3) Twitch (gql.twitch.tv, usher.ttvnw.net — реклама/лаги)"
  echo "  4) Supercell / Brawl Stars (brawlstars, clashofclans, supercell...)"
  echo "  5) Rutor & NTC.party (rutor.is, ntc.party)"
  echo "  6) Discord (discord.com, discord.media, discord.gg...)"
  echo "  7) GeoHide (350+ сервисов с гео-блокировкой РФ: AI Studio, Claude, Cursor...)"
  echo "  8) Ввести свой домен(ы) вручную"
  echo "  0) Отмена"
  echo
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu pchoice || return 0

  case "$pchoice" in
    0|"") return 0 ;;
    1)
      doms="ru su xn--p1ai"
      rec_name="Yandex Primary DoH"
      rec_uri="https://77.88.8.8/dns-query"
      ;;
    2)
      doms="instagram.com cdninstagram.com igcdn.com ig.me"
      rec_name="CleanBrowsing Security"
      rec_uri="https://doh.cleanbrowsing.org/doh/security-filter/"
      ;;
    3)
      doms="gql.twitch.tv usher.ttvnw.net"
      rec_name="Xbox-DNS"
      rec_uri="https://xbox-dns.ru/dns-query"
      ;;
    4)
      doms="supercell.com supercellid.com brawlstarsgame.com clashofclans.com clashroyaleapp.com supercell.helpshift.com"
      rec_name="NullsProxy"
      rec_uri="https://dns.nullsproxy.com/dns-query"
      ;;
    5)
      doms="rutor.is rutor.info ntc.party"
      rec_name="Malw Link"
      rec_uri="https://dns.malw.link/dns-query"
      ;;
    6)
      doms="discord.com discordapp.com discordapp.net discord.gg discord.media discordcdn.com"
      rec_name="Google DoH"
      rec_uri="https://dns.google/dns-query"
      ;;
    7)
      info "Загрузка списка GeoHide (350+ доменов)..."
      doms=$(_fetch_geohide_domains)
      if [ -z "$doms" ]; then
        error "Не удалось загрузить список GeoHide."
        return 1
      fi
      rec_name="Geo Hide"
      rec_uri="https://dns.geohide.ru/dns-query"
      ;;
    8)
      ask "Домены через запятую или пробел (напр. example.com,cdn.example.com): "
      read_menu doms || return 0
      local old_ifs="$IFS" d _dl=""
      IFS=',; 	'
      for d in $doms; do [ -n "$d" ] && _dl="${_dl:+$_dl }$d"; done
      IFS="$old_ifs"
      doms="$_dl"
      [ -z "$doms" ] && return 0
      ;;
    *)
      warn "${LBL_INVALID}"
      return 0
      ;;
  esac

  local port="" target_choice
  if [ -n "$rec_uri" ]; then
    echo
    printf '%s\n' "${BOLD}К какому DoH-серверу привязать:${NC}"
    printf '  1) Рекомендуемый: %s%s%s %s(%s)%s\n' "$GREEN" "$rec_name" "$NC" "$DIM" "$rec_uri" "$NC"
    echo "  2) Выбрать из других настроенных DoH-серверов"
    echo "  0) Отмена"
    ask "${LBL_YOUR_CHOICE} [1]: "
    read_menu target_choice || return 0
    case "$target_choice" in
      0) return 0 ;;
      2) port=$(owrt_pick_doh_port) ;;
      1|"")
        port=$(owrt_doh_get_or_add_port "$rec_uri")
        [ -n "$port" ] || { error "Не удалось добавить или получить порт для $rec_name."; return 1; }
        ;;
      *) warn "${LBL_INVALID}"; return 0 ;;
    esac
  else
    port=$(owrt_pick_doh_port)
  fi

  [ -n "$port" ] || return 0
  owrt_bind_domains_to_port "$doms" "$port"
}

owrt_unbind_menu() {
  local n=0 doms="" d p pick all_routes total=0 idx cur_d
  all_routes=$(owrt_dns_routes)
  [ -z "$all_routes" ] && { info "Привязок нет."; return 0; }
  total=$(printf '%s\n' "$all_routes" | grep -c '|')

  echo
  printf '%s\n' "${BOLD}Привязки доменов:${NC}"
  while IFS='|' read -r d p; do
    [ -n "$d" ] || continue
    n=$((n + 1))
    if [ "$n" -le 20 ]; then
      printf ' %2s) %-35s %s➔ 127.0.0.1#%s%s\n' "$n" "$d" "$DIM" "$p" "$NC"
    fi
    doms="$doms /$d/127.0.0.1#$p"
  done <<EOF
$all_routes
EOF
  if [ "$total" -gt 20 ]; then
    printf '  %s... и ещё %s домен(ов) (всего %s)%s\n' "$DIM" "$((total - 20))" "$total" "$NC"
  fi
  echo " a) Удалить все привязки"
  echo " g) Удалить только привязки GeoHide"
  echo " 0) Отмена"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu pick || return 0
  case "$pick" in
    a|A) owrt_route_del_all ;;
    g|G)
      local gdoms
      gdoms=$(_fetch_geohide_domains)
      if [ -n "$gdoms" ]; then
        info "Удаление записей GeoHide из dnsmasq..."
        local matches
        matches=$(printf '%s\n' "$all_routes" | awk -F'|' -v domains="$gdoms" '
          BEGIN { n=split(domains,a,/[[:space:]]+/); for(i=1;i<=n;i++) g[a[i]]=1 }
          $1 in g
        ') || return 1
        if [ -n "$matches" ]; then
          dns_transaction dhcp delete_local_routes "$matches" || return 1
          info "Привязки GeoHide удалены."
        else
          info "Привязок из списка GeoHide не найдено."
        fi
      else
        warn "Список GeoHide пуст или недоступен."
      fi
      ;;
    0|"") return 0 ;;
    *)
      case "$pick" in *[!0-9]*) warn "${LBL_INVALID}"; return 0 ;; esac
      [ "$pick" -ge 1 ] && [ "$pick" -le "$n" ] || { warn "${LBL_INVALID}"; return 0; }
      idx=0
      for cur_d in $doms; do
        idx=$((idx + 1))
        [ "$idx" -eq "$pick" ] && { d="$cur_d"; break; }
      done
      [ -n "$d" ] && dns_transaction dhcp owrt_route_del "$d"
      ;;
  esac
}

owrt_route_del() {
  uci -q del_list "dhcp.@dnsmasq[0].server=$1" &&
    uci commit dhcp && reload_dns_service || return 1
  info "Привязка удалена: $1"
}

owrt_route_del_all() {
  local routes
  routes=$(owrt_dns_routes) || return 1
  [ -n "$routes" ] || return 0
  dns_transaction dhcp delete_local_routes "$routes"
}

delete_local_routes() {
  local d p
  while IFS='|' read -r d p; do
    [ -n "$d" ] || continue
    [ -z "${2:-}" ] || [ "$p" = "$2" ] || continue
    uci -q del_list "dhcp.@dnsmasq[0].server=/$d/127.0.0.1#$p" || return 1
  done <<EOF
$1
EOF
  uci commit dhcp && reload_dns_service
}

owrt_del_server_menu() {
  local n=0 entries="" ent id port uri pick port_del="" idx
  echo
  printf '%s\n' "${BOLD}Удаление DoH-сервера:${NC}"
  while IFS='|' read -r id port uri; do
    [ -n "$id" ] || continue
    n=$((n + 1))
    printf ' %s) %s %s(127.0.0.1#%s)%s\n' "$n" "$uri" "$DIM" "$port" "$NC"
    entries="$entries ${id}|${port}"
  done <<EOF
$(hdp_instances)
EOF
  [ "$n" -eq 0 ] && { info "Серверов нет."; return 0; }
  echo " 0) Отмена"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu pick || return 0
  case "$pick" in 0|"") return 0 ;; esac
  case "$pick" in
    *[!0-9]*) warn "${LBL_INVALID}"; return 0 ;;
  esac
  [ "$pick" -ge 1 ] && [ "$pick" -le "$n" ] || { warn "${LBL_INVALID}"; return 0; }
  idx=0
  for ent in $entries; do
    idx=$((idx + 1))
    if [ "$idx" -eq "$pick" ]; then
      id=${ent%%|*}
      port_del=${ent#*|}
      break
    fi
  done
  [ -z "$port_del" ] && port_del=$(uci -q get "https-dns-proxy.$id.listen_port" 2>/dev/null)
  [ -n "$port_del" ] || return 1
  dns_transaction "https-dns-proxy dhcp" hdp_remove_server "$id" "$port_del" "$entries"
}

hdp_remove_server() {
  local id="$1" port_del="$2" entries="$3" ent cur_id cur_port seen_del=0 routes
  routes=$(owrt_dns_routes) || return 1
  if [ -z "$(uci -q get "https-dns-proxy.$id.listen_port" 2>/dev/null)" ]; then
    for ent in $entries; do
      cur_id=${ent%%|*}
      cur_port=${ent#*|}
      if [ "$cur_id" = "$id" ]; then
        seen_del=1
        continue
      fi
      [ "$seen_del" -eq 1 ] || continue
      if [ -z "$(uci -q get "https-dns-proxy.$cur_id.listen_port" 2>/dev/null)" ] && [ -n "$cur_port" ]; then
        uci set "https-dns-proxy.$cur_id.listen_port=$cur_port" || return 1
      fi
    done
  fi
  delete_local_routes "$routes" "$port_del" &&
    uci -q delete "https-dns-proxy.$id" &&
    uci commit https-dns-proxy &&
    "$INIT_BASE_DIR/https-dns-proxy" restart || return 1
  info "Сервер удалён."
}

owrt_add_doh_menu() {
  echo
  printf '%s\n' "${BOLD}Добавление DoH сервера (https-dns-proxy):${NC}"
  local num label uri raw_choices choice added_any=0 rc=0
  while IFS='|' read -r num label uri; do
    printf ' %2s) %s\n' "$num" "$label"
  done <<EOF
$(doh_servers_data)
EOF
  printf ' %2s) Ввести вручную (произвольный URI)\n' 32
  echo " 0) Отмена"
  printf '%s\n' "${DIM}────────────────────────────────────────────────────────${NC}"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu raw_choices || return 0
  [ -z "$raw_choices" ] || [ "$raw_choices" = "0" ] && return

  local old_ifs="$IFS" _norm_choices=""
  IFS=',; 	'
  for choice in $raw_choices; do [ -n "$choice" ] && _norm_choices="${_norm_choices:+$_norm_choices }$choice"; done
  IFS="$old_ifs"
  for choice in $_norm_choices; do
    case "$choice" in
      0) return 0 ;;
      32)
        ask "Введите URI DoH сервера: "
        read_menu uri || uri=""
        ;;
      *[!0-9]*) continue ;;
      *)
        uri=$(doh_servers_data | grep -E "^${choice}\|" | cut -d'|' -f3)
        ;;
    esac
    [ -n "$uri" ] || continue
    if owrt_doh_add "$uri"; then added_any=1; else rc=1; fi
  done
  [ "$added_any" -eq 1 ] || info "Ничего не добавлено."
  return "$rc"
}

menu_dns_manage() {
  local choice rc=0
  while true; do
    clear 2>/dev/null || true
    show_dns_servers_openwrt
    echo
    printf '%s\n' " ${BOLD}1)${NC} Добавить DoH сервер (https-dns-proxy)"
    printf '%s\n' " ${BOLD}2)${NC} Привязать домен к DoH серверу"
    printf '%s\n' " ${BOLD}3)${NC} ${RED}Удалить привязку домена${NC}"
    printf '%s\n' " ${BOLD}4)${NC} ${RED}Удалить DoH сервер${NC}"
    printf '%s\n' " ${BOLD}0)${NC} ${LBL_BACK_ITEM}"
    printf '%s\n' "${DIM}────────────────────────────────────────────────────────${NC}"
    printf '%s\n' "${DIM}DoT на OpenWrt этим меню не управляется — используйте DoH-серверы.${NC}"
    ask "${LBL_YOUR_CHOICE} [0]: "
    read_menu choice || return "$rc"
    case $choice in
      1) owrt_add_doh_menu || rc=1 ;;
      2) owrt_bind_domain_menu || rc=1 ;;
      3) owrt_unbind_menu || rc=1 ;;
      4) owrt_del_server_menu || rc=1 ;;
      0|"") return "$rc" ;;
      *) warn "Неверный ввод, попробуйте снова."; sleep 1 ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# 6. DoT/DoH bypass strategy в NFQWS_ARGS_CUSTOM + данные DoH-серверов
# Стратегии: strategies/dns_filter_nfqws1 | strategies/dns_filter_nfqws2
# ---------------------------------------------------------------------------

# Fallback, если скачивание с GitHub недоступно (формат nfqws2 / lua; pos=2 под delete_pos_1)
DOT_DOH_STRATEGY_NFQWS2='#DNS
--filter-tcp=443,853
--filter-l7=http,tls
--hostlist-domains=dns.iij.jp,dot.sb,dns.sb,doh.sb,dns.google,dot.pub,doh.pub,controld.com,opendns.com,anycast.censurfridns.dk,dns.alidns.com,libredns.gr,cloudflare-dns.com,one.one.one.one,opennameserver.org,cleanbrowsing.org,dns.adguard-dns.com,dns.comss.one,xbox-dns.ru,dns.malw.link,geohide.ru,dns.nextdns.io,dns10.quad9.net,dns.astracat.network,dns.bezmezhau.com,dns.dns-ai.ru,dns.mafioznik.xyz,free.shecan.ir
--out-range=-d10
--payload=tls_client_hello,http_req
--lua-desync=multisplit:pos=2,host+2,midsld+2,endsld-2:seqovl=4:tcp_ts_up
--lua-desync=fake:blob=tls_clienthello:tcp_md5:tcp_seq=10000:tls_mod=rnd,dupsid,sni=ozon.ru:repeats=3
--new
--filter-tcp=443,853
--filter-l7=http,tls
--ipset-ip=104.16.248.249,104.16.249.249,91.239.100.100,89.233.43.71,8.8.8.8,8.8.4.4,1.12.12.12,120.53.53.53,208.67.222.222,208.67.220.220,223.5.5.5,223.6.6.6,116.202.176.26,1.1.1.1,1.0.0.1,1.1.1.2,1.0.0.2,1.1.1.3,1.0.0.3,217.160.70.42,213.202.211.221,81.169.136.222,185.181.61.24,185.228.168.9,185.228.169.9,94.140.14.14,94.140.15.15,94.140.14.140,94.140.14.141,94.140.14.15,94.140.15.16,45.90.28.94,45.90.30.94,76.76.2.11,76.76.10.11,9.9.9.9,9.9.9.10,149.112.112.112,185.222.222.222,45.11.45.11,172.104.93.80
--out-range=-d10
--payload=tls_client_hello,http_req
--lua-desync=multisplit:pos=2,27:seqovl=4:tcp_ts_up
--lua-desync=fake:blob=tls_clienthello:tcp_md5:tcp_seq=10000:tls_mod=rnd,dupsid,sni=ozon.ru:repeats=3
--new
--filter-udp=443,853
--filter-l7=quic
--hostlist-domains=cloudflare-dns.com,dns.adguard-dns.com,dns.nextdns.io,nextdns.io,dns.google,controld.com
--payload=quic_initial
--lua-desync=send:ipfrag:ipfrag_pos_udp=88'

# Fallback для nfqws1 (классический dpi-desync)
DOT_DOH_STRATEGY_NFQWS1='#DNS
--filter-tcp=443,853 --filter-l7=http,tls --hostlist-domains=dns.iij.jp,dot.sb,dns.sb,doh.sb,dns.google,dot.pub,doh.pub,controld.com,opendns.com,anycast.censurfridns.dk,dns.alidns.com,libredns.gr,cloudflare-dns.com,one.one.one.one,opennameserver.org,cleanbrowsing.org,dns.adguard-dns.com,dns.comss.one,xbox-dns.ru,dns.malw.link,geohide.ru,dns.nextdns.io,dns10.quad9.net,dns.astracat.network,dns.bezmezhau.com,dns.dns-ai.ru,dns.mafioznik.xyz,free.shecan.ir --dpi-desync=fake,multisplit --dpi-desync-split-pos=1,host+2,midsld+2,endsld-2 --dpi-desync-split-seqovl=4 --dpi-desync-fooling=md5sig --dpi-desync-fake-tls=/etc/nfqws/tls_clienthello.bin --dpi-desync-fake-tls-mod=rnd,dupsid,sni=ozon.ru --dpi-desync-repeats=3
--new
--filter-tcp=443,853 --filter-l7=http,tls --ipset-ip=104.16.248.249,104.16.249.249,91.239.100.100,89.233.43.71,8.8.8.8,8.8.4.4,1.12.12.12,120.53.53.53,208.67.222.222,208.67.220.220,223.5.5.5,223.6.6.6,116.202.176.26,1.1.1.1,1.0.0.1,1.1.1.2,1.0.0.2,1.1.1.3,1.0.0.3,217.160.70.42,213.202.211.221,81.169.136.222,185.181.61.24,185.228.168.9,185.228.169.9,94.140.14.14,94.140.15.15,94.140.14.140,94.140.14.141,94.140.14.15,94.140.15.16,45.90.28.94,45.90.30.94,76.76.2.11,76.76.10.11,9.9.9.9,9.9.9.10,149.112.112.112,185.222.222.222,45.11.45.11,172.104.93.80 --dpi-desync=fake,multisplit --dpi-desync-split-pos=1,27 --dpi-desync-split-seqovl=4 --dpi-desync-fooling=md5sig --dpi-desync-fake-tls=/etc/nfqws/tls_clienthello.bin --dpi-desync-fake-tls-mod=rnd,dupsid,sni=ozon.ru --dpi-desync-repeats=3
--new
--filter-udp=443,853 --filter-l7=quic --hostlist-domains=cloudflare-dns.com,dns.adguard-dns.com,dns.nextdns.io,nextdns.io,dns.google,controld.com --dpi-desync=ipfrag2 --dpi-desync-ipfrag-pos-udp=88'

ensure_port_in_var() {
  local conf_file="$1" var="$2" port="$3" line raw val comment="" q="" new_val
  line=$(grep -E "^${var}=" "$conf_file" 2>/dev/null | head -1)
  if [ -z "$line" ]; then
    printf '%s=%s\n' "$var" "$port" >> "$conf_file" || return 1
    info "${var}: создано со значением $port"
    return 0
  fi
  raw=${line#"$var"=}
  case "$raw" in
    *[[:space:]]\#*)
      comment=" #${raw#*[[:space:]]#}"
      raw=${raw%%[[:space:]]#*}
      ;;
    \#*)
      comment=" $raw"
      raw=""
      ;;
  esac
  raw=$(printf '%s' "$raw" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  case "$raw" in
    \"*\") q='"' ;;
    \'*\') q="'" ;;
  esac
  val=$(printf '%s' "$raw" | tr -d "'\"")
  case ",$val," in
    *",${port},"*)
      info "${var}: порт $port уже есть ($val)"
      return 0
      ;;
  esac
  if [ -z "$val" ]; then new_val="$port"; else new_val="${val},${port}"; fi
  _conf_set_kv "$conf_file" "$var" "$new_val" "prepend" "$q" "$comment" || return 1
  info "${var}: добавлен порт $port → ${new_val}"
}

# Загрузить стратегию dns_filter для ver=1|2 в strat_tmp; return 0 при успехе
load_dot_doh_strategy() {
  local ver="$1" dest="$2"
  local url="${RAW_BASE}/strategies/dns_filter_nfqws${ver}"
  local tmp
  tmp=$(menu_mktemp "dnsfilter${ver}") || return 1

  rm -f "$tmp"
  if download_file "$url" "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    tr -d '\r' < "$tmp" | sed '/^[[:space:]]*$/d' > "$dest"
    rm -f "$tmp"
    strategy_retarget_paths "$dest"
    if ! grep -qE '^[[:space:]]*#DNS' "$dest" 2>/dev/null; then
      { printf '%s\n' '#DNS'; cat "$dest"; } > "${dest}.n" && mv "${dest}.n" "$dest" || {
        rm -f "${dest}.n"
        return 1
      }
    fi
    info "Стратегия dns_filter_nfqws${ver} скачана с GitHub."
    return 0
  fi
  rm -f "$tmp"

  warn "Не удалось скачать dns_filter_nfqws${ver} — используем встроенный fallback."
  if [ "$ver" = "1" ]; then
    printf '%s\n' "$DOT_DOH_STRATEGY_NFQWS1" > "$dest"
  else
    printf '%s\n' "$DOT_DOH_STRATEGY_NFQWS2" > "$dest"
  fi
  strategy_retarget_paths "$dest"
  return 0
}

# Вставить содержимое strat_tmp в NFQWS_ARGS_CUSTOM конфига conf (1 проход awk)
inject_custom_strategy() {
  local conf="$1" strat_tmp="$2"
  local tmp rc=0
  tmp=$(menu_mktemp conf-dot) || return 1
  [ -r "$conf" ] && [ -r "$strat_tmp" ] || return 1
  awk '
    function count_ch(s, ch,   n, c, i) {
      c = 0; n = length(s)
      for (i = 1; i <= n; i++) if (substr(s, i, 1) == ch) c++
      return c
    }
    function emit_strat(   i) {
      for (i = 1; i <= ns; i++) print strat[i]
    }
    NR == FNR {
      gsub(/\r/, "")
      strat[++ns] = $0
      next
    }
    {
      orig = $0
      tline = orig
      gsub(/\r/, "", tline)
      sub(/[ \t]+$/, "", tline)
      if (!in_block) {
        if (tline == "NFQWS_ARGS_CUSTOM=\"\"" || tline == "NFQWS_ARGS_CUSTOM=\047\047") {
          found = 1
          qchar = substr(tline, length("NFQWS_ARGS_CUSTOM=") + 1, 1)
          print "NFQWS_ARGS_CUSTOM=" qchar
          emit_strat()
          print qchar
          next
        }
        if (tline == "NFQWS_ARGS_CUSTOM=\"" || tline == "NFQWS_ARGS_CUSTOM=\047") {
          found = 1; in_block = 1; has_content = 0
          qchar = substr(tline, length("NFQWS_ARGS_CUSTOM=") + 1, 1)
          print tline
          next
        }
        if (index(tline, "NFQWS_ARGS_CUSTOM=\"") == 1 || index(tline, "NFQWS_ARGS_CUSTOM=\047") == 1) {
          qchar = substr(tline, length("NFQWS_ARGS_CUSTOM=") + 1, 1)
          rest = substr(tline, length("NFQWS_ARGS_CUSTOM=") + 2)
          found = 1
          if (substr(tline, length(tline), 1) == qchar && (count_ch(rest, qchar) % 2 == 1)) {
            body = substr(rest, 1, length(rest) - 1)
            print "NFQWS_ARGS_CUSTOM=" qchar
            bt = body; gsub(/[ \t]/, "", bt)
            if (bt != "") {
              print body
              print "--new"
            }
            emit_strat()
            print qchar
          } else {
            in_block = 1; has_content = 1
            print tline
          }
          next
        }
        print orig
      } else {
        if (substr(tline, length(tline), 1) == qchar && (count_ch(tline, qchar) % 2 == 1)) {
          body = substr(tline, 1, length(tline) - 1)
          bt = body; gsub(/[ \t\\]/, "", bt)
          if (bt != "") {
            print body
            has_content = 1
          }
          if (has_content) print "--new"
          emit_strat()
          print qchar
          in_block = 0
        } else {
          bt = tline; gsub(/[ \t\\]/, "", bt)
          if (bt != "") has_content = 1
          print tline
        }
      }
    }
    END {
      if (in_block) exit 42
      if (!found) {
        print ""
        print "NFQWS_ARGS_CUSTOM=\""
        emit_strat()
        print "\""
      }
    }
  ' "$strat_tmp" "$conf" > "$tmp" || rc=$?
  if [ "$rc" -ne 0 ]; then
    [ "$rc" -eq 42 ] && error "Не найдена закрывающая кавычка NFQWS_ARGS_CUSTOM — конфиг не изменён."
    rm -f "$tmp"
    return 1
  fi
  mv "$tmp" "$conf"
  return 0
}

apply_dot_doh_for_ver() {
  local ver="$1"
  local conf
  conf=$(nfqws_conf_path "$ver")

  if [ ! -f "$conf" ]; then
    error "Конфиг $conf не найден."
    return 1
  fi

  if grep -qE '#DNS|dot\.pub,doh\.pub|dns\.iij\.jp|xbox-dns\.ru' "$conf" 2>/dev/null; then
    warn "Похоже, стратегия DoT/DoH уже присутствует в конфиге (nfqws${ver})."
    confirm_no "Добавить повторно?" || { info "Пропуск nfqws${ver}."; return 0; }
  fi

  local rc=0
  STRATEGY_STAGE="$conf.new.$$"
  cp -p "$conf" "$STRATEGY_STAGE" && prepare_dot_doh "$ver" "$STRATEGY_STAGE" &&
    commit_strategy "$ver" "$STRATEGY_STAGE" || rc=1
  rm -f "$STRATEGY_STAGE"
  STRATEGY_STAGE=""
  return "$rc"
}

prepare_dot_doh() {
  local ver="$1" conf="$2" strat_tmp

  strat_tmp=$(menu_mktemp "nfqws${ver}-dot") || return 1
  load_dot_doh_strategy "$ver" "$strat_tmp" || {
    rm -f "$strat_tmp"
    return 1
  }

  if ! inject_custom_strategy "$conf" "$strat_tmp"; then
    rm -f "$strat_tmp"
    return 1
  fi
  rm -f "$strat_tmp"

  info "Стратегия DoT/DoH (dns_filter_nfqws${ver}) добавлена в NFQWS_ARGS_CUSTOM."

  if [ "$ver" = "2" ] && ! grep -qE -- '--blob=tls_clienthello:' "$conf" 2>/dev/null; then
    local blob_path
    blob_path="$(nfqws_blobs_dir 2)/tls_clienthello.bin"
    if _conf_ensure_blob_arg "$conf" "tls_clienthello" "$blob_path"; then
      info "В NFQWS_BASE_ARGS добавлен --blob=tls_clienthello:@${blob_path}"
    else
      warn "Не удалось добавить --blob=tls_clienthello:@${blob_path} в NFQWS_BASE_ARGS."
      return 1
    fi
  fi

  echo
  info "=== Проверка blobs [nfqws${ver}] ==="
  check_blobs "$ver" "$conf" || return 1

  echo
  info "=== Проверка портов 853 (DoT) [nfqws${ver}] ==="
  ensure_port_in_var "$conf" TCP_PORTS 853 &&
    ensure_port_in_var "$conf" UDP_PORTS 853
}

menu_dot_doh() {
  module_need strategy || return 1
  refresh_opkg_cache
  need_nfqws_installed || return 0

  echo
  info "Стратегии: dns_filter_nfqws1 / dns_filter_nfqws2"
  info "  https://github.com/d2-Project/nfqws-menu-openwrt/blob/main/strategies/dns_filter_nfqws1"
  info "  https://github.com/d2-Project/nfqws-menu-openwrt/blob/main/strategies/dns_filter_nfqws2"
  echo

  pick_nfqws_ver 1 || { info "Отменено."; return 0; }

  case "$NFQWS_VER" in
    1)
      confirm_yes "Добавить стратегию обхода DoT/DoH в NFQWS_ARGS_CUSTOM (nfqws1)?" || { info "Отменено."; return 0; }
      apply_dot_doh_for_ver 1 || return 1
      ;;
    2)
      confirm_yes "Добавить стратегию обхода DoT/DoH в NFQWS_ARGS_CUSTOM (nfqws2)?" || { info "Отменено."; return 0; }
      apply_dot_doh_for_ver 2 || return 1
      ;;
    both)
      confirm_yes "Добавить стратегию обхода DoT/DoH в оба конфига?" || { info "Отменено."; return 0; }
      local rc=0
      apply_dot_doh_for_ver 1 || rc=1
      apply_dot_doh_for_ver 2 || rc=1
      return "$rc"
      ;;
  esac
  return 0
}

# Data-driven DoH: N|label|uri
doh_servers_data() {
  cat <<'EOF'
1|Yandex Primary|https://77.88.8.8/dns-query
2|Yandex Secondary|https://77.88.8.1/dns-query
3|Cloudflare|https://cloudflare-dns.com/dns-query
4|Google|https://dns.google/dns-query
5|Quad9|https://dns.quad9.net/dns-query
6|CleanBrowsing|https://doh.cleanbrowsing.org/doh/security-filter/
7|OpenDNS|https://doh.opendns.com/dns-query
8|AdGuard Default|https://dns.adguard-dns.com/dns-query
9|AdGuard Family|https://family.adguard-dns.com/dns-query
10|ControlD Free|https://freedns.controld.com/p0
11|DNS.SB|https://doh.dns.sb/dns-query
12|DNS4EU Protective|https://protective.joindns4.eu/dns-query
13|DNS4EU Unfiltered|https://unfiltered.joindns4.eu/dns-query
14|OpenNameServer ns1|https://ns1.opennameserver.org/dns-query
15|OpenNameServer ns2|https://ns2.opennameserver.org/dns-query
16|OpenNameServer ns3|https://ns3.opennameserver.org/dns-query
17|OpenNameServer ns4|https://ns4.opennameserver.org/dns-query
18|IIJ Japan|https://public.dns.iij.jp/dns-query
19|Alibaba DNS|https://dns.alidns.com/dns-query
20|DNSPod|https://doh.pub/dns-query
21|Xbox-DNS|https://xbox-dns.ru/dns-query
22|Comss DNS|https://dns.comss.one/dns-query
23|Malw Link|https://dns.malw.link/dns-query
24|NullsProxy|https://dns.nullsproxy.com/dns-query
25|Cloudflare Gateway|https://5u35p8m9i7.cloudflare-gateway.com/dns-query
26|Geo Hide|https://dns.geohide.ru/dns-query
27|AstraCat|https://dns.astracat.network/dns-query
28|Bezmezhau|https://dns.bezmezhau.com/dns-query
29|DNS-AI|https://dns.dns-ai.ru/dns-query
30|Mafioznik|https://dns.mafioznik.xyz/dns-query
31|Shecan Free|https://free.shecan.ir/dns-query
EOF
}
