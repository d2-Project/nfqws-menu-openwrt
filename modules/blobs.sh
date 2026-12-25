#!/bin/sh
# shellcheck shell=busybox
# modules/blobs.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: strategy
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/blobs.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# map_file: name|basename
# list_file: idx|section|name|basename
# Один проход awk: секции + --blob= + fake:blob= (без grep/fork на каждую строку)
parse_fake_blobs() {
  local conf="$1"
  local map_file="$2"
  local list_file="$3"

  : > "$map_file"
  : > "$list_file"
  [ -f "$conf" ] || return 1

  # BusyBox/mawk-совместимый однопроходный разбор
  awk -v mapf="$map_file" -v listf="$list_file" '
  function basename(p,   n, a) {
    gsub(/["\047]/, "", p)
    if (p ~ /^0[xX][0-9a-fA-F]+/) return "(hex)"
    n = split(p, a, "/")
    return (n > 0 && a[n] != "") ? a[n] : p
  }
  BEGIN {
    cur = "?"
    idx = 0
  }
  {
    line = $0
    if (line ~ /^[[:space:]]*#/) next

    # Секции NFQWS_*ARGS*
    if (match(line, /^(NFQWS_BASE_ARGS|NFQWS_ARGS_QUIC|NFQWS_ARGS_UDP|NFQWS_ARGS_CUSTOM|NFQWS_EXTRA_ARGS|NFQWS_ARGS)=/)) {
      cur = substr(line, 1, RLENGTH - 1)
    }

    # Токены --blob=name:path (включая первую строку вида NFQWS_BASE_ARGS="--blob=...")
    n = split(line, tok, /[ \t]+/)
    for (i = 1; i <= n; i++) {
      sub(/^NFQWS_[A-Z0-9_]*=["\047]?/, "", tok[i])
      if (tok[i] ~ /^--blob=/) {
        rest = substr(tok[i], 8)   # после --blob=
        colon = index(rest, ":")
        if (colon < 1) continue
        name = substr(rest, 1, colon - 1)
        path = substr(rest, colon + 1)
        sub(/^@/, "", path)
        gsub(/["\047]/, "", path)
        if (name == "") continue
        base = basename(path)
        if (!(name in blobmap)) {
          blobmap[name] = base
          # порядок map не важен — пишем в END
        }
      }
    }

    # fake:blob=NAME / fake_switch:...:blob=NAME / syndata:blob=NAME / fakeddisorder:...:pattern=NAME / tls_client_hello_clone:...:fallback=NAME / seqovl_pattern=NAME
    if (index(line, "blob=") == 0 && index(line, "seqovl_pattern=") == 0 && index(line, "pattern=") == 0 && index(line, "fallback=") == 0) next
    tmp = line
    while (match(tmp, /((fake|tls_fake_disorder|fake_disorder|syndata):blob=|fake_switch:([^ \t"\047]*:)?blob=|fakeddisorder:([^ \t"\047]*:)?pattern=|tls_client_hello_clone:([^ \t"\047]*:)?fallback=|seqovl_pattern=)[^: \t"\047]+/)) {
      fb = substr(tmp, RSTART, RLENGTH)
      eq = 0
      for (k = length(fb); k >= 1; k--) {
        if (substr(fb, k, 1) == "=") { eq = k; break }
      }
      name = substr(fb, eq + 1)
      tmp = substr(tmp, RSTART + RLENGTH)
      if (name == "" || name == "ch_clone" || name ~ /^0[xX]/) continue
      if (name in seen) continue
      seen[name] = 1
      idx++
      order[idx] = name
      sec[name] = cur
    }
  }
  END {
    for (name in blobmap)
      print name "|" blobmap[name] > mapf
    close(mapf)
    for (i = 1; i <= idx; i++) {
      name = order[i]
      base = (name in blobmap) ? blobmap[name] : "(нет --blob= / встроенный)"
      print i "|" sec[name] "|" name "|" base > listf
    }
    close(listf)
    exit (idx > 0 ? 0 : 1)
  }
  ' "$conf"
}

_FB_MAP="" _FB_LIST="" _FB_CAND="" _FB_LOCAL="" _FB_REPO="" _FB_EDIT=""

_fb_tmp_cleanup() {
  rm -f "${_FB_MAP:-}" "${_FB_LIST:-}" "${_FB_CAND:-}" \
        "${_FB_LOCAL:-}" "${_FB_REPO:-}" "${_FB_EDIT:-}" 2>/dev/null || true
  _FB_MAP="" _FB_LIST="" _FB_CAND="" _FB_LOCAL="" _FB_REPO="" _FB_EDIT=""
}

unique_repo_blobs() {
  if [ ! -s "$BLOBS_SHA256SUMS_CACHE" ]; then
    cat
    return
  fi
  awk 'FILENAME == ARGV[1] { sub(/.*\//, "", $2); digest[$2]=$1; next }
       !($0 in digest) || !seen[digest[$0]]++' "$BLOBS_SHA256SUMS_CACHE" -
}

menu_change_fake_blob() {
  need_nfqws_installed || return 0
  pick_nfqws_ver 0 || { warn "Отменено."; return 0; }

  local conf blobs_dir map_file list_file cand_file choice bchoice
  conf=$(nfqws_conf_path "$NFQWS_VER")
  blobs_dir=$(nfqws_blobs_dir "$NFQWS_VER")
  if [ ! -f "$conf" ]; then
    error "Конфиг $conf не найден."
    return 0
  fi

  map_file=$(menu_mktemp fb-map) || return 1
  list_file=$(menu_mktemp fb-list) || { rm -f "$map_file"; return 1; }
  cand_file=$(menu_mktemp fb-cands) || { rm -f "$map_file" "$list_file"; return 1; }
  _FB_MAP="$map_file" _FB_LIST="$list_file" _FB_CAND="$cand_file"
  _FB_LOCAL=$(menu_mktemp fb-local) || { _fb_tmp_cleanup; return 1; }
  _FB_REPO=$(menu_mktemp fb-repo) || { _fb_tmp_cleanup; return 1; }
  _FB_EDIT=$(menu_mktemp fb-edit) || { _fb_tmp_cleanup; return 1; }
  echo
  info "Анализ конфига: $conf"
  if ! parse_fake_blobs "$conf" "$map_file" "$list_file"; then
    warn "В конфиге не найдено использований fake:blob=NAME: (кроме hex)."
    _fb_tmp_cleanup
    return 0
  fi

  echo
  printf '%s\n' "${BOLD}Сейчас в конфиге найдены следующие fake:blob:${NC}"
  local last_sec="" idx sec name base
  while IFS='|' read -r idx sec name base; do
    if [ "$sec" != "$last_sec" ]; then
      echo
      printf '%s\n' "${CYAN}${sec}${NC}"
      last_sec=$sec
    fi
    printf '  [%s] %s (%s)\n' "$idx" "$name" "$base"
  done < "$list_file"
  echo

  ask "Какой из найденных fake:blob требуется заменить? (номер / Enter = отмена): "
  read_menu choice || { info "Отменено."; _fb_tmp_cleanup; return 0; }
  case "$choice" in
    ''|0|q|Q|н|Н) info "Отменено."; _fb_tmp_cleanup; return 0 ;;
    *[!0-9]*)
      warn "Нужен номер."
      _fb_tmp_cleanup
      return 0
      ;;
  esac

  local _r_idx _r_sec _r_name _r_base sel_name="" sel_base="" sel_sec=""
  while IFS='|' read -r _r_idx _r_sec _r_name _r_base; do
    if [ "$_r_idx" = "$choice" ]; then
      sel_sec="$_r_sec"; sel_name="$_r_name"; sel_base="$_r_base"
      break
    fi
  done < "$list_file"
  if [ -z "$sel_name" ]; then
    warn "Номер $choice не найден в списке."
    _fb_tmp_cleanup
    return 0
  fi

  info "Выбрано: [$choice] $sel_name ($sel_base) в $sel_sec"

  echo
  printf '%s\n' "${BOLD}Доступные blob-файлы для замены (--blob=${sel_name}:...):${NC}"
  echo

  local i=1 b
  : > "$cand_file"

  if [ -d "$blobs_dir" ]; then
    for b in "$blobs_dir"/*.bin; do
      [ -f "$b" ] || continue
      printf '%s\n' "${b##*/}"
    done
  fi | sort -u > "$_FB_LOCAL"

  # Keep old raw filenames available to configs. Offer one remote name per digest.
  list_repo_blobs | unique_repo_blobs > "$_FB_REPO"

  {
    cat "$_FB_LOCAL" 2>/dev/null
    cat "$_FB_REPO" 2>/dev/null
  } | awk '!a[$0]++' > "$cand_file"

  i=1
  while IFS= read -r b; do
    [ -z "$b" ] && continue
    if [ -f "${blobs_dir}/${b}" ]; then
      printf '  [%2d] %s  (локально)\n' "$i" "$b"
    else
      printf '  [%2d] %s  (из репозитория)\n' "$i" "$b"
    fi
    i=$((i + 1))
  done < "$cand_file"
  local max_cand=$((i - 1))

  if [ "$max_cand" -lt 1 ]; then
    warn "Нет доступных .bin файлов."
    _fb_tmp_cleanup
    return 0
  fi
  echo
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu bchoice || { info "Отменено."; _fb_tmp_cleanup; return 0; }
  case "$bchoice" in
    ''|0|q|Q) info "Отменено."; _fb_tmp_cleanup; return 0 ;;
    *[!0-9]*)
      warn "Неверный номер."
      _fb_tmp_cleanup
      return 0
      ;;
  esac
  if [ "$bchoice" -lt 1 ] || [ "$bchoice" -gt "$max_cand" ]; then
    warn "Неверный номер."
    _fb_tmp_cleanup
    return 0
  fi

  local new_bin="" new_path idx_c=1
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    if [ "$idx_c" -eq "$bchoice" ]; then
      new_bin="$b"
      break
    fi
    idx_c=$((idx_c + 1))
  done < "$cand_file"
  new_path="${blobs_dir}/${new_bin}"

  if [ ! -f "$new_path" ]; then
    local blob_stage="${new_path}.new.$$" sums_ok=0
    info "Скачивание $new_bin → $new_path ..."
    mkdir -p "$blobs_dir"
    if ensure_blobs_sha256sums; then
      sums_ok=1
    fi
    if ! download_file "${RAW_BASE}/strategies/blobs/${new_bin}" "$blob_stage" ||
       ! [ -s "$blob_stage" ] ||
       ! _blob_verify_sha256 "$sums_ok" "$new_bin" "$blob_stage" "post" ||
       ! mv -f "$blob_stage" "$new_path"; then
      rm -f "$blob_stage"
      error "Не удалось скачать или проверить $new_bin"
      _fb_tmp_cleanup
      return 1
    fi
    info "Скачано."
  fi


  local tmp="$_FB_EDIT"
  if grep -qE -- "--blob=${sel_name}:" "$conf"; then
    awk -v key="--blob=${sel_name}:" -v rep="--blob=${sel_name}:@${new_path}" '
      {
        out = ""
        line = $0
        while ((pos = index(line, key)) > 0) {
          out = out substr(line, 1, pos - 1) rep
          rest = substr(line, pos + length(key))
          end = 1
          while (end <= length(rest)) {
            ch = substr(rest, end, 1)
            if (ch == " " || ch == "\t" || ch == "\"" || ch == "\047") break
            end++
          }
          line = substr(rest, end)
        }
        print out line
      }
    ' "$conf" > "$tmp"
  else
    warn "В конфиге нет --blob=${sel_name}:... — добавляю в NFQWS_BASE_ARGS."
    _conf_ensure_blob_arg "$conf" "$sel_name" "$new_path" "$tmp" || : > "$tmp"
  fi

  if [ ! -s "$tmp" ]; then
    error "Ошибка формирования нового конфига."
    rm -f "$tmp"
    _fb_tmp_cleanup
    return 1
  fi

  local conf_bak=""
  replace_file "$tmp" "$conf" || { _fb_tmp_cleanup; return 1; }
  conf_bak="${LAST_BACKUP:-}"
  info "Готово: --blob=${sel_name}:@${new_path}"
  info "  (было: $sel_base → стало: $new_bin)"

  echo
  if confirm_yes "Перезапустить сервис nfqws${NFQWS_VER}?"; then
    if service_restart "$(nfqws_init_path "$NFQWS_VER")"; then
      info "Сервис перезапущен."
    else
      warn "Не удалось перезапустить сервис nfqws${NFQWS_VER}."
      if [ -n "$conf_bak" ] && [ -f "$conf_bak" ]; then
        if restore_backup_file "$conf_bak" "$conf"; then
          warn "Конфиг $conf восстановлен из бэкапа."
          service_restart "$(nfqws_init_path "$NFQWS_VER")" || warn "Не удалось перезапустить сервис после отката."
        else
          error "Не удалось восстановить $conf из $conf_bak"
        fi
      fi
      _fb_tmp_cleanup
      return 1
    fi
  else
    info "Перезапуск пропущен — примените вручную."
  fi

  _fb_tmp_cleanup
  return 0
}
