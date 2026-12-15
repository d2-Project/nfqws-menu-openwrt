#!/bin/sh
# modules/strategy.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/strategy.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# Стратегии: подменяем возможные оставшиеся /opt пути под OpenWrt
strategy_retarget_paths() {
  local f="$1"
  [ -f "$f" ] || return 0
  _sed_inplace_atomic "s|/opt/etc/nfqws2/|${CONF_BASE_DIR}/nfqws2/|g; s|/opt/etc/nfqws/|${CONF_BASE_DIR}/nfqws/|g; s|/opt/var/log/|/var/log/|g" "$f" || true
}

# 1 проход awk по конфигу вместо цепочки grep|tr|tr|sed|sort
_extract_conf_paths() {
  local conf="$1" kind="$2"
  [ -r "$conf" ] || return 0
  awk -v kind="$kind" '
    BEGIN { sq = sprintf("%c", 39) }
    /^[[:space:]]*#/ { next }
    {
      gsub(/\r$/, "")
      n = split($0, tok, /[ \t]+/)
      for (i = 1; i <= n; i++) {
        t = tok[i]
        gsub("\"", "", t)
        gsub(sq, "", t)
        if (t == "") continue
        if (kind == "blob") {
          if (match(t, /[@=:]\/[^ \t]*\.bin/)) {
            print substr(t, RSTART + 1, RLENGTH - 1)
          }
        } else if (kind == "list") {
          if (match(t, /[=:]\/[^ \t]*\.list/)) {
            print substr(t, RSTART + 1, RLENGTH - 1)
          } else if (t ~ /^\/[^ \t]*\.list$/) {
            print t
          }
        } else if (kind == "lua") {
          if (match(t, /[@=]\/[^ \t]*\.lua(\.gz)?/)) {
            print substr(t, RSTART + 1, RLENGTH - 1)
          }
        }
      }
    }
  ' "$conf" 2>/dev/null | sort -u
}

extract_blob_paths() { _extract_conf_paths "$1" "blob"; }
extract_list_paths() { _extract_conf_paths "$1" "list"; }
# Пути --lua-init=@/etc/nfqws2/lua/....lua из конфига
extract_lua_paths()  { _extract_conf_paths "$1" "lua"; }

# lua считается на месте, если есть .lua или .lua.gz (nfqws2 принимает оба)
lua_file_present() {
  local p="$1"
  [ -f "$p" ] && return 0
  case "$p" in
    *.lua.gz)
      [ -f "${p%.gz}" ] && return 0
      ;;
    *.lua)
      [ -f "${p}.gz" ] && return 0
      ;;
  esac
  return 1
}

# Проверка lua из --lua-init; отсутствующие качаем из strategies/lua/
# $1=ver (совместимость) $2=conf  $3=auto (1 — без confirm)
check_lua() {
  local conf="$2" auto="${3:-0}"
  local paths path name missing=0 missing_list="" dest

  if [ ! -f "$conf" ]; then
    warn "Конфиг $conf не найден — проверка lua пропущена."
    return 1
  fi

  paths=$(extract_lua_paths "$conf")
  if [ -z "$paths" ]; then
    info "В конфиге нет --lua-init — проверка lua не требуется."
    return 0
  fi

  info "lua, указанные в конфиге (.lua или .lua.gz):"
  for path in $paths; do
    if lua_file_present "$path"; then
      if [ -f "$path" ]; then
        info "  OK  $path"
      elif [ -f "${path}.gz" ]; then
        info "  OK  ${path}.gz"
      else
        info "  OK  ${path%.gz}"
      fi
    else
      warn "  нет $path / ${path}.gz"
      missing=1
      missing_list="$missing_list $path"
    fi
  done

  [ "$missing" -eq 0 ] && { info "Все используемые lua на месте."; return 0; }

  warn "Часть lua отсутствует."
  if [ "$auto" != "1" ]; then
    confirm_yes "Скачать отсутствующие lua из strategies/lua/?" || return 0
  else
    info "Скачивание отсутствующих lua..."
  fi

  for path in $missing_list; do
    name="${path##*/}"
    # качаем без .gz — в репозитории strategies/lua/*.lua
    case "$name" in
      *.lua.gz) name="${name%.gz}" ;;
    esac
    dest="${path%/*}/${name}"
    mkdir -p "${dest%/*}"
    info "Скачивание $name → $dest"
    if download_file "${RAW_BASE}/strategies/lua/${name}" "$dest"; then
      info "  готово"
    else
      rm -f "$dest"
      warn "  нет в репозитории / ошибка загрузки — $name"
    fi
  done
}

# Универсальная проверка отсутствующих файлов из конфига
# Парное имя списка для совместимости user-extra.list <-> user_extra.list
_list_alt_name() {
  case "$1" in
    user-extra.list) printf '%s\n' "user_extra.list" ;;
    user_extra.list) printf '%s\n' "user-extra.list" ;;
  esac
}

# Проверка парного имени user-extra.list <-> user_extra.list и создание ссылки/копии
_ensure_alt_list_link() {
  local path="$1" dir_p base_p alt_name alt_p
  dir_p="${path%/*}"
  base_p="${path##*/}"
  alt_name=$(_list_alt_name "$base_p")
  [ -n "$alt_name" ] || return 1
  alt_p="${dir_p}/${alt_name}"
  if [ -f "$alt_p" ]; then
    ln -sf "$alt_p" "$path" 2>/dev/null || cp -f "$alt_p" "$path" 2>/dev/null || true
    [ -f "$path" ] && return 0
  fi
  return 1
}

# $1=label $2=conf $3=extractor_func $4=repo_subdir $5=ask_msg
check_conf_files() {
  local label="$1" conf="$2" extractor="$3" repo_sub="$4" ask_msg="$5"
  local paths path name missing=0 missing_list=""

  if [ ! -f "$conf" ]; then
    warn "Конфиг $conf не найден — проверка $label пропущена."
    return 1
  fi

  paths=$($extractor "$conf")
  if [ -z "$paths" ]; then
    info "В конфиге нет ссылок на $label — проверка не требуется."
    return 0
  fi

  info "$label, указанные в конфиге:"
  for path in $paths; do
    if [ -f "$path" ]; then
      info "  OK  $path"
    elif _ensure_alt_list_link "$path"; then
      info "  OK  $path (связан с парным списком)"
    else
      warn "  нет $path"
      missing=1
      missing_list="$missing_list $path"
    fi
  done

  [ "$missing" -eq 0 ] && { info "Все используемые $label на месте."; return 0; }

  warn "Часть $label отсутствует."
  confirm_yes "$ask_msg" || return 0

  for path in $missing_list; do
    name="${path##*/}"
    mkdir -p "${path%/*}"
    # auto.list заполняется демоном — пустой допустим только для него
    if [ "$repo_sub" = "lists" ] && [ "$name" = "auto.list" ]; then
      touch "$path"
      info "  создан пустой $path (заполняется демоном)"
      continue
    fi
    info "Скачивание $name → $path"
    if download_file "${RAW_BASE}/strategies/${repo_sub}/${name}" "$path"; then
      info "  готово"
    else
      alt_name=$(_list_alt_name "$name")
      if [ -n "$alt_name" ] && download_file "${RAW_BASE}/strategies/${repo_sub}/${alt_name}" "$path"; then
        info "  готово (fallback $alt_name)"
      else
        rm -f "$path"
        warn "  нет в репозитории / ошибка загрузки — файл не создан ($name)"
      fi
    fi
  done
}

# Пост/пре-проверка SHA256 одного blob: 0 = OK (или эталон недоступен), 1 = несовпадение.
_blob_verify_sha256() {
  local sums_ok="$1" name="$2" path="$3" mode="$4" expected local_sha
  if [ "$sums_ok" -eq 1 ] && have_sha256; then
    expected=$(blob_expected_sha256 "$name")
    if [ -n "$expected" ]; then
      local_sha=$(file_sha256 "$path" || true)
      if [ -n "$local_sha" ] && [ "$local_sha" = "$expected" ]; then
        if [ "$mode" = "check" ]; then
          info "  OK  $path  (sha256)"
        else
          info "  готово (sha256 OK)"
        fi
        return 0
      fi
      if [ "$mode" = "check" ]; then
        warn "  устарел/повреждён $path"
      else
        warn "  скачан, но sha256 не совпал — удаляю $path"
      fi
      [ -n "$local_sha" ] && info "    local  $local_sha"
      info "    expect $expected"
      return 1
    fi
    if [ "$mode" = "check" ]; then
      info "  OK  $path  (нет в SHA256SUMS)"
    else
      info "  готово (нет эталона в SHA256SUMS)"
    fi
    return 0
  fi
  if [ "$mode" = "check" ]; then
    info "  OK  $path"
  else
    info "  готово"
  fi
  return 0
}

# Добавить --blob=NAME:@PATH в NFQWS_BASE_ARGS конфига, если ещё не объявлен.
# $4 — опциональный выходной файл (иначе меняет $1 in-place).
_conf_ensure_blob_arg() {
  local conf="$1" blob_name="$2" blob_path="$3" out="${4:-}" tmp
  tmp="${out:-${conf}.blob.$$}"
  awk -v blob="--blob=${blob_name}:@${blob_path}" '
    BEGIN { done = 0 }
    !done && /^NFQWS_BASE_ARGS="/ {
      line = $0
      sub(/[ \t\r]+$/, "", line)
      if (line ~ /"$/ && line != "NFQWS_BASE_ARGS=\"") {
        sub(/"$/, "", line)
        print line " " blob "\""
      } else {
        print line
        print "                 " blob
      }
      done = 1
      next
    }
    { print }
    END {
      if (!done) {
        print ""
        print "# added by nfqws-menu"
        print "NFQWS_BASE_ARGS=\"${NFQWS_BASE_ARGS} " blob "\""
      }
    }
  ' "$conf" > "$tmp" || { [ -z "$out" ] && rm -f "$tmp"; return 1; }
  [ -s "$tmp" ] || { [ -z "$out" ] && rm -f "$tmp"; return 1; }
  if [ -z "$out" ]; then
    mv -f "$tmp" "$conf" || { rm -f "$tmp"; return 1; }
  fi
  return 0
}

# Проверка blobs: пакетный sha256sum + SHA256SUMS (2 процесса вместо ~140 форков).
# $1=ver (не используется, совместимость) $2=conf
check_blobs() {
  local conf="$2"
  local paths path name missing=0 missing_list="" existing_list="" sums_ok=0
  local batch_out kind p got exp

  if [ ! -f "$conf" ]; then
    warn "Конфиг $conf не найден — проверка blobs пропущена."
    return 1
  fi

  paths=$(extract_blob_paths "$conf")
  if [ -z "$paths" ]; then
    info "В конфиге нет ссылок на blobs — проверка не требуется."
    return 0
  fi

  if ensure_blobs_sha256sums; then
    sums_ok=1
    info "Эталон SHA256SUMS загружен (кэш: $BLOBS_SHA256SUMS_CACHE)."
  else
    warn "SHA256SUMS недоступен — проверка только по наличию файлов."
  fi

  info "blobs, указанные в конфиге:"
  for path in $paths; do
    if [ ! -f "$path" ]; then
      warn "  нет $path"
      missing=1
      missing_list="$missing_list $path"
    elif [ "$sums_ok" -eq 0 ] || ! have_sha256; then
      info "  OK  $path"
    else
      existing_list="$existing_list $path"
    fi
  done

  if [ -n "$existing_list" ]; then
    if command -v sha256sum >/dev/null 2>&1 && [ -s "$BLOBS_SHA256SUMS_CACHE" ]; then
      # Один вызов sha256sum по всем файлам + один awk-проход по манифесту
      # shellcheck disable=SC2086
      batch_out=$(
        {
          sha256sum $existing_list 2>/dev/null
          printf '%s\n' '---SUMS---'
          cat "$BLOBS_SHA256SUMS_CACHE" 2>/dev/null
        } | awk '
          /^---SUMS---$/ { sums = 1; next }
          !sums {
            if (NF >= 2) {
              h = $1; gsub(/\\/, "", h)
              p = $0; sub(/^[^ \t]+[ \t]+\*?/, "", p); sub(/\r$/, "", p)
              got[p] = h; order[++cnt] = p
            }
            next
          }
          sums && NF >= 2 {
            bn = $2; sub(/.*\//, "", bn)
            if (!(bn in want)) want[bn] = $1
          }
          END {
            for (i = 1; i <= cnt; i++) {
              p = order[i]; bn = p; sub(/.*\//, "", bn)
              if (bn in want) {
                if (got[p] == want[bn]) print "OK_SHA|" p
                else print "BAD|" p "|" got[p] "|" want[bn]
              } else {
                print "OK_NOSUM|" p
              }
            }
          }
        '
      )
      while IFS='|' read -r kind p got exp; do
        case "$kind" in
          OK_SHA)   info "  OK  $p  (sha256)" ;;
          OK_NOSUM) info "  OK  $p  (нет в SHA256SUMS)" ;;
          BAD)
            warn "  устарел/повреждён $p"
            [ -n "$got" ] && info "    local  $got"
            info "    expect $exp"
            missing=1
            missing_list="$missing_list $p"
            ;;
        esac
      done <<EOF
$batch_out
EOF
    else
      for path in $existing_list; do
        name="${path##*/}"
        if ! _blob_verify_sha256 "$sums_ok" "$name" "$path" "check"; then
          missing=1
          missing_list="$missing_list $path"
        fi
      done
    fi
  fi

  [ "$missing" -eq 0 ] && { info "Все используемые blobs на месте и актуальны."; return 0; }

  warn "Часть blobs отсутствует или не совпадает с репозиторием."
  confirm_yes "Скачать отсутствующие/устаревшие blobs из strategies/blobs/?" || return 0

  for path in $missing_list; do
    name="${path##*/}"
    mkdir -p "${path%/*}"
    info "Скачивание $name → $path"
    if ! download_file "${RAW_BASE}/strategies/blobs/${name}" "$path"; then
      rm -f "$path"
      warn "  нет в репозитории / ошибка загрузки — файл не создан ($name)"
      continue
    fi
    _blob_verify_sha256 "$sums_ok" "$name" "$path" "post" || rm -f "$path"
  done
}

check_lists() { check_conf_files "lists" "$2" extract_list_paths "lists" "Скачать отсутствующие lists из strategies/lists/?"; }

# Создать отсутствующие list-файлы из conf (пустые), чтобы демон не падал на hostlist/ipset.
ensure_conf_list_files() {
  local conf="$1" paths path
  [ -n "$conf" ] && [ -f "$conf" ] || return 0
  paths=$(extract_list_paths "$conf")
  [ -n "$paths" ] || return 0
  for path in $paths; do
    [ -f "$path" ] && continue
    mkdir -p "${path%/*}"
    if ! _ensure_alt_list_link "$path" && [ ! -f "$path" ]; then
      touch "$path"
      warn "Создан пустой list (отсутствовал): $path"
    fi
  done
}

# Обновить .list, на которые ссылается конфиг (или базовый набор OpenWrt).
# auto.list (демон) и пользовательский rkn.list (п. 4) не перезаписываются.
update_lists() {
  local ver="$1" conf="${2:-}" dest_dir paths path name alt_name tmp_dl count=0
  [ -n "$conf" ] || conf=$(nfqws_conf_path "$ver")
  dest_dir=$(nfqws_lists_dir "$ver")
  paths=""
  [ -f "$conf" ] && paths=$(extract_list_paths "$conf" 2>/dev/null || true)
  if [ -z "$paths" ]; then
    for name in user.list exclude.list ipset.list ipset_exclude.list; do
      paths="${paths}${paths:+ }${dest_dir}/${name}"
    done
  fi
  for path in $paths; do
    name="${path##*/}"
    mkdir -p "${path%/*}"
    case "$name" in
      auto.list|exclude-extra.list|ipset_exclude-extra.list)
        if [ ! -f "$path" ]; then
          touch "$path"
          info "  создан пустой $path ($name)"
        else
          info "  $name уже есть (не перезаписываем)"
        fi
        continue
        ;;
      rkn.list)
        if [ -s "$path" ]; then
          info "  $name уже есть (обновляется через п. 4 меню)"
          continue
        fi
        ;;
    esac
    info "Обновление $name ..."
    tmp_dl="/tmp/nfqws-list-${name}.$$"
    if download_file "${RAW_BASE}/strategies/lists/${name}" "$tmp_dl"; then
      mv -f "$tmp_dl" "$path"
      info "  → $path"
      count=$((count + 1))
    else
      alt_name=$(_list_alt_name "$name")
      if [ -n "$alt_name" ] && download_file "${RAW_BASE}/strategies/lists/${alt_name}" "$tmp_dl"; then
        mv -f "$tmp_dl" "$path"
        info "  → $path (fallback $alt_name)"
        count=$((count + 1))
      else
        rm -f "$tmp_dl"
        warn "  не удалось скачать $name"
        if [ ! -f "$path" ]; then
          touch "$path"
          warn "  создан пустой $path (иначе демон не стартует)"
        fi
      fi
    fi
  done
  info "Списки обновлены ($count, auto.list не изменялся)."
}

# Список *.conf из strategies/<ver>/ по корневому SHA256SUMS
list_strategies_from_sums() {
  local ver="$1"
  [ -s "$REPO_SHA256SUMS_CACHE" ] || return 1
  awk -v pref="strategies/${ver}/" '
    NF >= 2 {
      p = $2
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

# Проверка глобального IPv6 на интерфейсе (любой scope global; 0 = да).
iface_has_global_ipv6() {
  local ifaces="$1" iface
  [ -z "$ifaces" ] && return 1
  for iface in $ifaces; do
    [ -z "$iface" ] && continue
    if command -v ip >/dev/null 2>&1; then
      if ip -6 addr show dev "$iface" scope global 2>/dev/null | grep -qE 'inet6[[:space:]]+[0-9a-fA-F]'; then
        return 0
      fi
    else
      if ifconfig "$iface" 2>/dev/null | grep -qiE 'inet6.*Scope:Global'; then
        return 0
      fi
    fi
  done
  return 1
}

# Записать ISP_INTERFACE="…" в conf через единый _conf_set_kv.
set_isp_interface_line() {
  local conf="$1" val="$2"
  [ -n "$val" ] || return 0
  _conf_set_kv "$conf" "ISP_INTERFACE" "$val" "prepend" '"'
}

# $1=conf  $2=опционально: ISP из конфига ДО смены стратегии
fix_isp_interface() {
  local conf="$1" preferred="${2:-}" detected current ipv6_val current_ipv6 chosen iface_for_v6 conf_isp ans
  detected=$(detect_isp_interface)
  if [ -z "$detected" ]; then
    warn "Не удалось определить интерфейс провайдера (route/ip route)."
    return 1
  fi

  if [ -n "$preferred" ]; then
    current=$(printf '%s' "$preferred" | tr -d '\r"' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  else
    current=$(_conf_get_kv "$conf" "ISP_INTERFACE")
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
    conf_isp=$(_conf_get_kv "$conf" "ISP_INTERFACE")
    if [ "$conf_isp" != "$chosen" ]; then
      set_isp_interface_line "$conf" "$chosen"
      info "ISP_INTERFACE=\"$chosen\" записан в $conf"
    fi
  fi

  iface_for_v6="$chosen"
  [ -z "$iface_for_v6" ] && iface_for_v6=$(_conf_get_kv "$conf" "ISP_INTERFACE")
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

  current_ipv6=$(_conf_get_kv "$conf" "IPV6_ENABLED")
  if [ "$current_ipv6" = "$ipv6_val" ]; then
    info "IPV6_ENABLED уже = $ipv6_val — без изменений."
  else
    _conf_set_kv "$conf" "IPV6_ENABLED" "$ipv6_val" "after:ISP_INTERFACE" ""
    info "IPV6_ENABLED=$ipv6_val записан в $conf"
  fi
}

apply_strategy() {
  local ver="$1" conf_name="$2" conf_path conf_dest tmp had_rkn=0 rkn_path
  local init_script stopped_svc=0 cache_file saved_isp=""

  conf_dest=$(nfqws_conf_path "$ver")

  if [ "$conf_name" = "default" ]; then
    if [ "$ver" = "1" ]; then
      conf_path="https://raw.githubusercontent.com/nfqws/nfqws-keenetic/master/etc/nfqws/nfqws.conf"
    else
      conf_path="https://raw.githubusercontent.com/nfqws/nfqws2-keenetic/master/etc/nfqws2/nfqws2.conf"
    fi
  else
    conf_path="${RAW_BASE}/strategies/nfqws${ver}/${conf_name}"
  fi

  if [ ! -f "$conf_dest" ]; then
    error "Конфиг $conf_dest не найден. Сначала установите соответствующий пакет."
    return 1
  fi

  # Запоминаем привязку rkn.list в MODE_LIST — стратегия перезапишет весь конфиг
  if conf_has_rkn_hostlist "$conf_dest" "$ver"; then
    had_rkn=1
    info "В текущем конфиге есть привязка rkn.list — будет восстановлена после смены стратегии."
  fi

  # ISP_INTERFACE из текущего конфига (до замены стратегией) — эталон для сравнения с route
  saved_isp=$(_conf_get_kv "$conf_dest" "ISP_INTERFACE")

  info "Скачивание стратегии: $conf_name"
  info "URL: $conf_path"
  tmp="/tmp/nfqws-strategy-$$.conf"
  init_script=$(nfqws_init_path "$ver")

  if ! download_file "$conf_path" "$tmp"; then
    # default: запасной branch main
    if [ "$conf_name" = "default" ]; then
      case "$conf_path" in
        */master/*)
          conf_path="${conf_path%%/master/*}/main/${conf_path#*/master/}"
          info "Пробуем branch main: $conf_path"
          download_file "$conf_path" "$tmp" || true
          ;;
      esac
    fi
  fi

  # Сеть/DPI мешают — остановить nfqws и повторить (сервис может ломать загрузку)
  if [ ! -s "$tmp" ] && [ -x "$init_script" ]; then
    warn "Скачивание не удалось — останавливаем ${init_script##*/} и пробуем снова..."
    "$init_script" stop 2>/dev/null || true
    stopped_svc=1
    sleep 1
    download_file "$conf_path" "$tmp" || true
  fi

  if [ ! -s "$tmp" ]; then
    # offline: локальный кэш
    cache_file=$(cache_strategy_path "$ver" "$conf_name")
    if [ -f "$cache_file" ] && [ -s "$cache_file" ]; then
      warn "Сеть недоступна — берём из кэша: $cache_file"
      cp "$cache_file" "$tmp"
    else
      error "Не удалось скачать $conf_path (и нет кэша offline)"
      if [ "$stopped_svc" -eq 1 ]; then
        service_restart "$init_script" || warn "Не удалось запустить $init_script."
      fi
      rm -f "$tmp"
      return 1
    fi
  else
    save_strategy_cache "$ver" "$conf_name" "$tmp" 2>/dev/null || true
  fi

  # CRLF → LF: иначе source конфига даёт «: not found» и ломает порты в iptables
  if tr -d '\r' < "$tmp" > "${tmp}.lf" 2>/dev/null; then
    mv "${tmp}.lf" "$tmp"
  else
    rm -f "${tmp}.lf"
  fi

  # Стратегии в репозитории написаны под Entware (/opt/etc/nfqws*) —
  # на OpenWrt пакет живёт в /etc/nfqws*, подменяем префикс путей.
  strategy_retarget_paths "$tmp"

  if grep -qE '^(ISP_INTERFACE|NFQWS_ARGS|NFQWS_BASE_ARGS)=' "$tmp" 2>/dev/null; then
    backup_file "$conf_dest"
    cp "$tmp" "$conf_dest"
    info "Конфиг полностью заменён стратегией $conf_name"
  else
    warn "Файл стратегии не выглядит как полный конфиг — попробуйте вручную."
    cat "$tmp"
    rm -f "$tmp"
    if [ "$stopped_svc" -eq 1 ]; then
      service_restart "$init_script" || warn "Не удалось запустить $init_script."
    fi
    return 1
  fi
  rm -f "$tmp"

  echo
  info "=== Проверка ISP_INTERFACE / IPV6_ENABLED ==="
  # $saved_isp — значение из конфига до смены стратегии
  fix_isp_interface "$conf_dest" "$saved_isp"

  echo
  info "=== Проверка blobs ==="
  check_blobs "$ver" "$conf_dest"

  echo
  info "=== Проверка lua ==="
  check_lua "$ver" "$conf_dest"

  echo
  info "=== Проверка lists ==="
  check_lists "$ver" "$conf_dest"

  echo
  if confirm_no "Принудительно обновить все lists (user/exclude/ipset) из репозитория?"; then
    update_lists "$ver" "$conf_dest"
  else
    info "Принудительное обновление lists пропущено."
  fi
  ensure_conf_list_files "$conf_dest"

  # Восстановить привязку rkn.list в MODE_LIST, если она была до смены стратегии
  if [ "$had_rkn" -eq 1 ]; then
    echo
    info "=== Восстановление rkn.list (MODE_LIST + CUSTOM exclude) ==="
    # skip_backup=1 — бэкап уже сделан перед заменой конфига стратегией
    if inject_rkn_into_mode_list "$ver" "$conf_dest" 1; then
      rkn_path=$(rkn_list_path "$ver" 2>/dev/null || true)
      if [ -n "$rkn_path" ] && [ ! -f "$rkn_path" ]; then
        warn "Файл $rkn_path отсутствует — скачайте через пункт меню «rkn.list»."
      fi
    fi
  fi

  # ts-фулинг: нужен TCP timestamp на Windows
  warn_ts_fooling "$conf_dest"

  echo
  if service_restart "$(nfqws_init_path "$ver")"; then
    info "Сервис перезапущен."
  else
    warn "Не удалось перезапустить сервис ($(nfqws_init_path "$ver"))."
  fi
}

# Предупреждение, если в конфиге --dpi-desync-fooling=ts или tcp_ts
warn_ts_fooling() {
  local conf="$1"
  [ -f "$conf" ] || return 0
  # ищем в не-комментариях
  if ! grep -vE '^[[:space:]]*#' "$conf" 2>/dev/null | grep -qE -- '--dpi-desync-fooling=ts|tcp_ts'; then
    return 0
  fi
  echo
  printf '%s\n' "${RED}${BOLD}⚠ ВАЖНО${NC}"
  printf '%s\n' "${RED}При использовании ts-фулинг в стратегиях нужно убедиться,${NC}"
  printf '%s\n' "${RED}что TCP timestamp включён и работает (только для WINDOWS ОС).${NC}"
  echo
  printf '%s\n' "${RED}Включить метки времени RFC 1323 (CMD от администратора):${NC}"
  echo
  printf '%s\n' "${RED}  netsh interface tcp set global timestamps=enabled${NC}"
  echo
}

# Метка стратегии из комментария: # general (SIMPLE FAKE ALT).bat -> nfqws2
# Возвращает текст в скобках как есть (для отображения).
detect_current_strategy() {
  local conf="$1" id line
  [ -f "$conf" ] || return 0
  # 1) классика: # general (ALT11).bat -> NFQWS2 / Flowseal ... (берём первые скобки!)
  id=$(grep -iE 'general[[:space:]]*\(' "$conf" 2>/dev/null | \
    sed -n 's/^[^(]*(\([^)]*\)).*/\1/p' | head -1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  if [ -n "$id" ]; then
    printf '%s\n' "$id"
    return 0
  fi
  # 2) Flowseal 2.x без general(): # Flowseal 2.0.0 / ALT11 [/ ...]
  line=$(grep -iE '^[[:space:]]*#[[:space:]]*Flowseal[[:space:]]+[0-9]' "$conf" 2>/dev/null | head -1)
  if [ -n "$line" ]; then
    id=$(printf '%s\n' "$line" | sed -n 's|^[[:space:]]*#[^/]*/[[:space:]]*\([^/]*\).*|\1|p' | sed 's/[[:space:]]*$//;s/^[[:space:]]*//')
    if [ -n "$id" ]; then
      printf '%s\n' "$id"
      return 0
    fi
  fi
  # 3) android-порты: # anti_throttle.conf -> nfqws2-android ...
  line=$(grep -iE '^[[:space:]]*#[[:space:]]*[a-z0-9_-]+\.conf[[:space:]]*->[[:space:]]*nfqws2' "$conf" 2>/dev/null | head -1)
  if [ -n "$line" ]; then
    id=$(printf '%s\n' "$line" | sed -n 's|^[[:space:]]*#[[:space:]]*\([a-zA-Z0-9_-]*\)\.conf.*|\1|p')
    [ -n "$id" ] && printf '%s\n' "$id"
  fi
}

# Нормализация для сравнения: "SIMPLE FAKE ALT" / simple_fake_alt → simplefakealt
strategy_id_norm() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]_-'
}

# Восстановление конфига из .bak.* (nfqws.conf.bak.YYYYMMDDHHMMSS / nfqws2.conf.bak.…)
restore_conf_from_backup() {
  local ver="$1"
  local conf_dest conf_dir conf_base bak_list i f num selected strat tag count=0

  conf_dest=$(nfqws_conf_path "$ver")
  conf_dir="${conf_dest%/*}"
  conf_base="${conf_dest##*/}"

  echo
  info "Резервные копии конфига ($conf_base) — NFQWS V${ver}:"
  # от свежего к старому (timestamp в имени: .bak.YYYYMMDDHHMMSS)
  bak_list=$(
    for f in "$conf_dir"/"$conf_base".bak.*; do
      [ -f "$f" ] || continue
      echo "$f"
    done | sort -r
  )
  for f in $bak_list; do
    count=$((count + 1))
    # стратегия из комментария вида: #  general (ALT11).bat  ->  nfqws2
    strat=$(grep -iE 'general[[:space:]]*\(' "$f" 2>/dev/null | \
      sed -n 's/^[^(]*(\([^)]*\)).*/\1/p' | head -1 | tr -d '[:space:]')
    if [ -n "$strat" ]; then
      tag=" ($strat)"
    else
      tag=""
    fi
    if [ "$count" -eq 1 ]; then
      printf "  %s%2d) %s%s%s\n" "$YELLOW$BOLD" "$count" "${f##*/}" "$tag" "$NC"
    else
      printf "  %2d) %s%s\n" "$count" "${f##*/}" "$tag"
    fi
  done

  if [ "$count" -eq 0 ]; then
    warn "Резервные копии не найдены в $conf_dir"
    return 0
  fi

  echo "   0) ${LBL_BACK_ITEM}"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu num || return 0
  [ -z "$num" ] || [ "$num" = "0" ] && return 0

  i=1
  selected=""
  for f in $bak_list; do
    if [ "$i" = "$num" ]; then
      selected="$f"
      break
    fi
    i=$((i + 1))
  done
  [ -z "$selected" ] && { warn "Неверный номер"; return 1; }

  echo
  info "Восстановление из: ${selected##*/}"
  info "В текущий конфиг:  $conf_dest"
  if ! confirm_yes "Восстановить этот бэкап?"; then
    info "Отменено."
    return 0
  fi

  if ! cp -a "$selected" "$conf_dest"; then
    error "Не удалось скопировать $selected → $conf_dest"
    return 1
  fi
  info "Конфиг восстановлен из ${selected##*/}"

  echo
  info "=== Проверка ISP_INTERFACE / IPV6_ENABLED ==="
  fix_isp_interface "$conf_dest"

  echo
  if service_restart "$(nfqws_init_path "$ver")"; then
    info "Сервис перезапущен."
  else
    warn "Не удалось перезапустить сервис ($(nfqws_init_path "$ver"))."
  fi
}

menu_strategy() {
  need_nfqws_installed || return
  pick_nfqws_ver 0 || return

  local conf_dest current_id cur_norm dir list norm_list i files f norm num idx selected
  local cache_file has_cache
  conf_dest=$(nfqws_conf_path "$NFQWS_VER")
  current_id=$(detect_current_strategy "$conf_dest")
  cur_norm=""
  [ -n "$current_id" ] && {
    info "Текущая стратегия в конфиге: $current_id"
    cur_norm=$(strategy_id_norm "$current_id")
  }

  dir="nfqws${NFQWS_VER}"
  echo
  info "Доступные стратегии ($dir):"
  list=$(list_strategies "$dir" || true)
  if [ -z "$list" ]; then
    warn "Не удалось получить список стратегий (сеть / GitHub)."
    warn "Пробуем зеркала CDN и offline-кэш; default — из nfqws или кэша."
  fi

  i=1
  files="default"
  cache_file=$(cache_strategy_path "$NFQWS_VER" "default")
  has_cache=0
  [ -f "$cache_file" ] && [ -s "$cache_file" ] && has_cache=1
  if [ -z "$current_id" ]; then
    printf "  %s%2d) default  (стандартная из репозитория nfqws)  <-- текущая?%s\n" "$GREEN$BOLD" "$i" "$NC"
  elif [ "$has_cache" -eq 1 ]; then
    printf "  %s%2d) default  (стандартная из репозитория nfqws)%s\n" "$CYAN" "$i" "$NC"
  else
    printf "  %2d) default  (стандартная из репозитория nfqws)\n" "$i"
  fi
  i=2

  if [ -n "$list" ]; then
    # Нормализуем все имена за 1 awk вместо ~426 форков sed/tr в цикле
    norm_list=$(printf '%s\n' "$list" | awk '
      NF > 0 {
        f = $1; n = f
        sub(/\.conf$/, "", n)
        n = tolower(n)
        gsub(/[ \t\r_-]+/, "", n)
        print n "|" f
      }
    ')
    while IFS='|' read -r norm f; do
      [ -n "$f" ] || continue
      cache_file="${CACHE_DIR}/strategies/${dir}/${f}"
      has_cache=0
      [ -f "$cache_file" ] && [ -s "$cache_file" ] && has_cache=1
      if [ -n "$cur_norm" ] && [ "$norm" = "$cur_norm" ]; then
        printf "  %s%2d) %s  <-- текущая%s\n" "$GREEN$BOLD" "$i" "$f" "$NC"
      elif [ "$has_cache" -eq 1 ]; then
        printf "  %s%2d) %s%s\n" "$CYAN" "$i" "$f" "$NC"
      else
        printf "  %2d) %s\n" "$i" "$f"
      fi
      files="$files $f"
      i=$((i + 1))
    done <<EOF
$norm_list
EOF
  fi
  printf '  %s99) Восстановление из backup%s\n' "${YELLOW}${BOLD}" "$NC"
  echo "   0) ${LBL_BACK_ITEM}"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu num || return
  [ -z "$num" ] || [ "$num" = "0" ] && return

  if [ "$num" = "99" ]; then
    restore_conf_from_backup "$NFQWS_VER"
    return
  fi

  idx=1
  selected=""
  for f in $files; do
    if [ "$idx" = "$num" ]; then
      selected="$f"
      break
    fi
    idx=$((idx + 1))
  done
  [ -z "$selected" ] && { warn "Неверный номер"; return; }

  apply_strategy "$NFQWS_VER" "$selected"
}

list_repo_blobs() {
  # 1) strategies/blobs/SHA256SUMS  2) GitHub API  3) встроенный fallback
  local cache="/tmp/nfqws-repo-blobs.list"
  local cache_tmp="/tmp/nfqws-repo-blobs-$$.tmp"
  local list

  if _cache_is_fresh "$cache" 3600; then
    cat "$cache"
    return 0
  fi

  if ensure_blobs_sha256sums; then
    list=$(awk 'NF >= 2 {
      n = $2
      sub(/.*\//, "", n)
      if (n ~ /\.bin$/) print n
    }' "$BLOBS_SHA256SUMS_CACHE" 2>/dev/null | sort -u)
    if [ -n "$list" ]; then
      printf '%s\n' "$list" > "$cache_tmp" && mv -f "$cache_tmp" "$cache"
      rm -f "$cache_tmp"
      cat "$cache"
      return 0
    fi
  fi

  if fetch_url "${STRATEGIES_API}/blobs" 2>/dev/null | \
      grep -oE '"name":[[:space:]]*"[^"]+\.bin"' | \
      sed 's/.*"\([^"]*\.bin\)".*/\1/' | sort -u > "$cache_tmp" && [ -s "$cache_tmp" ]; then
    mv -f "$cache_tmp" "$cache"
    cat "$cache"
    return 0
  fi
  rm -f "$cache_tmp"

  printf '%s\n' \
    discord-ip-discovery-without-port.bin \
    legacy_default_http.bin legacy_default_tls.bin legacy_quic.bin \
    legacy_zero256.bin legacy_zero64.bin \
    quic_initial.bin quic_initial2.bin quic_initial_4pda_to.bin quic_initial_5ka_ru.bin \
    quic_initial_dbankcloud_ru.bin quic_initial_leagueoflegends.com.bin \
    quic_initial_lemana_pro.bin quic_initial_rr1kyber2.bin quic_initial_rutube_ru.bin \
    quic_initial_steam_chat_com.bin quic_initial_steamcommunity_com.bin \
    quic_initial_steamstatic_com.bin quic_initial_tencent_com.bin \
    quic_initial_vk_com.bin quic_initial_www_google_com.bin \
    quic_initial_www_google_com_2.bin quic_initial_www_google_com_3.bin \
    quic_lordfilm.bin quic_my_youtube_initial.bin \
    stun.bin stun2.bin \
    tls_burgerkingrus_ru.bin tls_cf1.bin tls_clienthello.bin tls_clienthello2.bin \
    tls_clienthello_4pda_to.bin tls_clienthello_5ka_ru.bin \
    tls_clienthello_awswaf_com.bin tls_clienthello_firpo_ru.bin \
    tls_clienthello_max_ru.bin tls_clienthello_retext_ai.bin \
    tls_clienthello_sochi_park.bin tls_clienthello_steam_chat_com.bin \
    tls_clienthello_steam_chat_com_full.bin tls_clienthello_steamstatic_com.bin \
    tls_clienthello_teamspeak_com.bin tls_clienthello_teamspeak_com_full.bin \
    tls_clienthello_www_google_com.bin tls_clienthello_www_google_com_2.bin \
    tls_clienthello_www_google_com_3.bin tls_clienthello_www_sferum_ru.bin \
    tls_gosuslugi.bin tls_lordfilm.bin tls_magnit.bin tls_sber.bin
}
