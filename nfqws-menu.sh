#!/bin/sh
# shellcheck shell=busybox
# nfqws-menu.sh — интерактивное меню установки/управления
# nfqws-keenetic / nfqws2-keenetic / nfqws-keenetic-web для OpenWrt
# Форк: https://github.com/d2-Project/nfqws-menu-openwrt (адаптация nfqws-menu под OpenWrt)
# Апстрим: https://github.com/rndnaame/nfqws-menu
#
# Версионирование (MAJOR.MINOR.PATCH):
#   PATCH (+0.0.1) — небольшие правки
#   MINOR (+0.1.0) — средние изменения
#   MAJOR (+1.0.0) — критические изменения

set -e
trap '' USR1 2>/dev/null || true

SCRIPT_VERSION="0.3.7"

RAW_BASE="https://raw.githubusercontent.com/d2-Project/nfqws-menu-openwrt/main"

# Туннели для fallback-скачивания, если основной канал недоступен (DPI и т.п.)
# Порядок = приоритет. opkgtun0 / opgktun0 — резервные туннельные интерфейсы.
FALLBACK_IFACES="awg0 t2s0 nwg0 opkgtun0 opgktun0"

# Таймауты скачивания (сек). Чуть выше для сильного DPI, но не слишком —
# чтобы быстрее уходить на fallback/зеркало.
CURL_CONNECT_TIMEOUT=5
CURL_MAX_TIME=25
CURL_MAX_TIME_LARGE=180   # rkn.list ~2 МБ и подобные
WGET_TIMEOUT=20

# Рабочий HTTPS-клиент: curl | wget | "" (после http_client_probe).
# Важно: command -v curl успешен и при битых .so / symbol lookup —
# поэтому проверяем реальный запуск curl --version.
HTTP_CLIENT=""
HTTP_CLIENT_WARNED=0


# ---------------------------------------------------------------------------
# Цвета
# ---------------------------------------------------------------------------
if [ -t 1 ]; then
  ESC=$(printf '\033')
  RED="${ESC}[0;31m"
  GREEN="${ESC}[0;32m"
  YELLOW="${ESC}[1;33m"
  CYAN="${ESC}[0;36m"
  DIM="${ESC}[2m"
  NC="${ESC}[0m"
  BOLD="${ESC}[1m"
else
  RED='' GREEN='' YELLOW='' CYAN='' DIM='' NC='' BOLD=''
fi

# ---------------------------------------------------------------------------
# Платформа и операционная система (OpenWrt / Linux)
# ---------------------------------------------------------------------------
ROUTER_OS=""        # openwrt | generic
ROUTER_OS_NAME=""   # OpenWrt, ImmortalWrt, Linux
ROUTER_OS_VER=""    # 24.10.1, 23.05.5, ...
ROUTER_MODEL=""     # Модель роутера
ROUTER_TITLE=""     # Версия/заголовок для строки меню
ROUTER_FW_TYPE="unknown"   # fw4 (nftables) | fw3 (iptables) | unknown
OS_HAS_NF_QUEUE=""  # 1=модули NFQUEUE есть/загружены, 0=нет, ""=не определено
OS_CHECKED=0
DISTRIB_ARCH_VAL=""
ARCH=""
ARCH_RAW=""
ARCH_SOURCE=""      # opkg | conf | openwrt_release | uname | none | ""
PKG_BACKEND=""
OPKG_CACHE_DIRTY=1
_RKN_CONF_CHANGED=0
GH_RAW_FAILED=0
GH_CDN_PREF=""
FALLBACK_IFACE_PREF=""
TG_WS_PROXY_RS_BIN="/usr/bin/tg-ws-proxy-rs"
# Used by service.sh before tgws.sh is loaded.
# shellcheck disable=SC2034
TG_WS_PROXY_RS_INIT="/etc/init.d/tg-ws-proxy-rs"

CONF_BASE_DIR="/etc"
INIT_BASE_DIR="/etc/init.d"
STATUS_FILE="/usr/lib/opkg/status"
OPKG_CONF_DIR="/etc/opkg"
APK_REPO_DIR="/etc/apk/repositories.d"
APK_KEYS_DIR="/etc/apk/keys"

_strip_cr_quotes() {
  local v="$1" cr
  cr=$(printf '\r')
  v="${v%"$cr"}"
  case "$v" in
    \"*\") v="${v#\"}"; v="${v%\"}" ;;
    \'*\') v="${v#\'}"; v="${v%\'}" ;;
  esac
  printf '%s' "$v"
}

detect_os() {
  [ "$OS_CHECKED" = "1" ] && return 0
  OS_CHECKED=1

  # 1) OpenWrt / ImmortalWrt / forks  2) generic Linux
  # (комментарии между ветками elif ломают парсер busybox ash — не вставлять)
  if [ -f /etc/openwrt_release ] || [ -f /etc/openwrt_version ]; then
    ROUTER_OS="openwrt"
  elif [ -f /etc/os-release ] && grep -qiE 'ID(_LIKE)?=.*(openwrt|immortalwrt)' /etc/os-release 2>/dev/null; then
    ROUTER_OS="openwrt"
  elif command -v uci >/dev/null 2>&1 && [ -d /etc/config ]; then
    ROUTER_OS="openwrt"
  else
    ROUTER_OS="generic"
  fi

  case "$ROUTER_OS" in
    openwrt)
      local id="" release="" rev="" arch="" desc="" k v
      if [ -f /etc/openwrt_release ]; then
        while IFS='=' read -r k v || [ -n "$k" ]; do
          v=$(_strip_cr_quotes "$v")
          case "$k" in
            DISTRIB_ID)          id="$v" ;;
            DISTRIB_RELEASE)     release="$v" ;;
            DISTRIB_REVISION)    rev="$v" ;;
            DISTRIB_ARCH)        arch="$v" ;;
            DISTRIB_DESCRIPTION) desc="$v" ;;
          esac
        done < /etc/openwrt_release
      fi
      ROUTER_OS_NAME="${id:-OpenWrt}"
      ROUTER_OS_VER="${release:-}"
      DISTRIB_ARCH_VAL="${arch:-}"
      if [ -n "$release" ]; then
        ROUTER_TITLE="$ROUTER_OS_NAME $release"
      elif [ -n "$rev" ]; then
        ROUTER_TITLE="$ROUTER_OS_NAME $rev"
      else
        ROUTER_TITLE="$ROUTER_OS_NAME"
      fi

      # Определение модели оборудования в OpenWrt
      if [ -f /tmp/sysinfo/model ]; then
        ROUTER_MODEL=$(tr -d '\r\n' < /tmp/sysinfo/model 2>/dev/null)
      elif [ -f /proc/device-tree/model ]; then
        ROUTER_MODEL=$(tr -d '\0\r\n' < /proc/device-tree/model 2>/dev/null)
      elif command -v ubus >/dev/null 2>&1; then
        ROUTER_MODEL=$(ubus call system board 2>/dev/null | sed -n 's/.*"model"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
      fi
      [ -z "$ROUTER_MODEL" ] && [ -n "$desc" ] && ROUTER_MODEL="$desc"
      [ -z "$ROUTER_MODEL" ] && ROUTER_MODEL="OpenWrt Device"

      # Определение подсистемы фаервола OpenWrt
      if [ -x /sbin/fw4 ] || command -v nft >/dev/null 2>&1; then
        ROUTER_FW_TYPE="fw4"
      elif [ -x /sbin/fw3 ] || command -v iptables >/dev/null 2>&1; then
        ROUTER_FW_TYPE="fw3"
      fi

      # Проверка наличия модулей NFQUEUE: сначала sysfs/procfs (0 форков), затем lsmod/opkg/apk
      if [ -r /proc/net/netfilter/nfnetlink_queue ] || \
         [ -d /sys/module/nft_queue ] || [ -d /sys/module/xt_NFQUEUE ] || \
         [ -d /sys/module/ipt_NFQUEUE ] || [ -d /sys/module/nfnetlink_queue ]; then
        OS_HAS_NF_QUEUE=1
      elif lsmod 2>/dev/null | grep -qE 'nft_queue|xt_NFQUEUE|ipt_NFQUEUE|nfnetlink_queue'; then
        OS_HAS_NF_QUEUE=1
      elif [ -r /usr/lib/opkg/status ] && grep -qE '^Package:[[:space:]]*kmod-(nft-queue|ipt-nfqueue)' /usr/lib/opkg/status 2>/dev/null; then
        OS_HAS_NF_QUEUE=1
      elif command -v apk >/dev/null 2>&1 && apk list --installed 2>/dev/null | grep -qE '^kmod-(nft-queue|ipt-nfqueue)-'; then
        OS_HAS_NF_QUEUE=1
      else
        OS_HAS_NF_QUEUE=0
      fi
      ;;

    generic|*)
      ROUTER_OS="generic"
      ROUTER_OS_NAME="Linux"
      local k v
      if [ -f /etc/os-release ]; then
        while IFS='=' read -r k v || [ -n "$k" ]; do
          v=$(_strip_cr_quotes "$v")
          case "$k" in
            NAME)       [ -n "$v" ] && ROUTER_OS_NAME="$v" ;;
            VERSION_ID) [ -n "$v" ] && ROUTER_OS_VER="$v" ;;
          esac
        done < /etc/os-release
      fi
      ROUTER_TITLE="${ROUTER_OS_NAME}${ROUTER_OS_VER:+ $ROUTER_OS_VER}"
      ROUTER_MODEL=$(cat /sys/devices/virtual/dmi/id/product_name 2>/dev/null || uname -n 2>/dev/null || echo "Linux Device")
      ;;
  esac
  pkg_backend >/dev/null 2>&1 || true
}

# ---------------------------------------------------------------------------
# Язык UI (${CONF_BASE_DIR}/nfqws-menu/nfqws-menu.lang, env NFQWS_MENU_LANG / NFQWS_MENU_UTF8)
# ---------------------------------------------------------------------------
UI_LANG_FILE="${CONF_BASE_DIR}/nfqws-menu/nfqws-menu.lang"
if [ "${NFQWS_MENU_LIB_ONLY:-0}" != 1 ] && [ ! -f "$UI_LANG_FILE" ] && [ -f "${CONF_BASE_DIR}/nfqws-menu.lang" ]; then
  mkdir -p "${CONF_BASE_DIR}/nfqws-menu" 2>/dev/null || true
  mv "${CONF_BASE_DIR}/nfqws-menu.lang" "$UI_LANG_FILE" 2>/dev/null || \
    cp "${CONF_BASE_DIR}/nfqws-menu.lang" "$UI_LANG_FILE" 2>/dev/null || true
fi

ui_detect_default_lang() {
  case "${NFQWS_MENU_LANG:-}" in
    ru|RU|utf8|UTF8) echo "ru"; return ;;
    en|EN|ascii|ASCII) echo "en"; return ;;
  esac
  case "${NFQWS_MENU_UTF8:-}" in
    1|yes|true|on|ON)  echo "ru"; return ;;
    0|no|false|off|OFF) echo "en"; return ;;
  esac
  if [ -r "$UI_LANG_FILE" ]; then
    local _ul="" _cr
    _cr=$(printf '\r')
    IFS= read -r _ul < "$UI_LANG_FILE" 2>/dev/null || _ul=""
    _ul="${_ul%"$_cr"}"
    case "$_ul" in
      *ru*|*RU*) echo "ru"; return ;;
      *en*|*EN*) echo "en"; return ;;
    esac
  fi
  if [ -n "${SSH_CONNECTION:-}" ] || [ -n "${SSH_CLIENT:-}" ] || [ -n "${SSH_TTY:-}" ]; then
    echo "ru"; return
  fi
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) echo "ru"; return ;;
  esac
  echo "en"
}

# Install and list prompts are read by lazy-loaded modules.
# shellcheck disable=SC2034
ui_apply_lang() {
  UI_LANG="$1"
  case "$UI_LANG" in
    ru)
      RUN_MARK=" ⚡"
      UPD_MARK=" ⭡"
      LBL_UPD_LEGEND="⭡ — доступна новая версия"
      LBL_INSTALLED="Установленные компоненты:"
      LBL_NONE="— ничего не установлено —"
      LBL_COMPONENTS="КОМПОНЕНТЫ"
      LBL_STRATEGIES="СТРАТЕГИИ / СПИСКИ"
      LBL_UTILS="УТИЛИТЫ"
      LBL_REMOVE="СЕРВИС"
      LBL_S1="Сжать bin/sbin (UPX)"
      LBL_S2="Сменить / проверить зеркала OpenWrt"
      LBL_S3="Починить базу OPKG (NUL/битый status)"
      LBL_U="Обновить все пакеты"
      LBL_1="Установка NFQWS / NFQWS2"
      LBL_3="Выбор стратегии"
      LBL_4="Обновить IPSet List"
      LBL_5="Загрузить rkn.list (125k+ доменов)"
      LBL_6="Обход блокировки DoT/DoH"
      LBL_7="Смена активных fake:blob"
      LBL_8="Обновление hosts"
      LBL_9="Управление DoT/DoH"
      LBL_17="Задержка flow offload"
      LBL_88="Удаление пакетов"
      LBL_99="Обновить скрипт"
      LBL_00="Выход"
      LBL_PROMPT="Выберите пункт [Enter = выход]: "
      LBL_BACK="Нажмите Enter для возврата в меню..."
      LBL_MODEL="Модель:"
      LBL_LANG="Language: RU"
      LBL_INVALID="Неверный пункт меню"
      LBL_BACK_ITEM="Назад"
      LBL_YOUR_CHOICE="Ваш выбор"
      LBL_INSTALL_TITLE="Установка NFQWS / NFQWS2"
      LBL_INSTALL_DIRECT="Прямая установка .ipk / .apk (обход фида)"
      LBL_IPSET_WARN1="⚠ ОСТОРОЖНО"
      LBL_IPSET_WARN2="Вы собираетесь изменить ipset.list."
      LBL_IPSET_WARN3="Большой список CIDR от Flowseal (33K+) может нагрузить роутер"
      LBL_IPSET_WARN4="и поломать работу отдельных сервисов / сайтов."
      LBL_IPSET_OPT1="Загрузить IPSet от FlowSeal (33K+ CIDR)"
      LBL_IPSET_OPT2="Загрузить стандартный IPSet от nfqws-keenetic"
      ;;
    *)
      UI_LANG="en"
      RUN_MARK=" *"
      UPD_MARK=" ⭡"
      LBL_UPD_LEGEND="⭡ — newer version available"
      LBL_INSTALLED="Installed components:"
      LBL_NONE="(none)"
      LBL_COMPONENTS="COMPONENTS"
      LBL_STRATEGIES="STRATEGIES / LISTS"
      LBL_UTILS="UTILITIES"
      LBL_REMOVE="SERVICE"
      LBL_S1="Compress bin/sbin (UPX)"
      LBL_S2="Switch / test OpenWrt repository mirrors"
      LBL_S3="Repair OPKG database (corrupt/NUL status)"
      LBL_U="Upgrade all packages"
      LBL_1="Install NFQWS / NFQWS2"
      LBL_3="Select strategy"
      LBL_4="Update IPSet list"
      LBL_5="Download rkn.list (125k+ domains)"
      LBL_6="Bypass DoT/DoH blocking"
      LBL_7="Switch active fake:blob"
      LBL_8="Update hosts file"
      LBL_9="Manage DoT/DoH DNS"
      LBL_17="Delay flow offload"
      LBL_88="Remove packages"
      LBL_99="Update this script"
      LBL_00="Exit"
      LBL_PROMPT="Select an option [Enter = exit]: "
      LBL_BACK="Press Enter to return to the menu..."
      LBL_MODEL="Model:"
      LBL_LANG="Language: EN"
      LBL_INVALID="Invalid menu option"
      LBL_BACK_ITEM="Back"
      LBL_YOUR_CHOICE="Your choice"
      LBL_INSTALL_TITLE="Install NFQWS / NFQWS2"
      LBL_INSTALL_DIRECT="Direct install .ipk / .apk (bypass feeds)"
      LBL_IPSET_WARN1="⚠ CAUTION"
      LBL_IPSET_WARN2="You are about to change ipset.list."
      LBL_IPSET_WARN3="A large Flowseal CIDR list (33K+) may load the router"
      LBL_IPSET_WARN4="and break some services / websites."
      LBL_IPSET_OPT1="Download IPSet from FlowSeal (33K+ CIDR)"
      LBL_IPSET_OPT2="Download standard IPSet from nfqws-keenetic"
      ;;
  esac
}

ui_apply_lang "$(ui_detect_default_lang)"

# --- Проверка новых версий: значения по умолчанию --------------------------
# Метки и подпись задаёт ui_apply_lang; здесь — только то, что нужно, если
# отрисовка случится до выбора языка.
: "${UPD_MARK:= ⭡}"
: "${LBL_UPD_LEGEND:=$UPD_MARK - a newer version is available}"
UPD_TTL="${NFQWS_MENU_UPDATE_TTL:-600}"   # 10 мин
UPD_REDRAW=0
UPD_JOB=""
MENU_PID=""
REMOTE_PID=""
UPX_STOPPED=""
STRATEGY_BACKUP=""
STRATEGY_STAGE=""

menu_change_language() {
  if [ "$UI_LANG" = "ru" ]; then
    ui_apply_lang "en"
  else
    ui_apply_lang "ru"
  fi
  mkdir -p "$(dirname "$UI_LANG_FILE")" 2>/dev/null || true
  echo "$UI_LANG" > "$UI_LANG_FILE" 2>/dev/null || true
}

info()  { printf '%s\n' "${GREEN}[+]${NC} $*"; }
warn()  { printf '%s\n' "${YELLOW}[!]${NC} $*"; }
error() { printf '%s\n' "${RED}[x]${NC} $*"; }
ask()   { printf '%s' "${CYAN}[?]${NC} $*"; }

# ---------------------------------------------------------------------------
# Общие хелперы
# ---------------------------------------------------------------------------

# Обычный read (без stty и без /dev/tty — иначе ломается Backspace у SSH-клиентов).
# Использование: read_menu varname
read_menu() {
  read -r "$1"
}

# Сбросить буфер stdin, чтобы «Enter» от установщика не проглатывал следующий read.
drain_stdin() {
  local _ds
  # BusyBox ash supports timed reads.
  # shellcheck disable=SC3045
  while read -r -t 0 _ds 2>/dev/null; do
    read -r _ds 2>/dev/null || break
  done
}

# confirm_yes: Y/n — да по умолчанию. confirm_no: y/N — нет по умолчанию.
confirm_yes() {
  ask "${1:-Continue?} [Y/n]: "
  # Ответ обнуляем перед чтением: если read не получит строки (конец ввода),
  # прежнее значение не должно означать «да» — иначе долгий подбор запускается
  # сам, а на экране при этом «[Y/n]: n».
  local ans=''
  read_menu ans || return 1
  case "$ans" in n|N|н|Н) return 1 ;; esac
  return 0
}

confirm_no() {
  ask "${1:-Continue?} [y/N]: "
  local ans=''
  read_menu ans || return 1
  case "$ans" in y|Y|д|Д) return 0 ;; esac
  return 1
}

pause_press_enter() {
  echo
  ask "${LBL_BACK:-Нажмите Enter для возврата в меню...}"
  read_menu _ || true
}

# Интерфейсы из FALLBACK_IFACES, которые есть в системе и не в состоянии down.
# WireGuard/Amnezia часто дают operstate=unknown — их тоже берём.
list_up_fallback_ifaces() {
  local iface oper up_list=""
  for iface in $FALLBACK_IFACES; do
    [ -d "/sys/class/net/$iface" ] || continue
    IFS= read -r oper < "/sys/class/net/$iface/operstate" 2>/dev/null || oper="down"
    case "$oper" in
      down) continue ;;
    esac
    if [ -n "${FALLBACK_IFACE_PREF:-}" ] && [ "$iface" = "$FALLBACK_IFACE_PREF" ]; then
      printf '%s\n' "$iface"
    else
      up_list="${up_list}${up_list:+ }${iface}"
    fi
  done
  for iface in $up_list; do
    printf '%s\n' "$iface"
  done
}

# Постоянный offline-кэш стратегий (на случай блокировки GitHub)
CACHE_DIR="${CONF_BASE_DIR}/nfqws-menu"
# Волатильный кэш (обновления, списки) — в RAM (/tmp), чтобы не изнашивать flash
RUNTIME_CACHE_DIR="/tmp/nfqws-menu"
# Модули меню (modules/*.sh) — постоянный кэш, сбрасывается при смене версии
MODULES_DIR="${CACHE_DIR}/modules"
# Маркер: файл запущен как ядро меню, а не подключён как библиотека.
# По нему modules/*.sh понимают, что их source'ят, а не запускают напрямую.
# Checked by each module when sourced.
# shellcheck disable=SC2034
NFQWS_MENU_CORE=1

cache_strategy_path() {
  # $1=ver(1|2) $2=имя.conf или default
  local ver="$1" name="$2"
  echo "${CACHE_DIR}/strategies/nfqws${ver}/${name}"
}

save_strategy_cache() {
  # $1=ver $2=name $3=src_file
  local ver="$1" name="$2" src="$3" dest
  [ -f "$src" ] && [ -s "$src" ] || return 1
  dest=$(cache_strategy_path "$ver" "$name")
  mkdir -p "$(dirname "$dest")" 2>/dev/null || true
  if ! cp "$src" "$dest.new.$$" || ! mv -f "$dest.new.$$" "$dest"; then
    rm -f "$dest.new.$$"
    return 1
  fi
  return 0
}

list_strategies_from_cache() {
  local ver="$1" d f
  d="${CACHE_DIR}/strategies/nfqws${ver}"
  [ -d "$d" ] || return 1
  # только *.conf, не default (его показываем отдельно)
  for f in "$d"/*.conf; do
    [ -f "$f" ] && [ -s "$f" ] || continue
    printf '%s\n' "${f##*/}"
  done
}

# Альтернативные URL для raw.githubusercontent.com / api.github.com (зеркала CDN).
# Учитывает липкое состояние сессии: GH_RAW_FAILED / GH_CDN_PREF.
github_alt_urls() {
  local url="$1" rest owner repo ref path_rest cdn_path
  local u_raw u_fastly u_cdn u_ghp

  case "$url" in
    https://raw.githubusercontent.com/*)
      rest="${url#https://raw.githubusercontent.com/}"
      owner="${rest%%/*}"; rest="${rest#*/}"
      repo="${rest%%/*}"; rest="${rest#*/}"
      ref="${rest%%/*}"; path_rest="${rest#*/}"
      if [ -n "$owner" ] && [ -n "$repo" ] && [ -n "$ref" ] && [ -n "$path_rest" ]; then
        case "$ref" in
          refs/heads/*) ref="${ref#refs/heads/}" ;;
          refs/tags/*)  ref="${ref#refs/tags/}" ;;
        esac
        # cache-bust query (?t=…) оставляем только для raw.githubusercontent.com;
        # для jsDelivr/ghproxy query убираем, чтобы CDN не ломали путь.
        cdn_path="$path_rest"
        case "$cdn_path" in *\?*) cdn_path="${cdn_path%%\?*}" ;; esac
        u_raw="https://raw.githubusercontent.com/${owner}/${repo}/${ref}/${path_rest}"
        u_fastly="https://fastly.jsdelivr.net/gh/${owner}/${repo}@${ref}/${cdn_path}"
        u_cdn="https://cdn.jsdelivr.net/gh/${owner}/${repo}@${ref}/${cdn_path}"
        u_ghp="https://ghproxy.net/https://raw.githubusercontent.com/${owner}/${repo}/${ref}/${cdn_path}"
        if [ "${GH_RAW_FAILED:-0}" = "1" ]; then
          case "${GH_CDN_PREF:-}" in
            cdn)     printf '%s\n' "$u_cdn" "$u_fastly" "$u_ghp" "$u_raw" ;;
            ghproxy) printf '%s\n' "$u_ghp" "$u_fastly" "$u_cdn" "$u_raw" ;;
            *)       printf '%s\n' "$u_fastly" "$u_cdn" "$u_ghp" "$u_raw" ;;
          esac
        else
          case "${GH_CDN_PREF:-}" in
            cdn)     printf '%s\n' "$u_raw" "$u_cdn" "$u_fastly" "$u_ghp" ;;
            ghproxy) printf '%s\n' "$u_raw" "$u_ghp" "$u_fastly" "$u_cdn" ;;
            *)       printf '%s\n' "$u_raw" "$u_fastly" "$u_cdn" "$u_ghp" ;;
          esac
        fi
        return 0
      fi
      ;;
    https://api.github.com/*)
      printf '%s\n' "$url"
      printf '%s\n' "https://ghproxy.net/${url}"
      return 0
      ;;
    https://github.com/*/releases/download/*)
      printf '%s\n' "$url"
      printf '%s\n' "https://ghproxy.net/${url}"
      return 0
      ;;
    https://*.github.io/*|http://*.github.io/*)
      printf '%s\n' "$url"
      printf '%s\n' "https://ghproxy.net/${url}"
      return 0
      ;;
  esac
  printf '%s\n' "$url"
}

# Проверка HTTPS-клиента: curl должен реально запускаться (не только path).
# Битый curl (libnghttp2 / symbol lookup) → предупреждение и fallback на wget.
http_client_probe() {
  local err
  if [ -n "$HTTP_CLIENT" ]; then
    [ "$HTTP_CLIENT" != "none" ]
    return $?
  fi

  if command -v curl >/dev/null 2>&1; then
    if curl --version >/dev/null 2>&1; then
      HTTP_CLIENT=curl
      return 0
    fi
    if [ "$HTTP_CLIENT_WARNED" -eq 0 ]; then
      HTTP_CLIENT_WARNED=1
      err=$(curl --version 2>&1 | head -1)
      warn "curl установлен, но не работает${err:+: $err}"
      warn "Частая причина: libnghttp2 / рассинхрон curl и libcurl."
      warn "Исправление: opkg update && opkg install --force-reinstall curl libcurl libnghttp2 ca-certificates"
    fi
  fi

  if command -v wget >/dev/null 2>&1; then
    # GNU wget-ssl: --version; BusyBox: может не поддержать — всё равно пробуем
    HTTP_CLIENT=wget
    return 0
  fi
  if [ -x /opt/libexec/wget-ssl ]; then
    HTTP_CLIENT=wget
    return 0
  fi

  HTTP_CLIENT=none
  if [ "$HTTP_CLIENT_WARNED" -eq 0 ]; then
    HTTP_CLIENT_WARNED=1
    error "Нет рабочего HTTPS-клиента (curl/wget-ssl)."
    warn "Установите: opkg install curl libcurl wget-ssl ca-certificates libnghttp2"
  fi
  return 1
}

# Одна попытка HTTP GET в stdout
_http_get_stdout() {
  local url="$1" iface="${2:-}"
  http_client_probe || return 1
  case "$HTTP_CLIENT" in
    curl)
      if [ -n "$iface" ]; then
        curl -fsSL --connect-timeout "$CURL_CONNECT_TIMEOUT" --max-time "$CURL_MAX_TIME" \
          --interface "$iface" "$url" 2>/dev/null
      else
        curl -fsSL --connect-timeout "$CURL_CONNECT_TIMEOUT" --max-time "$CURL_MAX_TIME" \
          "$url" 2>/dev/null
      fi
      ;;
    wget)
      [ -n "$iface" ] && return 1
      wget -qO- -T "$WGET_TIMEOUT" "$url" 2>/dev/null
      ;;
    *) return 1 ;;
  esac
}

# Одна попытка HTTP GET в файл ($4 = 1 включает индикатор прогресса)
_http_get_file_impl() {
  local url="$1" dest="$2" iface="${3:-}" progress="${4:-0}"
  rm -f "$dest"
  http_client_probe || return 1
  case "$HTTP_CLIENT" in
    curl)
      if [ -n "$iface" ]; then
        set -- --interface "$iface"
      else
        set --
      fi
      if [ "$progress" = "1" ]; then
        curl -fL --connect-timeout "$CURL_CONNECT_TIMEOUT" --max-time "$CURL_MAX_TIME" \
          "$@" --progress-bar -o "$dest" "$url"
      else
        curl -fsSL --connect-timeout "$CURL_CONNECT_TIMEOUT" --max-time "$CURL_MAX_TIME" \
          "$@" -H 'Cache-Control: no-cache' -H 'Pragma: no-cache' \
          "$url" -o "$dest" 2>/dev/null
      fi
      ;;
    wget)
      [ -n "$iface" ] && return 1
      if [ "$progress" = "1" ]; then
        # без -q — показывает % / скорость
        wget -O "$dest" -T "$WGET_TIMEOUT" --no-cache "$url" || \
          wget -O "$dest" -T "$WGET_TIMEOUT" "$url"
      else
        wget -qO "$dest" -T "$WGET_TIMEOUT" --no-cache "$url" 2>/dev/null || \
          wget -qO "$dest" -T "$WGET_TIMEOUT" "$url" 2>/dev/null
      fi
      ;;
    *) return 1 ;;
  esac
  [ -f "$dest" ] && [ -s "$dest" ]
}

_http_get_file()          { _http_get_file_impl "$1" "$2" "${3:-}" 0; }
_http_get_file_progress() { _http_get_file_impl "$1" "$2" "${3:-}" 1; }

# Как download_file, но с отображением хода (stderr).
# ---------------------------------------------------------------------------
# Единое скачивание: зеркала → (опц.) туннели → проверки
# download_file URL DEST [progress] [sh] [min=N] [timeout=N] [connect=N]
#   progress  — progress-bar (большие файлы)
#   sh        — shebang + sh -n (install.sh / меню)
#   min=N     — минимум байт (для sh по умолчанию 8000)
#   timeout=N — CURL_MAX_TIME / WGET на эту загрузку
# ---------------------------------------------------------------------------
_download_sticky_update() {
  local orig_url="$1" ok_alt="$2" iface="${3:-}"
  case "$orig_url" in
    https://raw.githubusercontent.com/*)
      case "$ok_alt" in
        https://raw.githubusercontent.com/*) GH_RAW_FAILED=0 ;;
        https://fastly.jsdelivr.net/*)       GH_RAW_FAILED=1; GH_CDN_PREF="fastly" ;;
        https://cdn.jsdelivr.net/*)          GH_RAW_FAILED=1; GH_CDN_PREF="cdn" ;;
        https://ghproxy.net/*)               GH_RAW_FAILED=1; GH_CDN_PREF="ghproxy" ;;
      esac
      ;;
  esac
  [ -n "$iface" ] && FALLBACK_IFACE_PREF="$iface"
  return 0
}

# Одна попытка скачать $1 → $2 с валидацией размера и (опц.) shebang / sh -n.
_download_try_file() {
  local alt="$1" dest="$2" progress="$3" min_bytes="$4" validate_sh="$5" iface="${6:-}" quiet="${7:-0}"
  local sz syn_err
  rm -f "$dest"
  if [ "$progress" -eq 1 ]; then
    _http_get_file_progress "$alt" "$dest" "$iface" || return 1
  else
    _http_get_file "$alt" "$dest" "$iface" || return 1
  fi
  if [ "$min_bytes" -gt 0 ]; then
    sz=$(wc -c < "$dest" 2>/dev/null | tr -d ' \t')
    case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
    if [ "$sz" -lt "$min_bytes" ]; then
      [ "$quiet" = "0" ] && warn "Обрывок (${sz} Б < ${min_bytes}) — другой источник..." >&2
      rm -f "$dest"
      return 1
    fi
  fi
  if [ "$validate_sh" -eq 1 ]; then
    if ! head -1 "$dest" | grep -qE '^#!/(usr/)?bin/(sh|bash)'; then
      [ "$quiet" = "0" ] && warn "Нет shebang — пропуск источника" >&2
      rm -f "$dest"
      return 1
    fi
    if [ "$quiet" = "0" ]; then
      syn_err=$(sh -n "$dest" 2>&1) || {
        warn "Скрипт битый (syntax) — пропуск источника" >&2
        [ -n "$syn_err" ] && printf '%s\n' "$syn_err" >&2
        rm -f "$dest"
        return 1
      }
    else
      sh -n "$dest" 2>/dev/null || { rm -f "$dest"; return 1; }
    fi
  fi
  return 0
}

download_file() {
  local url="$1" dest="$2"
  shift 2
  local progress=0 validate_sh=0 min_bytes=0 timeout="" connect=""
  local alt iface ok=0 _c _m _w alts

  while [ $# -gt 0 ]; do
    case "$1" in
      progress) progress=1 ;;
      sh|script) validate_sh=1 ;;
      min=*) min_bytes="${1#min=}" ;;
      timeout=*) timeout="${1#timeout=}" ;;
      connect=*) connect="${1#connect=}" ;;
    esac
    shift
  done

  case "$min_bytes" in ''|*[!0-9]*) min_bytes=0 ;; esac
  if [ "$validate_sh" -eq 1 ] && [ "$min_bytes" -eq 0 ]; then
    min_bytes=8000
  fi

  case "$dest" in
    */*) mkdir -p "${dest%/*}" 2>/dev/null || true ;;
  esac
  rm -f "$dest"

  _c="$CURL_CONNECT_TIMEOUT"
  _m="$CURL_MAX_TIME"
  _w="$WGET_TIMEOUT"
  if [ -n "$connect" ]; then
    CURL_CONNECT_TIMEOUT="$connect"
  else
    CURL_CONNECT_TIMEOUT=5
  fi
  if [ -n "$timeout" ]; then
    CURL_MAX_TIME="$timeout"
    WGET_TIMEOUT="$timeout"
  elif [ "$progress" -eq 1 ]; then
    CURL_MAX_TIME="$CURL_MAX_TIME_LARGE"
    WGET_TIMEOUT="$CURL_MAX_TIME_LARGE"
  else
    CURL_MAX_TIME=25
    WGET_TIMEOUT=20
  fi

  alts=$(github_alt_urls "$url")
  for alt in $alts; do
    [ "$validate_sh" -eq 1 ] && [ "$alt" != "$url" ] && info "Пробуем зеркало: $alt" >&2
    _download_try_file "$alt" "$dest" "$progress" "$min_bytes" "$validate_sh" "" 0 || continue
    _download_sticky_update "$url" "$alt" ""
    ok=1
    [ "$alt" != "$url" ] && info "Скачано через зеркало" >&2
    break
  done

  if [ "$ok" -ne 1 ] && [ "$HTTP_CLIENT" = "curl" ]; then
    for iface in $(list_up_fallback_ifaces); do
      warn "Основной канал недоступен, пробуем через $iface ..." >&2
      for alt in $alts; do
        _download_try_file "$alt" "$dest" "$progress" "$min_bytes" "$validate_sh" "$iface" 1 || continue
        _download_sticky_update "$url" "$alt" "$iface"
        ok=1
        info "Скачано через $iface" >&2
        break 2
      done
    done
  fi

  CURL_CONNECT_TIMEOUT="$_c"
  CURL_MAX_TIME="$_m"
  WGET_TIMEOUT="$_w"

  if [ "$ok" -ne 1 ] || [ ! -s "$dest" ]; then
    rm -f "$dest"
    return 1
  fi
  return 0
}

# Совместимость: тонкие обёртки (1–2 вызова в меню)
download_file_progress() {
  download_file "$1" "$2" progress
}

download_sh_validated() {
  download_file "$1" "$2" sh "min=${3:-8000}" connect=5 timeout=25
}


# Скачать URL в stdout: прямой → зеркала GitHub → туннели (--interface).
fetch_url() {
  local url="$1" alt iface body alts
  alts=$(github_alt_urls "$url")
  # 1) оригинал + CDN-зеркала
  for alt in $alts; do
    if body=$(_http_get_stdout "$alt"); then
      if [ -n "$body" ]; then
        [ "$alt" != "$url" ] && info "Скачано через зеркало" >&2
        printf '%s' "$body"
        return 0
      fi
    fi
  done
  # 2) туннели
  if http_client_probe && [ "$HTTP_CLIENT" = "curl" ]; then
    for iface in $(list_up_fallback_ifaces); do
      warn "Основной канал недоступен, пробуем через $iface ..." >&2
      for alt in $alts; do
        if body=$(_http_get_stdout "$alt" "$iface"); then
          if [ -n "$body" ]; then
            info "Скачано через $iface" >&2
            printf '%s' "$body"
            return 0
          fi
        fi
      done
    done
  fi
  return 1
}

# ---------------------------------------------------------------------------
# SHA256 для репозитория и blobs (единый SHA256SUMS + fallback strategies/blobs/SHA256SUMS)
# ---------------------------------------------------------------------------
REPO_SHA256SUMS_URL="${RAW_BASE}/SHA256SUMS"
REPO_SHA256SUMS_CACHE="/tmp/nfqws-repo-SHA256SUMS"
BLOBS_SHA256SUMS_URL="${RAW_BASE}/strategies/blobs/SHA256SUMS"
BLOBS_SHA256SUMS_CACHE="/tmp/nfqws-blobs-SHA256SUMS"

# 0 = есть sha256sum или openssl
have_sha256() {
  command -v sha256sum >/dev/null 2>&1 || command -v openssl >/dev/null 2>&1
}

# SHA256 файла → stdout (только хеш). При ошибке return 1.
file_sha256() {
  local f="$1"
  [ -f "$f" ] || return 1
  if command -v sha256sum >/dev/null 2>&1; then
    # GNU coreutils ставит "\\" перед строкой, если в имени файла есть
    # обратный слэш (Windows-путь) — хэш от этого не меняется, но
    # сравнение с манифестом ломается, поэтому чистим.
    sha256sum "$f" 2>/dev/null | awk '{sub(/^\\/, "", $1); print $1}'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 "$f" 2>/dev/null | awk '{print $NF}'
  else
    return 1
  fi
}

# 0 = кэш-файл не пуст и моложе $2 сек (fallback на свежий, если нет stat/date -r)
_cache_is_fresh() {
  local f="$1" ttl="$2" now age
  [ -f "$f" ] && [ -s "$f" ] || return 1
  now=$(date +%s 2>/dev/null || echo 0)
  if age=$(stat -c %Y "$f" 2>/dev/null); then
    [ $((now - age)) -lt "$ttl" ] && return 0
  elif age=$(date -r "$f" +%s 2>/dev/null); then
    [ $((now - age)) -lt "$ttl" ] && return 0
  else
    return 0
  fi
  return 1
}

# Скачать/обновить кэш корневого SHA256SUMS (TTL ~1ч). Используется для списка стратегий и blobs.
ensure_repo_sha256sums() {
  local tmp
  _cache_is_fresh "$REPO_SHA256SUMS_CACHE" 3600 && return 0
  tmp="${REPO_SHA256SUMS_CACHE}.tmp.$$"
  if download_file "$REPO_SHA256SUMS_URL" "$tmp" && [ -s "$tmp" ] && mv -f "$tmp" "$REPO_SHA256SUMS_CACHE"; then
    return 0
  fi
  rm -f "$tmp"
  [ -s "$REPO_SHA256SUMS_CACHE" ] && return 0
  return 1
}

# Скачать/обновить кэш SHA256SUMS для blobs (TTL ~1ч); сначала переиспользуем свежий REPO_SHA256SUMS_CACHE.
ensure_blobs_sha256sums() {
  local tmp
  _cache_is_fresh "$BLOBS_SHA256SUMS_CACHE" 3600 && return 0
  tmp="${BLOBS_SHA256SUMS_CACHE}.tmp.$$"
  if _cache_is_fresh "$REPO_SHA256SUMS_CACHE" 3600; then
    awk '
      NF >= 2 && $2 ~ /^strategies\/blobs\/[^\/]+\.bin$/ {
        bn = $2; sub(/^strategies\/blobs\//, "", bn)
        print $1 "  " bn
      }
    ' "$REPO_SHA256SUMS_CACHE" > "$tmp" 2>/dev/null || true
    if [ -s "$tmp" ] && mv -f "$tmp" "$BLOBS_SHA256SUMS_CACHE"; then
      return 0
    fi
    rm -f "$tmp"
  fi
  if download_file "$BLOBS_SHA256SUMS_URL" "$tmp" && [ -s "$tmp" ] && mv -f "$tmp" "$BLOBS_SHA256SUMS_CACHE"; then
    return 0
  fi
  rm -f "$tmp"
  # старый кэш лучше, чем ничего
  [ -s "$BLOBS_SHA256SUMS_CACHE" ] && return 0
  return 1
}

# Ожидаемый SHA256 для basename из кэша SUMS (пусто если нет)
blob_expected_sha256() {
  local name="$1"
  [ -s "$BLOBS_SHA256SUMS_CACHE" ] || return 0
  # формат: <hash>  <filename>  (два пробела) или hash + пробелы + name
  awk -v n="$name" '
    $2 == n { print $1; exit }
    NF >= 2 {
      # путь мог быть strategies/blobs/name
      bn = $2
      sub(/.*\//, "", bn)
      if (bn == n) { print $1; exit }
    }
  ' "$BLOBS_SHA256SUMS_CACHE" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Удалённые .sh: скачать (validated) + выполнить на полном tty
# ---------------------------------------------------------------------------
# $1=url  [$2=min_bytes, по умолчанию 8000; для коротких installers — 2000]

run_remote_sh() {
  local url="$1" min_bytes="${2:-8000}" tmp rc=0 ver="" h="" sz=""
  shift 2 2>/dev/null || shift $#
  tmp=$(menu_mktemp remote) || return 1
  # anti-cache: raw.githubusercontent.com иногда отдаёт старый main
  case "$url" in
    *raw.githubusercontent.com/*)
      url="${url%%\?*}?t=$(date +%s)"
      ;;
  esac
  if ! download_sh_validated "$url" "$tmp" "$min_bytes"; then
    error "Не удалось скачать целый скрипт: $url"
    rm -f "$tmp"
    return 1
  fi

  # Логируем реально скачанную версию/хэш (видно свежий скрипт или кэш CDN)
  ver=$(sed -n 's/^INSTALLER_VERSION="\([^"]*\)".*/\1/p' "$tmp" 2>/dev/null | head -1)
  if [ -z "$ver" ]; then
    ver=$(sed -n 's/^SCRIPT_VERSION="\([^"]*\)".*/\1/p' "$tmp" 2>/dev/null | head -1)
  fi
  h=$(file_sha256 "$tmp" 2>/dev/null | cut -c1-12 || true)
  if [ -z "$h" ]; then
    h=$(md5sum "$tmp" 2>/dev/null | awk '{print $1}' | cut -c1-12 || true)
  fi
  sz=$(wc -c < "$tmp" 2>/dev/null | tr -d ' \r\n' || true)
  if [ -n "$ver" ]; then
    info "Скачан скрипт: v${ver}  hash:${h:-?}  ${sz:-?} байт"
  else
    info "Скачан скрипт: hash:${h:-?}  ${sz:-?} байт (без метки версии)"
  fi

  # Полный tty — иначе интерактив (awg-menu и т.п.) не поднимается
  # фон + wait: гарантированный kill по PID при обрыве или отмене
  if [ -c /dev/tty ] && ( : < /dev/tty ) 2>/dev/null; then
    sh "$tmp" "$@" < /dev/tty > /dev/tty 2>&1 &
    REMOTE_PID=$!
  else
    sh "$tmp" "$@" &
    REMOTE_PID=$!
  fi
  wait "$REMOTE_PID" 2>/dev/null || rc=$?
  REMOTE_PID=""
  rm -f "$tmp"
  drain_stdin
  return "$rc"
}

# Единый формат пункта меню → удалённый установщик:
#   [+] Открываем: 11. awg-openwrt
#   [+] Источник: https://...
#   ================================================
# $1=номер  $2=название  $3=url  [$4=min_bytes]
run_menu_remote_sh() {
  local num="$1" name="$2" url="$3" min_bytes="${4:-8000}"
  echo
  info "Открываем: ${num}. ${name}"
  info "Источник: $url"
  printf '%s\n' "================================================"
  run_remote_sh "$url" "$min_bytes"
}

# ---------------------------------------------------------------------------
# Модули: тяжёлые части меню лежат в modules/*.sh и качаются по требованию.
# Файл модуля подключается через . (source) в текущий shell, поэтому видит
# переменные, цвета и хелперы ядра. Кэш: ${MODULES_DIR}, сбрасывается при
# несовпадении MODULES_BUILD; целостность сверяется по таблице MODULES_SUMS
# ниже (она генерируется вместе с ядром, поэтому всегда из того же коммита).
# ---------------------------------------------------------------------------
MODULES_LOADED=" "

# Отпечаток сборки модулей: меняется при любом изменении modules/*.sh.
# Кэш модулей действителен только при совпадении — номер версии тут не нужен.
MODULES_BUILD="701de721018dd1dc"

# имя модуля и sha256 его файла — заполняется генератором при сборке
MODULES_SUMS="
awg 3c6c9d1a00efb6d310e1c2b490652031370bc2c0ec5624de1ce5239bd85563d4
blobs 8126669c6cc60e2685c33b9af57a8ee5633552df88a715df4e3f436cc67fed59
dns d42b4b78253edb1a18604063776d2bfa196c0d3591168d84f2df3ffb8c3096ef
dpi-detector 9772811240d308ac5447be64774859e4c1cfab31655bdc055aef7740b9a8c2cc
flow-offload 18de3470acb24d53d23aa1e78d788f56d117ce3754a2f2e6670ce28e7db06b4f
hosts 438b60308b8353d4530caaeb0c8b5cc083550b2af81f64a747ad8c0b7af950cd
install 7a006a37583c62050641c79e4a017b43e80668aabafbaf7451048313bec2e8f8
lists 9d6831accec4fd55ddf1668519bcc8115b5a34a0c98a745b0a3d3fe3952a7f7d
magitrickle ee7f35e227819b4632c97d90b06d7b1dfd8947cb83a18a78ad18bd16fd5464fb
service b0b604eb77dff34dd39546abaeed433b1b11d8d1c5d15b1051d988d68a8d4528
strategy 586c132b024c52a4ddb10f27742881e3a8eafa7d9e0f5b092e989457b910bcf0
telemt 385be94c57028f785e4d6deb05cd52150ff2e45b9d95e33147423c77cb74a7da
tgws 79ea56f70ab0f99e886df458eb36d39e8e5de94a22b0f6880d25cbaf0f514d7a
"

# Зависимости модуля: что должно быть подключено до него.
module_deps() {
  case "$1" in
    blobs) printf '%s\n' "strategy" ;;
    *)     : ;;
  esac
}

_MODULES_RESET_DONE=0

_modules_stamp_ok() {
  local cur=""
  [ -f "${MODULES_DIR}/.version" ] || return 1
  IFS= read -r cur < "${MODULES_DIR}/.version" || return 1
  [ "$cur" = "$MODULES_BUILD" ]
}

_modules_reset() {
  local f name want
  mkdir -p "$MODULES_DIR" 2>/dev/null || return 1
  if ! have_sha256; then
    rm -f "${MODULES_DIR}"/*.sh 2>/dev/null || true
  else
    for f in "${MODULES_DIR}"/*.sh; do
      [ -e "$f" ] || continue
      name="${f##*/}"; name="${name%.sh}"
      want=$(_modules_expected_sha256 "$name" 2>/dev/null || true)
      if [ -z "$want" ] || ! _modules_verify_file "$name" "$f" "$want"; then
        rm -f "$f" 2>/dev/null || true
      fi
    done
  fi
  printf '%s\n' "$MODULES_BUILD" > "${MODULES_DIR}/.version" 2>/dev/null || true
  MODULES_LOADED=" "
  _MODULES_RESET_DONE=1
}

_modules_prepare() {
  _modules_stamp_ok && return 0
  _modules_reset
}

_modules_expected_sha256() {   # $1 = имя модуля
  printf '%s\n' "$MODULES_SUMS" | awk -v n="$1" '$1 == n { print $2; exit }'
}

# Сверка файла с таблицей из ядра. Нет sha256sum на прошивке — доверяем
# файлу (иначе меню не запустится вовсе); есть — требуем совпадения.
_modules_verify_file() {   # $1 = имя, $2 = путь, [$3 = ожидаемый sha256]
  local want got
  want="${3:-$(_modules_expected_sha256 "$1" 2>/dev/null || true)}"
  [ -n "$want" ] || return 0
  got=$(file_sha256 "$2" 2>/dev/null || true)
  [ -n "$got" ] || return 0
  [ "$got" = "$want" ]
}

module_fetch() {   # $1 = имя модуля → файл в кэше
  local name="$1" dest tmp
  _modules_prepare || return 1
  dest="${MODULES_DIR}/${name}.sh"
  tmp="${dest}.new.$$"
  rm -f "$tmp"
  if ! download_file "${RAW_BASE}/modules/${name}.sh" "$tmp" sh min=200; then
    rm -f "$tmp"
    error "Не удалось скачать модуль: ${name}"
    return 1
  fi
  if ! _modules_verify_file "$name" "$tmp"; then
    error "Контрольная сумма модуля ${name} не совпала — файл отброшен"
    rm -f "$tmp"
    return 1
  fi
  mv -f "$tmp" "$dest" 2>/dev/null || { rm -f "$tmp"; return 1; }
}

module_need() {   # $1 = имя модуля; подключает его и зависимости
  local name="$1" dep f
  [ -n "$name" ] || return 1
  case "$MODULES_LOADED" in *" ${name} "*) return 0 ;; esac
  for dep in $(module_deps "$name"); do
    module_need "$dep" || return 1
  done
  f="${MODULES_DIR}/${name}.sh"
  if [ -s "$f" ] && _modules_stamp_ok; then
    if [ "$_MODULES_RESET_DONE" != "1" ] && ! _modules_verify_file "$name" "$f"; then
      warn "Модуль ${name} в кэше повреждён — перекачиваю"
      rm -f "$f" 2>/dev/null || true
      [ -e "$f" ] && { error "Повреждённый модуль ${name} не удалился из кэша"; return 1; }
    fi
  fi
  if [ ! -s "$f" ] || ! _modules_stamp_ok; then
    module_fetch "$name" || return 1
  fi
  # shellcheck disable=SC1090
  . "$f" || { error "Модуль ${name} не подключился"; return 1; }
  MODULES_LOADED="${MODULES_LOADED}${name} "
  return 0
}
# Записать opkg-репозиторий и обновить индекс
ensure_opkg_repo() {
  local name="$1" url="$2"
  if [ "$(pkg_backend)" = "apk" ]; then
    # OpenWrt 25.x: apk-индекс packages.adb + файл-декларация в repositories.d
    mkdir -p "$APK_REPO_DIR"
    echo "${url}/packages.adb" > "${APK_REPO_DIR}/${name}.list"
  else
    mkdir -p "$OPKG_CONF_DIR"
    echo "src/gz $name $url" > "$OPKG_CONF_DIR/${name}.conf"
  fi
  pkg_update
}

# Бэкенд пакетного менеджера: opkg (Entware, OpenWrt ≤24.10) или apk (OpenWrt 25.x)
pkg_backend() {
  if [ -z "${PKG_BACKEND:-}" ]; then
    if command -v opkg >/dev/null 2>&1; then
      PKG_BACKEND="opkg"
    elif command -v apk >/dev/null 2>&1; then
      PKG_BACKEND="apk"
    else
      PKG_BACKEND="none"
    fi
  fi
  printf '%s\n' "$PKG_BACKEND"
}

pkg_update() {
  if [ "$(pkg_backend)" = "apk" ]; then
    apk update
  else
    opkg update
  fi
}

pkg_install() {
  OPKG_CACHE_DIRTY=1
  if [ "$(pkg_backend)" = "apk" ]; then
    apk --update-cache add "$@"
  else
    opkg install "$@"
  fi
}

# Установка локального файла пакета (.ipk / .apk)
pkg_install_file() {
  OPKG_CACHE_DIRTY=1
  if [ "$(pkg_backend)" = "apk" ]; then
    apk add --allow-untrusted "$@"
  else
    opkg install "$@"
  fi
}

# LAN IP роутера для подсказок со ссылками LuCI / веб-интерфейса
get_lan_ip() {
  uci get network.lan.ipaddr 2>/dev/null || echo "<ip-роутера>"
}

pkg_remove() {
  OPKG_CACHE_DIRTY=1
  if [ "$(pkg_backend)" = "apk" ]; then
    # apk del не знает --autoremove (зависимости чистит сам) — фильтруем
    local args="" a
    for a in "$@"; do
      [ "$a" = "--autoremove" ] && continue
      args="$args $a"
    done
    # shellcheck disable=SC2086
    apk del $args
  else
    opkg remove "$@"
  fi
}

# URL нативного фида OpenWrt для nfqws
nfqws_feed_url() {
  echo "https://nfqws.github.io/$1/openwrt"
}

# GPG-ключ нативного фида OpenWrt (opkg проверяет подпись Packages).
# Файл ключа: <feed>/openwrt/<feed>.pub
ensure_openwrt_feed_key() {
  local feed="$1"
  if [ "$(pkg_backend)" = "apk" ]; then
    # apk: ключ .pem кладётся в /etc/apk/keys (проверка подписи автоматическая)
    local pem="${APK_KEYS_DIR}/${feed}.pem"
    mkdir -p "$APK_KEYS_DIR" || { error "Не создать $APK_KEYS_DIR."; return 1; }
    if ! download_file "https://nfqws.github.io/$feed/openwrt/$feed.pem" "$pem"; then
      error "Не удалось скачать ключ фида $feed (.pem)."
      return 1
    fi
    info "Ключ фида $feed установлен: $pem"
    return 0
  fi
  local key_file rc=0
  if ! command -v opkg-key >/dev/null 2>&1; then
    error "opkg-key не найден — установка подписанных пакетов OpenWrt невозможна."
    return 1
  fi
  key_file=$(menu_mktemp feedpub) || return 1
  if ! download_file "https://nfqws.github.io/$feed/openwrt/$feed.pub" "$key_file"; then
    rm -f "$key_file"
    error "Не удалось скачать GPG-ключ фида $feed."
    return 1
  fi
  opkg-key add "$key_file" >/dev/null 2>&1 || rc=$?
  rm -f "$key_file"
  if [ "$rc" -ne 0 ]; then
    error "opkg-key add не прошёл."
    return 1
  fi
  info "GPG-ключ фида $feed добавлен."
  return 0
}

# Перезапуск init-скрипта; возвращает реальный код ошибки restart/отсутствия скрипта
service_restart() {
  local init="$1"
  [ -x "$init" ] || return 1
  "$init" restart >/dev/null 2>&1
}

# Бэкап файла с меткой времени ($2 = сколько копий хранить, по умолчанию 5)
backup_file() {
  local f="$1" keep="${2:-5}" stamp n=0 dest old skip
  case "$keep" in ''|*[!0-9]*|0) keep=5 ;; esac
  skip=$((keep - 1))
  LAST_BACKUP=""
  [ -f "$f" ] || return 0
  stamp=$(date +%Y%m%d%H%M%S) || return 1
  while :; do
    dest=$(printf '%s.bak.%s.%04d' "$f" "$stamp" "$n")
    [ -e "$dest" ] || break
    n=$((n + 1))
  done
  cp -p "$f" "$dest" || { rm -f "$dest"; return 1; }
  LAST_BACKUP="$dest"
  info "Бэкап: $LAST_BACKUP"
  # Only rotate numbered backups created by this version.
  for old in "$f".bak.??????????????.????; do
    [ -f "$old" ] || continue
    case "${old#"$f.bak."}" in *[!0-9.]*) continue ;; esac
    [ "$old" = "$dest" ] || printf '%s\n' "$old"
  done | sort -r | if [ "$skip" -gt 0 ]; then sed "1,${skip}d"; else cat; fi | while IFS= read -r old; do
    rm -f "$old" || warn "Не удалось удалить $old"
  done
}

replace_file() {
  local src="$1" dest="$2" keep="${3:-5}" stage="$2.new.$$"
  [ -s "$src" ] || return 1
  if cp "$src" "$stage" && backup_file "$dest" "$keep" && mv -f "$stage" "$dest"; then
    return 0
  fi
  rm -f "$stage"
  error "Ошибка записи $dest"
  return 1
}

restore_backup_file() {
  local bak="$1" dest="$2" stage="${2}.rb.$$"
  [ -n "$bak" ] && [ -f "$bak" ] || return 1
  if cp -p "$bak" "$stage" && mv -f "$stage" "$dest"; then
    return 0
  fi
  rm -f "$stage"
  return 1
}

MENU_TMP_DIR=""
menu_mktemp() {
  local prefix="${1:-tmp}"
  if [ -n "${MENU_TMP_DIR:-}" ] && [ -d "$MENU_TMP_DIR" ]; then
    mktemp "${MENU_TMP_DIR}/${prefix}.XXXXXX"
  else
    mktemp "/tmp/nfqws-${prefix}.XXXXXX"
  fi
}

# Атомарная sed-фильтрация файла (защита от усечения при сбое записи)
_sed_inplace_atomic() {
  local expr="$1" f="$2" tmp="${2}.tmp.$$"
  [ -f "$f" ] || return 0
  if sed "$expr" "$f" > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$f" 2>/dev/null || { rm -f "$tmp"; return 1; }
  else
    rm -f "$tmp"
    return 1
  fi
}

# Прочитать KEY=val из конфига (снимает кавычки, \r и хвостовой комментарий)
_conf_get_kv() {
  local file="$1" key="$2"
  [ -r "$file" ] || return 0
  _KV_K="$key" awk '
    BEGIN { k = ENVIRON["_KV_K"]; sq = sprintf("%c", 39) }
    $0 ~ ("^[[:space:]]*" k "=") {
      v = $0
      sub(/\r$/, "", v)
      sub("^[[:space:]]*" k "=", "", v)
      if (substr(v, 1, 1) == "\"") {
        v = substr(v, 2)
        sub(/"([[:space:]]*(#.*)?)?$/, "", v)
      } else if (substr(v, 1, 1) == sq) {
        v = substr(v, 2)
        sub(sq "([[:space:]]*(#.*)?)?$", "", v)
      } else {
        sub(/^[[:space:]]*#.*$/, "", v)
        sub(/[[:space:]]+#.*$/, "", v)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      }
      print v
      exit
    }
  ' "$file" 2>/dev/null
}

# Единая атомарная запись KEY=VAL в conf:
# $1=file $2=key $3=val [$4=pos: append|prepend|after:KEY] [$5=quote] [$6=comment] [$7=chmod]
_conf_set_kv() {
  local file="$1" key="$2" val="$3" pos="${4:-append}" quote="${5:-}" comment="${6:-}" mode="${7:-}"
  local tmp="${file}.tmp.$$" after_key=""
  [ -f "$file" ] || return 1
  case "$pos" in
    after:*) after_key="${pos#after:}" ;;
  esac
  if ! _KV_K="$key" _KV_V="$val" _KV_Q="$quote" _KV_C="$comment" \
       _KV_POS="$pos" _KV_AFTER="$after_key" \
       awk '
         BEGIN {
           k = ENVIRON["_KV_K"]; v = ENVIRON["_KV_V"]; q = ENVIRON["_KV_Q"]
           c = ENVIRON["_KV_C"]; pos = ENVIRON["_KV_POS"]; ak = ENVIRON["_KV_AFTER"]
           newline = k "=" q v q c
           done = 0; lines = 0; ak_idx = 0
         }
         {
           line = $0; sub(/\r$/, "", line)
           if (!done && line ~ ("^[[:space:]]*" k "=")) {
             line = newline
             done = 1
           }
           buf[++lines] = line
           if (ak != "" && !ak_idx && line ~ ("^[[:space:]]*" ak "=")) ak_idx = lines
         }
         END {
           if (done) {
             for (i = 1; i <= lines; i++) print buf[i]
           } else if (ak_idx > 0) {
             for (i = 1; i <= ak_idx; i++) print buf[i]
             print newline
             for (i = ak_idx + 1; i <= lines; i++) print buf[i]
           } else if (pos == "prepend" || pos ~ /^after:/) {
             print newline
             for (i = 1; i <= lines; i++) print buf[i]
           } else {
             for (i = 1; i <= lines; i++) print buf[i]
             print newline
           }
         }
       ' "$file" > "$tmp" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  [ -n "$mode" ] && { chmod "$mode" "$tmp" 2>/dev/null || true; }
  mv -f "$tmp" "$file" 2>/dev/null || { rm -f "$tmp"; return 1; }
  return 0
}

# Нормализация сырого идентификатора → ARCH (mipsel|mips|aarch64|armv7|x86_64|x86).
# Пустой результат = не распознано. mipsel* / mipselsf* проверяются ДО mips*.
_arch_normalize() {
  case "$1" in
    aarch64*|arm64*)                    echo "aarch64" ;;
    arm*                     )          echo "armv7" ;;
    mipsel*|mips64el*          )        echo "mipsel" ;;
    mips*        )                      echo "mips" ;;
    x86_64*|amd64*|x64*)                echo "x86_64" ;;
    i[3-6]86*|x86*      )               echo "x86" ;;
    *)                                  echo "" ;;
  esac
}

# Лучшая строка «arch NAME PRIORITY» из stdin (opkg print-architecture или opkg.conf).
_arch_pick_best() {
  awk '
    $1 == "arch" && $2 != "" && $2 != "all" {
      p = $3 + 0
      n = $2
      bonus = 0
      if (n ~ /^mipsel/ || n ~ /^mipselsf/ || n ~ /^mips64el/) bonus = 2
      else if (n ~ /^aarch64/ || n ~ /^arm64/) bonus = 2
      else if (n ~ /^arm/ || n ~ /^armv7/) bonus = 2
      score = p * 10 + bonus
      if (score > best) { best = score; name = n }
    }
    END { if (name != "") print name }
  '
}

_arch_from_opkg() {
  if [ "$(pkg_backend)" = "apk" ]; then
    # apk --print-arch отдаёт одно слово — приведём к виду «arch NAME PRI»
    apk --print-arch 2>/dev/null | awk '{ print "arch " $1 " 100" }' | _arch_pick_best
    return
  fi
  opkg print-architecture 2>/dev/null | _arch_pick_best
}

# Чтение /etc/opkg.conf
_arch_from_opkg_conf() {
  local conf="${1:-/etc/opkg.conf}" line name from_url=""
  [ -f "$conf" ] || return 0

  name=$(grep -E '^[[:space:]]*arch[[:space:]]+' "$conf" 2>/dev/null | _arch_pick_best)
  if [ -n "$name" ]; then
    printf '%s\n' "$name"
    return 0
  fi

  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      src/gz*|src\ *)
        case "$line" in
          *mipselsf*|*mips64el*) from_url="mipselsf"; break ;;
          *mipssf*)              from_url="mipssf"; break ;;
          *aarch64*|*arm64*)     from_url="aarch64"; break ;;
          *armv7*|*armhf*)       from_url="armv7"; break ;;
          */x64*|*x86_64*)       from_url="x86_64"; break ;;
          */x86*|*i386*)         from_url="x86"; break ;;
        esac
        ;;
    esac
  done < "$conf"
  [ -n "$from_url" ] && printf '%s\n' "$from_url"
  return 0
}

# Строка под заголовком: Модель: WR3000P (KN-3811) 5.1.5 aarch64
# ARCH зелёный из opkg / openwrt_release, жёлтый из opkg.conf / uname.
print_arch_line() {
  local arch_col
  case "$ARCH_SOURCE" in
    opkg|openwrt_release) arch_col="$GREEN" ;;
    conf|uname) arch_col="$YELLOW" ;;
    *) arch_col="$DIM" ;;
  esac

  printf '%s' "${LBL_MODEL:-Model:}"
  if [ -n "$ROUTER_MODEL" ]; then
    printf ' %s' "$ROUTER_MODEL"
  else
    printf ' %s—%s' "$DIM" "$NC"
  fi
  if [ -n "$ROUTER_TITLE" ]; then
    printf ' (%s)' "$ROUTER_TITLE"
  fi
  if [ -n "$ARCH" ]; then
    printf ' %s%s%s' "$arch_col" "$ARCH" "$NC"
  fi
  printf '\n'

  if [ "$ROUTER_OS" = "openwrt" ] || [ "$ROUTER_OS" = "generic" ]; then
    if [ "$OS_HAS_NF_QUEUE" = "0" ]; then
      if [ "$ROUTER_FW_TYPE" = "fw4" ]; then
        printf '%s\n' "${RED}${BOLD}[!] Модули ядра NFQUEUE не найдены. Установите пакет kmod-nft-queue менеджером пакетов прошивки${NC}"
      else
        printf '%s\n' "${RED}${BOLD}[!] Модули ядра NFQUEUE не найдены. Установите пакеты kmod-ipt-nfqueue iptables-mod-nfqueue менеджером пакетов прошивки${NC}"
      fi
    fi
  fi
}

detect_arch() {
  local um cand

  # Гарантируем, что ОС уже определена
  [ "$OS_CHECKED" = "1" ] || detect_os

  # Уже определено — только перерисовать строку
  if [ -n "$ARCH" ] || [ -n "$ARCH_SOURCE" ]; then
    print_arch_line
    return 0
  fi

  # 1) opkg print-architecture
  ARCH_RAW=$(_arch_from_opkg || true)
  ARCH=$(_arch_normalize "$ARCH_RAW")
  [ -n "$ARCH" ] && ARCH_SOURCE="opkg"

  # 2) opkg.conf
  if [ -z "$ARCH" ]; then
    ARCH_RAW=$(_arch_from_opkg_conf || true)
    ARCH=$(_arch_normalize "$ARCH_RAW")
    [ -n "$ARCH" ] && ARCH_SOURCE="conf"
  fi

  # 3) OpenWrt: DISTRIB_ARCH из /etc/openwrt_release
  if [ -z "$ARCH" ] && [ "$ROUTER_OS" = "openwrt" ] && [ -n "${DISTRIB_ARCH_VAL:-}" ]; then
    cand=$(_arch_normalize "$DISTRIB_ARCH_VAL")
    if [ -n "$cand" ]; then
      ARCH="$cand"
      ARCH_RAW="$DISTRIB_ARCH_VAL"
      ARCH_SOURCE="openwrt_release"
    fi
  fi

  # 4) uname -m
  if [ -z "$ARCH" ]; then
    um=$(uname -m 2>/dev/null || true)
    cand=$(_arch_normalize "$um")
    if [ -n "$cand" ]; then
      ARCH="$cand"
      ARCH_RAW="$um"
      ARCH_SOURCE="uname"
    fi
  fi

  [ -z "$ARCH_SOURCE" ] && ARCH_SOURCE="none"

  print_arch_line

  if [ -z "$ARCH" ]; then
    warn "ARCH не определена — установка NFQWS по архитектуре может быть недоступна."
  fi
  return 0
}

need_arch() {
  [ -z "$ARCH" ] && detect_arch
  if [ -z "$ARCH" ]; then
    error "Нужна архитектура: проверьте вывод opkg print-architecture / apk --print-arch или /etc/opkg.conf."
    return 1
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Кэш opkg / процессов
# ---------------------------------------------------------------------------
OPKG_INSTALLED_CACHE=""
PROC_CACHE=""
PORT90_CACHE=""

# Список установленных из статуса opkg (/usr/lib/opkg/status) — без вызова opkg, без lock.
# Только Status «… installed» (не «not-installed» — старые residual-записи).
# Формат строк: «name - version».
refresh_opkg_cache() {
  if [ "$(pkg_backend)" = "apk" ]; then
    # apk list --installed: «name-version arch {…} [installed]» → «name - version».
    # Версию собираем с конца: -rN ревизия + сегмент, начинающийся с цифры
    # (regex не подходит: левое совпадение режет имена типа nfqws-keenetic-*).
    OPKG_INSTALLED_CACHE=$(apk list --installed 2>/dev/null | awk '{
      nv = $1
      n = split(nv, seg, "-")
      ver = ""
      if (n >= 2 && seg[n] ~ /^r[0-9]+$/) { ver = "-" seg[n]; n-- }
      if (n >= 1 && seg[n] ~ /^[0-9]/) { ver = seg[n] ver; n-- }
      name = seg[1]
      for (i = 2; i <= n; i++) name = name "-" seg[i]
      if (name != "" && ver != "") print name " - " ver
    }') || OPKG_INSTALLED_CACHE=""
    OPKG_CACHE_DIRTY=0
    return 0
  fi
  local status="$STATUS_FILE"
  [ -r "$status" ] || status="/usr/lib/opkg/status"
  [ -r "$status" ] || status="/var/lib/opkg/status"
  if [ ! -r "$status" ]; then
    OPKG_INSTALLED_CACHE=""
    OPKG_CACHE_DIRTY=0
    return 0
  fi
  OPKG_INSTALLED_CACHE=$(awk '
    function flush() {
      # « installed» есть у installed; у not-installed пробела перед installed нет
      if (ok && pkg != "" && ver != "") print pkg " - " ver
      pkg = ""; ver = ""; ok = 0
    }
    /^Package:[[:space:]]*/ {
      flush()
      pkg = $0
      sub(/^Package:[[:space:]]*/, "", pkg)
      next
    }
    /^Version:[[:space:]]*/ {
      ver = $0
      sub(/^Version:[[:space:]]*/, "", ver)
      next
    }
    /^Status:[[:space:]]*/ {
      ok = ($0 ~ / installed/)
      next
    }
    /^$/ { flush() }
    END { flush() }
  ' "$status" 2>/dev/null) || OPKG_INSTALLED_CACHE=""
  OPKG_CACHE_DIRTY=0
}

refresh_proc_cache() {
  PROC_CACHE=$(ps w 2>/dev/null || ps 2>/dev/null || true)
}

# Без fork: использует pkg_version
is_installed() {
  pkg_version "$1" >/dev/null
}

# Без grep/sed/head — один shell-цикл по кэшу
pkg_version() {
  local line pref
  [ -n "$OPKG_INSTALLED_CACHE" ] && [ "${OPKG_CACHE_DIRTY:-1}" = 0 ] || refresh_opkg_cache
  pref="$1 - "
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "$pref"*) printf '%s\n' "${line#"$pref"}"; return 0 ;;
    esac
  done <<EOF
$OPKG_INSTALLED_CACHE
EOF
  return 1
}

port_is_open() {
  local port="$1" ok=1 hex_port files=""
  if [ "$port" = "90" ] && [ -n "$PORT90_CACHE" ]; then
    [ "$PORT90_CACHE" = "1" ]
    return $?
  fi
  if [ -r /proc/net/tcp ] || [ -r /proc/net/tcp6 ]; then
    hex_port=$(printf '%04X' "$port")
    [ -r /proc/net/tcp ] && files="/proc/net/tcp"
    [ -r /proc/net/tcp6 ] && files="${files}${files:+ }/proc/net/tcp6"
    # shellcheck disable=SC2086
    awk -v hp=":${hex_port}" '
      NR > 1 && $4 == "0A" && index($2, hp) == (length($2) - length(hp) + 1) { found=1; exit }
      END { exit (found ? 0 : 1) }
    ' $files 2>/dev/null && ok=0
  elif command -v netstat >/dev/null 2>&1; then
    netstat -lnt 2>/dev/null | grep -qE "[.:]${port}[[:space:]]" && ok=0
  elif command -v ss >/dev/null 2>&1; then
    ss -lnt 2>/dev/null | grep -qE "[.:]${port}[[:space:]]" && ok=0
  fi
  if [ "$port" = "90" ]; then
    if [ "$ok" -eq 0 ]; then PORT90_CACHE=1; else PORT90_CACHE=0; fi
  fi
  return "$ok"
}

proc_running() {
  local name="$1" line
  [ -n "$PROC_CACHE" ] || refresh_proc_cache
  # Быстрая отсечка по подстроке без fork, затем проверка целого имени бинарника
  # (чтобы nfqws не срабатывал на nfqws2 / nfqws-menu.sh, а tg-ws-proxy — на tg-ws-proxy-rs)
  case "$PROC_CACHE" in
    *"$name"*) ;;
    *) return 1 ;;
  esac
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      *"/$name "*|*"/$name"|*" $name "*|*" $name") return 0 ;;
    esac
  done <<EOF
$PROC_CACHE
EOF
  return 1
}

# Запущен ли amneziawg: модуль ядра загружен или поднят интерфейс awg*.
# Вызывается только для awg (см. show_installed) — остальные kind'и проверяются напрямую.
service_is_up() {
  [ -d /sys/module/amneziawg ] && return 0
  if command -v awg >/dev/null 2>&1; then
    awg show interfaces 2>/dev/null | grep -q . && return 0
  fi
  if command -v ip >/dev/null 2>&1; then
    ip link show awg0 >/dev/null 2>&1 && return 0
  fi
  return 1
}

# Один awk: OPKG + PROC + UPD → готовые строки статуса (минимум fork на MIPS)
# Метки ⭡: ключи UPD_CACHE = nfqws-keenetic|nfqws2-keenetic|nfqws-keenetic-web|
#   tg-ws-proxy-rs|dpi-detector (см. upd_check_bg).
show_installed() {
  local out web_up=0 awg_up=0 with_legend=0
  local extras="" rs_ver dpi_ver _dpi_bin _awg_ver _tm_ver
  [ "${1:-}" = "--with-legend" ] && with_legend=1
  PORT90_CACHE=""
  [ "${OPKG_CACHE_DIRTY:-1}" = "1" ] && refresh_opkg_cache
  refresh_proc_cache

  echo
  printf '%s\n' "${BOLD}${LBL_INSTALLED}${NC}"

  # port 90 / awg — один раз
  port_is_open 90 && web_up=1
  service_is_up && awg_up=1

  # Внешние tool-версии (не из opkg) — до awk
  if [ -x "${TG_WS_PROXY_RS_BIN:-/usr/bin/tg-ws-proxy-rs}" ]; then
    rs_ver=$(tg_ws_proxy_rs_version 2>/dev/null) || rs_ver="ok"
    extras="${extras}tool|tg-ws-proxy-rs|${rs_ver:-ok}|tg-ws-proxy-rs
"
  fi
  _dpi_bin=$(dpi_detector_bin)
  if [ -x "$_dpi_bin" ]; then
    dpi_ver=$("$_dpi_bin" --version 2>/dev/null | head -1 | \
      sed -n 's/.*dpi-detector[[:space:]]\+\([^[:space:]]*\).*/\1/p') || dpi_ver="ok"
    extras="${extras}tool|dpi-detector|${dpi_ver:-ok}|
"
  fi
  if [ -x /usr/bin/telemt ] || [ -f /etc/init.d/telemt ]; then
    _tm_ver=""
    if [ -x /usr/bin/telemt ]; then
      _tm_ver=$(/usr/bin/telemt --version 2>/dev/null | head -n1 | sed -n 's/.*\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p')
    fi
    extras="${extras}tool|telemt|${_tm_ver:-ok}|telemt
"
  fi
  if [ -d /sys/module/amneziawg ] || command -v awg >/dev/null 2>&1; then
    _awg_ver=""
    if [ -r /sys/module/amneziawg/version ]; then
      _awg_ver=$(tr -d '\r\n' < /sys/module/amneziawg/version 2>/dev/null)
    fi
    extras="${extras}tool|amneziawg|${_awg_ver:-ok}|amneziawg
"
  fi
  # список сервисов в /etc/init.d
  if [ -d /etc/init.d ]; then
    local f base
    for f in /etc/init.d/nfqws*; do
      [ -f "$f" ] && [ -x "$f" ] || continue
      base=${f##*/}
      [ -n "$base" ] || continue
      # пакеты nfqws* и так показываются строками opkg — не дублировать
      case "$base" in
        nfqws-keenetic|nfqws2-keenetic|nfqws-keenetic-web) continue ;;
      esac
      extras="${extras}init|${base}
"
    done
  fi

  out=$(
    WEB_UP="$web_up" AWG_UP="$awg_up" \
    WITH_LEGEND="$with_legend" MENU_VER="$SCRIPT_VERSION" LBL_UPD_LEGEND="$LBL_UPD_LEGEND" \
    G="$GREEN" N="$NC" R="${RUN_MARK}" U="${UPD_MARK}" D="$DIM" \
    awk -v none="$LBL_NONE" '
    function ver_norm(v) {
      sub(/^[vV]/, "", v)
      sub(/\+.*/, "", v)
      if (!sub(/-r[0-9]+$/, "", v)) sub(/-[0-9]+$/, "", v)
      return v
    }
    function ver_gt(a, b,   i, na, nb, xa, xb, ca, cb) {
      a = ver_norm(a); b = ver_norm(b)
      if (a == "" || b == "" || a == b) return 0
      na = split(a, A, /[^0-9A-Za-z]+/)
      nb = split(b, B, /[^0-9A-Za-z]+/)
      for (i = 1; i <= na || i <= nb; i++) {
        xa = (i <= na) ? A[i] : "0"
        xb = (i <= nb) ? B[i] : "0"
        if (xa ~ /^[0-9]+$/ && xb ~ /^[0-9]+$/) {
          ca = xa + 0; cb = xb + 0
          if (ca > cb) return 1
          if (ca < cb) return 0
        } else {
          if (xa > xb) return 1
          if (xa < xb) return 0
        }
      }
      return 0
    }
    function row(name, ver, mark,   s) {
      s = sprintf("  %s%-22s%s %s%s", G, name, N, ver, mark)
      print s
      shown++
    }
    function mark_run(on) { return on ? R : "" }
    function mark_upd(pkg, localv,   rem) {
      rem = remote[pkg]
      if (rem == "" || localv == "" || rem == localv) return ""
      if (ver_gt(rem, localv)) {
        legend_cnt++
        legend_out = legend_out sprintf("\n  %s  %s → %s%s%s", D, pkg, G, rem, N)
        return U G rem N
      }
      return ""
    }
    function proc_has(s) { return PROC ~ ("(^|[[:space:]/])" s "([[:space:]]|$)") }

    BEGIN {
      section = "opkg"
      shown = 0
      legend_cnt = 0
      legend_out = ""
      G = ENVIRON["G"]; N = ENVIRON["N"]; R = ENVIRON["R"]
      U = ENVIRON["U"]; D = ENVIRON["D"]
      WEB_UP = ENVIRON["WEB_UP"] + 0
      AWG_UP = ENVIRON["AWG_UP"] + 0
      WITH_LEGEND = ENVIRON["WITH_LEGEND"] + 0
      MENU_VER = ENVIRON["MENU_VER"]
      LBL_UPD_LEGEND = ENVIRON["LBL_UPD_LEGEND"]
    }
    /^---PROC---$/ { section = "proc"; next }
    /^---UPD---$/  { section = "upd";  next }
    /^---EXTRA---$/ { section = "extra"; next }
    section == "opkg" {
      if ($0 ~ /^[^ ]+ - /) {
        pkg = $1
        ver = $0
        sub(/^[^ ]+ - /, "", ver)
        opkg[pkg] = ver
      }
      next
    }
    section == "proc" { PROC = PROC $0 "\n"; next }
    section == "upd" {
      if ($1 != "" && $1 != "checked") {
        rem = $0; sub(/^[^ ]+ /, "", rem)
        remote[$1] = rem
      }
      next
    }
    section == "extra" {
      if ($0 ~ /^tool\|/) {
        n = split($0, t, "|")
        # tool|name|ver
        tname = t[2]; tver = t[3]
        tools[tname] = tver
        next
      }
      if ($0 ~ /^init\|/) {
        svc = substr($0, 6)
        if (svc != "") inits[svc] = 1
        next
      }
      next
    }
    END {
      if (WITH_LEGEND && ("menu" in remote) && MENU_VER != "" && ver_gt(remote["menu"], MENU_VER)) {
        legend_cnt++
        legend_out = sprintf("\n  %s  menu → %s%s%s", D, G, remote["menu"], N)
      }

      # --- основные opkg-пакеты ---
      if ("nfqws-keenetic" in opkg) {
        m = mark_run(proc_has("nfqws")) mark_upd("nfqws-keenetic", opkg["nfqws-keenetic"])
        row("nfqws-keenetic", opkg["nfqws-keenetic"], m)
      }
      if ("nfqws2-keenetic" in opkg) {
        m = mark_run(proc_has("nfqws2")) mark_upd("nfqws2-keenetic", opkg["nfqws2-keenetic"])
        row("nfqws2-keenetic", opkg["nfqws2-keenetic"], m)
      }
      if ("nfqws-keenetic-web" in opkg) {
        m = mark_run(WEB_UP || proc_has("lighttpd")) mark_upd("nfqws-keenetic-web", opkg["nfqws-keenetic-web"])
        row("nfqws-keenetic-web", opkg["nfqws-keenetic-web"], m)
      }
      # tools (tg-ws, dpi, keenkit, telemt)
      if ("tg-ws-proxy-rs" in tools) {
        m = mark_run(proc_has("tg-ws-proxy-rs")) mark_upd("tg-ws-proxy-rs", tools["tg-ws-proxy-rs"])
        row("tg-ws-proxy-rs", tools["tg-ws-proxy-rs"], m)
      }
      if ("magitrickle" in opkg) {
        m = mark_run(proc_has("magitrickle")) mark_upd("magitrickle", opkg["magitrickle"])
        row("magitrickle", opkg["magitrickle"], m)
      }
      if ("dpi-detector" in tools) {
        m = mark_upd("dpi-detector", tools["dpi-detector"])
        row("dpi-detector", tools["dpi-detector"], m)
      }
      # awg-openwrt (AmneziaWG)
      if (("kmod-amneziawg" in opkg) || ("amneziawg-tools" in opkg) || ("luci-proto-amneziawg" in opkg) || ("amneziawg" in tools)) {
        aver = ("kmod-amneziawg" in opkg) ? opkg["kmod-amneziawg"] : (("amneziawg-tools" in opkg) ? opkg["amneziawg-tools"] : (("amneziawg" in tools) ? tools["amneziawg"] : "ok"))
        up = AWG_UP || proc_has("amneziawg")
        m = mark_run(up)
        row("awg-openwrt", aver, m)
      }
      if ("luci-app-telemt" in opkg) {
        tver = ("telemt" in opkg) ? opkg["telemt"] : opkg["luci-app-telemt"]
        m = mark_run(proc_has("telemt")) mark_upd("luci-app-telemt", opkg["luci-app-telemt"])
        row("luci-app-telemt", tver, m)
      } else if ("telemt" in opkg) {
        m = mark_run(proc_has("telemt")) mark_upd("telemt", opkg["telemt"])
        row("telemt", opkg["telemt"], m)
      } else if ("telemt" in tools) {
        m = mark_run(proc_has("telemt"))
        row("telemt", tools["telemt"], m)
      }

      # прочие init.d
      skip["nfqws"]=1; skip["nfqws2"]=1; skip["lighttpd"]=1
      skip["tg-ws-proxy"]=1; skip["tg-ws-proxy-rs"]=1; skip["magitrickle"]=1
      skip["telemt"]=1; skip["luci-app-telemt"]=1
      skip["kmod-amneziawg"]=1; skip["amneziawg-tools"]=1
      skip["luci-proto-amneziawg"]=1; skip["luci-app-amneziawg"]=1; skip["luci-i18n-amneziawg-ru"]=1
      skip["amneziawg"]=1; skip["awg-manager"]=1
      for (svc in inits) {
        if (svc in skip) continue
        ver = (svc in opkg) ? opkg[svc] : ""
        m = mark_run(proc_has(svc))
        row(svc, ver, m)
      }

      if (shown == 0) printf "  %s%s%s\n", D, none, N
      if (WITH_LEGEND && legend_cnt > 0) {
        printf "\n  %s%s%s%s", D, LBL_UPD_LEGEND, N, legend_out
      }
    }
    ' <<EOF
$OPKG_INSTALLED_CACHE
---PROC---
$PROC_CACHE
---UPD---
$( [ -f "${UPD_CACHE:-}" ] && cat "$UPD_CACHE" 2>/dev/null )
---EXTRA---
$extras
EOF
  )
  printf '%s\n' "$out"
  echo
}

nfqws_conf_path() {
  case "$1" in
    1) echo "${CONF_BASE_DIR}/nfqws/nfqws.conf" ;;
    2) echo "${CONF_BASE_DIR}/nfqws2/nfqws2.conf" ;;
  esac
}

# OpenWrt: procd-сервисы nfqws-keenetic / nfqws2-keenetic (или nfqws / nfqws2)
nfqws_init_path() {
  case "$1" in
    1)
      if [ -x "${INIT_BASE_DIR}/nfqws" ]; then
        echo "${INIT_BASE_DIR}/nfqws"
      elif [ -x "${INIT_BASE_DIR}/nfqws-keenetic" ]; then
        echo "${INIT_BASE_DIR}/nfqws-keenetic"
      elif [ -f "${INIT_BASE_DIR}/nfqws" ]; then
        echo "${INIT_BASE_DIR}/nfqws"
      else
        echo "${INIT_BASE_DIR}/nfqws-keenetic"
      fi
      ;;
    2)
      if [ -x "${INIT_BASE_DIR}/nfqws2" ]; then
        echo "${INIT_BASE_DIR}/nfqws2"
      elif [ -x "${INIT_BASE_DIR}/nfqws2-keenetic" ]; then
        echo "${INIT_BASE_DIR}/nfqws2-keenetic"
      elif [ -f "${INIT_BASE_DIR}/nfqws2" ]; then
        echo "${INIT_BASE_DIR}/nfqws2"
      else
        echo "${INIT_BASE_DIR}/nfqws2-keenetic"
      fi
      ;;
  esac
}

nfqws_lists_dir() {
  case "$1" in
    1) echo "${CONF_BASE_DIR}/nfqws" ;;
    2) echo "${CONF_BASE_DIR}/nfqws2/lists" ;;
  esac
}

# Выбор активной установленной версии (ставит HAS_NFQWS1/2; при согласии лениво грузит install)
need_nfqws_installed() {
  local has1=0 has2=0
  is_installed "nfqws-keenetic"  && has1=1
  is_installed "nfqws2-keenetic" && has2=1
  if [ "$has1" -eq 0 ] && [ "$has2" -eq 0 ]; then
    warn "Ни одна версия NFQWS не установлена."
    if confirm_yes "Перейти к установке?"; then
      module_need install && menu_install_nfqws
    fi
    return 1
  fi
  HAS_NFQWS1=$has1
  HAS_NFQWS2=$has2
  return 0
}

# $1 = allow_both (1|0). Ставит NFQWS_VER = 1|2|both
# NFQWS_VER is the result consumed by the calling module.
# shellcheck disable=SC2034
pick_nfqws_ver() {
  local allow_both="${1:-0}" c
  if [ "$HAS_NFQWS1" -eq 1 ] && [ "$HAS_NFQWS2" -eq 1 ]; then
    echo
    echo "Установлены обе версии."
    echo "  1) nfqws-keenetic  (v1)"
    echo "  2) nfqws2-keenetic (v2)"
    [ "$allow_both" = "1" ] && echo "  a) Обе"
    ask "${LBL_YOUR_CHOICE} [0]: "
    read_menu c || return 1
    case "$c" in
      1) NFQWS_VER=1 ;;
      2) NFQWS_VER=2 ;;
      a|A|а|А)
        [ "$allow_both" = "1" ] || return 1
        NFQWS_VER=both
        ;;
      *) return 1 ;;
    esac
  elif [ "$HAS_NFQWS1" -eq 1 ]; then
    NFQWS_VER=1
  else
    NFQWS_VER=2
  fi
  return 0
}

# Версия из raw VERSION (быстрые jsDelivr → ghproxy)
fetch_pkg_version_file() {
  local repo="$1" ver url _c _m _w
  _c="$CURL_CONNECT_TIMEOUT"; _m="$CURL_MAX_TIME"; _w="$WGET_TIMEOUT"
  CURL_CONNECT_TIMEOUT=4
  CURL_MAX_TIME=10
  WGET_TIMEOUT=10
  ver=""
  for url in \
    "https://fastly.jsdelivr.net/gh/${repo}@master/VERSION" \
    "https://cdn.jsdelivr.net/gh/${repo}@master/VERSION" \
    "https://ghproxy.net/https://raw.githubusercontent.com/${repo}/master/VERSION"
  do
    ver=$(_http_get_stdout "$url" 2>/dev/null | tr -d ' \t\r\n' | head -1)
    [ -n "$ver" ] && break
    ver=""
  done
  CURL_CONNECT_TIMEOUT="$_c"
  CURL_MAX_TIME="$_m"
  WGET_TIMEOUT="$_w"
  [ -n "$ver" ] || return 1
  printf '%s\n' "$ver"
}

# Аргумент --hostlist=.../rkn.list для указанной версии nfqws (путь — rkn_list_path)
rkn_hostlist_arg() {
  local p
  p=$(rkn_list_path "$1") || return 1
  printf '%s\n' "--hostlist=$p"
}

# Аргумент --hostlist-exclude=.../rkn.list для IP-профилей в CUSTOM
rkn_hostlist_exclude_arg() {
  local p
  p=$(rkn_list_path "$1") || return 1
  printf '%s\n' "--hostlist-exclude=$p"
}

# Путь к rkn.list для версии
rkn_list_path() {
  case "$1" in
    1) echo "$(nfqws_lists_dir 1)/rkn.list" ;;
    2) echo "$(nfqws_lists_dir 2)/rkn.list" ;;
    *) return 1 ;;
  esac
}

# Есть ли в конфиге привязка rkn.list (MODE_LIST / hostlist)
conf_has_rkn_hostlist() {
  local conf="$1" ver="$2" arg
  arg=$(rkn_hostlist_arg "$ver") || return 1
  [ -f "$conf" ] || return 1
  grep -qF -- "$arg" "$conf" 2>/dev/null
}

# Вставить --hostlist=.../rkn.list в MODE_LIST конфига и
# --hostlist-exclude=.../rkn.list в IP-профили NFQWS_ARGS_CUSTOM (идемпотентно).
# Возвращает 0 если успешно / уже есть, 1 при ошибке.
# $1=ver  $2=conf (опционально; по умолчанию nfqws_conf_path)
# $3=1 — не делать backup (уже сделан, напр. в apply_strategy)
inject_rkn_into_mode_list() {
  local ver="$1" conf="${2:-}" skip_backup="${3:-0}"
  local hostlist_arg exclude_arg user_list tmp_conf mode_ok=0
  _RKN_CONF_CHANGED=0

  hostlist_arg=$(rkn_hostlist_arg "$ver") || return 1
  exclude_arg=$(rkn_hostlist_exclude_arg "$ver") || return 1
  [ -z "$conf" ] && conf=$(nfqws_conf_path "$ver")
  [ -f "$conf" ] || { warn "Конфиг не найден: $conf — rkn не привязан."; return 1; }

  case "$ver" in
    1) user_list="$(nfqws_lists_dir 1)/user.list" ;;
    2) user_list="$(nfqws_lists_dir 2)/user.list" ;;
    *) return 1 ;;
  esac

  # --- 1) MODE_LIST: --hostlist=.../rkn.list ---
  if grep -qF -- "$hostlist_arg" "$conf" 2>/dev/null; then
    info "MODE_LIST уже содержит $hostlist_arg"
    mode_ok=1
  elif grep -qE '^[[:space:]]*MODE_LIST=' "$conf" 2>/dev/null; then
    [ "$skip_backup" = "1" ] || { backup_file "$conf" || return 1; skip_backup=1; }
    # Вставляем --hostlist=...rkn.list перед закрывающей кавычкой.
    # awk надёжнее busybox sed (пробелы, пустые кавычки, CRLF, single quotes).
    tmp_conf="$conf.mode.$$"
    awk -v arg="$hostlist_arg" '
      BEGIN { done=0; in_ml=0; qchar="\""; indent="           " }
      /^[[:space:]]*MODE_LIST=/ && !done {
        line=$0
        sub(/\r$/, "", line)
        # MODE_LIST="content" / MODE_LIST=\047content\047 → ... content arg"
        if (match(line, /^[[:space:]]*MODE_LIST=["\047]/)) {
          prefix = substr(line, 1, RSTART+RLENGTH-1)
          q = substr(line, RSTART+RLENGTH-1, 1)
          rest = substr(line, RSTART+RLENGTH)
          if (index(rest, q) > 0) {
            qpos = index(rest, q)
            content = substr(rest, 1, qpos-1)
            gsub(/[ \t]+$/, "", content)
            if (content == "")
              print prefix arg q substr(rest, qpos+1)
            else
              print prefix content " " arg q substr(rest, qpos+1)
            done=1
          } else {
            print line
            in_ml=1
            qchar=q
          }
        } else {
          print line " " arg
          done=1
        }
        next
      }
      in_ml {
        line=$0
        sub(/\r$/, "", line)
        if (match(line, /^[ \t]+/)) {
          indent = substr(line, RSTART, RLENGTH)
        }
        qpos = index(line, qchar)
        if (qpos > 0) {
          before = substr(line, 1, qpos-1)
          after = substr(line, qpos)
          gsub(/[ \t]+$/, "", before)
          if (before != "") print before
          print indent arg after
          in_ml=0
          done=1
          next
        }
        print line
        next
      }
      { print }
    ' "$conf" > "$tmp_conf" && mv "$tmp_conf" "$conf" || { rm -f "$tmp_conf"; return 1; }
    if grep -qF -- "$hostlist_arg" "$conf" 2>/dev/null; then
      info "В MODE_LIST добавлено: $hostlist_arg"
      _RKN_CONF_CHANGED=1
      mode_ok=1
    else
      warn "Не удалось изменить MODE_LIST автоматически — добавьте вручную:"
      warn "  MODE_LIST=\"... $hostlist_arg\""
      rm -f "$tmp_conf"
    fi
  else
    # MODE_LIST отсутствует — создаём с user.list + rkn
    [ "$skip_backup" = "1" ] || { backup_file "$conf" || return 1; skip_backup=1; }
    printf '\nMODE_LIST="--hostlist=%s %s"\n' "$user_list" "$hostlist_arg" >> "$conf" || return 1
    info "MODE_LIST создан с user.list и rkn.list"
    _RKN_CONF_CHANGED=1
    mode_ok=1
  fi

  # --- 2) CUSTOM: --hostlist-exclude=.../rkn.list перед --ipset=.../ipset.list ---
  # Работаем строго внутри NFQWS_ARGS_CUSTOM="...|\047...\047", по 1 exclude на профиль (--new). Идемпотентно.
  tmp_conf="$conf.rkn.$$"
  if awk -v rkn_ex="$exclude_arg" '
    function add_ex(s) {
      if (index(s, rkn_ex) > 0) { profile_has_rkn=1; return s }
      if (profile_has_rkn) return s
      if (match(s, /(^|[[:space:]])--ipset=\/[^[:space:]\047"]*\/ipset\.list/)) {
        profile_has_rkn=1
        # сохранить пробел перед --ipset, если он попал в match
        if (substr(s, RSTART, 1) ~ /[[:space:]]/) {
          return substr(s, 1, RSTART) rkn_ex " " substr(s, RSTART+1)
        }
        return substr(s, 1, RSTART-1) rkn_ex " " substr(s, RSTART)
      }
      return s
    }
    function proc_inline(body,   out, seg, delim) {
      out=""
      while (match(body, /(^|[[:space:]])--new([[:space:]]|$)/)) {
        seg = substr(body, 1, RSTART-1)
        delim = substr(body, RSTART, RLENGTH)
        body = substr(body, RSTART+RLENGTH)
        out = out add_ex(seg) delim
        profile_has_rkn=0
      }
      return out add_ex(body)
    }
    BEGIN { in_custom=0; profile_has_rkn=0; qchar="\"" }
    {
      line=$0
      sub(/\r$/, "", line)

      # комментарии — без изменений (иначе «голый» exclude рядом с # --ipset)
      if (line ~ /^[[:space:]]*#/) { print line; next }

      if (!in_custom && match(line, /^[[:space:]]*NFQWS_ARGS_CUSTOM=["\047]/)) {
        in_custom=1
        profile_has_rkn=0
        qchar = substr(line, RSTART+RLENGTH-1, 1)
        pfx = substr(line, 1, RSTART+RLENGTH-1)
        rest = substr(line, RSTART+RLENGTH)
        print pfx proc_inline(rest)
        if (rest ~ (qchar "[[:space:]]*$")) in_custom=0
        next
      }

      if (in_custom) {
        if (line ~ /(^|[[:space:]])--new([[:space:]]|$)/) {
          print proc_inline(line)
        } else {
          if (index(line, rkn_ex) > 0) profile_has_rkn=1
          if (!profile_has_rkn && line ~ /(^|[[:space:]])--ipset=\/[^[:space:]\047"]*\/ipset\.list/) {
            if (line ~ /ipset-exclude|ipset_exclude/) {
              line = add_ex(line)
            } else {
              indent=line
              sub(/[^ \t].*/, "", indent)
              if (indent == "") indent="                   "
              print indent rkn_ex
              profile_has_rkn=1
            }
          }
          print line
        }
        if (line ~ (qchar "[[:space:]]*$")) in_custom=0
        next
      }

      print line
    }
  ' "$conf" > "$tmp_conf" && [ -s "$tmp_conf" ]; then
    if cmp -s "$conf" "$tmp_conf" 2>/dev/null; then
      if grep -qF -- "$exclude_arg" "$conf" 2>/dev/null; then
        info "CUSTOM уже содержит $exclude_arg"
      else
        info "CUSTOM: нет IP-профилей (--ipset=.../ipset.list) для exclude (пропуск)"
      fi
      rm -f "$tmp_conf"
    else
      [ "$skip_backup" = "1" ] || { backup_file "$conf" || { rm -f "$tmp_conf"; return 1; }; skip_backup=1; }
      mv "$tmp_conf" "$conf" || { rm -f "$tmp_conf"; return 1; }
      _RKN_CONF_CHANGED=1
      info "В CUSTOM добавлен $exclude_arg (IP-профили)"
    fi
  else
    rm -f "$tmp_conf"
    warn "Не удалось обработать NFQWS_ARGS_CUSTOM для exclude rkn.list"
    return 1
  fi

  [ "$mode_ok" -eq 1 ] || return 1
  return 0
}

hdp_installed() {
  [ -x /etc/init.d/https-dns-proxy ] && return 0
  command -v https-dns-proxy >/dev/null 2>&1 && return 0
  return 1
}

reload_dns_service() {
  local init="$INIT_BASE_DIR/dnsmasq"
  if [ -x "$init" ] && { "$init" reload || "$init" restart; }; then
    info "dnsmasq перечитан."
    return 0
  fi
  error "Не удалось перечитать dnsmasq"
  return 1
}

# ---------------------------------------------------------------------------
# 99. Обновить скрипт
# ---------------------------------------------------------------------------
extract_script_version() {
  local src="${1:--}"
  grep -E '^SCRIPT_VERSION=' "$src" 2>/dev/null | head -1 | \
    sed -n 's/^SCRIPT_VERSION="\([^"]*\)".*/\1/p'
}

# Канонический путь скрипта меню: установленная копия, иначе та, из которой
# запущены сейчас (иначе п.99 пишет в один файл, а `menu` ссылается на другой)
menu_script_target() {
  local t="/usr/bin/nfqws-menu.sh"
  if [ ! -f "$t" ] && [ -n "${SCRIPT_PATH:-}" ] && [ -f "$SCRIPT_PATH" ]; then
    case "$SCRIPT_PATH" in
      */menu) ;;
      /usr/*|/etc/*|/root/*|/tmp/*) t="$SCRIPT_PATH" ;;
    esac
  fi
  printf '%s\n' "$t"
}

update_self() {
  local dest tmp
  dest=$(menu_script_target)
  tmp=$(menu_mktemp update) || return 1
  local remote_ver url

  info "Скачивание nfqws-menu.sh ..."
  url="${RAW_BASE}/nfqws-menu.sh"
  if ! download_file "$url" "$tmp" sh min=50000 connect=5 timeout=40; then
    rm -f "$tmp"
    error "Не удалось скачать целый скрипт ни с одного источника"
    return 1
  fi
  if ! grep -q 'SCRIPT_VERSION=' "$tmp" 2>/dev/null; then
    error "В файле нет SCRIPT_VERSION"
    rm -f "$tmp"
    return 1
  fi

  remote_ver=$(extract_script_version "$tmp")
  [ -z "$remote_ver" ] && remote_ver="?"
  if [ "$remote_ver" = "$SCRIPT_VERSION" ]; then
    info "Уже актуальная версия: v${SCRIPT_VERSION}"
    rm -f "$tmp"
    return 0
  fi

  info "Установка v${remote_ver} (было v${SCRIPT_VERSION}) → $dest"
  # dest — сам работающий скрипт: пишем в .new на той же ФС и mv -f (атомарно).
  # Прямая cat > $dest при обрыве записи (нет места) портит меню без отката.
  if ! cat "$tmp" > "${dest}.new"; then
    error "Не удалось записать ${dest}.new"
    rm -f "$tmp" "${dest}.new"
    return 1
  fi
  chmod +x "${dest}.new" 2>/dev/null || true
  if ! mv -f "${dest}.new" "$dest"; then
    error "Не удалось заменить $dest"
    rm -f "$tmp" "${dest}.new"
    return 1
  fi
  rm -f "$tmp"
  rm -f "${UPD_CACHE}" "${CACHE_DIR}/updates.cache" 2>/dev/null || true
  SCRIPT_PATH="$dest"
  export SCRIPT_PATH
  ensure_menu_symlink
  upd_cleanup
  trap - USR1 HUP INT TERM EXIT 2>/dev/null || true
  trap '' USR1 2>/dev/null || true
  info "Перезапуск меню..."
  exec sh "$dest"
}

# ---------------------------------------------------------------------------
# 10–14. Утилиты
# ---------------------------------------------------------------------------
# Shared by service.sh and dpi-detector.sh.
# shellcheck disable=SC2034
DPI_DETECTOR_INSTALL_URL="https://raw.githubusercontent.com/Runnin4ik/dpi-detector/rust/install.sh"

# dpi-detector: приоритет /usr/bin (OpenWrt), fallback /usr/local/bin или /tmp
dpi_detector_bin() {
  if [ -x /usr/bin/dpi-detector ]; then
    echo "/usr/bin/dpi-detector"
  elif [ -x /usr/local/bin/dpi-detector ]; then
    echo "/usr/local/bin/dpi-detector"
  elif command -v dpi-detector >/dev/null 2>&1; then
    command -v dpi-detector
  elif [ -x /tmp/dpi-detector ]; then
    echo "/tmp/dpi-detector"
  else
    echo "/usr/bin/dpi-detector"
  fi
}

# Перенести dpi-detector в /usr/bin, если установщик положил бинарник в /usr/local/bin или /tmp
_dpi_detector_promote() {
  local src
  [ -x /usr/bin/dpi-detector ] && return 0
  for src in /usr/local/bin/dpi-detector /tmp/dpi-detector; do
    if [ -x "$src" ]; then
      cp -f "$src" /usr/bin/dpi-detector 2>/dev/null && chmod +x /usr/bin/dpi-detector && return 0
    fi
  done
  return 1
}

is_tg_ws_proxy_rs_installed() { [ -x "${TG_WS_PROXY_RS_BIN:-/usr/bin/tg-ws-proxy-rs}" ]; }

tg_ws_proxy_rs_version() {
  "$TG_WS_PROXY_RS_BIN" --version 2>/dev/null | head -1 | \
    sed -n 's/.*[[:space:]]\([0-9][0-9.]*\)[[:space:]]*$/\1/p'
}

is_telemt_installed() {
  is_installed "luci-app-telemt" || is_installed "telemt" || \
    [ -x /usr/bin/telemt ] || [ -f /etc/init.d/telemt ] || [ -f /etc/config/telemt ]
}

is_dpi_detector_installed() {
  [ -x "$(dpi_detector_bin)" ] || command -v dpi-detector >/dev/null 2>&1
}

dpi_detector_version() {
  local bin
  bin=$(dpi_detector_bin)
  [ -x "$bin" ] || return 1
  "$bin" --version 2>/dev/null | head -1 | \
    sed -n 's/.*dpi-detector[[:space:]]\+\([^[:space:]]*\).*/\1/p'
}

is_awg_openwrt_installed() {
  is_installed "amneziawg-tools" || is_installed "kmod-amneziawg" || is_installed "luci-proto-amneziawg" || [ -d /sys/module/amneziawg ] || command -v awg >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# 7. Смена активных fake:blob
# ---------------------------------------------------------------------------
nfqws_blobs_dir() {
  case "$1" in
    1) echo "${CONF_BASE_DIR}/nfqws" ;;
    2) echo "${CONF_BASE_DIR}/nfqws2/blobs" ;;
  esac
}

# Принудительная остановка nfqws/nfqws2 перед remove/reinstall.
# init is_running() ломается на пустом pidfile (bad number / kill without pid),
# из-за чего процесс остаётся висеть после opkg remove.
_stop_nfqws_hard() {
  local ver="$1" init proc pidf
  case "$ver" in
    1) proc="nfqws";  pidf="/var/run/nfqws.pid" ;;
    2) proc="nfqws2"; pidf="/var/run/nfqws2.pid" ;;
    *) return 0 ;;
  esac
  init=$(nfqws_init_path "$ver")
  [ -x "$init" ] && "$init" stop 2>/dev/null || true
  killall "$proc" 2>/dev/null || true
  rm -f "$pidf"
}

menu_remove() {
  echo
  printf '%s\n' "${BOLD}Что удалить?${NC}"
  echo

  refresh_opkg_cache

  local items="" p i=1 target idx choice
  is_installed "nfqws-keenetic"     && items="$items nfqws-keenetic"
  is_installed "nfqws2-keenetic"    && items="$items nfqws2-keenetic"
  is_installed "nfqws-keenetic-web" && items="$items nfqws-keenetic-web"
  is_dpi_detector_installed         && items="$items dpi-detector"
  is_awg_openwrt_installed          && items="$items awg-openwrt"
  is_tg_ws_proxy_rs_installed       && items="$items tg-ws-proxy-rs"
  is_installed "magitrickle"        && items="$items magitrickle"
  is_telemt_installed               && items="$items luci-app-telemt"

  if [ -n "$items" ]; then
    for p in $items; do
      printf "  [%d] %s\n" "$i" "$p"
      i=$((i + 1))
    done
  else
    warn "Установленных пакетов не найдено."
  fi
  echo "  [a] Удалить все пакеты NFQWS"
  echo "  [b] Удалить резервные копии (.bak.* / *-opkg)"
  echo "  [0] ${LBL_BACK_ITEM}"
  echo
  ask "${LBL_YOUR_CHOICE} [0]: "
  read_menu choice || return 0

  case "$choice" in
    0|"") return ;;
    b|B|б|Б) module_need service || return; remove_backups ;;
    a|A|а|А)
      if confirm_no "Точно удалить все пакеты NFQWS (и dpi-detector, если есть)?"; then
        _stop_nfqws_hard 2
        _stop_nfqws_hard 1
        pkg_remove nfqws-keenetic-web nfqws2-keenetic nfqws-keenetic 2>/dev/null || true
        _stop_nfqws_hard 2
        _stop_nfqws_hard 1
        module_need dpi-detector || return
        remove_dpi_detector
        info "Удаление завершено."
      fi
      ;;
    *)
      idx=1; target=""
      for p in $items; do
        [ "$idx" = "$choice" ] && { target="$p"; break; }
        idx=$((idx + 1))
      done
      [ -z "$target" ] && { warn "Неверный выбор"; return; }
      confirm_no "Удалить $target?" || return
      case "$target" in
        dpi-detector)  module_need dpi-detector || return; remove_dpi_detector ;;
        awg-openwrt|awg-manager) module_need awg || return; remove_awg_openwrt ;;
        tg-ws-proxy-rs) module_need tgws || return; remove_tg_ws_proxy_rs ;;
        magitrickle)   module_need magitrickle || return; remove_magitrickle ;;
        telemt|luci-app-telemt) module_need telemt || return; remove_telemt ;;
        nfqws-keenetic|nfqws2-keenetic)
          module_need service || return
          remove_nfqws_pkg "$target" || true
          info "$target удалён."
          ;;
        *)
          pkg_remove "$target"
          info "$target удалён."
          ;;
      esac
      ;;
  esac
}

menu_service() {
  local schoice
  while true; do
    echo
    printf '%s\n' "${BOLD}${CYAN}[::]  ${LBL_REMOVE} (S)${NC}"
    echo "      1. $LBL_S1"
    echo "      2. $LBL_S2"
    echo "      3. $LBL_S3"
    echo "      U. $LBL_U"
    echo "      0. ${LBL_BACK_ITEM}"
    echo
    ask "${LBL_YOUR_CHOICE} [0]: "
    read_menu schoice || return 0
    case "$schoice" in
      1) module_need service || return 0; service_upx_compress || true ;;
      2) module_need service || return 0; service_mirror_menu || true ;;
      3) module_need service || return 0; service_opkg_repair || true ;;
      U|u) module_need service || return 0; opkg_upgrade_all || true ;;
      0|"") return 0 ;;
      *) warn "Неверный выбор." ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# Проверка новых версий: в фоне, чтобы меню открывалось сразу
# ---------------------------------------------------------------------------
# Меню не ждёт сеть: версии с сервера тянет отдельный процесс, он кладёт их в
# кэш и будит меню сигналом USR1, по которому цикл перерисовывает экран. Метки
# появляются сами через секунду-другую после открытия, а сам экран рисуется
# мгновенно — в том числе когда GitHub недоступен.
#
# В кэше лежат только версии с сервера, без сравнения: сравнение с
# установленными делается при отрисовке, поэтому после обновления метка
# исчезает сразу и перепроверка для этого не нужна.
UPD_CACHE="${RUNTIME_CACHE_DIR}/updates.cache"

# Версия с сервера в stdout (curl стримит Range без tmp-файла)
upd_menu_version() {
  local url alt ver
  url="${RAW_BASE}/nfqws-menu.sh"
  http_client_probe >/dev/null 2>&1 || return 1
  for alt in $(github_alt_urls "$url"); do
    if [ "$HTTP_CLIENT" = "curl" ]; then
      ver=$(curl -fsS -m 8 -r 0-2047 "$alt" 2>/dev/null | extract_script_version -) || ver=""
    else
      ver=$(_http_get_stdout "$alt" 2>/dev/null | head -n 30 | extract_script_version -) || ver=""
    fi
    if [ -n "$ver" ]; then
      printf '%s' "$ver"
      return 0
    fi
  done
  return 1
}

# Извлечь тег из GitHub Releases API (работает и с curl, и через _http_get_stdout/wget).
_upd_fetch_release_tag_api() {   # $1 = api_url
  local alt json tag
  http_client_probe >/dev/null 2>&1 || return 1
  for alt in $(github_alt_urls "$1"); do
    if [ "$HTTP_CLIENT" = "curl" ]; then
      json=$(curl -fsS -m 10 -H 'Accept: application/vnd.github+json' "$alt" 2>/dev/null) || json=""
    else
      json=$(_http_get_stdout "$alt" 2>/dev/null) || json=""
    fi
    [ -n "$json" ] || continue
    tag=$(printf '%s' "$json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
    [ -n "$tag" ] || continue
    printf '%s' "${tag#v}"
    return 0
  done
  return 1
}

# Тег последнего стабильного релиза: быстрый редирект releases/latest (curl),
# либо fallback на API releases/latest через зеркала (в т.ч. для систем без curl).
upd_release_tag() {   # $1 = owner/repo
  local repo="$1" loc
  if http_client_probe >/dev/null 2>&1 && [ "$HTTP_CLIENT" = "curl" ]; then
    loc=$(curl -sS -m 8 -o /dev/null -w '%{redirect_url}' "https://github.com/${repo}/releases/latest" 2>/dev/null) || loc=""
    case "$loc" in
      */releases/tag/*)
        loc="${loc##*/releases/tag/}"
        printf '%s' "${loc#v}"
        return 0
        ;;
    esac
  fi
  _upd_fetch_release_tag_api "https://api.github.com/repos/${repo}/releases/latest"
}

# Новейший релиз включая pre-release (API releases?per_page=1).
# Нужен для dpi-detector: все теги — prerelease, /releases/latest пустой.
upd_release_tag_any() {   # $1 = owner/repo
  _upd_fetch_release_tag_api "https://api.github.com/repos/$1/releases?per_page=1"
}

upd_abort() {
  local pid
  for pid in $2; do
    command -v pkill >/dev/null 2>&1 && pkill -TERM -P "$pid" 2>/dev/null || true
    kill "$pid" 2>/dev/null || true
  done
  rm -f "$1" "$1".* 2>/dev/null || true
  exit 0
}

# Версии с сервера в кэш (параллельно в фоне). Проверяются только установленные.
upd_check_bg() {
  local tmp="${UPD_CACHE}.tmp.$$" pids="" pid pair pkg repo f ver
  mkdir -p "$RUNTIME_CACHE_DIR" 2>/dev/null || true
  : > "$tmp" || return 1
  trap 'upd_abort "$tmp" "$pids"' TERM HUP INT

  ( ver=$(upd_menu_version 2>/dev/null) || ver=""
    [ -n "$ver" ] && printf 'menu %s\n' "$ver" > "${tmp}.menu" ) &
  pids="$pids $!"

  for pair in \
    nfqws-keenetic:nfqws/nfqws-keenetic \
    nfqws2-keenetic:nfqws/nfqws2-keenetic \
    nfqws-keenetic-web:nfqws/nfqws-keenetic-web
  do
    pkg="${pair%%:*}"; repo="${pair#*:}"
    is_installed "$pkg" || continue
    ( ver=$(fetch_pkg_version_file "$repo" 2>/dev/null) || ver=""
      [ -n "$ver" ] && printf '%s %s\n' "$pkg" "$ver" > "${tmp}.${pkg}" ) &
    pids="$pids $!"
  done

  if is_tg_ws_proxy_rs_installed; then
    ( ver=$(upd_release_tag "valnesfjord/tg-ws-proxy-rs" 2>/dev/null) || ver=""
      [ -n "$ver" ] && printf 'tg-ws-proxy-rs %s\n' "$ver" > "${tmp}.tgws" ) &
    pids="$pids $!"
  fi
  if is_dpi_detector_installed; then
    # все релизы dpi-detector — pre-release; /releases/latest их не видит
    ( ver=$(upd_release_tag_any "Runnin4ik/dpi-detector" 2>/dev/null) || ver=""
      [ -n "$ver" ] && printf 'dpi-detector %s\n' "$ver" > "${tmp}.dpi" ) &
    pids="$pids $!"
  fi

  for pid in $pids; do
    wait "$pid" 2>/dev/null || true
    pids=${pids#*"$pid"}
  done
  for f in "${tmp}".*; do
    [ -s "$f" ] && cat "$f" >> "$tmp" 2>/dev/null || true
  done
  rm -f "${tmp}".* 2>/dev/null || true
  trap - TERM HUP INT
  # Время проверки пишется всегда: иначе неудачный прогон повторялся бы на
  # каждом входе в меню.
  printf 'checked %s\n' "$(date +%s)" >> "$tmp"
  mv "$tmp" "$UPD_CACHE" 2>/dev/null || { rm -f "$tmp"; return 1; }
  # USR1 только если есть реальные метки — иначе лишний clear меню
  if ! upd_has_pending; then
    return 0
  fi
  if [ -r "/proc/${MENU_PID}/cmdline" ] &&
     tr -d '\0' < "/proc/${MENU_PID}/cmdline" 2>/dev/null | grep -q 'nfqws-menu'
  then
    kill -USR1 "$MENU_PID" 2>/dev/null || true
  fi
  return 0
}

# Кэш моложе TTL — сеть не нужна.
upd_cache_fresh() {
  local checked now
  [ -f "$UPD_CACHE" ] || return 1
  checked=$(sed -n 's/^checked //p' "$UPD_CACHE" 2>/dev/null | head -1)
  case "$checked" in
    ''|*[!0-9]*) return 1 ;;
  esac
  now=$(date +%s)
  [ $((now - checked)) -lt "$UPD_TTL" ]
}

# Блокировка одного экземпляра. Активную сессию не прерываем.
MENU_PIDFILE="/tmp/nfqws-menu.pid"

ensure_single_instance() {
  local old="" lock="$MENU_PIDFILE.lock"
  if ! mkdir "$lock" 2>/dev/null; then
    [ -s "$lock/pid" ] || sleep 1
    if [ -s "$lock/pid" ]; then
      IFS= read -r old < "$lock/pid" || return 1
      case "$old" in ''|*[!0-9]*) return 1 ;; esac
      if kill -0 "$old" 2>/dev/null; then
        error "Меню уже запущено (PID $old)"
        return 1
      fi
      # Serialize recovery of a lock left after SIGKILL.
      mkdir "$lock/recover" 2>/dev/null || return 1
      if [ "$(cat "$lock/pid" 2>/dev/null)" != "$old" ]; then
        rmdir "$lock/recover"
        return 1
      fi
      rm -f "$lock/pid"
      rmdir "$lock/recover" && rmdir "$lock" && mkdir "$lock" || return 1
    else
      # Recover an empty lock directory left by SIGKILL before pid write.
      mkdir "$lock/recover" 2>/dev/null || return 1
      if [ -s "$lock/pid" ]; then
        rmdir "$lock/recover"
        return 1
      fi
      rm -f "$lock/pid"
      rmdir "$lock/recover" && rmdir "$lock" && mkdir "$lock" || return 1
    fi
  fi
  if ! printf '%s\n' "$$" > "$lock/pid"; then
    rm -f "$lock/pid"
    rmdir "$lock"
    return 1
  fi
  MENU_PID=$$
  MENU_TMP_DIR=$(mktemp -d /tmp/nfqws-menu.XXXXXX 2>/dev/null) || MENU_TMP_DIR=""
  trap 'upd_cleanup' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  printf '%s\n' "$$" > "$MENU_PIDFILE" || return 1
}

upd_cleanup() {
  [ -n "${MENU_PID:-}" ] || return 0
  MENU_PID=""
  trap '' HUP INT TERM
  if [ -n "${REMOTE_PID:-}" ]; then
    kill -KILL "$REMOTE_PID" 2>/dev/null || true
    wait "$REMOTE_PID" 2>/dev/null || true
    REMOTE_PID=""
  fi
  [ -z "${UPD_JOB:-}" ] || { kill "$UPD_JOB" 2>/dev/null || true; wait "$UPD_JOB" 2>/dev/null || true; }
  [ -z "${UPX_STOPPED:-}" ] || upx_resume || true
  [ -z "${STRATEGY_BACKUP:-}" ] || strategy_rollback || true
  [ -z "${STRATEGY_STAGE:-}" ] || rm -f "$STRATEGY_STAGE" "$STRATEGY_STAGE.tmp.$$" "$STRATEGY_STAGE.mode.$$" "$STRATEGY_STAGE.rkn.$$"
  rm -f "${UPD_CACHE}.tmp.$$" 2>/dev/null || true
  if [ "$(cat "$MENU_PIDFILE.lock/pid" 2>/dev/null)" = "$$" ]; then
    rm -f "$MENU_PIDFILE" "$MENU_PIDFILE.lock/pid"
    rmdir "$MENU_PIDFILE.lock" 2>/dev/null || true
  fi
  if [ -n "${MENU_TMP_DIR:-}" ]; then
    rm -rf "$MENU_TMP_DIR" 2>/dev/null || true
    MENU_TMP_DIR=""
  fi
  rm -f /tmp/nfqws-*."$$" /tmp/nfqws-*-"$$" /tmp/nfqws-*."$$".* /tmp/nfqws-*-"$$".* 2>/dev/null || true
  return 0
}

# Один раз при входе в меню: подписка на сигнал и, если кэш устарел, фоновый
# процесс. Кэш свежий — метки рисуются сразу, без единого запроса.
upd_start() {
  trap 'UPD_REDRAW=1' USR1 2>/dev/null || true
  # NFQWS_MENU_UPDATE_BG=0 — без фоновой проверки (без второго кадра)
  case "${NFQWS_MENU_UPDATE_BG:-1}" in
    0|false|FALSE|no|NO) return 0 ;;
  esac
  upd_cache_fresh && return 0
  ( upd_check_bg ) </dev/null >/dev/null 2>&1 &
  UPD_JOB=$!
  return 0
}

# Версия с сервера для ключа (пусто — данных нет).
upd_remote() {
  [ -f "$UPD_CACHE" ] || return 0
  sed -n "s/^$1 //p" "$UPD_CACHE" 2>/dev/null | head -1
}

# Установленная версия для ключа.
upd_local() {
  local _v
  case "$1" in
    menu)           printf '%s' "$SCRIPT_VERSION" ;;
    tg-ws-proxy-rs) tg_ws_proxy_rs_version 2>/dev/null ;;
    dpi-detector)   dpi_detector_version 2>/dev/null ;;
    awg-openwrt|awg-manager)
      _v=$(pkg_version "kmod-amneziawg" 2>/dev/null)
      [ -z "$_v" ] && _v=$(pkg_version "amneziawg-tools" 2>/dev/null)
      printf '%s' "$_v"
      ;;
    *)              pkg_version "$1" 2>/dev/null ;;
  esac
  return 0
}

# Нормализация для сравнения: v1.2.3+r3 → 1.2.3; 1.2.3-1 → 1.2.3; 1.2.3-r0 → 1.2.3
# (build +rN / opkg -N / apk -rN не считаются «новее upstream»).
# Zero-fork реализация на чистом ash/POSIX shell (без вызовов sed/awk).
ver_norm() {
  local v="$1" tail
  case "$v" in [vV]*) v="${v#[vV]}" ;; esac
  case "$v" in *+*) v="${v%%+*}" ;; esac
  case "$v" in *-*)
    tail="${v##*-}"
    case "$tail" in r[0-9]*) tail="${tail#r}" ;; esac
    case "$tail" in ''|*[!0-9]*) ;; *) v="${v%-*}" ;; esac
    ;;
  esac
  printf '%s' "$v"
}

# Сравнение версий a > b (semver-подобно: 1.2.10 > 1.2.9). 0 = да.
# Ревизионный суффикс (-1, +rN) отсекается у обеих сторон через ver_norm.
ver_gt() {
  local a b ia ib n=1
  a=$(ver_norm "$1")
  b=$(ver_norm "$2")
  [ -n "$a" ] && [ -n "$b" ] || return 1
  [ "$a" = "$b" ] && return 1
  while [ $n -le 8 ]; do
    ia="${a%%.*}"; ib="${b%%.*}"
    case "$ia" in ''|*[!0-9]*) ia=0 ;; esac
    case "$ib" in ''|*[!0-9]*) ib=0 ;; esac
    [ "$ia" -gt "$ib" ] 2>/dev/null && return 0
    [ "$ia" -lt "$ib" ] 2>/dev/null && return 1
    [ "$a" = "$ia" ] && a=0 || a="${a#*.}"
    [ "$b" = "$ib" ] && b=0 || b="${b#*.}"
    [ "$a" = "0" ] && [ "$b" = "0" ] && [ $n -gt 1 ] && return 1
    n=$((n + 1))
  done
  return 1
}

# Есть ли хоть одна метка обновления по текущему кэшу.
upd_has_pending() {
  local key rest
  [ -f "$UPD_CACHE" ] || return 1
  while read -r key rest; do
    case "$key" in ''|checked) continue ;; esac
    [ -n "$(upd_mark "$key")" ] && return 0
  done < "$UPD_CACHE"
  return 1
}

# Метка: только если на сервере НОВЕЕ, чем установлено. « ⭡1.2.7».
upd_mark() {
  local remote installed
  remote=$(upd_remote "$1")
  [ -n "$remote" ] || return 0
  installed=$(upd_local "$1")
  [ -n "$installed" ] || return 0
  [ "$remote" = "$installed" ] && return 0
  ver_gt "$remote" "$installed" || return 0
  # стрелка + версия на сервере зелёным
  printf '%s%s%s%s' "$UPD_MARK" "$GREEN" "$remote" "$NC"
  return 0
}

_check_upd_redraw() {
  [ "$UPD_REDRAW" = 1 ] || return 1
  UPD_REDRAW=0
  READ_RC=1
  return 0
}

# Чтение выбора с оглядкой на фоновую проверку. READ_RC: 0 — ввод получен,
# 1 — перерисовать (пришла проверка), 2 — stdin закрыт (меню завершается).
# На BusyBox/ash USR1 часто НЕ прерывает блокирующий read — поэтому на TTY
# крутим read -t 1 и сами смотрим UPD_REDRAW (перерисовка без Enter).
read_choice() {
  local _var="$1"
  READ_RC=0
  if [ -t 0 ]; then
    # Пока фоновая проверка жива — ждём USR1 по 1с, чтобы перерисовать без Enter;
    # как только завершилась — переходим на блокирующий read (0 пробуждений CPU).
    while [ -n "${UPD_JOB:-}" ]; do
      _check_upd_redraw && return 1
      if [ ! -t 0 ]; then
        READ_RC=2
        return 1
      fi
      if ! kill -0 "$UPD_JOB" 2>/dev/null; then
        UPD_JOB=""
        _check_upd_redraw && return 1
        break
      fi
      # shellcheck disable=SC3045
    if read -r -t 1 "${_var?}" 2>/dev/null; then
        return 0
      fi
      if [ ! -t 0 ]; then
        READ_RC=2
        return 1
      fi
      _check_upd_redraw && return 1
    done
  fi
  # Блокирующий read (нет активного фона / уже завершён / pipe)
  if read_menu "$_var"; then
    return 0
  fi
  _check_upd_redraw && return 1
  READ_RC=2
  return 1
}

# ---------------------------------------------------------------------------
# Главное меню
# ---------------------------------------------------------------------------
# Выполнить пункт главного меню ($1 = 1..8|10..14|S|U|77|88|99).
# Передаём код операции вызывающему коду.
# Тело пункта лежит в модуле (modules/<name>.sh) и подгружается здесь,
# чтобы ядро оставалось компактным; module_need кэширует загрузку.
run_menu_choice() {
  local choice="$1"
  case "$choice" in
    1)  module_need install || return 1; menu_install_nfqws ;;
    2)  module_need strategy || return 1; menu_strategy ;;
    3)  module_need lists || return 1; update_ipset_list ;;
    4)  module_need lists || return 1; update_rkn_list ;;
    5)  module_need dns || return 1; menu_dot_doh ;;
    6)  module_need blobs || return 1; menu_change_fake_blob ;;
    7)  module_need hosts || return 1; menu_update_hosts ;;
    8)  module_need dns || return 1; menu_dns_manage ;;
    10) module_need dpi-detector || return 1; menu_dpi_detector ;;
    11) module_need awg || return 1; menu_awg_openwrt ;;
    12) module_need magitrickle || return 1; menu_magitrickle ;;
    # 15/16 — алиасы старой нумерации (совместимость)
    13|15) module_need telemt || return 1; menu_telemt ;;
    14|16) module_need tgws || return 1; menu_tg_ws_proxy_rs ;;
    17) module_need flow-offload || return 1; menu_flow_offload ;;
    S|s) menu_service ;;
    U|u) module_need service || return 1; opkg_upgrade_all ;;
    77) menu_change_language; return 0 ;;
    88) menu_remove ;;
    99) update_self ;;
    00|0|"")
      info "$LBL_00."
      return 0
      ;;
    *) warn "${LBL_INVALID:-Invalid menu option}"; return 1 ;;
  esac
}

main_menu() {
  detect_os
  ensure_single_instance || exit 1
  [ "${OPKG_CACHE_DIRTY:-1}" = "1" ] && refresh_opkg_cache
  upd_start
  local os_tag="OpenWrt" choice
  [ "$ROUTER_OS" = "generic" ] && os_tag="Linux"
  while true; do
    clear 2>/dev/null || true
    echo
    printf '%s\n' "${CYAN}========================================${NC}"
    printf '%s\n' "${CYAN}${BOLD}    NFQWS-MENU ($os_tag)  v${SCRIPT_VERSION}$(upd_mark menu)${NC}"
    printf '%s\n' "${CYAN}========================================${NC}"
    detect_arch
    show_installed --with-legend
    printf '%s\n' "${CYAN}${BOLD}[::]  ${LBL_COMPONENTS}${NC}"
    echo "      1.  $LBL_1"
    echo
    printf '%s\n' "${CYAN}${BOLD}[::]  ${LBL_STRATEGIES}${NC}"
    echo "      2.  $LBL_3"
    echo "      3.  $LBL_4"
    echo "      4.  $LBL_5"
    echo "      5.  $LBL_6"
    echo "      6.  $LBL_7"
    echo "      7.  $LBL_8"
    echo "      8.  $LBL_9"
    echo
    printf '%s\n' "${CYAN}${BOLD}[::]  ${LBL_UTILS}${NC}"
    echo "      10. dpi-detector"
    echo "      11. awg-openwrt (AmneziaWG)"
    echo "      12. MagiTrickle"
    echo "      13. luci-app-telemt (MTProxy)"
    echo "      14. TG WS Proxy Rust"
    echo "      17. $LBL_17"
    echo
    printf '%s\n' "${CYAN}${BOLD}[::]  ${LBL_REMOVE} [${GREEN}S${CYAN}${BOLD}]  |  ${LBL_LANG} [${GREEN}77${CYAN}${BOLD}]${NC}"
    echo "      88. $LBL_88"
    echo "      99. $LBL_99"
    echo "      00. $LBL_00"
    echo
    ask "$LBL_PROMPT"
    if read_choice choice; then
      :   # обычный путь: выбор разбирается ниже
    elif [ "$READ_RC" = 1 ]; then
      continue    # пришла фоновая проверка версий — перерисуем с метками
    else
      exit 1      # stdin закрыт: как и раньше, выходим из меню
    fi

    run_menu_choice "$choice" || warn "Операция завершилась с ошибкой."
    case "$choice" in 00|0|"") exit 0 ;; esac
    [ "$choice" = "77" ] && continue

    # После внешних установщиков stdin часто «грязный» — чистим перед паузой;
    # сбрасываем UPD_REDRAW, чтобы USR1 за время подменю не пролистал вывод.
    drain_stdin
    UPD_REDRAW=0
    echo
    ask "$LBL_BACK"
    if read_choice _; then
      :
    elif [ "$READ_RC" = 1 ]; then
      continue
    else
      exit 1
    fi
  done
}

# ---------------------------------------------------------------------------
# Точка входа
# ---------------------------------------------------------------------------
case "$0" in
  /*) SCRIPT_PATH="$0" ;;
  *)
    if [ -f "$0" ]; then
      SCRIPT_PATH="$(pwd)/$0"
    elif command -v "$0" >/dev/null 2>&1; then
      SCRIPT_PATH=$(command -v "$0")
    else
      SCRIPT_PATH="$(pwd)/$0"
    fi
    ;;
esac
if [ -L "$SCRIPT_PATH" ]; then
  SCRIPT_PATH=$(readlink -f "$SCRIPT_PATH" 2>/dev/null || readlink "$SCRIPT_PATH" 2>/dev/null || echo "$SCRIPT_PATH")
fi
if [ ! -f "$SCRIPT_PATH" ]; then
  for a in "$0" "$@"; do
    case "$a" in
      *.sh)
        if [ -f "$a" ]; then
          case "$a" in /*) SCRIPT_PATH="$a" ;; *) SCRIPT_PATH="$(pwd)/$a" ;; esac
          break
        fi
        ;;
    esac
  done
fi
export SCRIPT_PATH

# Алиасы CLI → код пункта меню (в нижнем регистре).
# Пустой вывод = help; «-» = неизвестно.
resolve_menu_arg() {
  local a
  a=$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')
  case "$a" in
    -h|--help|help|h) printf '%s\n' "" ;;
    1|nfqws|install) printf '%s\n' "1" ;;
    2|strategy|strategies) printf '%s\n' "2" ;;
    3|ipset) printf '%s\n' "3" ;;
    4|rkn) printf '%s\n' "4" ;;
    5|dot|doh|dotdoh) printf '%s\n' "5" ;;
    6|blob|fake|fakeblob) printf '%s\n' "6" ;;
    7|hosts) printf '%s\n' "7" ;;
    8|dns) printf '%s\n' "8" ;;
    10|dpi|dpi-detector|dpidetector) printf '%s\n' "10" ;;
    11|awg|awgm|awg-openwrt) printf '%s\n' "11" ;;
    12|magitrickle|magi) printf '%s\n' "12" ;;
    13|15|telemt|telemt-panel) printf '%s\n' "13" ;;
    14|16|tgws|tg-ws|tgwsrs|tg-ws-proxy|tg-ws-proxy-rs) printf '%s\n' "14" ;;
    17|flow-offload|flowoffload|offload) printf '%s\n' "17" ;;
    s|service) printf '%s\n' "S" ;;
    u|upgrade|opkg-upgrade) printf '%s\n' "U" ;;
    77|lang|language) printf '%s\n' "77" ;;
    88|remove|uninstall) printf '%s\n' "88" ;;
    99|self|update|self-update) printf '%s\n' "99" ;;
    0|00|exit|quit) printf '%s\n' "0" ;;
    *) printf '%s\n' "-" ;;
  esac
}

menu_cli_help() {
  echo "Usage: menu [item|alias]"
  echo "  menu                 interactive menu"
  echo "  menu help | menu -h  this help"
  echo
  echo "Items (number or alias):"
  echo "  1  nfqws|install          install NFQWS/NFQWS2"
  echo "  2  strategy               choose strategy"
  echo "  3  ipset                  update IPSet list"
  echo "  4  rkn                    load rkn.list"
  echo "  5  dot|doh                DoT/DoH bypass"
  echo "  6  blob|fake              change fake:blob"
  echo "  7  hosts                  update hosts"
  echo "  8  dns                    manage DoT/DoH"
  echo "  10 dpi|dpi-detector       DPI detector"
  echo "  11 awg|awg-openwrt        AmneziaWG manager"
  echo "  12 magitrickle|magi       MagiTrickle"
  echo "  13 telemt                 luci-app-telemt (MTProxy)"
  echo "  14 tgws|tg-ws-proxy-rs    TG WS Proxy Rust"
  echo "  17 flow-offload           delay flow offload for nfqws2"
  echo "  S  service                service tools"
  echo "  U  u|upgrade              upgrade packages"
  echo "  77 lang                   interface language"
  echo "  88 remove                 remove packages"
  echo "  99 update|self            update this script"
}

ensure_menu_symlink() {
  local target link="/usr/bin/menu" cur
  target=$(menu_script_target)
  [ -d /usr/bin ] || link="/bin/menu"
  [ -f "$target" ] || return 0
  # curl -o сбрасывает +x — всегда восстанавливаем, иначе menu → Permission denied
  chmod +x "$target" 2>/dev/null || true
  mkdir -p "$(dirname "$link")" 2>/dev/null || return 0
  if [ -L "$link" ]; then
    cur=$(readlink "$link" 2>/dev/null || true)
    [ "$cur" = "$target" ] && return 0
  fi
  [ -e "$link" ] && [ ! -L "$link" ] && return 0
  ln -sf "$target" "$link" 2>/dev/null || true
}

# Не запускаем интерактивное меню, если скрипт подключён как библиотека (тесты)
if [ "${NFQWS_MENU_LIB_ONLY:-0}" = 1 ] || { [ -n "${BASH_SOURCE:-}" ] && [ "$BASH_SOURCE" != "$0" ]; }; then
  # Bash rejects return outside a sourced file. ash accepts it in either case.
  # shellcheck disable=SC2317
  return 0 2>/dev/null || exit 0
fi

# Быстрый разбор help / неизвестных ключей ДО ensure_menu_symlink и detect_os
if [ -n "${1:-}" ]; then
  _arg=$(resolve_menu_arg "$1")
  case "$_arg" in
    "")
      menu_cli_help
      exit 0
      ;;
    -)
      warn "Unknown item: $1"
      echo "Try: menu help"
      exit 1
      ;;
  esac
fi

ensure_menu_symlink

if ! command -v opkg >/dev/null 2>&1 && ! command -v apk >/dev/null 2>&1; then
  error "Пакетный менеджер (opkg/apk) не найден."
  exit 1
fi

detect_os

# Быстрый запуск пункта: menu 14 | menu tgws | menu u | menu S …
if [ -n "${1:-}" ]; then
  ensure_single_instance || exit 1
  echo
  printf '%s\n' "${CYAN}${BOLD}NFQWS-MENU v${SCRIPT_VERSION}${NC} → $1 ($_arg)"
  echo
  detect_arch 2>/dev/null || true
  rc=0
  run_menu_choice "$_arg" || rc=$?
  exit "$rc"
fi

main_menu
