#!/bin/sh
# shellcheck shell=busybox
# modules/strategy.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/strategy.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }
STRATEGIES_API="https://api.github.com/repos/d2-Project/nfqws-menu-openwrt/contents/strategies"

# Стратегии: подменяем возможные оставшиеся /opt пути под OpenWrt
strategy_retarget_paths() {
  local f="$1"
  [ -f "$f" ] || return 0
  _sed_inplace_atomic "s|/opt/etc/nfqws2/|${CONF_BASE_DIR}/nfqws2/|g; s|/opt/etc/nfqws/|${CONF_BASE_DIR}/nfqws/|g; s|/opt/var/log/|/var/log/|g" "$f"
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

fetch_strategy_list() {
  local path="$1" name="${1##*/}" alt stage="$1.new.$$"
  mkdir -p "${path%/*}" || return 1
  if ! download_file "$RAW_BASE/strategies/lists/$name" "$stage"; then
    alt=$(_list_alt_name "$name")
    if [ -z "$alt" ] || ! download_file "$RAW_BASE/strategies/lists/$alt" "$stage"; then
      rm -f "$stage"
      return 1
    fi
  fi
  if [ ! -s "$stage" ] || ! backup_file "$path" || ! mv -f "$stage" "$path"; then
    rm -f "$stage"
    return 1
  fi
  info "Обновлён $path"
}

check_lists() {
  local paths path missing=""
  paths=$(extract_list_paths "$1") || return 1
  for path in $paths; do
    [ -f "$path" ] && continue
    _ensure_alt_list_link "$path" && continue
    case "${path##*/}" in auto.list|exclude-extra.list|ipset_exclude-extra.list) continue ;; esac
    warn "Нет $path"
    missing="$missing $path"
  done
  [ -n "$missing" ] || return 0
  confirm_yes "Скачать отсутствующие списки?" || return 0
  for path in $missing; do
    fetch_strategy_list "$path" || warn "Не удалось загрузить $path"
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
  confirm_yes "Скачать отсутствующие/устаревшие blobs из strategies/blobs/?" || return 1

  for path in $missing_list; do
    name="${path##*/}"
    mkdir -p "${path%/*}"
    info "Скачивание $name → $path"
    local stage="$path.new.$$"
    if ! download_file "${RAW_BASE}/strategies/blobs/${name}" "$stage" ||
       ! [ -s "$stage" ] || ! _blob_verify_sha256 "$sums_ok" "$name" "$stage" post ||
       ! mv -f "$stage" "$path"; then
      rm -f "$stage"
      error "Не удалось обновить $name"
      return 1
    fi
  done
}


verify_strategy_files() {
  local conf="$1" path paths
  paths=$(extract_list_paths "$conf") || return 1
  for path in $paths; do
    [ -f "$path" ] && continue
    case "${path##*/}" in
      auto.list|exclude-extra.list|ipset_exclude-extra.list|user-extra.list)
        mkdir -p "${path%/*}" && touch "$path" || return 1 ;;
      *) error "Нет обязательного списка $path"; return 1 ;;
    esac
  done
  paths=$(extract_lua_paths "$conf") || return 1
  for path in $paths; do
    lua_file_present "$path" || { error "Нет $path"; return 1; }
  done
  paths=$(extract_blob_paths "$conf") || return 1
  for path in $paths; do
    [ -s "$path" ] || { error "Нет данных $path"; return 1; }
  done
}

strategy_valid() {
  local key
  sh -n "$1" || return 1
  for key in ISP_INTERFACE NFQWS_ARGS TCP_PORTS UDP_PORTS; do
    grep -qE "^${key}=.+" "$1" || return 1
  done
}

strategy_running() {
  "$1" running >/dev/null 2>&1 || pidof "$2" >/dev/null 2>&1
}

strategy_restart() {
  local n=0
  service_restart "$1" || return 1
  while [ "$n" -lt 5 ]; do
    sleep 1
    strategy_running "$1" "$2" && return 0
    n=$((n + 1))
  done
  return 1
}

strategy_rollback() {
  [ -n "${STRATEGY_BACKUP:-}" ] || return 0
  local bak="$STRATEGY_BACKUP"
  STRATEGY_BACKUP=""
  if ! restore_backup_file "$bak" "$STRATEGY_TARGET"; then
    error "Не удалось вернуть $STRATEGY_TARGET из $bak"
    return 1
  fi
  warn "Восстановлен предыдущий конфиг"
  if [ "$STRATEGY_ACTIVE" = 1 ]; then
    strategy_restart "$STRATEGY_INIT" "$STRATEGY_PROC" || { error "Не удалось вернуть службу в работу"; return 1; }
  fi
}

commit_strategy() {
  local ver="$1" stage="$2"
  STRATEGY_TARGET=$(nfqws_conf_path "$ver")
  STRATEGY_INIT=$(nfqws_init_path "$ver")
  STRATEGY_PROC=nfqws
  [ "$ver" != 2 ] || STRATEGY_PROC=nfqws2
  [ -x "$STRATEGY_INIT" ] && strategy_valid "$stage" && verify_strategy_files "$stage" || return 1
  STRATEGY_ACTIVE=0
  strategy_running "$STRATEGY_INIT" "$STRATEGY_PROC" && STRATEGY_ACTIVE=1
  [ -f "$STRATEGY_TARGET" ] && backup_file "$STRATEGY_TARGET" || return 1
  STRATEGY_BACKUP="$LAST_BACKUP"
  if ! mv -f "$stage" "$STRATEGY_TARGET"; then
    STRATEGY_BACKUP=""
    return 1
  fi
  if [ "$STRATEGY_ACTIVE" = 1 ]; then
    if ! strategy_restart "$STRATEGY_INIT" "$STRATEGY_PROC"; then
      strategy_rollback
      return 1
    fi
  else
    info "Служба была остановлена и оставлена выключенной."
  fi
  STRATEGY_BACKUP=""
  info "Конфиг обновлён."
}
# Обновить .list, на которые ссылается конфиг (или базовый набор OpenWrt).
# auto.list (демон) и пользовательский rkn.list (п. 4) не перезаписываются.
update_lists() {
  local ver="$1" conf="${2:-}" dest_dir paths path name alt stage staged="" count=0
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
    mkdir -p "${path%/*}" || { _cleanup_staged_lists "$staged"; return 1; }
    case "$name" in
      auto.list|exclude-extra.list|ipset_exclude-extra.list)
        if [ ! -f "$path" ]; then
          touch "$path" || { _cleanup_staged_lists "$staged"; return 1; }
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
    stage="${path}.new.$$"
    if ! download_file "$RAW_BASE/strategies/lists/$name" "$stage"; then
      alt=$(_list_alt_name "$name")
      if [ -z "$alt" ] || ! download_file "$RAW_BASE/strategies/lists/$alt" "$stage"; then
        rm -f "$stage"
        _cleanup_staged_lists "$staged"
        error "Не удалось загрузить $path"
        return 1
      fi
    fi
    if [ ! -s "$stage" ]; then
      rm -f "$stage"
      _cleanup_staged_lists "$staged"
      error "Пустой список при загрузке $path"
      return 1
    fi
    staged="${staged}${stage}|${path}
"
  done
  local s p
  while IFS='|' read -r s p; do
    [ -n "$s" ] && [ -n "$p" ] || continue
    if ! backup_file "$p" || ! mv -f "$s" "$p"; then
      _cleanup_staged_lists "$staged"
      error "Не удалось обновить $p"
      return 1
    fi
    info "Обновлён $p"
    count=$((count + 1))
  done <<EOF
$staged
EOF
  info "Списки обновлены ($count, auto.list не изменялся)."
}

_cleanup_staged_lists() {
  local s p
  [ -n "${1:-}" ] || return 0
  while IFS='|' read -r s p; do
    [ -n "$s" ] && rm -f "$s"
  done <<EOF
$1
EOF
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
  local iface="" wan_json up=""
  # 1) OpenWrt ubus / uci (приоритет активному WAN-интерфейсу роутера)
  if command -v ubus >/dev/null 2>&1; then
    wan_json=$(ubus call network.interface.wan status 2>/dev/null || true)
    up=$(printf '%s' "$wan_json" | jsonfilter -e '@.up' 2>/dev/null || true)
    if [ "$up" = "true" ]; then
      iface=$(printf '%s' "$wan_json" | jsonfilter -e '@.l3_device' 2>/dev/null || true)
      [ -z "$iface" ] && iface=$(printf '%s' "$wan_json" | jsonfilter -e '@.device' 2>/dev/null || true)
    fi
  fi
  if [ -z "$iface" ] && [ "$up" != "false" ] && command -v uci >/dev/null 2>&1; then
    iface=$(uci -q get network.wan.device || uci -q get network.wan.ifname || true)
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
  local previous_v6="${3:-}" wan6="" wan6_json="" wan6_up="" wan_confirmed=1
  detected=$(detect_isp_interface)
  if [ -z "$detected" ]; then
    wan_confirmed=0
    [ "$#" -gt 1 ] || preferred=$(_conf_get_kv "$conf" ISP_INTERFACE)
    [ -n "$preferred" ] || { error "WAN неизвестен, применение отменено"; return 1; }
    warn "WAN недоступен, сохраняем $preferred"
    detected="$preferred"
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
      set_isp_interface_line "$conf" "$chosen" || return 1
      info "ISP_INTERFACE=\"$chosen\" записан в $conf"
    fi
  fi

  iface_for_v6="$chosen"
  [ -z "$iface_for_v6" ] && iface_for_v6=$(_conf_get_kv "$conf" "ISP_INTERFACE")
  [ -z "$iface_for_v6" ] && iface_for_v6="$detected"

  if command -v ubus >/dev/null 2>&1; then
    wan6_json=$(ubus call network.interface.wan6 status 2>/dev/null || true)
    wan6_up=$(printf '%s' "$wan6_json" | jsonfilter -e '@.up' 2>/dev/null || true)
    if [ "$wan6_up" != "false" ]; then
      wan6=$(printf '%s' "$wan6_json" | jsonfilter -e '@.l3_device' 2>/dev/null || true)
    fi
  fi
  if iface_has_global_ipv6 "$iface_for_v6 $wan6"; then
    ipv6_val=1
    case " $iface_for_v6 " in
      *" $wan6 "*) ;;
      *) if [ -n "$wan6" ] && iface_has_global_ipv6 "$wan6"; then
           set_isp_interface_line "$conf" "$iface_for_v6 $wan6" || return 1
         fi ;;
    esac
  elif [ "$wan_confirmed" -eq 1 ]; then
    ipv6_val=0
    info "Глобальный IPv6 не обнаружен на $iface_for_v6${wan6:+ $wan6} → IPV6_ENABLED=0"
  else
    ipv6_val="${previous_v6:-$(_conf_get_kv "$conf" IPV6_ENABLED)}"
    [ -n "$ipv6_val" ] || return 0
    warn "IPv6 не подтверждён, сохраняем IPV6_ENABLED=$ipv6_val"
  fi
  current_ipv6=$(_conf_get_kv "$conf" "IPV6_ENABLED")
  if [ "$current_ipv6" = "$ipv6_val" ]; then
    info "IPV6_ENABLED уже = $ipv6_val — без изменений."
  else
    _conf_set_kv "$conf" "IPV6_ENABLED" "$ipv6_val" "after:ISP_INTERFACE" "" || return 1
    info "IPV6_ENABLED=$ipv6_val записан в $conf"
  fi
}

_STRATEGY_DL_TMP=""

apply_strategy() {
  local rc=0
  STRATEGY_STAGE="$(nfqws_conf_path "$1").new.$$"
  _STRATEGY_DL_TMP=$(menu_mktemp strategy) || { STRATEGY_STAGE=""; return 1; }
  prepare_strategy "$1" "$2" "$STRATEGY_STAGE" || rc=1
  rm -f "$STRATEGY_STAGE" "$STRATEGY_STAGE.tmp.$$" "$_STRATEGY_DL_TMP"
  STRATEGY_STAGE=""
  _STRATEGY_DL_TMP=""
  return "$rc"
}

prepare_strategy() {
  local rc=0 _own_tmp=""
  if [ -z "${_STRATEGY_DL_TMP:-}" ]; then
    _own_tmp=$(menu_mktemp strategy) || return 1
    _STRATEGY_DL_TMP="$_own_tmp"
  fi
  _prepare_strategy_impl "$@" || rc=$?
  if [ -n "$_own_tmp" ]; then
    rm -f "$_own_tmp"
    _STRATEGY_DL_TMP=""
  fi
  return "$rc"
}

_prepare_strategy_impl() {
  local ver="$1" conf_name="$2" stage="$3" conf_path conf_dest tmp had_rkn=0 rkn_path
  local cache_file saved_isp saved_v6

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
  tmp="${_STRATEGY_DL_TMP:-}"
  [ -n "$tmp" ] || tmp=$(menu_mktemp strategy) || return 1
  saved_v6=$(_conf_get_kv "$conf_dest" IPV6_ENABLED)
  rm -f "$tmp"
  if ! download_file "$conf_path" "$tmp"; then
    rm -f "$tmp"
    if [ "$conf_name" = default ]; then
      download_file "${conf_path%%/master/*}/main/${conf_path#*/master/}" "$tmp" || rm -f "$tmp"
    fi
  fi
  if [ ! -s "$tmp" ]; then
    cache_file=$(cache_strategy_path "$ver" "$conf_name")
    if [ ! -s "$cache_file" ] || ! cp "$cache_file" "$tmp"; then
      error "Нет стратегии в сети и кэше"
      return 1
    fi
    warn "Используем кэш $cache_file"
  fi
  if ! tr -d '\r' < "$tmp" > "$stage" || ! strategy_retarget_paths "$stage" || ! strategy_valid "$stage"; then
    error "Неполная или некорректная стратегия"
    return 1
  fi
  fix_isp_interface "$stage" "$saved_isp" "$saved_v6" || return 1
  check_blobs "$ver" "$stage" && check_lua "$ver" "$stage" && check_lists "$stage" || return 1
  if confirm_no "Принудительно обновить все lists (user/exclude/ipset) из репозитория?"; then
    update_lists "$ver" "$stage" || return 1
  fi
  if [ "$had_rkn" = 1 ]; then
    rkn_path=$(rkn_list_path "$ver") || return 1
    if [ -s "$rkn_path" ]; then
      inject_rkn_into_mode_list "$ver" "$stage" 1 || return 1
    else
      warn "Файл $rkn_path отсутствует или пуст."
      confirm_no "Продолжить смену стратегии без привязки rkn.list?" || return 1
    fi
  fi
  warn_ts_fooling "$stage"
  commit_strategy "$ver" "$stage" || return 1
  save_strategy_cache "$ver" "$conf_name" "$tmp" || warn "Кэш не обновлён"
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

  local rc=0
  STRATEGY_STAGE="$conf_dest.new.$$"
  cp -p "$selected" "$STRATEGY_STAGE" && fix_isp_interface "$STRATEGY_STAGE" &&
    commit_strategy "$ver" "$STRATEGY_STAGE" || rc=1
  rm -f "$STRATEGY_STAGE"
  STRATEGY_STAGE=""
  return "$rc"
}

menu_strategy() {
  need_nfqws_installed || return
  pick_nfqws_ver 0 || return 0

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
  local cache_tmp list

  if _cache_is_fresh "$cache" 3600; then
    cat "$cache"
    return 0
  fi
  cache_tmp=$(menu_mktemp repo-blobs) || return 1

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
