#!/bin/sh
# modules/strategy.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: install
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/strategy.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# Стратегии: подменяем возможные оставшиеся /opt пути под OpenWrt
strategy_retarget_paths() {
  local f="$1"
  [ -f "$f" ] || return 0
  _sed_inplace_atomic "s|/opt/etc/nfqws2/|${CONF_BASE_DIR}/nfqws2/|g; s|/opt/etc/nfqws/|${CONF_BASE_DIR}/nfqws/|g; s|/opt/var/log/|/var/log/|g" "$f" || true
}

# ---------------------------------------------------------------------------
# Архитектура / модель (кэш)
# ---------------------------------------------------------------------------
ARCH=""
ARCH_RAW=""
ARCH_SOURCE=""   # opkg | conf | openwrt_release | uname | ""

extract_blob_paths() {
  grep -vE '^[[:space:]]*#' "$1" 2>/dev/null | tr ' \t' '\n' | tr -d '"'\''' | \
    sed -n -e 's/.*@\(\/[^[:space:]]*\.bin\).*/\1/p' \
           -e 's/.*[=:]\(\/[^[:space:]]*\.bin\).*/\1/p' | sort -u
}

extract_list_paths() {
  grep -vE '^[[:space:]]*#' "$1" 2>/dev/null | tr ' \t' '\n' | tr -d '"'\''' | \
    sed -n -e 's/.*[=:]\(\/[^[:space:]]*\.list\).*/\1/p' \
           -e 's/^\(\/[^[:space:]]*\.list\)$/\1/p' | sort -u
}

# Пути --lua-init=@/etc/nfqws2/lua/....lua из конфига
extract_lua_paths() {
  grep -vE '^[[:space:]]*#' "$1" 2>/dev/null | tr ' \t' '\n' | tr -d '"'\''' | \
    sed -n -e 's/.*@\(\/[^[:space:]]*\.lua\(\.gz\)\?\).*/\1/p' \
           -e 's/.*=\(\/[^[:space:]]*\.lua\(\.gz\)\?\).*/\1/p' | sort -u
}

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
    name=$(basename "$path")
    # качаем без .gz — в репозитории strategies/lua/*.lua
    case "$name" in
      *.lua.gz) name="${name%.gz}" ;;
    esac
    dest="$(dirname "$path")/$name"
    mkdir -p "$(dirname "$dest")"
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

# $1=label $2=conf $3=extractor_func $4=repo_subdir $5=ask_msg
check_conf_files() {
  local label="$1" conf="$2" extractor="$3" repo_sub="$4" ask_msg="$5"
  local paths path name missing=0 missing_list="" dir_p base_p alt_p alt_name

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
    else
      # Проверка парного имени user-extra.list <-> user_extra.list на роутере
      dir_p="$(dirname "$path")"
      base_p="$(basename "$path")"
      alt_name=$(_list_alt_name "$base_p")
      alt_p=""
      [ -n "$alt_name" ] && alt_p="${dir_p}/${alt_name}"
      if [ -n "$alt_p" ] && [ -f "$alt_p" ]; then
        ln -sf "$alt_p" "$path" 2>/dev/null || cp -f "$alt_p" "$path" 2>/dev/null || true
      fi
      if [ -f "$path" ]; then
        info "  OK  $path (связан с $(basename "$alt_p"))"
      else
        warn "  нет $path"
        missing=1
        missing_list="$missing_list $path"
      fi
    fi
  done

  [ "$missing" -eq 0 ] && { info "Все используемые $label на месте."; return 0; }

  warn "Часть $label отсутствует."
  confirm_yes "$ask_msg" || return 0

  for path in $missing_list; do
    name=$(basename "$path")
    mkdir -p "$(dirname "$path")"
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

# Проверка blobs: наличие + SHA256 (по strategies/blobs/SHA256SUMS).
# Устаревшие/битые и отсутствующие предлагается скачать.
# $1=ver (не используется, совместимость) $2=conf
check_blobs() {
  local conf="$2"
  local paths path name missing=0 missing_list="" sums_ok=0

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
    name=$(basename "$path")
    if [ ! -f "$path" ]; then
      warn "  нет $path"
      missing=1
      missing_list="$missing_list $path"
      continue
    fi
    if ! _blob_verify_sha256 "$sums_ok" "$name" "$path" "check"; then
      missing=1
      missing_list="$missing_list $path"
    fi
  done

  [ "$missing" -eq 0 ] && { info "Все используемые blobs на месте и актуальны."; return 0; }

  warn "Часть blobs отсутствует или не совпадает с репозиторием."
  confirm_yes "Скачать отсутствующие/устаревшие blobs из strategies/blobs/?" || return 0

  for path in $missing_list; do
    name=$(basename "$path")
    mkdir -p "$(dirname "$path")"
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
  local conf="$1" paths path dir_p base_p alt_name alt_p
  [ -n "$conf" ] && [ -f "$conf" ] || return 0
  paths=$(extract_list_paths "$conf")
  [ -n "$paths" ] || return 0
  for path in $paths; do
    [ -f "$path" ] && continue
    dir_p=$(dirname "$path")
    base_p=$(basename "$path")
    mkdir -p "$dir_p"
    alt_name=$(_list_alt_name "$base_p")
    alt_p=""
    [ -n "$alt_name" ] && alt_p="${dir_p}/${alt_name}"
    if [ -n "$alt_p" ] && [ -f "$alt_p" ]; then
      ln -sf "$alt_p" "$path" 2>/dev/null || cp -f "$alt_p" "$path" 2>/dev/null || true
    fi
    if [ ! -f "$path" ]; then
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
    name=$(basename "$path")
    mkdir -p "$(dirname "$path")"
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
    tmp_dl="/tmp/nfqws-list-$$-${name}"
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
  if grep -qE '^ISP_INTERFACE=' "$conf_dest" 2>/dev/null; then
    saved_isp=$(grep -E '^ISP_INTERFACE=' "$conf_dest" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '\r"' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  fi

  info "Скачивание стратегии: $conf_name"
  info "URL: $conf_path"
  tmp="/tmp/nfqws-strategy-$$.conf"
  init_script=$(nfqws_init_path "$ver")

  if ! download_file "$conf_path" "$tmp"; then
    # default: запасной branch main
    if [ "$conf_name" = "default" ] && echo "$conf_path" | grep -q '/master/'; then
      conf_path=$(echo "$conf_path" | sed 's|/master/|/main/|')
      info "Пробуем branch main: $conf_path"
      download_file "$conf_path" "$tmp" || true
    fi
  fi

  # Сеть/DPI мешают — остановить nfqws и повторить (сервис может ломать загрузку)
  if [ ! -s "$tmp" ] && [ -x "$init_script" ]; then
    warn "Скачивание не удалось — останавливаем $(basename "$init_script") и пробуем снова..."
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
  local conf="$1"
  [ -f "$conf" ] || return 0
  grep -iE 'general[[:space:]]*\(' "$conf" 2>/dev/null | \
    sed -n 's/.*(\([^)]*\)).*/\1/p' | head -1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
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
  conf_dir=$(dirname "$conf_dest")
  conf_base=$(basename "$conf_dest")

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
      sed -n 's/.*(\([^)]*\)).*/\1/p' | head -1 | tr -d '[:space:]')
    if [ -n "$strat" ]; then
      tag=" ($strat)"
    else
      tag=""
    fi
    if [ "$count" -eq 1 ]; then
      printf "  %s%2d) %s%s%s\n" "$YELLOW$BOLD" "$count" "$(basename "$f")" "$tag" "$NC"
    else
      printf "  %2d) %s%s\n" "$count" "$(basename "$f")" "$tag"
    fi
  done

  if [ "$count" -eq 0 ]; then
    warn "Резервные копии не найдены в $conf_dir"
    return 0
  fi

  echo "   0) ${LBL_BACK_ITEM}"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read -r num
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
  info "Восстановление из: $(basename "$selected")"
  info "В текущий конфиг:  $conf_dest"
  if ! confirm_yes "Восстановить этот бэкап?"; then
    info "Отменено."
    return 0
  fi

  if ! cp -a "$selected" "$conf_dest"; then
    error "Не удалось скопировать $selected → $conf_dest"
    return 1
  fi
  info "Конфиг восстановлен из $(basename "$selected")"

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

  local conf_dest current_id dir list i files f base num idx selected
  local cache_file has_cache
  conf_dest=$(nfqws_conf_path "$NFQWS_VER")
  current_id=$(detect_current_strategy "$conf_dest")
  [ -n "$current_id" ] && info "Текущая стратегия в конфиге: $current_id"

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

  # shellcheck disable=SC2086
  for f in $list; do
    base=$(echo "$f" | sed 's/\.conf$//' | tr '[:upper:]' '[:lower:]')
    cache_file=$(cache_strategy_path "$NFQWS_VER" "$f")
    has_cache=0
    [ -f "$cache_file" ] && [ -s "$cache_file" ] && has_cache=1
    # SIMPLE FAKE ALT ↔ simple_fake_alt (пробелы/подчёркивания не учитываем)
    if [ -n "$current_id" ] && [ "$(strategy_id_norm "$base")" = "$(strategy_id_norm "$current_id")" ]; then
      printf "  %s%2d) %s  <-- текущая%s\n" "$GREEN$BOLD" "$i" "$f" "$NC"
    elif [ "$has_cache" -eq 1 ]; then
      printf "  %s%2d) %s%s\n" "$CYAN" "$i" "$f" "$NC"
    else
      printf "  %2d) %s\n" "$i" "$f"
    fi
    files="$files $f"
    i=$((i + 1))
  done
  printf '  %s99) Восстановление из backup%s\n' "${YELLOW}${BOLD}" "$NC"
  echo "   0) ${LBL_BACK_ITEM}"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read -r num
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

# ---------------------------------------------------------------------------
# 4. IPSet List
# ---------------------------------------------------------------------------
IPSET_FLOWSEAL_URL="https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/refs/heads/main/.service/ipset-service.txt"
# Стандартные списки из официальных пакетов nfqws
IPSET_NFQWS1_URL="https://raw.githubusercontent.com/nfqws/nfqws-keenetic/master/etc/nfqws/ipset.list"
IPSET_NFQWS2_URL="https://raw.githubusercontent.com/nfqws/nfqws2-keenetic/master/etc/nfqws2/lists/ipset.list"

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
    quic_initial.bin quic_initial_4pda_to.bin quic_initial_5ka_ru.bin \
    quic_initial_dbankcloud_ru.bin quic_initial_leagueoflegends.com.bin \
    quic_initial_lemana_pro.bin quic_initial_rr1kyber2.bin quic_initial_rutube_ru.bin \
    quic_initial_steam_chat_com.bin quic_initial_steamcommunity_com.bin \
    quic_initial_steamstatic_com.bin quic_initial_tencent_com.bin \
    quic_initial_vk_com.bin quic_initial_www_google_com.bin \
    quic_lordfilm.bin quic_my_youtube_initial.bin \
    stun.bin stun2.bin \
    tls_burgerkingrus_ru.bin tls_cf1.bin tls_clienthello.bin \
    tls_clienthello_4pda_to.bin tls_clienthello_5ka_ru.bin \
    tls_clienthello_awswaf_com.bin tls_clienthello_firpo_ru.bin \
    tls_clienthello_max_ru.bin tls_clienthello_retext_ai.bin \
    tls_clienthello_sochi_park.bin tls_clienthello_steam_chat_com.bin \
    tls_clienthello_steam_chat_com_full.bin tls_clienthello_steamstatic_com.bin \
    tls_clienthello_teamspeak_com.bin tls_clienthello_teamspeak_com_full.bin \
    tls_clienthello_www_google_com.bin tls_clienthello_www_sferum_ru.bin \
    tls_gosuslugi.bin tls_lordfilm.bin tls_magnit.bin tls_sber.bin
}
