#!/bin/sh
# shellcheck shell=busybox
# modules/hosts.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/hosts.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

HOSTS_MARK_BEGIN="# >>> nfqws-menu hosts >>>"
HOSTS_MARK_END="# <<< nfqws-menu hosts <<<"

# Файл без управляемого блока nfqws-menu
hosts_strip_block() {
  awk -v B="$HOSTS_MARK_BEGIN" -v E="$HOSTS_MARK_END" \
    '$0 == B { if (skip || seen++) exit 1; skip=1; next }
     $0 == E { if (!skip) exit 1; skip=0; next }
     !skip {print}
     END {if (skip) exit 1}' "$1"
}

# Пары «IP<TAB>DOMAIN» из текущего блока /etc/hosts
hosts_existing_pairs() {
  awk -v B="$HOSTS_MARK_BEGIN" -v E="$HOSTS_MARK_END" \
    '$0 == B { inb=1; next } $0 == E { inb=0; next } inb && NF >= 2 { print $1 "\t" $2 }' "$CONF_BASE_DIR/hosts" 2>/dev/null
}

# Текущие статические записи — форматированные строки на stdout
host_entries_view() {
  [ -r /etc/hosts ] || return 0
  local ip domain
  while IFS="$(printf '\t')" read -r ip domain || [ -n "$ip" ]; do
    [ -n "$ip" ] && [ -n "$domain" ] || continue
    printf '  %s%-40s%s %s➔%s %s\n' "$CYAN" "$domain" "$NC" "$DIM" "$NC" "$ip"
  done <<EOF
$(hosts_existing_pairs)
EOF
}

# Без аргумента удаляем блок. С аргументом добавляем пары из файла.
# ash can discard function locals before EXIT. Keep cleanup state in this subshell.
host_entries_apply() (
  hosts="$CONF_BASE_DIR/hosts" tx_stage="$CONF_BASE_DIR/hosts.nfqws.$$"
  tx_pairs="$tx_stage.pairs"
  trap 'rm -f "$tx_stage" "$tx_pairs"' EXIT
  trap 'exit 1' HUP INT TERM
  if [ -f "$hosts" ]; then
    hosts_strip_block "$hosts" > "$tx_stage" || {
      error "Ошибка чтения или повреждены маркеры $hosts"
      return 1
    }
  else
    : > "$tx_stage" || return 1
  fi
  if [ -n "${1:-}" ]; then
    : > "$tx_pairs" || return 1
    if [ -f "$hosts" ]; then
      hosts_existing_pairs > "$tx_pairs" || return 1
    fi
    cat "$1" >> "$tx_pairs" || return 1
    printf '%s\n' "$HOSTS_MARK_BEGIN" >> "$tx_stage" &&
      awk -F '\t' 'NF>=2 && $1!="" && $2!="" && !seen[$1,$2]++ {print $1, $2}' "$tx_pairs" >> "$tx_stage" &&
      printf '%s\n' "$HOSTS_MARK_END" >> "$tx_stage" || return 1
  fi
  backup_file "$hosts" && mv -f "$tx_stage" "$hosts" || return 1
  if ! reload_dns_service; then
    if [ -n "$LAST_BACKUP" ]; then
      if ! cp -p "$LAST_BACKUP" "$tx_stage" || ! mv -f "$tx_stage" "$hosts" || ! reload_dns_service; then
        error "Проверьте $hosts"
      fi
    else
      rm -f "$hosts"
    fi
    return 1
  fi
  info "Обновлён $hosts"
)

menu_update_hosts() {
  local hosts_url="${RAW_BASE}/hosts"
  local tmp="/tmp/nfqws-hosts-$$.txt"
  local sec_file="/tmp/nfqws-hosts-sec-$$.txt"
  local raw_choices c choices

  info "Загрузка hosts..."
  if ! download_file "$hosts_url" "$tmp"; then
    error "Не удалось загрузить $hosts_url"
    rm -f "$tmp" "$sec_file"
    return 1
  fi

  # Секции = строки, начинающиеся с # (без пустых)
  awk '/^#/ {
    name = $0
    sub(/^#+[ \t]*/, "", name)
    gsub(/[ \t\r]+$/, "", name)
    if (name != "") print name
  }' "$tmp" > "$sec_file"

  if [ ! -s "$sec_file" ]; then
    error "В файле hosts нет секций (комментариев #...)"
    rm -f "$tmp" "$sec_file"
    return 1
  fi

  local n_sec
  n_sec=$(wc -l < "$sec_file" | tr -d ' ')

  echo
  printf '%s\n' "${BOLD}Какие записи добавить в hosts (можно несколько через запятую или все)?${NC}"
  local i=1
  while IFS= read -r sec || [ -n "$sec" ]; do
    printf ' %s) #%s\n' "$i" "$sec"
    i=$((i + 1))
  done < "$sec_file"
  local all_num=$i
  printf ' %s) Все\n' "$all_num"
  printf ' %s88) Удалить записи%s\n' "$RED" "$NC"
  printf ' %s99) Просмотреть записи%s\n' "$YELLOW" "$NC"
  printf ' 0) Отмена\n'
  printf '%s\n' "${DIM}────────────────────────────────────────────────────────${NC}"
  ask "Выберите варианты: "
  read -r raw_choices

  [ -z "$raw_choices" ] || [ "$raw_choices" = "0" ] && {
    rm -f "$tmp" "$sec_file"
    return 0
  }

  # 99 — просмотреть текущие записи ip host на роутере
  local want_view=0
  for c in $(echo "$raw_choices" | tr ',;' '  '); do
    [ "$c" = "99" ] && want_view=1 && break
  done
  if [ "$want_view" -eq 1 ]; then
    echo
    printf '%s\n' "${BOLD}${YELLOW}Текущие статические DNS-записи:${NC}"
    printf '%s\n' "${DIM}────────────────────────────────────────────────────────${NC}"
    local view_cnt=0 view_line
    while IFS= read -r view_line || [ -n "$view_line" ]; do
      [ -n "$view_line" ] || continue
      view_cnt=$((view_cnt + 1))
      printf '%s\n' "$view_line"
    done <<EOF
$(host_entries_view)
EOF
    if [ "$view_cnt" -eq 0 ]; then
      printf '  %s— записей нет —%s\n' "$DIM" "$NC"
    else
      printf '%s\n' "${DIM}────────────────────────────────────────────────────────${NC}"
      info "Всего: $view_cnt"
    fi
    rm -f "$tmp" "$sec_file"
    return 0
  fi

  # 88 — удалить все домены из блока nfqws-menu в /etc/hosts
  local want_delete=0
  for c in $(echo "$raw_choices" | tr ',;' '  '); do
    [ "$c" = "88" ] && want_delete=1 && break
  done
  if [ "$want_delete" -eq 1 ]; then
    local existing_cnt
    existing_cnt=$(hosts_existing_pairs | wc -l | tr -d ' ')
    if [ "${existing_cnt:-0}" -eq 0 ]; then
      info "Записей nfqws-menu в /etc/hosts нет."
      rm -f "$tmp" "$sec_file"
      return 0
    fi

    if ! confirm_no "Удалить все записи nfqws-menu из /etc/hosts (${existing_cnt} шт.)?"; then
      rm -f "$tmp" "$sec_file"
      return 0
    fi

    host_entries_apply || { rm -f "$tmp" "$sec_file"; return 1; }
    rm -f "$tmp" "$sec_file"
    info "Готово."
    return 0
  fi

  # Нормализуем выбор: запятые/пробелы → список номеров
  local selected_all=0 sel_file="/tmp/nfqws-hosts-sel-$$.txt" nums=" " idx_s=1 sec
  choices=$(printf '%s' "$raw_choices" | tr ',;' '  ')

  for c in $choices; do
    case "$c" in
      "$all_num"|all|все|ALL) selected_all=1; break ;;
      ''|*[!0-9]*) continue ;;
    esac
    [ "$c" -ge 1 ] 2>/dev/null && [ "$c" -le "$n_sec" ] 2>/dev/null && nums="${nums}${c} "
  done

  : > "$sel_file"
  while IFS= read -r sec || [ -n "$sec" ]; do
    [ -z "$sec" ] && continue
    if [ "$selected_all" -eq 1 ]; then
      info "Секция: #$sec"
      printf '%s\n' "$sec" >> "$sel_file"
    else
      case "$nums" in
        *" ${idx_s} "*)
          info "Секция: #$sec"
          printf '%s\n' "$sec" >> "$sel_file"
          ;;
      esac
    fi
    idx_s=$((idx_s + 1))
  done < "$sec_file"

  if [ ! -s "$sel_file" ]; then
    warn "Ничего не выбрано."
    rm -f "$tmp" "$sec_file" "$sel_file"
    return 0
  fi

  local pairs_uniq="/tmp/nfqws-hosts-uniq-$$.txt"
  # 1 проход awk по всему файлу hosts для всех выбранных секций (с валидацией и дедупликацией)
  awk '
    FNR == NR { want[$0] = 1; next }
    /^#/ {
      name = $0
      sub(/^#+[ \t]*/, "", name)
      gsub(/[ \t\r]+$/, "", name)
      insec = (name in want) ? 1 : 0
      next
    }
    insec && NF >= 2 {
      ip = $1
      domain = $2
      if (ip !~ /^[0-9a-fA-F.:]+$/) next
      if (domain == "" || domain ~ /^\./ || domain ~ /\.\./ || domain !~ /\./) next
      if (!seen[ip "\t" domain]++) print ip "\t" domain
    }
  ' "$sel_file" "$tmp" > "$pairs_uniq"

  if [ ! -s "$pairs_uniq" ]; then
    warn "В выбранных секциях нет валидных записей IP DOMAIN."
    rm -f "$tmp" "$sec_file" "$sel_file" "$pairs_uniq"
    return 0
  fi

  host_entries_apply "$pairs_uniq" || { rm -f "$tmp" "$sec_file" "$sel_file" "$pairs_uniq"; return 1; }

  rm -f "$tmp" "$sec_file" "$sel_file" "$pairs_uniq"
  info "Готово."
}
