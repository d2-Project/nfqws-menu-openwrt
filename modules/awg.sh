#!/bin/sh
# shellcheck shell=busybox
# modules/awg.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/awg.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }
AWG_OPENWRT_CHECK_URL="https://raw.githubusercontent.com/2Grey/awg-openwrt/master/amneziawg-check.sh"
AWG_OPENWRT_INSTALL_URL="https://raw.githubusercontent.com/2Grey/awg-openwrt/master/amneziawg-feed-install.sh"

install_awg_openwrt() {
  local extra_arg="$1"
  echo
  info "Установка AmneziaWG (2Grey/awg-openwrt)..."
  if [ -n "$extra_arg" ]; then
    run_remote_sh "$AWG_OPENWRT_INSTALL_URL" 4000 "$extra_arg"
  else
    run_remote_sh "$AWG_OPENWRT_INSTALL_URL" 4000
  fi
  refresh_opkg_cache
  echo
  pause_press_enter
}

check_awg_openwrt() {
  echo
  info "Диагностика AmneziaWG (amneziawg-check.sh)..."
  run_remote_sh "$AWG_OPENWRT_CHECK_URL" 2000
  echo
  pause_press_enter
}

menu_awg_openwrt() {
  local choice kmod_st tools_st proto_st ru_st mod_ver
  while :; do
    echo
    printf '%s\n' "${CYAN}${BOLD}              awg-openwrt (AmneziaWG для OpenWrt)${NC}"
    printf '%s\n' "${DIM}     https://github.com/2Grey/awg-openwrt${NC}"
    echo

    if is_installed "kmod-amneziawg"; then
      kmod_st="${GREEN}установлен${NC} ($(pkg_version "kmod-amneziawg" 2>/dev/null || echo "ok"))"
    else
      kmod_st="${YELLOW}не установлен${NC}"
    fi

    if is_installed "amneziawg-tools"; then
      tools_st="${GREEN}установлен${NC} ($(pkg_version "amneziawg-tools" 2>/dev/null || echo "ok"))"
    else
      tools_st="${YELLOW}не установлен${NC}"
    fi

    if is_installed "luci-proto-amneziawg"; then
      proto_st="${GREEN}установлен${NC} ($(pkg_version "luci-proto-amneziawg" 2>/dev/null || echo "ok"))"
    else
      proto_st="${YELLOW}не установлен${NC}"
    fi

    if is_installed "luci-i18n-amneziawg-ru"; then
      ru_st="${GREEN}установлен${NC}"
    else
      ru_st="${DIM}не установлен${NC}"
    fi

    if [ -d /sys/module/amneziawg ]; then
      mod_ver="загружен"
      [ -r /sys/module/amneziawg/version ] && mod_ver="загружен ($(cat /sys/module/amneziawg/version 2>/dev/null))"
      mod_ver="${GREEN}${mod_ver} (⚡)${NC}"
    else
      mod_ver="${DIM}не загружен${NC}"
    fi

    printf '  Ядро (kmod-amneziawg):        %b\n' "$kmod_st"
    printf '  Утилиты (amneziawg-tools):    %b\n' "$tools_st"
    printf '  Протокол LuCI:                %b\n' "$proto_st"
    printf '  Русский перевод LuCI:         %b\n' "$ru_st"
    printf '  Модуль в ядре:                %b\n' "$mod_ver"
    echo
    echo "  [1] Установить / обновить AmneziaWG (с русским переводом LuCI)"
    echo "  [2] Установить / обновить AmneziaWG (без перевода)"
    echo "  [3] Диагностика системы (amneziawg-check.sh)"
    echo "  [4] Статус интерфейсов (awg show)"
    echo "  [8] Удалить AmneziaWG (пакеты и репозиторий)"
    echo "  [0] Назад"
    echo
    ask "Ваш выбор [0]: "
    read_menu choice || return 0
    case "$choice" in
      1) install_awg_openwrt "-r" ;;
      2) install_awg_openwrt ;;
      3) check_awg_openwrt ;;
      4)
        echo
        if command -v awg >/dev/null 2>&1; then
          info "Вывод 'awg show':"
          awg show || true
        else
          warn "Утилита 'awg' не найдена (пакет amneziawg-tools не установлен)."
        fi
        echo
        pause_press_enter
        ;;
      8)
        if confirm_no "Удалить AmneziaWG (пакеты kmod-amneziawg, amneziawg-tools, luci-proto-amneziawg и фид)?"; then
          remove_awg_openwrt
          pause_press_enter
        fi
        ;;
      0|"") return 0 ;;
      *) warn "Неверный выбор" ;;
    esac
  done
}

remove_awg_openwrt() {
  pkg_remove luci-i18n-amneziawg-ru luci-proto-amneziawg luci-app-amneziawg amneziawg-tools kmod-amneziawg 2>/dev/null || true
  if [ -f /etc/opkg/customfeeds.conf ]; then
    _sed_inplace_atomic '\|^[[:space:]]*src/gz[[:space:]][[:space:]]*awg[[:space:]]|d; \|2grey\.github\.io/awg-openwrt|d; \|slava-shchipunov\.github\.io/awg-openwrt|d' /etc/opkg/customfeeds.conf || true
  fi
  if [ -f /etc/apk/repositories.d/customfeeds.list ]; then
    _sed_inplace_atomic '\|2grey\.github\.io/awg-openwrt|d; \|slava-shchipunov\.github\.io/awg-openwrt|d' /etc/apk/repositories.d/customfeeds.list || true
  fi
  rm -f /etc/apk/keys/awg-openwrt-feed.pem /tmp/awg-openwrt-feed.* 2>/dev/null || true
  refresh_opkg_cache
  info "AmneziaWG удалён."
}
