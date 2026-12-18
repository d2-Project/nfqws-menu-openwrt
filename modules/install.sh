#!/bin/sh
# shellcheck shell=busybox
# modules/install.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/install.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# ---------------------------------------------------------------------------
# 1–2. Установка пакетов
# ---------------------------------------------------------------------------
install_deps() {
  info "Установка зависимостей..."
  pkg_update && pkg_install ca-certificates curl || return 1
  if [ "$(pkg_backend)" = opkg ]; then
    pkg_install wget-ssl 2>/dev/null || warn "wget-ssl недоступен, используем curl"
  fi
}

ask_web_install() {
  echo
  if confirm_no "Установить веб-интерфейс nfqws-keenetic-web?"; then
    install_web
  fi
}

# Pre-fetch replacement and recovery packages before touching an installed version.
stage_package() (
  name="$1" dir="$2" version="${3:-}"
  mkdir -p "$dir" && cd "$dir" || return 1
  if [ "$(pkg_backend)" = apk ]; then
    apk fetch "$name${version:+=}${version}" >&2 || return 1
    set -- ./*.apk
  else
    opkg download "$name" >&2 || return 1
    set -- ./*.ipk
    if [ -n "$version" ]; then
      case "$1" in
        "./${name}_${version}_"*.ipk) ;;
        *) error "Нет пакета $name версии $version для восстановления"; return 1 ;;
      esac
    fi
  fi
  [ "$#" = 1 ] && [ -s "$1" ] || return 1
  printf '%s/%s\n' "$dir" "${1#./}"
)

restore_install() {
  trap '' HUP INT TERM
  local failed=0
  refresh_opkg_cache
  if [ -n "$tx_old_archive" ] && ! is_installed "$tx_other"; then
    if is_installed "$tx_pkg"; then pkg_remove "$tx_pkg" || failed=1; fi
    pkg_install "$tx_old_archive" || failed=1
  fi
  if [ -n "$tx_web_archive" ] && ! is_installed nfqws-keenetic-web; then
    pkg_install "$tx_web_archive" || failed=1
  fi
  if [ -f "$tx_work/conf" ]; then
    cp -p "$tx_work/conf" "$tx_conf.new.$$" && mv -f "$tx_conf.new.$$" "$tx_conf" || failed=1
  fi
  if [ "$tx_active" = 1 ]; then service_restart "$tx_init" || failed=1; fi
  if [ "$failed" = 1 ]; then
    error "Восстановление не завершено. Файлы сохранены в $tx_work"
    return 1
  fi
  rm -rf "$tx_work"
}

# ash can discard function locals before EXIT. Keep cleanup state in this subshell.
install_core() (
  tx_pkg="$1" archive="${2:-}"
  tx_old_archive="" tx_web_archive="" tx_active=0 switching=0
  case "$tx_pkg" in
    nfqws-keenetic) tx_other=nfqws2-keenetic; old_ver=2; current=1 ;;
    nfqws2-keenetic) tx_other=nfqws-keenetic; old_ver=1; current=2 ;;
    *) return 1 ;;
  esac
  if is_installed "$tx_other"; then
    confirm_no "Удалить $tx_other и его веб-интерфейс для установки $tx_pkg?" || return 1
    switching=1
  else
    old_ver="$current"
  fi
  tx_work=$(mktemp -d /tmp/nfqws-install.XXXXXX) || return 1
  trap 'rm -rf "$tx_work"' EXIT
  trap 'exit 1' HUP INT TERM
  if [ "$switching" = 1 ]; then
    if [ -z "$archive" ]; then
      archive=$(stage_package "$tx_pkg" "$tx_work/new") || return 1
    fi
    tx_old_archive=$(stage_package "$tx_other" "$tx_work/old" "$(pkg_version "$tx_other")") || return 1
    if is_installed nfqws-keenetic-web; then
      tx_web_archive=$(stage_package nfqws-keenetic-web "$tx_work/web" "$(pkg_version nfqws-keenetic-web)") || return 1
    fi
  fi
  tx_init=$(nfqws_init_path "$old_ver")
  tx_conf=$(nfqws_conf_path "$old_ver")
  proc=nfqws
  [ "$old_ver" != 2 ] || proc=nfqws2
  if [ -f "$tx_conf" ]; then cp -p "$tx_conf" "$tx_work/conf" || return 1; fi
  if [ -x "$tx_init" ] && { "$tx_init" running >/dev/null 2>&1 || pidof "$proc" >/dev/null 2>&1; }; then
    tx_active=1
  fi
  trap 'restore_install' EXIT
  if [ "$switching" = 1 ]; then
    [ "$tx_active" = 0 ] || "$tx_init" stop || return 1
    if [ -n "$tx_web_archive" ]; then pkg_remove nfqws-keenetic-web || return 1; fi
    pkg_remove "$tx_other" || return 1
    refresh_opkg_cache
    if is_installed "$tx_other"; then return 1; fi
  fi
  if [ -n "${2:-}" ]; then
    pkg_install_file "$archive" || return 1
  else
    pkg_install "${archive:-$tx_pkg}" || return 1
  fi
  refresh_opkg_cache
  is_installed "$tx_pkg" || return 1
  if [ "$tx_active" = 1 ]; then service_restart "$(nfqws_init_path "$current")" || return 1; fi
  trap - EXIT HUP INT TERM
  rm -rf "$tx_work"
)

install_nfqws() {
  local pkg="$1"
  need_arch && install_deps && ensure_openwrt_feed_key "$pkg" &&
    ensure_opkg_repo "$pkg" "$(nfqws_feed_url "$pkg")" || return 1
  install_core "$pkg" || { refresh_opkg_cache; error "Не удалось установить $pkg"; return 1; }
  refresh_opkg_cache
  info "$pkg установлен."
  ask_web_install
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

  local rc=0
  case "$pkg" in
    nfqws-keenetic|nfqws2-keenetic) install_core "$pkg" "$dest" || rc=1 ;;
    *) pkg_install_file "$dest" || rc=1 ;;
  esac
  if [ "$rc" != 0 ]; then
    error "Ошибка установки $fn"
    rm -f "$dest"
    refresh_opkg_cache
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
  local choice rc=0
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
    read_menu choice || return "$rc"
    case "$choice" in
      1) install_package_direct "nfqws-keenetic" || rc=1 ;;
      2) install_package_direct "nfqws2-keenetic" || rc=1 ;;
      3) install_package_direct "nfqws-keenetic-web" || rc=1 ;;
      0|"") return "$rc" ;;
      *) warn "${LBL_INVALID}"; rc=1 ;;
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
    1) install_nfqws nfqws-keenetic ;;
    2) install_nfqws nfqws2-keenetic ;;
    3) install_web ;;
    4) menu_install_ipk_direct ;;
    0|"") return ;;
    *) warn "${LBL_INVALID}" ;;
  esac
}

install_web() {
  info "Установка nfqws-keenetic-web..."
  install_deps || return 1
  ensure_openwrt_feed_key "nfqws-keenetic-web" || return 1
  ensure_opkg_repo "nfqws-keenetic-web" "$(nfqws_feed_url nfqws-keenetic-web)" || return 1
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
