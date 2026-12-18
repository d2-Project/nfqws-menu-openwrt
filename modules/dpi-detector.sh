#!/bin/sh
# shellcheck shell=busybox
# modules/dpi-detector.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/dpi-detector.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

cleanup_dpi_detector_dupes() {
  local bin primary="" f
  bin=$(dpi_detector_bin)
  if [ -x "$bin" ]; then
    primary="$bin"
  elif command -v dpi-detector >/dev/null 2>&1; then
    primary=$(command -v dpi-detector)
  fi
  [ -z "$primary" ] && return 0
  for f in /tmp/dpi-detector ${HOME:+$HOME/dpi-detector} /tmp/dpi-detector*; do
    [ -f "$f" ] || continue
    [ "$f" = "$primary" ] && continue
    rm -f "$f" && info "  удалён дубликат: $f"
  done
}

menu_dpi_detector() {
  _dpi_detector_promote || true
  local bin
  bin=$(dpi_detector_bin)

  if [ -x "$bin" ]; then
    echo
    info "Открываем: 10. dpi-detector"
    info "Локально: $bin"
    printf '%s\n' "================================================"
    cleanup_dpi_detector_dupes
    if [ -c /dev/tty ] && ( : < /dev/tty ) 2>/dev/null; then
      "$bin" </dev/tty
    else
      "$bin"
    fi
    return 0
  fi

  export DPI_INSTALL_DIR="/usr/bin"
  run_menu_remote_sh "10" "dpi-detector" "$DPI_DETECTOR_INSTALL_URL" || return 1

  _dpi_detector_promote || true
  bin=$(dpi_detector_bin)

  echo
  info "Очистка дубликатов dpi-detector (/tmp)..."
  cleanup_dpi_detector_dupes
  if [ -x "$bin" ]; then
    info "Запуск $bin ..."
    if [ -c /dev/tty ] && ( : < /dev/tty ) 2>/dev/null; then
      "$bin" </dev/tty
    else
      "$bin"
    fi
  else
    warn "Бинарник $bin не найден — запуск пропущен."
  fi
}

remove_dpi_detector() {
  local paths f found=0
  paths="$(dpi_detector_bin) /usr/bin/dpi-detector /usr/local/bin/dpi-detector /tmp/dpi-detector"
  [ -n "$HOME" ] && paths="$paths $HOME/dpi-detector"
  for f in $paths; do
    [ -f "$f" ] && rm -f "$f" && info "  удалён: $f" && found=1
  done
  f=$(command -v dpi-detector 2>/dev/null || true)
  [ -n "$f" ] && [ -f "$f" ] && rm -f "$f" && info "  удалён: $f" && found=1
  if [ "$found" -eq 0 ]; then
    warn "dpi-detector не найден."
  else
    info "dpi-detector удалён."
  fi
}
