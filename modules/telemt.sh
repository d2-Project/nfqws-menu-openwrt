#!/bin/sh
# shellcheck shell=busybox
# modules/telemt.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/telemt.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# ---------------------------------------------------------------------------
# 13. luci-app-telemt — LuCI Web UI + core daemon (Medvedolog/luci-app-telemt)
# ---------------------------------------------------------------------------
LUCI_TELEMT_REPO="Medvedolog/luci-app-telemt"
LUCI_TELEMT_VER="3.5.8"
TELEMT_OWRT_REPO="Medvedolog/telemt_owrt"
TELEMT_OWRT_TAG="3.5.8-2"
TELEMT_OWRT_VER="3.5.8-r2"

_telemt_detect_core_arch() {
  [ -z "$ARCH" ] && detect_arch
  local raw="${DISTRIB_ARCH_VAL:-$ARCH_RAW}"
  case "$ARCH" in
    aarch64)
      case "$raw" in
        *cortex-a53*) echo "aarch64_cortex-a53" ;;
        *)            echo "aarch64_generic" ;;
      esac
      ;;
    x86_64)
      echo "x86_64"
      ;;
    *)
      echo ""
      ;;
  esac
}

install_luci_telemt() {
  local core_arch sel_arch="" core_fn core_url luci_fn luci_url
  local dest_core dest_luci backend ext="ipk" arch_choice

  backend=$(pkg_backend)
  [ "$backend" = "apk" ] && ext="apk"
  core_arch=$(_telemt_detect_core_arch)

  echo
  info "Подготовка к установке luci-app-telemt..."
  printf '%s\n' "  Пакетный менеджер: ${backend}"
  printf '%s\n' "  Архитектура роутера: ${ARCH:-unknown} (${DISTRIB_ARCH_VAL:-$ARCH_RAW})"
  echo

  if [ -n "$core_arch" ]; then
    info "Автоопределение архитектуры ядра: ${core_arch}"
    echo "  1) ${core_arch} (рекомендуется)"
    echo "  2) aarch64_cortex-a53"
    echo "  3) aarch64_generic"
    echo "  4) x86_64"
    echo "  5) Только веб-интерфейс luci-app-telemt (без ядра)"
    ask "Выберите вариант [1]: "
    read -r arch_choice
    case "$arch_choice" in
      2) sel_arch="aarch64_cortex-a53" ;;
      3) sel_arch="aarch64_generic" ;;
      4) sel_arch="x86_64" ;;
      5) sel_arch="" ;;
      1|"") sel_arch="$core_arch" ;;
      *) warn "Неверный выбор, используется ${core_arch}"; sel_arch="$core_arch" ;;
    esac
  else
    warn "Официальные прекомпилированные пакеты telemt_owrt собраны под aarch64 и x86_64."
    warn "Для архитектуры ${ARCH:-unknown} ядро telemt потребуется собрать или установить отдельно."
    if ! confirm_yes "Продолжить установку веб-интерфейса luci-app-telemt?"; then
      return 0
    fi
    sel_arch=""
  fi

  # 1. Установка ядра telemt (если выбрана архитектура)
  if [ -n "$sel_arch" ]; then
    if [ "$backend" = "apk" ]; then
      core_fn="telemt-${TELEMT_OWRT_VER}_${sel_arch}.apk"
    else
      core_fn="telemt_${TELEMT_OWRT_VER}_${sel_arch}.ipk"
    fi
    core_url="https://github.com/${TELEMT_OWRT_REPO}/releases/download/${TELEMT_OWRT_TAG}/${core_fn}"
    dest_core=$(menu_mktemp telemt-core) || return 1
    mv -f "$dest_core" "${dest_core}.${ext}" 2>/dev/null || true
    dest_core="${dest_core}.${ext}"

    info "Скачивание ядра telemt (${core_fn})..."
    rm -f "$dest_core"
    if ! download_file "$core_url" "$dest_core" progress; then
      error "Не удалось скачать ядро telemt (${core_fn})."
      rm -f "$dest_core"
      return 1
    fi

    info "Установка пакета ядра ${core_fn}..."
    if ! pkg_install_file "$dest_core"; then
      warn "Ошибка при установке пакета ядра ${core_fn}."
    fi
    rm -f "$dest_core"
  fi

  # 2. Установка зависимостей LuCI
  info "Установка зависимостей (luci-base, luci-compat, ca-bundle, qrencode)..."
  pkg_install luci-base luci-compat ca-bundle qrencode 2>/dev/null || true

  # 3. Установка luci-app-telemt
  if [ "$backend" = "apk" ]; then
    luci_fn="luci-app-telemt-${LUCI_TELEMT_VER}-r1.apk"
  else
    luci_fn="luci-app-telemt_${LUCI_TELEMT_VER}-r1_all.ipk"
  fi
  luci_url="https://github.com/${LUCI_TELEMT_REPO}/releases/download/${LUCI_TELEMT_VER}/${luci_fn}"
  dest_luci=$(menu_mktemp telemt-luci) || return 1
  mv -f "$dest_luci" "${dest_luci}.${ext}" 2>/dev/null || true
  dest_luci="${dest_luci}.${ext}"

  info "Скачивание веб-интерфейса ${luci_fn}..."
  rm -f "$dest_luci"
  if ! download_file "$luci_url" "$dest_luci" progress; then
    # Fallback на стабильную версию 3.4.0
    warn "Попытка загрузки версии 3.4.0..."
    if [ "$backend" = "apk" ]; then
      luci_fn="luci-app-telemt_3.4.0_noarch.apk"
    else
      luci_fn="luci-app-telemt_3.4.0_all.ipk"
    fi
    luci_url="https://github.com/${LUCI_TELEMT_REPO}/releases/download/3.4.0/${luci_fn}"
    if ! download_file "$luci_url" "$dest_luci" progress; then
      error "Не удалось скачать luci-app-telemt."
      rm -f "$dest_luci"
      return 1
    fi
  fi

  info "Установка пакета ${luci_fn}..."
  if ! pkg_install_file "$dest_luci"; then
    error "Не удалось установить ${luci_fn}."
    rm -f "$dest_luci"
    return 1
  fi
  rm -f "$dest_luci"

  # Очистка кешей LuCI
  rm -rf /tmp/luci-indexcache /tmp/luci-modulecache 2>/dev/null || true
  refresh_opkg_cache

  # Включение автозапуска сервиса procd
  if [ -x /etc/init.d/telemt ]; then
    /etc/init.d/telemt enable 2>/dev/null || true
  fi

  echo
  info "Установка luci-app-telemt успешно завершена!"
  local lan_ip; lan_ip=$(get_lan_ip)
  printf '%s\n' "  Веб-интерфейс доступен в LuCI:"
  printf '%s\n' "  ${GREEN}${BOLD}http://${lan_ip}/cgi-bin/luci/admin/services/telemt${NC}"
  echo

  if [ -x /etc/init.d/telemt ]; then
    if confirm_yes "Запустить сервис telemt прямо сейчас?"; then
      /etc/init.d/telemt restart
    fi
  fi
  return 0
}

remove_telemt() {
  echo
  info "Удаление luci-app-telemt и telemt..."
  if [ -x /etc/init.d/telemt ]; then
    /etc/init.d/telemt stop 2>/dev/null || true
    /etc/init.d/telemt disable 2>/dev/null || true
  fi
  pkg_remove luci-app-telemt telemt 2>/dev/null || true
  rm -f /usr/bin/telemt /etc/init.d/telemt
  rm -rf /tmp/etc/telemt.toml /tmp/telemt* /tmp/luci-app-telemt*
  rm -rf /tmp/luci-indexcache /tmp/luci-modulecache 2>/dev/null || true
  if [ -f /etc/config/telemt ]; then
    if confirm_no "Удалить конфигурацию и секреты (/etc/config/telemt)?"; then
      rm -f /etc/config/telemt
      info "Конфигурация /etc/config/telemt удалена."
    else
      info "Конфигурация сохранена в /etc/config/telemt."
    fi
  fi
  refresh_opkg_cache
  info "luci-app-telemt и telemt удалены."
}

telemt_show_info() {
  echo
  printf '%s\n' "${CYAN}${BOLD}Параметры сервиса telemt (из UCI /etc/config/telemt):${NC}"
  if ! [ -f /etc/config/telemt ]; then
    warn "Конфигурационный файл /etc/config/telemt не найден."
    return 0
  fi
  local port host secret lan_ip
  port=$(uci get telemt.main.port 2>/dev/null || echo "не задан")
  host=$(uci get telemt.main.mask_host 2>/dev/null || echo "не задан")
  secret=$(uci get telemt.main.secret 2>/dev/null || echo "")
  lan_ip=$(get_lan_ip)

  printf '  Порт:       %s\n' "$port"
  printf '  Маскировка: %s\n' "$host"
  [ -n "$secret" ] && printf '  Секрет:     %s\n' "$secret"
  echo
  printf '%s\n' "  Веб-интерфейс LuCI (настройка, пользователи, QR-коды):"
  printf '%s\n' "  ${GREEN}${BOLD}http://${lan_ip}/cgi-bin/luci/admin/services/telemt${NC}"
}

menu_telemt() {
  local choice lan_ip ver_luci ver_core svc_st
  while :; do
    echo
    printf '%s\n' "${CYAN}${BOLD}              luci-app-telemt (MTProxy для OpenWrt)${NC}"
    printf '%s\n' "${DIM}     LuCI: https://github.com/Medvedolog/luci-app-telemt${NC}"
    printf '%s\n' "${DIM}     Core: https://github.com/Medvedolog/telemt_owrt${NC}"
    echo

    if is_installed "luci-app-telemt"; then
      ver_luci=$(pkg_version "luci-app-telemt")
      printf '  Веб-интерфейс LuCI:  %sустановлен%s (%s)\n' "${GREEN}" "${NC}" "${ver_luci:-ok}"
    else
      printf '  Веб-интерфейс LuCI:  %sне установлен%s\n' "${YELLOW}" "${NC}"
    fi

    if [ -x /usr/bin/telemt ]; then
      ver_core=$(/usr/bin/telemt --version 2>/dev/null | head -n1 | sed -n 's/.*\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p')
      [ -z "$ver_core" ] && ver_core=$(pkg_version "telemt")
      printf '  Ядро telemt:         %sустановлено%s (/usr/bin/telemt %s)\n' "${GREEN}" "${NC}" "${ver_core:-ok}"
    else
      printf '  Ядро telemt:         %sне установлено%s\n' "${YELLOW}" "${NC}"
    fi

    if [ -x /etc/init.d/telemt ]; then
      if proc_running "telemt"; then
        svc_st="${GREEN}запущен (⚡)${NC}"
      else
        svc_st="${RED}остановлен${NC}"
      fi
      printf '  Сервис telemt:       %s\n' "$svc_st"
    fi

    lan_ip=$(get_lan_ip)
    printf '  Ссылка в LuCI:       http://%s/cgi-bin/luci/admin/services/telemt\n' "$lan_ip"
    echo
    echo "  1. Установить / обновить luci-app-telemt и ядро telemt"
    echo "  2. Запустить сервис telemt"
    echo "  3. Перезапустить сервис telemt"
    echo "  4. Остановить сервис telemt"
    echo "  5. Журнал сервиса (logread / telemt)"
    echo "  6. Параметры подключения (UCI)"
    echo "  7. Удалить luci-app-telemt и ядро"
    echo "  0. ${LBL_BACK_ITEM:-Назад}"
    echo
    ask "${LBL_YOUR_CHOICE:-Ваш выбор} [0]: "
    read_menu choice || return 0

    case "$choice" in
      0|"") return 0 ;;
      1) install_luci_telemt ;;
      2)
        if [ -x /etc/init.d/telemt ]; then
          /etc/init.d/telemt start
          info "Команда start отправлена."
        else
          warn "Сервис /etc/init.d/telemt не найден."
        fi
        ;;
      3)
        if [ -x /etc/init.d/telemt ]; then
          /etc/init.d/telemt restart
          info "Команда restart отправлена."
        else
          warn "Сервис /etc/init.d/telemt не найден."
        fi
        ;;
      4)
        if [ -x /etc/init.d/telemt ]; then
          /etc/init.d/telemt stop
          info "Сервис telemt остановлен."
        else
          warn "Сервис /etc/init.d/telemt не найден."
        fi
        ;;
      5)
        echo
        info "Последние записи журнала telemt:"
        if command -v logread >/dev/null 2>&1; then
          logread -e telemt | tail -n 25
        else
          cat /var/log/telemt.log 2>/dev/null | tail -n 25 || warn "Логи не найдены."
        fi
        ;;
      6) telemt_show_info ;;
      7)
        if confirm_yes "Точно удалить luci-app-telemt и ядро telemt?"; then
          remove_telemt
        fi
        ;;
      *) warn "${LBL_INVALID:-Неверный выбор}" ;;
    esac
  done
}
