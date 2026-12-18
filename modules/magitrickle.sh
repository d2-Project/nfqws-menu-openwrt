#!/bin/sh
# shellcheck shell=busybox
# modules/magitrickle.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/magitrickle.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

menu_magitrickle() {
  echo
  info "MagiTrickle"
  refresh_opkg_cache

  local mag_init="/etc/init.d/magitrickle"

  if is_installed "magitrickle"; then
    info "Пакет установлен — обновление..."
    pkg_update
    pkg_install magitrickle
    if [ -x "$mag_init" ]; then
      "$mag_init" restart
      info "Сервис перезапущен: $mag_init restart"
    else
      warn "Init-скрипт $mag_init не найден."
    fi
    info "Обновление завершено."
  else
    info "Пакет не установлен — установка..."
    confirm_yes "Добавить репозиторий MagiTrickle и установить пакет?" || { info "Отменено."; return 0; }
    if ! run_remote_sh "http://bin.magitrickle.dev/packages/add_repo.sh" 500; then
      error "Не удалось выполнить установщик репозитория MagiTrickle."
      return 1
    fi
    pkg_update
    pkg_install magitrickle
    if [ -x "$mag_init" ]; then
      "$mag_init" start
      info "Сервис запущен: $mag_init start"
    else
      warn "Init-скрипт $mag_init не найден."
    fi
    info "Установка завершена."
  fi

  echo
  printf '%s\n' "${BOLD}Управление сервисом${NC}"
  cat << EOF
$mag_init (start | stop | restart | status)
EOF
}

remove_magitrickle() {
  local mag_init="/etc/init.d/magitrickle"
  if is_installed "magitrickle"; then
    [ -x "$mag_init" ] && "$mag_init" stop 2>/dev/null || true
    pkg_remove magitrickle 2>/dev/null || true
    info "magitrickle удалён."
  else
    warn "magitrickle не установлен."
  fi
  # репозиторий пишет add_repo.sh — имя файла нам неизвестно, ищем по подстроке
  local repo_files="" f rc="$OPKG_CONF_DIR"
  [ "$(pkg_backend)" = "apk" ] && rc="$APK_REPO_DIR"
  for f in "$rc"/*magitrickle*; do
    if [ -f "$f" ]; then
      repo_files="$repo_files
$f"
    fi
  done
  [ -n "$repo_files" ] || return 0
  echo
  while IFS= read -r f || [ -n "$f" ]; do
    [ -n "$f" ] && printf '%s\n' "  ${DIM}$f${NC}"
  done <<EOF
$repo_files
EOF
  if confirm_no "Удалить репозиторий MagiTrickle?"; then
    while IFS= read -r f || [ -n "$f" ]; do
      if [ -f "$f" ]; then
        rm -f "$f" && info "  удалён: $f"
      fi
    done <<EOF
$repo_files
EOF
  else
    info "Репозиторий MagiTrickle оставлен."
  fi
}
