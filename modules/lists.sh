#!/bin/sh
# modules/lists.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: install strategy
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/lists.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# Санитизация hostlist/ipset: без #/; пустых, хвостовых пробелов и \r (CRLF).
# $1=src $2=dest. 0=ok, 1=пусто/ошибка. Число записей — в глобальной
# _LIST_CLEAN_COUNT: явный контракт вместо скрытого динамического скоупа $count.
_list_file_clean() {
  local src="$1" dest="$2"
  awk '!/^[[:space:]]*([#;]|$)/ {
    gsub(/[ \t\r]+$/, "")
    if ($0 != "") print
  }' "$src" > "$dest" 2>/dev/null || true
  _LIST_CLEAN_COUNT=$(wc -l < "$dest" 2>/dev/null | tr -d ' ')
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
  dir=$(dirname "$dest")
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
  read -r choice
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
  local dest init_script conf need_restart=0 had_rkn=0 sum_before sum_after

  dest=$(rkn_list_path "$ver") || return 1
  init_script=$(nfqws_init_path "$ver")
  conf=$(nfqws_conf_path "$ver")

  if [ "$skip_dl" -eq 0 ]; then
    mkdir -p "$(dirname "$dest")"
    cp "$src_tmp" "$dest"
    info "Записано: $dest ($cnt строк)"
    need_restart=1
  fi

  # Была ли привязка до inject (чтобы не перезапускать зря)
  conf_has_rkn_hostlist "$conf" "$ver" && had_rkn=1
  sum_before=$(file_sha256 "$conf" 2>/dev/null || cksum "$conf" 2>/dev/null || true)

  inject_rkn_into_mode_list "$ver" "$conf" || true

  sum_after=$(file_sha256 "$conf" 2>/dev/null || cksum "$conf" 2>/dev/null || true)
  if [ "$need_restart" -eq 1 ] || [ "$sum_before" != "$sum_after" ]; then
    need_restart=1
  elif [ "$had_rkn" -eq 0 ] && conf_has_rkn_hostlist "$conf" "$ver"; then
    need_restart=1
  fi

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

# ---------------------------------------------------------------------------
# 6. DoT/DoH bypass strategy в NFQWS_ARGS_CUSTOM
# Стратегии: strategies/dns_filter_nfqws1 | strategies/dns_filter_nfqws2
# ---------------------------------------------------------------------------

# Fallback, если скачивание с GitHub недоступно (формат nfqws2 / lua)
DOT_DOH_STRATEGY_NFQWS2='#DNS
--filter-tcp=443,853
--filter-l7=http,tls
--hostlist-domains=dns.iij.jp,dot.sb,dns.sb,doh.sb,dns.google,dot.pub,doh.pub,controld.com,opendns.com,anycast.censurfridns.dk,dns.alidns.com,libredns.gr,cloudflare-dns.com,one.one.one.one,opennameserver.org,cleanbrowsing.org,dns.adguard-dns.com,dns.comss.one,xbox-dns.ru,dns.malw.link,geohide.ru,dns.nextdns.io,dns10.quad9.net,dns.astracat.network,dns.bezmezhau.com,dns.dns-ai.ru,dns.mafioznik.xyz,free.shecan.ir
--out-range=-d10
--payload=tls_client_hello,http_req
--lua-desync=multisplit:pos=1,host+2,midsld+2,endsld-2:seqovl=4:tcp_ts_up
--lua-desync=fake:blob=tls_clienthello:tcp_md5:tcp_seq=10000:tls_mod=rnd,dupsid,sni=ozon.ru:repeats=3
--new
--filter-tcp=443,853
--filter-l7=http,tls
--ipset-ip=104.16.248.249,104.16.249.249,91.239.100.100,89.233.43.71,8.8.8.8,8.8.4.4,1.12.12.12,120.53.53.53,208.67.222.222,208.67.220.220,223.5.5.5,223.6.6.6,116.202.176.26,1.1.1.1,1.0.0.1,1.1.1.2,1.0.0.2,1.1.1.3,1.0.0.3,217.160.70.42,213.202.211.221,81.169.136.222,185.181.61.24,185.228.168.9,185.228.169.9,94.140.14.14,94.140.15.15,94.140.14.140,94.140.14.141,94.140.14.15,94.140.15.16,45.90.28.94,45.90.30.94,76.76.2.11,76.76.10.11,9.9.9.9,9.9.9.10,149.112.112.112,185.222.222.222,45.11.45.11,172.104.93.80
--out-range=-d10
--payload=tls_client_hello,http_req
--lua-desync=multisplit:pos=1,27:seqovl=4:tcp_ts_up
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
  local conf_file="$1" var="$2" port="$3" line raw val comment="" q="" new_val out_line tmp
  line=$(grep -E "^${var}=" "$conf_file" 2>/dev/null | head -1)
  if [ -z "$line" ]; then
    printf '%s=%s\n' "$var" "$port" >> "$conf_file"
    info "${var}: создано со значением $port"
    return 0
  fi
  raw=${line#${var}=}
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
  if echo ",$val," | grep -qE ",${port},"; then
    info "${var}: порт $port уже есть ($val)"
    return 0
  fi
  if [ -z "$val" ]; then new_val="$port"; else new_val="${val},${port}"; fi
  out_line="${var}=${q}${new_val}${q}${comment}"
  tmp="${conf_file}.port.$$"
  awk -v var="$var" -v rep="$out_line" '
    !done && $0 ~ "^" var "=" { print rep; done=1; next }
    { print }
  ' "$conf_file" > "$tmp" && [ -s "$tmp" ] && mv -f "$tmp" "$conf_file"
  rm -f "$tmp"
  info "${var}: добавлен порт $port → ${new_val}"
}

# Загрузить стратегию dns_filter для ver=1|2 в strat_tmp; return 0 при успехе
load_dot_doh_strategy() {
  local ver="$1" dest="$2"
  local url="${RAW_BASE}/strategies/dns_filter_nfqws${ver}"
  local tmp="/tmp/dns_filter_nfqws${ver}-$$.txt"

  rm -f "$tmp"
  if download_file "$url" "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    # убрать CRLF и пустые ведущие строки
    tr -d '\r' < "$tmp" | sed '/^[[:space:]]*$/d' > "$dest"
    rm -f "$tmp"
    strategy_retarget_paths "$dest"
    # маркер #DNS в начало, если его нет
    if ! grep -qE '^[[:space:]]*#DNS' "$dest" 2>/dev/null; then
      { printf '%s\n' '#DNS'; cat "$dest"; } > "${dest}.n" && mv "${dest}.n" "$dest"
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

# Проверить, является ли строка закрытием блока NFQWS_ARGS_CUSTOM с кавычкой q
_ics_is_closing_line() {
  local ln="$1" qc="$2" stripped qcnt
  stripped=$(printf '%s' "$ln" | sed 's/[[:space:]]*$//')
  case "$stripped" in
    *"$qc") ;;
    *) return 1 ;;
  esac
  qcnt=$(printf '%s' "$stripped" | tr -cd "$qc" | wc -c)
  [ $((qcnt % 2)) -eq 1 ]
}

# Вставить содержимое strat_tmp в NFQWS_ARGS_CUSTOM конфига conf
inject_custom_strategy() {
  local conf="$1" strat_tmp="$2"
  local tmp="/tmp/nfqws-conf-dot-$$.tmp"
  local found=0 in_block=0 has_content=0 qchar='"' line tline body trimmed

  : > "$tmp"
  while IFS= read -r line || [ -n "$line" ]; do
    tline=$(printf '%s' "$line" | tr -d '\r' | sed 's/[[:space:]]*$//')
    if [ "$in_block" -eq 0 ]; then
      case "$tline" in
        NFQWS_ARGS_CUSTOM=\"\"|NFQWS_ARGS_CUSTOM=\'\')
          found=1
          qchar=${tline#NFQWS_ARGS_CUSTOM=}
          qchar=${qchar%?}
          printf 'NFQWS_ARGS_CUSTOM=%s\n' "$qchar" >> "$tmp"
          cat "$strat_tmp" >> "$tmp"
          printf '%s\n' "$qchar" >> "$tmp"
          ;;
        NFQWS_ARGS_CUSTOM=\"|NFQWS_ARGS_CUSTOM=\')
          found=1; in_block=1
          qchar=${tline#NFQWS_ARGS_CUSTOM=}
          printf '%s\n' "$tline" >> "$tmp"
          ;;
        NFQWS_ARGS_CUSTOM=\"*\"|NFQWS_ARGS_CUSTOM=\'*\')
          found=1
          qchar=${tline#NFQWS_ARGS_CUSTOM=}
          qchar=$(printf '%s' "$qchar" | cut -c1)
          body=${tline#NFQWS_ARGS_CUSTOM=${qchar}}
          body=${body%${qchar}}
          printf 'NFQWS_ARGS_CUSTOM=%s\n' "$qchar" >> "$tmp"
          if [ -n "$(echo "$body" | tr -d '[:space:]')" ]; then
            printf '%s\n' "$body" >> "$tmp"
            printf -- '--new\n' >> "$tmp"
          fi
          cat "$strat_tmp" >> "$tmp"
          printf '%s\n' "$qchar" >> "$tmp"
          ;;
        NFQWS_ARGS_CUSTOM=\"*|NFQWS_ARGS_CUSTOM=\'*)
          found=1; in_block=1; has_content=1
          qchar=${tline#NFQWS_ARGS_CUSTOM=}
          qchar=$(printf '%s' "$qchar" | cut -c1)
          printf '%s\n' "$tline" >> "$tmp"
          ;;
        *)
          printf '%s\n' "$line" >> "$tmp"
          ;;
      esac
    else
      if _ics_is_closing_line "$tline" "$qchar"; then
        trimmed=$tline
        body=${trimmed%${qchar}}
        if [ -n "$(echo "$body" | tr -d '[:space:]\\')" ]; then
          printf '%s\n' "$body" >> "$tmp"
          has_content=1
        fi
        [ "$has_content" -eq 1 ] && printf -- '--new\n' >> "$tmp"
        cat "$strat_tmp" >> "$tmp"
        printf '%s\n' "$qchar" >> "$tmp"
        in_block=0
      else
        if [ -n "$(echo "$tline" | tr -d '[:space:]\\')" ]; then
          has_content=1
        fi
        printf '%s\n' "$tline" >> "$tmp"
      fi
    fi
  done < "$conf"

  if [ "$found" -eq 0 ]; then
    printf '\nNFQWS_ARGS_CUSTOM="\n' >> "$tmp"
    cat "$strat_tmp" >> "$tmp"
    printf '"\n' >> "$tmp"
  fi

  if [ "$in_block" -eq 1 ]; then
    error "Не найдена закрывающая кавычка NFQWS_ARGS_CUSTOM — конфиг не изменён."
    rm -f "$tmp"
    return 1
  fi

  mv "$tmp" "$conf"
  return 0
}

apply_dot_doh_for_ver() {
  local ver="$1"
  local conf init_script strat_tmp svc_name

  conf=$(nfqws_conf_path "$ver")
  init_script=$(nfqws_init_path "$ver")
  if [ "$ver" = "1" ]; then
    svc_name="nfqws"
  else
    svc_name="nfqws2"
  fi

  if [ ! -f "$conf" ]; then
    error "Конфиг $conf не найден."
    return 1
  fi

  if grep -qE '#DNS|dot\.pub,doh\.pub|dns\.iij\.jp|xbox-dns\.ru' "$conf" 2>/dev/null; then
    warn "Похоже, стратегия DoT/DoH уже присутствует в конфиге (nfqws${ver})."
    confirm_no "Добавить повторно?" || { info "Пропуск nfqws${ver}."; return 0; }
  fi

  backup_file "$conf"

  strat_tmp="/tmp/nfqws${ver}-dot-$$.txt"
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
    fi
  fi

  echo
  info "=== Проверка blobs [nfqws${ver}] ==="
  check_blobs "$ver" "$conf"

  echo
  info "=== Проверка портов 853 (DoT) [nfqws${ver}] ==="
  ensure_port_in_var "$conf" "TCP_PORTS" "853"
  ensure_port_in_var "$conf" "UDP_PORTS" "853"
  if service_restart "$init_script"; then
    info "Сервис $svc_name перезапущен."
  else
    warn "Не удалось перезапустить сервис $svc_name."
  fi
  return 0
}

menu_dot_doh() {
  refresh_opkg_cache
  need_nfqws_installed || return 0

  echo
  info "Стратегии: dns_filter_nfqws1 / dns_filter_nfqws2"
  info "  https://github.com/Dea1hwa1cher/nfqws-menu-openwrt/blob/main/strategies/dns_filter_nfqws1"
  info "  https://github.com/Dea1hwa1cher/nfqws-menu-openwrt/blob/main/strategies/dns_filter_nfqws2"
  echo

  pick_nfqws_ver 1 || { info "Отменено."; return 0; }

  case "$NFQWS_VER" in
    1)
      confirm_yes "Добавить стратегию обхода DoT/DoH в NFQWS_ARGS_CUSTOM (nfqws1)?" || { info "Отменено."; return 0; }
      apply_dot_doh_for_ver 1 || true
      ;;
    2)
      confirm_yes "Добавить стратегию обхода DoT/DoH в NFQWS_ARGS_CUSTOM (nfqws2)?" || { info "Отменено."; return 0; }
      apply_dot_doh_for_ver 2 || true
      ;;
    both)
      confirm_yes "Добавить стратегию обхода DoT/DoH в оба конфига?" || { info "Отменено."; return 0; }
      apply_dot_doh_for_ver 1 || true
      apply_dot_doh_for_ver 2 || true
      ;;
  esac
  return 0
}

# ---------------------------------------------------------------------------
# Данные DoH-серверов для OpenWrt
# ---------------------------------------------------------------------------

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






# ---------------------------------------------------------------------------
# Управление DoT/DoH — OpenWrt: https-dns-proxy (DoH) + dnsmasq per-domain.
# Сервер = uci-секция https-dns-proxy (listen_port задаём всегда явно),
# привязка домена = list dhcp.@dnsmasq[0].server «/domain/127.0.0.1#PORT».
# dnsmasq_config_update='' — не подменять все upstream'ы dnsmasq на прокси.
# DoT (ndmc dns-proxy) на OpenWrt не реализован — только DoH.
# ---------------------------------------------------------------------------
HDP_PORT_BASE=5053
