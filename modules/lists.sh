#!/bin/sh
# shellcheck shell=busybox
# modules/lists.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/lists.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# Санитизация hostlist/ipset: без #/; пустых, хвостовых пробелов и \r (CRLF).
# $1=src $2=dest. 0=ok, 1=пусто/ошибка. Число записей — в _LIST_CLEAN_COUNT (1 проход awk).
_list_file_clean() {
  local src="$1" dest="$2"
  _LIST_CLEAN_COUNT=$(awk -v out="$dest" '
    !/^[[:space:]]*([#;]|$)/ {
      gsub(/[ \t\r]+$/, "")
      if ($0 != "") {
        print > out
        cnt++
      }
    }
    END { close(out); print cnt + 0 }
  ' "$src" 2>/dev/null) || _LIST_CLEAN_COUNT=0
  case "$_LIST_CLEAN_COUNT" in ''|*[!0-9]*) _LIST_CLEAN_COUNT=0 ;; esac
  [ "$_LIST_CLEAN_COUNT" -gt 0 ]
}

_clean_downloaded_list() {
  local tmp="$1"
  if ! _list_file_clean "$tmp" "${tmp}.clean"; then
    error "Скачанный файл пуст или не содержит записей."
    rm -f "$tmp" "${tmp}.clean"
    return 1
  fi
  mv -f "${tmp}.clean" "$tmp" || { rm -f "$tmp" "${tmp}.clean"; return 1; }
  info "Записей в списке: $_LIST_CLEAN_COUNT"
  return 0
}

# ---------------------------------------------------------------------------
# 4. IPSet List & 5. rkn.list
# ---------------------------------------------------------------------------
IPSET_FLOWSEAL_URL="https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/refs/heads/main/.service/ipset-service.txt"
IPSET_NFQWS1_URL="https://raw.githubusercontent.com/nfqws/nfqws-keenetic/master/etc/nfqws/ipset.list"
IPSET_NFQWS2_URL="https://raw.githubusercontent.com/nfqws/nfqws2-keenetic/master/etc/nfqws2/lists/ipset.list"

# Скачать URL → tmp (очищенный in-place). Выставляет count. 0=ok, 1=ошибка.
_ipset_fetch_clean() {
  local url="$1" tmp="$2"
  info "URL: $url"
  if ! download_file "$url" "$tmp"; then
    error "Не удалось скачать список."
    return 1
  fi
  _clean_downloaded_list "$tmp"
}

_ipset_apply() {
  local ver="$1" src="$2" dest bak=""
  dest="$(nfqws_lists_dir "$ver")/ipset.list"
  mkdir -p "${dest%/*}" && replace_file "$src" "$dest" || return 1
  bak="${LAST_BACKUP:-}"
  info "Записано: $dest ($_LIST_CLEAN_COUNT строк)"
  if ! service_restart "$(nfqws_init_path "$ver")"; then
    error "Не удалось перезапустить NFQWS v$ver"
    if [ -n "$bak" ] && [ -f "$bak" ]; then
      if cp -p "$bak" "${dest}.rb.$$" && mv -f "${dest}.rb.$$" "$dest"; then
        warn "Восстановлен предыдущий $dest из $bak"
        service_restart "$(nfqws_init_path "$ver")" || true
      else
        rm -f "${dest}.rb.$$"
      fi
    fi
    return 1
  fi
}

update_ipset_list() {
  need_nfqws_installed || return

  local choice tmp
  tmp="/tmp/nfqws-ipset-$$.txt"

  echo
  printf '%s\n' "${RED}${BOLD}${LBL_IPSET_WARN1}${NC}"
  printf '%s\n' "${RED}${LBL_IPSET_WARN2}${NC}"
  printf '%s\n' "${RED}${LBL_IPSET_WARN3}${NC}"
  printf '%s\n' "${RED}${LBL_IPSET_WARN4}${NC}"
  echo
  echo "  1) ${LBL_IPSET_OPT1}"
  echo "  2) ${LBL_IPSET_OPT2}"
  echo "  0) ${LBL_BACK_ITEM}"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu choice || return 0
  case "$choice" in
    1) ;;
    2) ;;
    0|"") return 0 ;;
    *) warn "${LBL_INVALID}"; return 1 ;;
  esac

  pick_nfqws_ver 1 || return 0

  local versions="$NFQWS_VER" ver url rc=0
  [ "$versions" != both ] || versions="1 2"
  if [ "$choice" = 1 ]; then
    _ipset_fetch_clean "$IPSET_FLOWSEAL_URL" "$tmp" || { rm -f "$tmp"; return 1; }
  fi
  for ver in $versions; do
    if [ "$choice" = 2 ]; then
      case "$ver" in
        1) url="$IPSET_NFQWS1_URL" ;;
        2) url="$IPSET_NFQWS2_URL" ;;
      esac
      if ! _ipset_fetch_clean "$url" "$tmp"; then
        rc=1
        continue
      fi
    fi
    _ipset_apply "$ver" "$tmp" || rc=1
  done
  rm -f "$tmp"
  return "$rc"
}

# ---------------------------------------------------------------------------
# 5. rkn.list (zapret4rocket) → lists + MODE_LIST (nfqws v1 / nfqws2)
# ---------------------------------------------------------------------------
RKN_LIST_URL="https://raw.githubusercontent.com/IndeecFOX/zapret4rocket/master/extra_strats/TCP/RKN/List.txt"
# Зеркало (как в zapret4rocket/z4r) — если GitHub raw режется DPI
RKN_LIST_MIRROR_URL="http://mizulina.shit.vc:666/IndeecFOX/zapret4rocket/master/extra_strats/TCP/RKN/List.txt"

# Применить rkn.list к выбранной версии: $1=ver $2=src_tmp $3=count $4=skip_download
_rkn_apply_for_ver() {
  local ver="$1" src_tmp="$2" cnt="$3" skip_dl="$4"
  local dest init_script conf conf_bak="" need_restart=0

  dest=$(rkn_list_path "$ver") || return 1
  init_script=$(nfqws_init_path "$ver")
  conf=$(nfqws_conf_path "$ver")

  if [ "$skip_dl" -eq 0 ]; then
    mkdir -p "${dest%/*}" && replace_file "$src_tmp" "$dest" || return 1
    info "Записано: $dest ($cnt строк)"
    need_restart=1
  fi

  _RKN_CONF_CHANGED=0
  [ -s "$dest" ] || { error "Нет непустого $dest"; return 1; }
  [ -f "$conf" ] && { backup_file "$conf" || return 1; conf_bak="${LAST_BACKUP:-}"; }
  inject_rkn_into_mode_list "$ver" "$conf" 1 || return 1
  [ "${_RKN_CONF_CHANGED:-0}" -eq 1 ] && need_restart=1

  if [ "$need_restart" -eq 1 ]; then
    if service_restart "$init_script"; then
      info "Сервис перезапущен ($init_script)."
    else
      error "Не удалось перезапустить $init_script"
      if [ "${_RKN_CONF_CHANGED:-0}" -eq 1 ] && [ -n "$conf_bak" ] && [ -f "$conf_bak" ]; then
        if cp -p "$conf_bak" "${conf}.rb.$$" && mv -f "${conf}.rb.$$" "$conf"; then
          warn "Восстановлен предыдущий $conf из $conf_bak"
          service_restart "$init_script" || true
        else
          rm -f "${conf}.rb.$$"
        fi
      fi
      return 1
    fi
  else
    info "Изменений нет — перезапуск сервиса не требуется (v$ver)."
  fi
}

update_rkn_list() {
  need_nfqws_installed || return
  pick_nfqws_ver 1 || return 0

  local tmp="/tmp/nfqws-rkn-$$.txt"
  local versions="$NFQWS_VER" ver check_dest skip_download=1 keep="" rc=0
  [ "$versions" != both ] || versions="1 2"
  _LIST_CLEAN_COUNT=0
  for ver in $versions; do
    check_dest=$(rkn_list_path "$ver") || return 1
    if [ -s "$check_dest" ] && ! confirm_no "Обновить $check_dest?"; then
      keep="$keep $ver"
    else
      skip_download=0
    fi
  done

  if [ "$skip_download" -eq 0 ]; then
    info "Скачивание rkn.list (zapret4rocket, ~2 МБ) ..."
    # Сначала GitHub raw; зеркала — если raw недоступен (DPI)
    local _old_max="$CURL_MAX_TIME" _old_wget="$WGET_TIMEOUT" _ok=0 _u
    CURL_MAX_TIME="${CURL_MAX_TIME_LARGE:-180}"
    WGET_TIMEOUT="$CURL_MAX_TIME"
    for _u in \
      "$RKN_LIST_URL" \
      "https://cdn.jsdelivr.net/gh/IndeecFOX/zapret4rocket@master/extra_strats/TCP/RKN/List.txt" \
      "https://fastly.jsdelivr.net/gh/IndeecFOX/zapret4rocket@master/extra_strats/TCP/RKN/List.txt" \
      "https://ghproxy.net/https://raw.githubusercontent.com/IndeecFOX/zapret4rocket/master/extra_strats/TCP/RKN/List.txt" \
      "$RKN_LIST_MIRROR_URL"
    do
      [ -n "$_u" ] || continue
      info "URL: $_u"
      if download_file_progress "$_u" "$tmp"; then
        # sanity: rkn.list должен быть заметного размера (>100 КБ)
        local _sz
        _sz=$(wc -c < "$tmp" 2>/dev/null | tr -d ' ')
        if [ -n "$_sz" ] && [ "$_sz" -gt 100000 ] 2>/dev/null; then
          info "Получено: $((_sz / 1024)) КБ"
          _ok=1
          break
        fi
        warn "Скачано слишком мало байт ($_sz) — пробуем следующий источник..."
        rm -f "$tmp"
      else
        warn "Не удалось с этого URL — следующий источник..."
      fi
    done
    CURL_MAX_TIME="$_old_max"
    WGET_TIMEOUT="$_old_wget"
    if [ "$_ok" -ne 1 ]; then
      error "Не удалось скачать rkn.list (все источники недоступны или таймаут)."
      rm -f "$tmp"
      return 1
    fi

    _clean_downloaded_list "$tmp" || return 1
  fi

  for ver in $versions; do
    case " $keep " in
      *" $ver "*) skip_download=1 ;;
      *) skip_download=0 ;;
    esac
    _rkn_apply_for_ver "$ver" "$tmp" "$_LIST_CLEAN_COUNT" "$skip_download" || rc=1
  done
  rm -f "$tmp"
  return "$rc"
}
