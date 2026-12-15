#!/bin/sh
# modules/lists.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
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
  mv -f "${tmp}.clean" "$tmp"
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

_ipset_write_file() {
  local src="$1" dest="$2" cnt="$3" dir
  dir="${dest%/*}"
  mkdir -p "$dir"
  backup_file "$dest"
  cp "$src" "$dest"
  info "Записано: $dest ($cnt строк)"
}

_ipset_apply_and_restart() {
  local src="$1" cnt="$2"
  case "$NFQWS_VER" in
    1)
      _ipset_write_file "$src" "$(nfqws_lists_dir 1)/ipset.list" "$cnt"
      if service_restart "$(nfqws_init_path 1)"; then
        info "Сервис nfqws перезапущен."
      else
        warn "Не удалось перезапустить сервис nfqws."
      fi
      ;;
    2)
      _ipset_write_file "$src" "$(nfqws_lists_dir 2)/ipset.list" "$cnt"
      if service_restart "$(nfqws_init_path 2)"; then
        info "Сервис nfqws2 перезапущен."
      else
        warn "Не удалось перезапустить сервис nfqws2."
      fi
      ;;
    both)
      _ipset_write_file "$src" "$(nfqws_lists_dir 1)/ipset.list" "$cnt"
      _ipset_write_file "$src" "$(nfqws_lists_dir 2)/ipset.list" "$cnt"
      if service_restart "$(nfqws_init_path 1)" && service_restart "$(nfqws_init_path 2)"; then
        info "Сервисы перезапущены."
      else
        warn "Не все сервисы удалось перезапустить."
      fi
      ;;
  esac
}

# Скачать (с очисткой) и применить ipset к текущей NFQWS_VER. 0=ok.
_ipset_fetch_apply() {
  local url="$1" tmp="$2"
  _ipset_fetch_clean "$url" "$tmp" || return 1
  _ipset_apply_and_restart "$tmp" "$_LIST_CLEAN_COUNT"
  return 0
}

update_ipset_list() {
  need_nfqws_installed || return

  local choice tmp src_label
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

  pick_nfqws_ver 1 || return

  if [ "$choice" = "1" ]; then
    src_label="Flowseal/zapret-discord-youtube"
    info "Скачивание IPSet с $src_label ..."
    _ipset_fetch_apply "$IPSET_FLOWSEAL_URL" "$tmp" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    return 0
  fi

  # choice=2 — стандартный ipset из поставки пакета (URL зависит от версии)
  src_label="nfqws (поставка пакета)"
  info "Скачивание стандартного IPSet ($src_label) ..."

  case "$NFQWS_VER" in
    1)
      _ipset_fetch_apply "$IPSET_NFQWS1_URL" "$tmp" || { rm -f "$tmp"; return 1; }
      ;;
    2)
      _ipset_fetch_apply "$IPSET_NFQWS2_URL" "$tmp" || { rm -f "$tmp"; return 1; }
      ;;
    both)
      # одна из версий может не скачаться — ставим то, что скачалось
      _ipset_fetch_apply "$IPSET_NFQWS1_URL" "$tmp" || warn "nfqws1: ipset.list не обновлён."
      _ipset_fetch_apply "$IPSET_NFQWS2_URL" "$tmp" || warn "nfqws2: ipset.list не обновлён."
      ;;
  esac
  rm -f "$tmp"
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
  local dest init_script conf need_restart=0

  dest=$(rkn_list_path "$ver") || return 1
  init_script=$(nfqws_init_path "$ver")
  conf=$(nfqws_conf_path "$ver")

  if [ "$skip_dl" -eq 0 ]; then
    mkdir -p "${dest%/*}"
    cp "$src_tmp" "$dest"
    info "Записано: $dest ($cnt строк)"
    need_restart=1
  fi

  _RKN_CONF_CHANGED=0
  inject_rkn_into_mode_list "$ver" "$conf" || true
  [ "${_RKN_CONF_CHANGED:-0}" -eq 1 ] && need_restart=1

  if [ "$need_restart" -eq 1 ]; then
    if service_restart "$init_script"; then
      info "Сервис перезапущен ($init_script)."
    else
      warn "Не удалось перезапустить сервис ($init_script)."
    fi
  else
    info "Изменений нет — перезапуск сервиса не требуется (v$ver)."
  fi
}

update_rkn_list() {
  need_nfqws_installed || return
  pick_nfqws_ver 1 || return

  local tmp="/tmp/nfqws-rkn-$$.txt"
  local skip_download=0
  _LIST_CLEAN_COUNT=0

  # Проверяем существующие файлы (любая из выбранных версий)
  local check_dest=""
  case "$NFQWS_VER" in
    1)   check_dest=$(rkn_list_path 1) ;;
    2)   check_dest=$(rkn_list_path 2) ;;
    both) check_dest=$(rkn_list_path 2)
          [ -f "$(rkn_list_path 1)" ] && check_dest=$(rkn_list_path 1)
          ;;
  esac

  if [ -n "$check_dest" ] && [ -f "$check_dest" ]; then
    # Не считаем 125k строк через grep — на роутере это долго.
    # Размер в КБ (мгновенно); точный count — только после скачивания.
    local existing_kb
    existing_kb=$(wc -c < "$check_dest" 2>/dev/null | tr -d ' ')
    if [ -n "$existing_kb" ] && [ "$existing_kb" -gt 0 ] 2>/dev/null; then
      existing_kb=$((existing_kb / 1024))
    else
      existing_kb="?"
    fi
    info "Файл уже существует: $check_dest (${existing_kb} КБ)"
    if ! confirm_no "Обновить rkn.list?"; then
      info "Обновление списка пропущено."
      skip_download=1
    fi
  fi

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

  case "$NFQWS_VER" in
    1)   _rkn_apply_for_ver 1 "$tmp" "$_LIST_CLEAN_COUNT" "$skip_download" ;;
    2)   _rkn_apply_for_ver 2 "$tmp" "$_LIST_CLEAN_COUNT" "$skip_download" ;;
    both)
      _rkn_apply_for_ver 1 "$tmp" "$_LIST_CLEAN_COUNT" "$skip_download"
      _rkn_apply_for_ver 2 "$tmp" "$_LIST_CLEAN_COUNT" "$skip_download"
      ;;
  esac

  rm -f "$tmp"
}
