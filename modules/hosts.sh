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

# Пары «IP<TAB>DOMAIN» из текущего блока /etc/hosts (с проверкой парности маркеров)
hosts_existing_pairs() {
  [ -f "$CONF_BASE_DIR/hosts" ] || return 0
  awk -v B="$HOSTS_MARK_BEGIN" -v E="$HOSTS_MARK_END" \
    '$0 == B { if (inb || seen++) exit 1; inb=1; next }
     $0 == E { if (!inb) exit 1; inb=0; next }
     inb && NF >= 2 { print $1 "\t" $2 }
     END { if (inb) exit 1 }' "$CONF_BASE_DIR/hosts"
}

# Текущие статические записи — форматированные строки на stdout
host_entries_view() {
  [ -r "$CONF_BASE_DIR/hosts" ] || return 0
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
  trap 'rm -f "$tx_stage" "$tx_pairs" "$tx_pairs.new"' EXIT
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
    if [ "${2:-merge}" = update ]; then
      # Replace only the selected domain and address family. Preserve unrelated entries.
      if [ -f "$hosts" ]; then hosts_existing_pairs > "$tx_pairs" || return 1; fi
      awk -F '\t' 'FILENAME == ARGV[1] { seen[$2,(index($1,":")>0)]=1; print; next }
        !(($2,(index($1,":")>0)) in seen)' "$1" "$tx_pairs" > "$tx_pairs.new" &&
        mv "$tx_pairs.new" "$tx_pairs" || return 1
    else
      if [ "${2:-merge}" = merge ] && [ -f "$hosts" ]; then
        hosts_existing_pairs > "$tx_pairs" || return 1
      fi
      cat "$1" >> "$tx_pairs" || return 1
    fi
    printf '%s\n' "$HOSTS_MARK_BEGIN" >> "$tx_stage" &&
      awk -F '\t' 'NF>=2 && $1!="" && $2!="" && !seen[$1,$2]++ {print $1, $2}' "$tx_pairs" >> "$tx_stage" &&
      printf '%s\n' "$HOSTS_MARK_END" >> "$tx_stage" || return 1
  fi
  backup_file "$hosts" && mv -f "$tx_stage" "$hosts" || return 1
  if ! reload_dns_service; then
    if [ -n "$LAST_BACKUP" ]; then
      if ! restore_backup_file "$LAST_BACKUP" "$hosts" || ! reload_dns_service; then
        error "Проверьте $hosts"
      fi
    else
      rm -f "$hosts"
    fi
    return 1
  fi
  info "Обновлён $hosts"
)

# Проверяем только пары из выбранной секции или управляемого блока /etc/hosts.
hosts_https_ok() {
  local ip="$1" domain="$2" code
  case "$domain" in ''|*[!a-zA-Z0-9._-]*) return 1 ;; esac
  case "$ip" in *:*) ip="[$ip]" ;; esac
  code=$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 3 --max-time 8 \
    --resolve "$domain:443:$ip" "https://$domain/") || return 1
  case "$code" in 2??|3??|401|403|404) return 0 ;; *) return 1 ;; esac
}

hosts_checked_apply() (
  action="$1"
  pids=""
  tx_hosts_dir=$(mktemp -d /tmp/nfqws-hosts.XXXXXX) || return 1
  hosts_cleanup_workers() {
    for _hp in $pids; do
      command -v pkill >/dev/null 2>&1 && pkill -TERM -P "$_hp" 2>/dev/null || true
      kill "$_hp" 2>/dev/null || true
    done
    for _hp in $pids; do wait "$_hp" 2>/dev/null || true; done
    pids=""
    rm -rf "$tx_hosts_dir"
  }
  trap 'hosts_cleanup_workers' EXIT
  trap 'exit 1' HUP INT TERM
  if ! curl --version >/dev/null 2>&1; then
    error "Для проверки HTTPS требуется curl."
    return 1
  fi
  if [ "$action" = cleanup ]; then
    hosts_existing_pairs > "$tx_hosts_dir/input" || return 1
  else
    cp "$2" "$tx_hosts_dir/input" || return 1
  fi
  : > "$tx_hosts_dir/valid" || return 1
  failed=0
  idx=0
  running=0
  pids=""
  max_jobs=6
  info "Проверка HTTPS с именем сервера (SNI)..."
  while IFS="$(printf '\t')" read -r ip domain; do
    [ -n "$ip" ] && [ -n "$domain" ] || continue
    idx=$((idx + 1))
    (
      if hosts_https_ok "$ip" "$domain"; then
        printf '%s\t%s\n' "$ip" "$domain" > "$tx_hosts_dir/ok.$idx"
      else
        printf '%s\t%s\n' "$ip" "$domain" > "$tx_hosts_dir/fail.$idx"
      fi
    ) &
    pids="$pids $!"
    running=$((running + 1))
    if [ "$running" -ge "$max_jobs" ]; then
      for pid in $pids; do wait "$pid" 2>/dev/null || true; done
      pids=""
      running=0
    fi
  done < "$tx_hosts_dir/input"
  for pid in $pids; do wait "$pid" 2>/dev/null || true; done
  i=1
  while [ "$i" -le "$idx" ]; do
    if [ -f "$tx_hosts_dir/ok.$i" ]; then
      cat "$tx_hosts_dir/ok.$i" >> "$tx_hosts_dir/valid" || return 1
    elif [ -f "$tx_hosts_dir/fail.$i" ]; then
      IFS="$(printf '\t')" read -r ip domain < "$tx_hosts_dir/fail.$i"
      warn "Нет ответа HTTPS от $domain ($ip)"
      failed=$((failed + 1))
    fi
    i=$((i + 1))
  done
  if [ "$action" = cleanup ]; then
    [ "$failed" -gt 0 ] || { info "Удалять нечего."; return 0; }
    confirm_no "Удалить недоступные записи ($failed шт.) из блока меню?" || return 0
    if [ -s "$tx_hosts_dir/valid" ]; then
      host_entries_apply "$tx_hosts_dir/valid" replace
    else
      host_entries_apply
    fi
  else
    [ -s "$tx_hosts_dir/valid" ] || { error "Нет доступных записей, hosts сохранён."; return 1; }
    awk -F '\t' '!seen[$2,(index($1,":")>0)]++' "$tx_hosts_dir/valid" > "$tx_hosts_dir/selected" || return 1
    host_entries_apply "$tx_hosts_dir/selected" update
  fi
)

menu_update_hosts() {
  local hosts_url="${RAW_BASE}/hosts"
  local tmp sec_file
  local raw_choices c choices
  tmp=$(menu_mktemp hosts) || return 1
  sec_file=$(menu_mktemp hosts-sec) || { rm -f "$tmp"; return 1; }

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
  echo " 77) Проверить HTTPS и очистить недоступные записи меню"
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

  if [ "$raw_choices" = 77 ]; then
    rm -f "$tmp" "$sec_file"
    hosts_checked_apply cleanup
    return $?
  fi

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
    local existing_out existing_cnt
    if ! existing_out=$(hosts_existing_pairs); then
      error "Повреждены маркеры блока nfqws-menu в $CONF_BASE_DIR/hosts"
      rm -f "$tmp" "$sec_file"
      return 1
    fi
    existing_cnt=$(printf '%s\n' "$existing_out" | awk 'NF { c++ } END { print c + 0 }')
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
  local selected_all=0 sel_file nums=" " idx_s=1 sec
  sel_file=$(menu_mktemp hosts-sel) || { rm -f "$tmp" "$sec_file"; return 1; }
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

  local pairs_uniq
  pairs_uniq=$(menu_mktemp hosts-uniq) || { rm -f "$tmp" "$sec_file" "$sel_file"; return 1; }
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

  hosts_checked_apply update "$pairs_uniq" || { rm -f "$tmp" "$sec_file" "$sel_file" "$pairs_uniq"; return 1; }

  rm -f "$tmp" "$sec_file" "$sel_file" "$pairs_uniq"
  info "Готово."
}
