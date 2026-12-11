#!/bin/sh
# modules/dns.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: install lists
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/dns.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

hdp_ensure() {
  command -v uci >/dev/null 2>&1 || { error "uci не найден."; return 1; }
  local was_installed=0 cur srv_list r doh_cleaned=0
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
    if uci -q get https-dns-proxy.config.dnsmasq_config_update >/dev/null 2>&1; then
      uci set https-dns-proxy.config.dnsmasq_config_update=''
    elif uci -q get https-dns-proxy.config.update_dnsmasq_config >/dev/null 2>&1; then
      uci set https-dns-proxy.config.update_dnsmasq_config=''
    fi
    uci commit https-dns-proxy
    # Снять глобальный перехват 127.0.0.1#PORT, который postinst успел прописать в dnsmasq
    if [ "$was_installed" -eq 0 ]; then
      srv_list=$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null || true)
      for r in $srv_list; do
        case "$r" in
          /*) ;; # выборочная привязка /domain/... остаётся
          127.0.0.1\#*)
            uci -q del_list "dhcp.@dnsmasq[0].server=$r" && doh_cleaned=1
            ;;
        esac
      done
      if [ "$doh_cleaned" -eq 1 ]; then
        uci commit dhcp
      fi
      /etc/init.d/https-dns-proxy restart >/dev/null 2>&1 || true
      reload_dns_service
    fi
    info "https-dns-proxy переведён в режим выборочных доменов (только привязанные домены пойдут через DoH)."
  fi
  return 0
}

# Список инстансов: «uci-секция|эффективный порт|URI».
# Порт без явного listen_port пакет выдаёт по счётчику от 5053, причём шагает
# на КАЖДЫЙ инстанс (init: port="$((port+1))" после запуска), поэтому считаем
# здесь так же — иначе новый порт совпал бы с занятым авто-портом.
hdp_instances() {
  local out line id uri port auto next
  out=$(uci -q show https-dns-proxy 2>/dev/null) || return 0
  auto=$HDP_PORT_BASE
  printf '%s\n' "$out" | grep -E '^https-dns-proxy\.[^=]+=https-dns-proxy$' | \
  while IFS= read -r line; do
    id=${line#https-dns-proxy.}
    id=${id%=https-dns-proxy}
    [ -n "$id" ] || continue
    uri=$(uci -q get "https-dns-proxy.$id.resolver_url" 2>/dev/null)
    port=$(uci -q get "https-dns-proxy.$id.listen_port" 2>/dev/null)
    case "$port" in
      ''|*[!0-9]*) port=$auto ;;
    esac
    next=$((auto + 1))
    auto=$next
    printf '%s|%s|%s\n' "$id" "$port" "${uri:-?}"
  done
}

hdp_next_port() {
  local max=$((HDP_PORT_BASE - 1)) line port _id _uri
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
      /*/*127.0.0.1\#*) ;;
      *) continue ;;
    esac
    d=${r#/}
    printf '%s|%s\n' "${d%%/*}" "${d##*#}"
  done
}

show_dns_servers_openwrt() {
  echo
  printf '%s\n' "${BOLD}DoH-серверы (https-dns-proxy):${NC}"
  local any=0 line id port uri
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
  any=0
  local d p all_routes="" total=0 shown=0
  all_routes=$(owrt_dns_routes)
  if [ -n "$all_routes" ]; then
    total=$(printf '%s\n' "$all_routes" | grep -c '|')
  fi
  if [ "$total" -gt 0 ]; then
    while IFS='|' read -r d p; do
      [ -n "$d" ] || continue
      shown=$((shown + 1))
      if [ "$shown" -le 10 ]; then
        printf '  %s%-40s%s %s➔ 127.0.0.1#%s%s\n' "$CYAN" "$d" "$NC" "$DIM" "$p" "$NC"
      fi
    done <<EOF
$all_routes
EOF
    if [ "$total" -gt 10 ]; then
      printf '  %s... и ещё %s домен(ов) (всего %s)%s\n' "$DIM" "$((total - 10))" "$total" "$NC"
    fi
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
  local uri="$1" host bootstrap="" sid port id u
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
      if [ "$(printf '%s' "$host" | tr -cd '.' | wc -c)" = "3" ]; then
        bootstrap="$host"
      fi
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

  port=$(hdp_next_port)
  sid=$(uci add https-dns-proxy https-dns-proxy 2>/dev/null) || { error "uci add не удался."; return 1; }
  uci set "https-dns-proxy.$sid.resolver_url=$uri"
  [ -n "$bootstrap" ] && uci set "https-dns-proxy.$sid.bootstrap_dns=$bootstrap"
  uci set "https-dns-proxy.$sid.listen_port=$port"
  uci commit https-dns-proxy
  /etc/init.d/https-dns-proxy enable >/dev/null 2>&1 || true
  /etc/init.d/https-dns-proxy restart >/dev/null 2>&1 || /etc/init.d/https-dns-proxy start >/dev/null 2>&1 || true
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
  read -r pick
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
  local tmp="/tmp/nfqws-domains-geohide-$$.txt"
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
  local doms="$1" port="$2" d oldp count=0 cur_routes NL='
'
  [ -n "$doms" ] && [ -n "$port" ] || return 1
  if ! uci -q get dhcp.@dnsmasq[0] >/dev/null 2>&1; then
    uci add dhcp dnsmasq >/dev/null
  fi
  cur_routes=$(owrt_dns_routes)
  for d in $doms; do
    [ -n "$d" ] || continue
    case "$d" in '#'*|'//'*) continue ;; esac
    # Если уже привязан к этому же порту — пропускаем
    case "${NL}${cur_routes}${NL}" in
      *"${NL}${d}|${port}${NL}"*) continue ;;
    esac
    # Если был привязан к другому порту — удаляем без повторного uci get (используем cur_routes)
    case "${NL}${cur_routes}${NL}" in
      *"${NL}${d}|"*)
        for oldp in $(printf '%s\n' "$cur_routes" | awk -F'|' -v t="$d" '$1 == t { print $2 }'); do
          uci -q del_list "dhcp.@dnsmasq[0].server=/$d/127.0.0.1#$oldp" || true
        done
        ;;
    esac
    if uci -q add_list "dhcp.@dnsmasq[0].server=/$d/127.0.0.1#$port"; then
      count=$((count + 1))
    fi
  done
  if [ "$count" -gt 0 ]; then
    uci commit dhcp
    reload_dns_service
    info "Привязано доменов: $count ➔ 127.0.0.1#$port"
  else
    info "Все выбранные домены уже привязаны к 127.0.0.1#$port (без изменений)."
  fi
  return 0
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
  read -r pchoice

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
      read -r doms
      doms=$(echo "$doms" | tr ',;' '  ')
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
    read -r target_choice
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
  local n=0 doms="" d p pick all_routes total=0 shown=0 idx cur_d
  all_routes=$(owrt_dns_routes)
  [ -z "$all_routes" ] && { info "Привязок нет."; return 0; }
  total=$(printf '%s\n' "$all_routes" | grep -c '|')

  echo
  printf '%s\n' "${BOLD}Привязки доменов:${NC}"
  while IFS='|' read -r d p; do
    [ -n "$d" ] || continue
    n=$((n + 1))
    shown=$((shown + 1))
    if [ "$shown" -le 20 ]; then
      printf ' %2s) %-35s %s➔ 127.0.0.1#%s%s\n' "$n" "$d" "$DIM" "$p" "$NC"
    fi
    doms="$doms $d"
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
  read -r pick
  case "$pick" in
    a|A) owrt_route_del_all ;;
    g|G)
      local gdoms
      gdoms=$(_fetch_geohide_domains)
      if [ -n "$gdoms" ]; then
        info "Удаление записей GeoHide из dnsmasq..."
        local count=0 srv_list r d gtmp="/tmp/nfqws-geohide-del-$$.txt"
        srv_list=$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null || true)
        if [ -n "$srv_list" ]; then
          printf '%s\n' "$gdoms" | awk 'NF { gsub(/^[ \t]+|[ \t]+$/, ""); if ($0 != "") print $0 }' > "$gtmp"
          for r in $(printf '%s\n' "$srv_list" | tr ' ' '\n' | awk '
            NR == FNR { g[$0] = 1; next }
            /^\// && index($0, "127.0.0.1#") > 0 {
              d = substr($0, 2)
              sub(/\/.*/, "", d)
              if (d in g) print $0
            }
          ' "$gtmp" -); do
            uci -q del_list "dhcp.@dnsmasq[0].server=$r" && count=$((count + 1)) || true
          done
          rm -f "$gtmp"
        fi
        if [ "$count" -gt 0 ]; then
          uci commit dhcp
          reload_dns_service
          info "Удалено привязок GeoHide: $count"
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
      [ -n "$d" ] && owrt_route_del "$d"
      ;;
  esac
}

owrt_route_del() {
  # $1 = домен; $2 = nocommit (опционально: 1 = без commit/reload)
  local list r d removed=0 nocommit="${2:-0}"
  list=$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null) || return 0
  for r in $list; do
    d=${r#/}
    d=${d%%/*}
    [ "$d" = "$1" ] || continue
    uci -q del_list "dhcp.@dnsmasq[0].server=$r" && removed=$((removed + 1))
  done
  [ "$removed" -eq 0 ] && return 1
  if [ "$nocommit" != "1" ]; then
    uci commit dhcp
    reload_dns_service
    info "Привязка удалена: $1"
  fi
  return 0
}

owrt_route_del_all() {
  local list r removed=0
  list=$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null) || return 0
  for r in $list; do
    case "$r" in
      /*/*127.0.0.1\#*) ;;
      *) continue ;;
    esac
    uci -q del_list "dhcp.@dnsmasq[0].server=$r" && removed=$((removed + 1))
  done
  [ "$removed" -eq 0 ] && { info "Привязок нет."; return 0; }
  uci commit dhcp
  reload_dns_service
  info "Удалено привязок: $removed"
}

owrt_del_server_menu() {
  local n=0 entries="" ent id port uri pick port_del="" d p idx cur_id cur_port seen_del=0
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
  read -r pick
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
  # Если удаляемая секция была на авто-порту (без listen_port), фиксируем текущие
  # авто-порты последующих секций, чтобы при удалении их порты не сдвинулись.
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
        uci set "https-dns-proxy.$cur_id.listen_port=$cur_port"
      fi
    done
  fi
  uci -q delete "https-dns-proxy.$id"
  uci commit https-dns-proxy
  if [ -n "$port_del" ]; then
    while IFS='|' read -r d p; do
      [ -n "$d" ] || continue
      [ "$p" = "$port_del" ] || continue
      uci -q del_list "dhcp.@dnsmasq[0].server=/$d/127.0.0.1#$port_del"
    done <<EOF
$(owrt_dns_routes)
EOF
    uci commit dhcp
  fi
  /etc/init.d/https-dns-proxy restart >/dev/null 2>&1 || true
  reload_dns_service
  info "Сервер удалён."
}

owrt_add_doh_menu() {
  echo
  printf '%s\n' "${BOLD}Добавление DoH сервера (https-dns-proxy):${NC}"
  local line num label uri raw_choices choice added_any=0
  while IFS='|' read -r num label uri; do
    printf ' %2s) %s\n' "$num" "$label"
  done <<EOF
$(doh_servers_data)
EOF
  printf ' %2s) Ввести вручную (произвольный URI)\n' 32
  echo " 0) Отмена"
  printf '%s\n' "${DIM}────────────────────────────────────────────────────────${NC}"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read -r raw_choices
  [ -z "$raw_choices" ] || [ "$raw_choices" = "0" ] && return

  for choice in $(echo "$raw_choices" | tr ',;' '  '); do
    case "$choice" in
      0) return 0 ;;
      32)
        ask "Введите URI DoH сервера: "
        read -r uri
        [ -n "$uri" ] && { owrt_doh_add "$uri" && added_any=1; }
        ;;
      *[!0-9]*) continue ;;
      *)
        uri=$(doh_servers_data | grep -E "^${choice}\|" | cut -d'|' -f3)
        [ -n "$uri" ] && { owrt_doh_add "$uri" && added_any=1; }
        ;;
    esac
  done
  [ "$added_any" -eq 1 ] || info "Ничего не добавлено."
}

menu_dns_manage() {
  local choice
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
    read -r choice
    case $choice in
      1) owrt_add_doh_menu ;;
      2) owrt_bind_domain_menu ;;
      3) owrt_unbind_menu ;;
      4) owrt_del_server_menu ;;
      0|"") return 0 ;;
      *) warn "Неверный ввод, попробуйте снова."; sleep 1 ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# 8. Обновление hosts (статические DNS-записи в /etc/hosts)
# ---------------------------------------------------------------------------
HOSTS_MARK_BEGIN="# >>> nfqws-menu hosts >>>"
HOSTS_MARK_END="# <<< nfqws-menu hosts <<<"
