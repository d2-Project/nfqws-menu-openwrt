#!/bin/sh
# modules/install.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/install.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# ---------------------------------------------------------------------------
# 1–2. Установка пакетов
# ---------------------------------------------------------------------------
install_deps() {
  info "Установка зависимостей..."
  pkg_update
  pkg_install ca-certificates curl 2>/dev/null || {
    pkg_install ca-certificates 2>/dev/null || true
    pkg_install curl 2>/dev/null || true
  }
  if [ "$(pkg_backend)" = "opkg" ]; then
    pkg_install wget-ssl 2>/dev/null || true
    pkg_remove wget-nossl 2>/dev/null || true
  fi
}

ask_web_install() {
  echo
  if confirm_no "Установить веб-интерфейс nfqws-keenetic-web?"; then
    install_web
  fi
}

# Конфликт пакетов nfqws-keenetic ↔ nfqws2-keenetic: ставить вместе нельзя.
# $1 = версия, которую ОСТАВЛЯЕМ (1|2) — противоположная удаляется вместе с web.
# 0 = конфликта нет или устранён; 1 = пользователь отказался (вызов отменяет установку).
resolve_nfqws_conflict() {
  local keep="$1" other other_pkg
  [ "$keep" = "1" ] && { other=2; other_pkg="nfqws2-keenetic"; } || { other=1; other_pkg="nfqws-keenetic"; }
  is_installed "$other_pkg" || return 0
  warn "Обнаружен ${other_pkg}. Пакеты конфликтуют — ставить вместе нельзя."
  if ! confirm_no "Удалить ${other_pkg} (и веб-интерфейс)?"; then
    warn "Установка отменена (${other_pkg} остаётся)."
    return 1
  fi
  _stop_nfqws_hard "$other"
  pkg_remove nfqws-keenetic-web "$other_pkg" 2>/dev/null || true
  _stop_nfqws_hard "$other"
  refresh_opkg_cache
  return 0
}

install_nfqws1() {
  need_arch || return 1
  info "Установка nfqws-keenetic (версия 1)..."
  resolve_nfqws_conflict 1 || return 1
  install_deps
  ensure_openwrt_feed_key "nfqws-keenetic" || return 1
  ensure_opkg_repo "nfqws-keenetic" "$(nfqws_feed_url nfqws-keenetic)"
  if pkg_install nfqws-keenetic; then
    refresh_opkg_cache
    if is_installed "nfqws-keenetic"; then
      info "nfqws-keenetic установлен."
      ask_web_install
    else
      error "opkg не сообщил об ошибке, но пакет nfqws-keenetic не установлен."
      return 1
    fi
  else
    error "Не удалось установить nfqws-keenetic (конфликт или ошибка opkg)."
    return 1
  fi
}

install_nfqws2() {
  need_arch || return 1
  info "Установка nfqws2-keenetic (версия 2)..."
  resolve_nfqws_conflict 2 || return 1
  install_deps
  ensure_openwrt_feed_key "nfqws2-keenetic" || return 1
  ensure_opkg_repo "nfqws2-keenetic" "$(nfqws_feed_url nfqws2-keenetic)"
  if pkg_install nfqws2-keenetic; then
    refresh_opkg_cache
    if is_installed "nfqws2-keenetic"; then
      info "nfqws2-keenetic установлен."
      ask_web_install
    else
      error "opkg не сообщил об ошибке, но пакет nfqws2-keenetic не установлен."
      return 1
    fi
  else
    error "Не удалось установить nfqws2-keenetic (конфликт или ошибка opkg)."
    return 1
  fi
}

# Прямая установка .ipk / .apk из GitHub Releases (обход блокировок фидов)
install_package_direct() {
  local pkg="$1" ver repo fn ext backend dest dl_ok=0 cand u url1 url2 url3 url4
  need_arch || return 1
  backend=$(pkg_backend)
  ext="ipk"
  [ "$backend" = "apk" ] && ext="apk"

  case "$pkg" in
    nfqws-keenetic)
      repo="nfqws/nfqws-keenetic"
      ;;
    nfqws2-keenetic)
      repo="nfqws/nfqws2-keenetic"
      ;;
    nfqws-keenetic-web)
      repo="nfqws/nfqws-keenetic-web"
      ;;
    *)
      error "Неизвестный пакет: $pkg"
      return 1
      ;;
  esac

  echo
  info "Запрос актуальной версии ${pkg} через зеркала..."
  ver=$(fetch_pkg_version_file "$repo" 2>/dev/null || true)
  if [ -z "$ver" ]; then
    case "$pkg" in
      nfqws-keenetic)     ver="2.11.4" ;;
      nfqws2-keenetic)    ver="1.3.1" ;;
      nfqws-keenetic-web) ver="3.0.24" ;;
    esac
    warn "Не удалось получить версию из сети, используется базовая: ${ver}"
  else
    info "Актуальная версия: ${ver}"
  fi

  local min_sz=100000 fn_alt fn_list
  [ "$pkg" = "nfqws-keenetic-web" ] && min_sz=10000

  fn="${pkg}_${ver#v}_all_openwrt.${ext}"
  dest="/tmp/nfqws-pkg-${pkg}-$$.${ext}"
  rm -f "$dest"

  info "Скачивание пакета ${fn}..."
  if [ "$ext" = "apk" ]; then
    fn_alt="${pkg}-${ver#v}_noarch.${ext}"
    fn_list="$fn $fn_alt ${pkg}-${ver#v}.${ext}"
  else
    fn_list="$fn"
  fi

  for cand in $fn_list; do
    url1="https://ghproxy.net/https://github.com/${repo}/releases/download/v${ver#v}/${cand}"
    url2="https://github.com/${repo}/releases/download/v${ver#v}/${cand}"
    url3="https://nfqws.github.io/${pkg}/openwrt/${cand}"
    url4="https://nfqws.github.io/${pkg}/openwrt/${pkg}_${ver#v}_all.${ext}"
    for u in "$url1" "$url2" "$url3" "$url4"; do
      if download_file "$u" "$dest" progress "min=${min_sz}"; then
        dl_ok=1
        break 2
      fi
    done
  done

  if [ "$dl_ok" -ne 1 ] || [ ! -f "$dest" ]; then
    error "Не удалось скачать пакет ${fn} ни с одного зеркала."
    rm -f "$dest"
    return 1
  fi

  case "$pkg" in
    nfqws-keenetic)
      resolve_nfqws_conflict 1 || { rm -f "$dest"; return 1; }
      ;;
    nfqws2-keenetic)
      resolve_nfqws_conflict 2 || { rm -f "$dest"; return 1; }
      ;;
  esac

  # Остановка сервиса перед обновлением бинарника
  case "$pkg" in
    nfqws2-keenetic) _stop_nfqws_hard 2 ;;
    nfqws-keenetic)  _stop_nfqws_hard 1 ;;
  esac

  info "Установка ${fn}..."
  if ! pkg_install_file "$dest"; then
    error "Ошибка установки пакета ${fn}."
    rm -f "$dest"
    return 1
  fi
  rm -f "$dest"
  refresh_opkg_cache

  info "Пакет ${pkg} успешно установлен!"
  case "$pkg" in
    nfqws-keenetic|nfqws2-keenetic)
      ask_web_install
      ;;
    nfqws-keenetic-web)
      info "Веб-интерфейс установлен."
      info "Адрес: http://$(get_lan_ip):90"
      info "Логин/пароль — учётные данные root-пользователя роутера"
      ;;
  esac
  return 0
}

menu_install_ipk_direct() {
  local choice
  while true; do
    echo
    printf '%s\n' "${BOLD}── ${LBL_INSTALL_DIRECT:-Прямая установка .ipk / .apk} ──${NC}"
    printf '%s\n' "${DIM}Скачивание standalone-пакетов с релизов GitHub / ghproxy.${NC}"
    printf '%s%s%s\n' "${DIM}Формат пакета для текущей системы: " "$(pkg_backend)" "${NC}"
    echo
    printf "  %s1)%s  nfqws-keenetic (версия 1)\n" "$GREEN" "$NC"
    printf "  %s2)%s  nfqws2-keenetic (версия 2)\n" "$GREEN" "$NC"
    printf "  %s3)%s  nfqws-keenetic-web (веб-интерфейс)\n" "$GREEN" "$NC"
    printf "  %s0)%s  ${LBL_BACK_ITEM}\n" "$DIM" "$NC"
    ask "${LBL_YOUR_CHOICE} [0]: "
    read_menu choice
    case "$choice" in
      1) install_package_direct "nfqws-keenetic" ;;
      2) install_package_direct "nfqws2-keenetic" ;;
      3) install_package_direct "nfqws-keenetic-web" ;;
      0|"") return 0 ;;
      *) warn "${LBL_INVALID}" ;;
    esac
  done
}

menu_install_nfqws() {
  local choice
  echo
  printf '%s\n' "${BOLD}── ${LBL_INSTALL_TITLE} ──${NC}"
  printf "  %s1)%s  nfqws-keenetic\n" "$GREEN" "$NC"
  printf "  %s2)%s  nfqws2-keenetic\n" "$GREEN" "$NC"
  printf "  %s3)%s  nfqws-keenetic-web\n" "$GREEN" "$NC"
  printf "  %s4)%s  ${LBL_INSTALL_DIRECT}\n" "$GREEN" "$NC"
  printf "  %s0)%s  ${LBL_BACK_ITEM}\n" "$DIM" "$NC"
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu choice
  case "$choice" in
    1) install_nfqws1 ;;
    2) install_nfqws2 ;;
    3) install_web ;;
    4) menu_install_ipk_direct ;;
    0|"") return ;;
    *) warn "${LBL_INVALID}" ;;
  esac
}

install_web() {
  info "Установка nfqws-keenetic-web..."
  install_deps
  ensure_openwrt_feed_key "nfqws-keenetic-web" || return 1
  ensure_opkg_repo "nfqws-keenetic-web" "$(nfqws_feed_url nfqws-keenetic-web)"
  if pkg_install nfqws-keenetic-web; then
    refresh_opkg_cache
    if is_installed "nfqws-keenetic-web"; then
      info "Веб-интерфейс установлен."
      info "Адрес: http://$(get_lan_ip):90"
      info "Логин/пароль — учётные данные root-пользователя роутера"
      info "Авторизацию можно отключить: ${CONF_BASE_DIR}/nfqws_web.conf → enabled = false"
      return 0
    fi
    error "pkg_install не сообщил об ошибке, но пакет nfqws-keenetic-web не установлен."
    return 1
  fi
  error "Не удалось установить nfqws-keenetic-web."
  return 1
}
