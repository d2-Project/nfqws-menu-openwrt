#!/bin/sh
# modules/install.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/install.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# ---------------------------------------------------------------------------
# Выбор версии NFQWS (1 / 2 / both) — общий для strategy и ipset
# ---------------------------------------------------------------------------
# $1 = allow_both (1|0). Результат в переменную NFQWS_VER.
need_nfqws_installed() {
  local has1=0 has2=0
  is_installed "nfqws-keenetic"  && has1=1
  is_installed "nfqws2-keenetic" && has2=1
  if [ "$has1" -eq 0 ] && [ "$has2" -eq 0 ]; then
    warn "Ни одна версия NFQWS не установлена."
    if confirm_yes "Перейти к установке?"; then
      menu_install_nfqws
    fi
    return 1
  fi
  HAS_NFQWS1=$has1
  HAS_NFQWS2=$has2
  return 0
}

pick_nfqws_ver() {
  # $1 = allow_both (1|0). Ставит NFQWS_VER = 1|2|both
  local allow_both="${1:-0}" c
  if [ "$HAS_NFQWS1" -eq 1 ] && [ "$HAS_NFQWS2" -eq 1 ]; then
    echo
    echo "Установлены обе версии."
    echo "  1) nfqws-keenetic  (v1)"
    echo "  2) nfqws2-keenetic (v2)"
    [ "$allow_both" = "1" ] && echo "  a) Обе"
    ask "${LBL_YOUR_CHOICE} [0]: "
    read -r c
    case "$c" in
      1) NFQWS_VER=1 ;;
      2) NFQWS_VER=2 ;;
      a|A|а|А)
        [ "$allow_both" = "1" ] || return 1
        NFQWS_VER=both
        ;;
      *) return 1 ;;
    esac
  elif [ "$HAS_NFQWS1" -eq 1 ]; then
    NFQWS_VER=1
  else
    NFQWS_VER=2
  fi
  return 0
}

# ---------------------------------------------------------------------------
# 1–2. Установка пакетов
# ---------------------------------------------------------------------------
install_deps() {
  info "Установка зависимостей..."
  pkg_update
  pkg_install ca-certificates curl 2>/dev/null || {
    pkg_install ca-certificates 2>/dev/null || true
    pkg_install curl 2>/dev/null || true
  }
  if [ "$(pkg_backend)" = "opkg" ]; then
    pkg_install wget-ssl 2>/dev/null || true
    pkg_remove wget-nossl 2>/dev/null || true
  fi
}

ask_web_install() {
  echo
  if confirm_no "Установить веб-интерфейс nfqws-keenetic-web?"; then
    install_web
  fi
}

# Конфликт пакетов nfqws-keenetic ↔ nfqws2-keenetic: ставить вместе нельзя.
# $1 = версия, которую ОСТАВЛЯЕМ (1|2) — противоположная удаляется вместе с web.
# 0 = конфликта нет или устранён; 1 = пользователь отказался (вызов отменяет установку).
resolve_nfqws_conflict() {
  local keep="$1" other other_pkg
  [ "$keep" = "1" ] && { other=2; other_pkg="nfqws2-keenetic"; } || { other=1; other_pkg="nfqws-keenetic"; }
  is_installed "$other_pkg" || return 0
  warn "Обнаружен ${other_pkg}. Пакеты конфликтуют — ставить вместе нельзя."
  if ! confirm_no "Удалить ${other_pkg} (и веб-интерфейс)?"; then
    warn "Установка отменена (${other_pkg} остаётся)."
    return 1
  fi
  _stop_nfqws_hard "$other"
  pkg_remove nfqws-keenetic-web "$other_pkg" 2>/dev/null || true
  _stop_nfqws_hard "$other"
  refresh_opkg_cache
  return 0
}

install_nfqws1() {
  need_arch || return 1
  info "Установка nfqws-keenetic (версия 1)..."
  resolve_nfqws_conflict 1 || return 1
  install_deps
  ensure_openwrt_feed_key "nfqws-keenetic" || return 1
  ensure_opkg_repo "nfqws-keenetic" "$(nfqws_feed_url nfqws-keenetic)"
  if pkg_install nfqws-keenetic; then
    refresh_opkg_cache
    if is_installed "nfqws-keenetic"; then
      info "nfqws-keenetic установлен."
      ask_web_install
    else
      error "opkg не сообщил об ошибке, но пакет nfqws-keenetic не установлен."
      return 1
    fi
  else
    error "Не удалось установить nfqws-keenetic (конфликт или ошибка opkg)."
    return 1
  fi
}

install_nfqws2() {
  need_arch || return 1
  info "Установка nfqws2-keenetic (версия 2)..."
  resolve_nfqws_conflict 2 || return 1
  install_deps
  ensure_openwrt_feed_key "nfqws2-keenetic" || return 1
  ensure_opkg_repo "nfqws2-keenetic" "$(nfqws_feed_url nfqws2-keenetic)"
  if pkg_install nfqws2-keenetic; then
    refresh_opkg_cache
    if is_installed "nfqws2-keenetic"; then
      info "nfqws2-keenetic установлен."
      ask_web_install
    else
      error "opkg не сообщил об ошибке, но пакет nfqws2-keenetic не установлен."
      return 1
    fi
  else
    error "Не удалось установить nfqws2-keenetic (конфликт или ошибка opkg)."
    return 1
  fi
}

# Прямая установка .ipk / .apk из GitHub Releases (обход блокировок фидов)
install_package_direct() {
  local pkg="$1" ver repo fn ext backend dest dl_ok=0 cand u url1 url2 url3 url4
  need_arch || return 1
  backend=$(pkg_backend)
  ext="ipk"
  [ "$backend" = "apk" ] && ext="apk"

  case "$pkg" in
    nfqws-keenetic)
      repo="nfqws/nfqws-keenetic"
      ;;
    nfqws2-keenetic)
      repo="nfqws/nfqws2-keenetic"
      ;;
    nfqws-keenetic-web)
      repo="nfqws/nfqws-keenetic-web"
      ;;
    *)
      error "Неизвестный пакет: $pkg"
      return 1
      ;;
  esac

  echo
  info "Запрос актуальной версии ${pkg} через зеркала..."
  ver=$(fetch_pkg_version_file "$repo" 2>/dev/null || true)
  if [ -z "$ver" ]; then
    case "$pkg" in
      nfqws-keenetic)     ver="2.11.4" ;;
      nfqws2-keenetic)    ver="1.3.1" ;;
      nfqws-keenetic-web) ver="3.0.24" ;;
    esac
    warn "Не удалось получить версию из сети, используется базовая: ${ver}"
  else
    info "Актуальная версия: ${ver}"
  fi

  local min_sz=100000 fn_alt fn_list
  [ "$pkg" = "nfqws-keenetic-web" ] && min_sz=10000

  fn="${pkg}_${ver#v}_all_openwrt.${ext}"
  dest="/tmp/nfqws-pkg-${pkg}-$$.${ext}"
  rm -f "$dest"

  info "Скачивание пакета ${fn}..."
  if [ "$ext" = "apk" ]; then
    fn_alt="${pkg}-${ver#v}_noarch.${ext}"
    fn_list="$fn $fn_alt ${pkg}-${ver#v}.${ext}"
  else
    fn_list="$fn"
  fi

  for cand in $fn_list; do
    url1="https://ghproxy.net/https://github.com/${repo}/releases/download/v${ver#v}/${cand}"
    url2="https://github.com/${repo}/releases/download/v${ver#v}/${cand}"
    url3="https://nfqws.github.io/${pkg}/openwrt/${cand}"
    url4="https://nfqws.github.io/${pkg}/openwrt/${pkg}_${ver#v}_all.${ext}"
    for u in "$url1" "$url2" "$url3" "$url4"; do
      if download_file "$u" "$dest" progress "min=${min_sz}"; then
        dl_ok=1
        break 2
      fi
    done
  done

  if [ "$dl_ok" -ne 1 ] || [ ! -f "$dest" ]; then
    error "Не удалось скачать пакет ${fn} ни с одного зеркала."
    rm -f "$dest"
    return 1
  fi

  case "$pkg" in
    nfqws-keenetic)
      resolve_nfqws_conflict 1 || { rm -f "$dest"; return 1; }
      ;;
    nfqws2-keenetic)
      resolve_nfqws_conflict 2 || { rm -f "$dest"; return 1; }
      ;;
  esac

  # Остановка сервиса перед обновлением бинарника
  case "$pkg" in
    nfqws2-keenetic) _stop_nfqws_hard 2 ;;
    nfqws-keenetic)  _stop_nfqws_hard 1 ;;
  esac

  info "Установка ${fn}..."
  if ! pkg_install_file "$dest"; then
    error "Ошибка установки пакета ${fn}."
    rm -f "$dest"
    return 1
  fi
  rm -f "$dest"
  refresh_opkg_cache

  info "Пакет ${pkg} успешно установлен!"
  case "$pkg" in
    nfqws-keenetic|nfqws2-keenetic)
      ask_web_install
      ;;
    nfqws-keenetic-web)
      info "Веб-интерфейс установлен."
      info "Адрес: http://$(get_lan_ip):90"
      info "Логин/пароль — учётные данные root-пользователя роутера"
      ;;
  esac
  return 0
}

menu_install_ipk_direct() {
  local choice
  while true; do
    echo
    printf '%s\n' "${BOLD}── ${LBL_INSTALL_DIRECT:-Прямая установка .ipk / .apk} ──${NC}"
    printf '%s\n' "${DIM}Скачивание standalone-пакетов с релизов GitHub / ghproxy.${NC}"
    printf '%s%s%s\n' "${DIM}Формат пакета для текущей системы: " "$(pkg_backend)" "${NC}"
    echo
    printf "  %s1)%s  nfqws-keenetic (версия 1)\n" "$GREEN" "$NC"
    printf "  %s2)%s  nfqws2-keenetic (версия 2)\n" "$GREEN" "$NC"
    printf "  %s3)%s  nfqws-keenetic-web (веб-интерфейс)\n" "$GREEN" "$NC"
    printf "  %s0)%s  ${LBL_BACK_ITEM}\n" "$DIM" "$NC"
    ask "${LBL_YOUR_CHOICE} [0]: "
    read_menu choice
    case "$choice" in
      1) install_package_direct "nfqws-keenetic" ;;
      2) install_package_direct "nfqws2-keenetic" ;;
      3) install_package_direct "nfqws-keenetic-web" ;;
      0|"") return 0 ;;
      *) warn "${LBL_INVALID}" ;;
    esac
  done
}

menu_install_nfqws() {
  local choice
  echo
  printf '%s\n' "${BOLD}── ${LBL_INSTALL_TITLE} ──${NC}"
  printf "  %s1)%s  nfqws-keenetic\n" "$GREEN" "$NC"
  printf "  %s2)%s  nfqws2-keenetic\n" "$GREEN" "$NC"
  printf "  %s3)%s  nfqws-keenetic-web\n" "$GREEN" "$NC"
  printf "  %s4)%s  ${LBL_INSTALL_DIRECT}\n" "$GREEN" "$NC"
  printf "  %s0)%s  ${LBL_BACK_ITEM}\n" "$DIM" "$NC"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu choice
  case "$choice" in
    1) install_nfqws1 ;;
    2) install_nfqws2 ;;
    3) install_web ;;
    4) menu_install_ipk_direct ;;
    0|"") return ;;
    *) warn "${LBL_INVALID}" ;;
  esac
}

install_web() {
  info "Установка nfqws-keenetic-web..."
  install_deps
  ensure_openwrt_feed_key "nfqws-keenetic-web" || return 1
  ensure_opkg_repo "nfqws-keenetic-web" "$(nfqws_feed_url nfqws-keenetic-web)"
  if pkg_install nfqws-keenetic-web; then
    refresh_opkg_cache
    if is_installed "nfqws-keenetic-web"; then
      info "Веб-интерфейс установлен."
      info "Адрес: http://$(get_lan_ip):90"
      info "Логин/пароль — учётные данные root-пользователя роутера"
      info "Авторизацию можно отключить: ${CONF_BASE_DIR}/nfqws_web.conf → enabled = false"
      return 0
    fi
    error "pkg_install не сообщил об ошибке, но пакет nfqws-keenetic-web не установлен."
    return 1
  fi
  error "Не удалось установить nfqws-keenetic-web."
  return 1
}

# ---------------------------------------------------------------------------
# 3. Стратегии
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Корневой SHA256SUMS (список strategies/nfqwsN/*.conf без GitHub API)
# ---------------------------------------------------------------------------
REPO_SHA256SUMS_URL="${RAW_BASE}/SHA256SUMS"
REPO_SHA256SUMS_CACHE="/tmp/nfqws-repo-SHA256SUMS"

ensure_repo_sha256sums() {
  local tmp
  _cache_is_fresh "$REPO_SHA256SUMS_CACHE" 3600 && return 0
  tmp="${REPO_SHA256SUMS_CACHE}.tmp.$$"
  if download_file "$REPO_SHA256SUMS_URL" "$tmp" && [ -s "$tmp" ] && mv -f "$tmp" "$REPO_SHA256SUMS_CACHE"; then
    return 0
  fi
  rm -f "$tmp"
  [ -s "$REPO_SHA256SUMS_CACHE" ] && return 0
  return 1
}

# Имена *.conf из strategies/<ver>/ по корневому SHA256SUMS
list_strategies_from_sums() {
  local ver="$1"
  [ -s "$REPO_SHA256SUMS_CACHE" ] || return 1
  awk -v pref="strategies/${ver}/" '
    NF >= 2 {
      p = $2
      # только strategies/nfqwsN/name.conf (без подкаталогов)
      if (index(p, pref) != 1) next
      rest = substr(p, length(pref) + 1)
      if (rest ~ /\//) next
      if (rest ~ /\.conf$/) print rest
    }
  ' "$REPO_SHA256SUMS_CACHE" | sort -u
}

list_strategies() {
  # 1) SHA256SUMS  2) GitHub API  3) локальный кэш (offline)
  local ver="$1"
  local list="" url cache_list

  if ensure_repo_sha256sums; then
    list=$(list_strategies_from_sums "$ver" || true)
  fi
  if [ -z "$list" ]; then
    url="${STRATEGIES_API}/${ver}"
    list=$(fetch_url "$url" 2>/dev/null | grep -o '"name": *"[^"]*\.conf"' | sed 's/.*"\([^"]*\)".*/\1/' || true)
  fi

  cache_list=$(list_strategies_from_cache "$ver" 2>/dev/null || true)
  if [ -n "$cache_list" ]; then
    list=$(printf '%s\n%s\n' "$list" "$cache_list" | grep -E '\.conf$' | sort -u)
  fi

  if [ -n "$list" ]; then
    printf '%s\n' "$list" | grep -E '\.conf$' || true
    return 0
  fi
  return 1
}

detect_isp_interface() {
  local iface="" wan_json up
  # 1) OpenWrt ubus / uci (приоритет активному WAN-интерфейсу роутера)
  if command -v ubus >/dev/null 2>&1; then
    wan_json=$(ubus call network.interface.wan status 2>/dev/null || true)
    up=$(printf '%s' "$wan_json" | jsonfilter -e '@.up' 2>/dev/null || true)
    if [ "$up" = "true" ]; then
      iface=$(printf '%s' "$wan_json" | jsonfilter -e '@.l3_device' 2>/dev/null || true)
      [ -z "$iface" ] && iface=$(printf '%s' "$wan_json" | jsonfilter -e '@.device' 2>/dev/null || true)
    fi
    if [ -z "$iface" ]; then
      wan_json=$(ubus call network.interface.wan6 status 2>/dev/null || true)
      up=$(printf '%s' "$wan_json" | jsonfilter -e '@.up' 2>/dev/null || true)
      [ "$up" = "true" ] && iface=$(printf '%s' "$wan_json" | jsonfilter -e '@.l3_device' 2>/dev/null || true)
    fi
  fi
  if [ -z "$iface" ] && command -v uci >/dev/null 2>&1; then
    iface=$(uci -q get network.wan.device || uci -q get network.wan.ifname || uci -q get network.wan6.device || uci -q get network.wan6.ifname || true)
  fi
  # 2) ip route (с фильтрацией туннельных интерфейсов VPN/контейнеров/мостов)
  if [ -z "$iface" ] && command -v ip >/dev/null 2>&1; then
    iface=$(ip route 2>/dev/null | awk '
      /^default/ {
        for (i=1; i<=NF; i++) {
          if ($i == "dev") {
            d = $(i+1)
            if (d !~ /^(wg|awg|nwg|tun|tap|t2s|singtun|sing|ovpn|tailscale|docker|veth|br-)/) {
              print d
              found = 1
              exit
            }
            if (!fallback) fallback = d
          }
        }
      }
      END {
        if (!found && fallback) print fallback
      }
    ')
  fi
  # 3) route -n / route fallback
  if [ -z "$iface" ]; then
    iface=$(route -n 2>/dev/null | awk '/^0\.0\.0\.0/ {print $8; exit}')
  fi
  if [ -z "$iface" ]; then
    iface=$(route 2>/dev/null | awk '/^default/ {print $NF; exit}')
  fi
  echo "$iface"
}

# Проверка глобального IPv6 на интерфейсе (любой scope global, не только 2a00*).
# $1 — один iface или несколько через пробел ("ppp0 eth3"): достаточно одного с global.
# Возвращает 0 если найден, иначе 1.
iface_has_global_ipv6() {
  local ifaces="$1" iface
  [ -z "$ifaces" ] && return 1
  for iface in $ifaces; do
    [ -z "$iface" ] && continue
    if command -v ip >/dev/null 2>&1; then
      # любой inet6 … scope global (2a00, 2a02, 2606, 2001, …); без link/host
      if ip -6 addr show dev "$iface" scope global 2>/dev/null | grep -qE 'inet6[[:space:]]+[0-9a-fA-F]'; then
        return 0
      fi
    else
      # ifconfig (BusyBox): "inet6 addr: 2a02:…/64 Scope:Global"
      if ifconfig "$iface" 2>/dev/null | grep -qiE 'inet6.*Scope:Global'; then
        return 0
      fi
    fi
  done
  return 1
}

# Записать ISP_INTERFACE="…" в conf (замена или вставка в начало).
set_isp_interface_line() {
  local conf="$1" val="$2" tmp
  [ -n "$val" ] || return 0
  tmp="${conf}.isp.$$"
  if grep -qE '^[[:space:]]*ISP_INTERFACE=' "$conf" 2>/dev/null; then
    awk -v v="$val" '
      !done && /^[[:space:]]*ISP_INTERFACE=/ { print "ISP_INTERFACE=\"" v "\""; done=1; next }
      { print }
    ' "$conf" > "$tmp" && mv -f "$tmp" "$conf"
  else
    { printf 'ISP_INTERFACE="%s"\n' "$val"; cat "$conf"; } > "$tmp" && mv -f "$tmp" "$conf"
  fi
  rm -f "$tmp"
}

# $1=conf  $2=опционально: ISP из конфига ДО смены стратегии (эталон для сравнения)
fix_isp_interface() {
  local conf="$1" preferred="${2:-}" detected current ipv6_val current_ipv6 chosen iface_for_v6 conf_isp ans _v6tmp
  detected=$(detect_isp_interface)
  if [ -z "$detected" ]; then
    warn "Не удалось определить интерфейс провайдера (route/ip route)."
    return 1
  fi

  # Эталон: переданное значение из старого конфига, иначе то что уже в conf
  # tr -d '\r"' — иначе CRLF из .conf даёт \r и ломает вывод
  if [ -n "$preferred" ]; then
    current=$(printf '%s' "$preferred" | tr -d '\r"' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  else
    current=$(grep -E '^ISP_INTERFACE=' "$conf" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r"' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  fi

  info "Интерфейс провайдера (default route): ${GREEN}${detected}${NC}"
  if [ -n "$current" ]; then
    info "В текущем конфиге: ISP_INTERFACE=\"${RED}${current}${NC}\""
  else
    info "В текущем конфиге ISP_INTERFACE не задан."
  fi

  chosen=""
  if [ -n "$current" ] && [ "$current" = "$detected" ]; then
    info "ISP_INTERFACE уже совпадает с интерфейсом провайдера."
    chosen="$detected"
  elif [ -z "$current" ]; then
    ask "Установить ISP_INTERFACE=\"${GREEN}${detected}${NC}\"? [${GREEN}Y${NC}/${RED}n${NC}]: "
    read -r ans || ans=n
    case "$ans" in
      n|N|н|Н) warn "ISP_INTERFACE не изменён." ;;
      *) chosen="$detected" ;;
    esac
  else
    # current ≠ detected: Y → detected, N → оставить как в текущем конфиге
    ask "Установить ISP_INTERFACE=\"${GREEN}${detected}${NC}\"? (в текущем конфиге: \"${RED}${current}${NC}\") [${GREEN}Y${NC}/${RED}n${NC}]: "
    read -r ans || ans=n
    case "$ans" in
      n|N|н|Н)
        chosen="$current"
        info "Оставляем ISP_INTERFACE=\"${RED}${current}${NC}\" из текущего конфига."
        ;;
      *) chosen="$detected" ;;
    esac
  fi

  if [ -n "$chosen" ]; then
    conf_isp=$(grep -E '^ISP_INTERFACE=' "$conf" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r"' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    if [ "$conf_isp" != "$chosen" ]; then
      set_isp_interface_line "$conf" "$chosen"
      info "ISP_INTERFACE=\"$chosen\" записан в $conf"
    fi
  fi

  # --- IPV6_ENABLED: по фактическому ISP (chosen или то что в conf / detected) ---
  iface_for_v6="$chosen"
  [ -z "$iface_for_v6" ] && iface_for_v6=$(grep -E '^ISP_INTERFACE=' "$conf" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r"' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  [ -z "$iface_for_v6" ] && iface_for_v6="$detected"

  echo
  info "=== Проверка IPv6 на $iface_for_v6 ==="
  if iface_has_global_ipv6 "$iface_for_v6"; then
    ipv6_val=1
    info "Найден глобальный IPv6 (scope global) на $iface_for_v6 → IPV6_ENABLED=1"
  else
    ipv6_val=0
    info "Глобальный IPv6 на $iface_for_v6 не найден → IPV6_ENABLED=0"
  fi

  current_ipv6=$(grep -E '^IPV6_ENABLED=' "$conf" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r"' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  if [ "$current_ipv6" = "$ipv6_val" ]; then
    info "IPV6_ENABLED уже = $ipv6_val — без изменений."
  else
    if grep -qE '^[[:space:]]*IPV6_ENABLED=' "$conf" 2>/dev/null; then
      _v6tmp="${conf}.v6.$$"
      awk -v v="$ipv6_val" '
        !done && /^[[:space:]]*IPV6_ENABLED=/ { print "IPV6_ENABLED=" v; done=1; next }
        { print }
      ' "$conf" > "$_v6tmp" && mv -f "$_v6tmp" "$conf"
      rm -f "$_v6tmp"
    else
      if grep -qE '^ISP_INTERFACE=' "$conf" 2>/dev/null; then
        _v6tmp="${conf}.new.$$"
        awk -v v="$ipv6_val" '
          !done && /^ISP_INTERFACE=/ { print; print "IPV6_ENABLED=" v; done=1; next }
          { print }
        ' "$conf" > "$_v6tmp" && mv -f "$_v6tmp" "$conf"
        rm -f "$_v6tmp"
      else
        _v6tmp="${conf}.new.$$"
        printf 'IPV6_ENABLED=%s\n' "$ipv6_val" | cat - "$conf" > "$_v6tmp" && mv -f "$_v6tmp" "$conf"
        rm -f "$_v6tmp"
      fi
    fi
    info "IPV6_ENABLED=$ipv6_val записан в $conf"
  fi
}
