#!/bin/sh
# nfqws-menu.sh — интерактивное меню установки/управления
# nfqws-keenetic / nfqws2-keenetic / nfqws-keenetic-web для OpenWrt
# Форк: https://github.com/Dea1hwa1cher/nfqws-menu-openwrt (адаптация nfqws-menu под OpenWrt)
# Апстрим: https://github.com/rndnaame/nfqws-menu
#
# Версионирование (MAJOR.MINOR.PATCH):
#   PATCH (+0.0.1) — небольшие правки
#   MINOR (+0.1.0) — средние изменения
#   MAJOR (+1.0.0) — критические изменения

set -e
trap '' USR1 2>/dev/null || true

SCRIPT_VERSION="0.3.0"

RAW_BASE="https://raw.githubusercontent.com/Dea1hwa1cher/nfqws-menu-openwrt/main"
STRATEGIES_API="https://api.github.com/repos/Dea1hwa1cher/nfqws-menu-openwrt/contents/strategies"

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
  BLUE="${ESC}[0;34m"
  CYAN="${ESC}[0;36m"
  MAGENTA="${ESC}[0;35m"
  DIM="${ESC}[2m"
  NC="${ESC}[0m"
  BOLD="${ESC}[1m"
else
  RED= GREEN= YELLOW= BLUE= CYAN= MAGENTA= DIM= NC= BOLD=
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

CONF_BASE_DIR="/etc"
INIT_BASE_DIR="/etc/init.d"
STATUS_FILE="/usr/lib/opkg/status"
OPKG_CONF_DIR="/etc/opkg"
APK_REPO_DIR="/etc/apk/repositories.d"
APK_KEYS_DIR="/etc/apk/keys"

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
      local id release rev arch desc
      if [ -f /etc/openwrt_release ]; then
        id=$(sed -n "s/^DISTRIB_ID=['\"]\?\([^'\"]*\)['\"]\?/\1/p" /etc/openwrt_release 2>/dev/null | head -1)
        release=$(sed -n "s/^DISTRIB_RELEASE=['\"]\?\([^'\"]*\)['\"]\?/\1/p" /etc/openwrt_release 2>/dev/null | head -1)
        rev=$(sed -n "s/^DISTRIB_REVISION=['\"]\?\([^'\"]*\)['\"]\?/\1/p" /etc/openwrt_release 2>/dev/null | head -1)
        arch=$(sed -n "s/^DISTRIB_ARCH=['\"]\?\([^'\"]*\)['\"]\?/\1/p" /etc/openwrt_release 2>/dev/null | head -1)
        desc=$(sed -n "s/^DISTRIB_DESCRIPTION=['\"]\?\([^'\"]*\)['\"]\?/\1/p" /etc/openwrt_release 2>/dev/null | head -1)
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
        ROUTER_MODEL=$(cat /tmp/sysinfo/model 2>/dev/null | tr -d '\r\n')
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

      # Проверка наличия модулей NFQUEUE в ядре OpenWrt
      if lsmod 2>/dev/null | grep -qE 'nft_queue|xt_NFQUEUE|ipt_NFQUEUE|nfnetlink_queue'; then
        OS_HAS_NF_QUEUE=1
      elif [ -r /proc/net/netfilter/nfnetlink_queue ]; then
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
      if [ -f /etc/os-release ]; then
        ROUTER_OS_NAME=$(sed -n "s/^NAME=['\"]\?\([^'\"]*\)['\"]\?/\1/p" /etc/os-release 2>/dev/null | head -1)
        ROUTER_OS_VER=$(sed -n "s/^VERSION_ID=['\"]\?\([^'\"]*\)['\"]\?/\1/p" /etc/os-release 2>/dev/null | head -1)
      fi
      ROUTER_TITLE="${ROUTER_OS_NAME}${ROUTER_OS_VER:+ $ROUTER_OS_VER}"
      ROUTER_MODEL=$(cat /sys/devices/virtual/dmi/id/product_name 2>/dev/null || uname -n 2>/dev/null || echo "Linux Device")
      ;;
  esac
}

detect_os

# ---------------------------------------------------------------------------
# Язык UI (${CONF_BASE_DIR}/nfqws-menu/nfqws-menu.lang, env NFQWS_MENU_LANG / NFQWS_MENU_UTF8)
# ---------------------------------------------------------------------------
UI_LANG_FILE="${CONF_BASE_DIR}/nfqws-menu/nfqws-menu.lang"
if [ ! -f "$UI_LANG_FILE" ] && [ -f "${CONF_BASE_DIR}/nfqws-menu.lang" ]; then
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
  if [ -f "$UI_LANG_FILE" ]; then
    case "$(cat "$UI_LANG_FILE" 2>/dev/null | tr -d ' \r\n')" in
      ru|RU) echo "ru"; return ;;
      en|EN) echo "en"; return ;;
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

ui_apply_lang() {
  UI_LANG="$1"
  case "$UI_LANG" in
    ru)
      UI_UTF8=1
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
      UI_UTF8=0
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
  local iface oper
  for iface in $FALLBACK_IFACES; do
    [ -d "/sys/class/net/$iface" ] || continue
    oper=$(cat "/sys/class/net/$iface/operstate" 2>/dev/null || echo down)
    case "$oper" in
      down) continue ;;
    esac
    echo "$iface"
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
  cp "$src" "$dest" 2>/dev/null || return 1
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
# Печатает по одному URL на строку; исходный — первым.
github_alt_urls() {
  # Порядок: оригинал → CDN → ghproxy (мёртвый proxy не первым)
  local url="$1" rest owner repo ref path_rest cdn_path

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
        printf '%s\n' "https://raw.githubusercontent.com/${owner}/${repo}/${ref}/${path_rest}"
        printf '%s\n' "https://fastly.jsdelivr.net/gh/${owner}/${repo}@${ref}/${cdn_path}"
        printf '%s\n' "https://cdn.jsdelivr.net/gh/${owner}/${repo}@${ref}/${cdn_path}"
        printf '%s\n' "https://ghproxy.net/https://raw.githubusercontent.com/${owner}/${repo}/${ref}/${cdn_path}"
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
download_file() {
  local url="$1" dest="$2"
  shift 2
  local progress=0 validate_sh=0 min_bytes=0 timeout="" connect=""
  local alt iface sz syn_err ok=0 _c _m _w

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

  mkdir -p "$(dirname "$dest")" 2>/dev/null || true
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

  for alt in $(github_alt_urls "$url"); do
    rm -f "$dest"
    # Только fallback-зеркала (основной URL уже в «Источник:»)
    [ "$validate_sh" -eq 1 ] && [ "$alt" != "$url" ] && info "Пробуем зеркало: $alt" >&2
    if [ "$progress" -eq 1 ]; then
      _http_get_file_progress "$alt" "$dest" || continue
    else
      _http_get_file "$alt" "$dest" || continue
    fi

    sz=$(wc -c < "$dest" 2>/dev/null | tr -d ' \t')
    case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
    if [ "$min_bytes" -gt 0 ] && [ "$sz" -lt "$min_bytes" ]; then
      warn "Обрывок (${sz} Б < ${min_bytes}) — другой источник..." >&2
      rm -f "$dest"
      continue
    fi
    if [ "$validate_sh" -eq 1 ]; then
      if ! head -1 "$dest" | grep -qE '^#!/(usr/)?bin/(sh|bash)'; then
        warn "Нет shebang — пропуск источника" >&2
        rm -f "$dest"
        continue
      fi
      syn_err=$(sh -n "$dest" 2>&1) || {
        warn "Скрипт битый (syntax) — пропуск источника" >&2
        [ -n "$syn_err" ] && printf '%s\n' "$syn_err" >&2
        rm -f "$dest"
        continue
      }
    fi

    ok=1
    [ "$alt" != "$url" ] && info "Скачано через зеркало" >&2
    break
  done

  if [ "$ok" -ne 1 ] && [ "$HTTP_CLIENT" = "curl" ]; then
    for iface in $(list_up_fallback_ifaces); do
      warn "Основной канал недоступен, пробуем через $iface ..." >&2
      for alt in $(github_alt_urls "$url"); do
        rm -f "$dest"
        if [ "$progress" -eq 1 ]; then
          _http_get_file_progress "$alt" "$dest" "$iface" || continue
        else
          _http_get_file "$alt" "$dest" "$iface" || continue
        fi
        sz=$(wc -c < "$dest" 2>/dev/null | tr -d ' \t')
        case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
        if [ "$min_bytes" -gt 0 ] && [ "$sz" -lt "$min_bytes" ]; then
          rm -f "$dest"
          continue
        fi
        if [ "$validate_sh" -eq 1 ]; then
          head -1 "$dest" | grep -qE '^#!/(usr/)?bin/(sh|bash)' || { rm -f "$dest"; continue; }
          sh -n "$dest" 2>/dev/null || { rm -f "$dest"; continue; }
        fi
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
  local url="$1" alt iface body
  # 1) оригинал + CDN-зеркала
  for alt in $(github_alt_urls "$url"); do
    if body=$(_http_get_stdout "$alt"); then
      if [ -n "$body" ]; then
        [ "$alt" != "$url" ] && info "Скачано через зеркало" >&2
        printf '%s' "$body"
        return 0
      fi
    fi
  done
  # 2) туннели
  if command -v curl >/dev/null 2>&1; then
    for iface in $(list_up_fallback_ifaces); do
      warn "Основной канал недоступен, пробуем через $iface ..." >&2
      for alt in $(github_alt_urls "$url"); do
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
# SHA256 для blobs (strategies/blobs/SHA256SUMS)
# ---------------------------------------------------------------------------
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
    sha256sum "$f" 2>/dev/null | awk '{print $1}' | tr -d '\\'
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

# Скачать/обновить кэш SHA256SUMS (TTL ~1ч). Не фатально при ошибке сети.
ensure_blobs_sha256sums() {
  local tmp
  _cache_is_fresh "$BLOBS_SHA256SUMS_CACHE" 3600 && return 0
  tmp="${BLOBS_SHA256SUMS_CACHE}.tmp.$$"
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

# Убить зависшие sh /tmp/nfqws-remote-*.sh (обрыв SSH / Ctrl+C / дубли)
_kill_stale_remote_sh() {
  local _self="$$" _pid _rest
  if command -v pkill >/dev/null 2>&1; then
    pkill -9 -f '/tmp/nfqws-remote-[0-9][0-9]*\.sh' 2>/dev/null || true
  fi
  # BusyBox ps: PID в 1-м поле; grep [n] — без себя в выводе grep
  ps 2>/dev/null | grep -E '[n]fqws-remote-[0-9]+\.sh' | while read -r _pid _rest; do
    case "$_pid" in ''|*[!0-9]*) continue ;; esac
    [ "$_pid" = "$_self" ] && continue
    kill -9 "$_pid" 2>/dev/null || true
  done
  rm -f /tmp/nfqws-remote-*.sh 2>/dev/null || true
}

_run_remote_sh_restore_traps() {
  if [ -n "${MENU_PID:-}" ]; then
    trap 'upd_cleanup' EXIT
    trap 'upd_cleanup; exit 129' HUP
    trap 'upd_cleanup; exit 130' INT
    trap 'upd_cleanup; exit 143' TERM
  else
    trap - EXIT HUP INT TERM
  fi
}

run_remote_sh() {
  local url="$1" min_bytes="${2:-8000}" tmp rc=0 _rpid="" ver="" h="" sz=""
  shift 2 2>/dev/null || shift $#
  _kill_stale_remote_sh
  tmp="/tmp/nfqws-remote-$$.sh"
  # anti-cache: raw.githubusercontent.com иногда отдаёт старый main
  case "$url" in
    *raw.githubusercontent.com/*)
      url="${url%%\?*}?t=$(date +%s)"
      ;;
  esac
  # при HUP/INT/TERM/EXIT — гарантированно убить дочерний remote, иначе остаются зомби sh
  trap 'if [ -n "${_rpid:-}" ]; then kill -9 "$_rpid" 2>/dev/null || true; fi; rm -f /tmp/nfqws-remote-$$.sh 2>/dev/null; _run_remote_sh_restore_traps' EXIT HUP INT TERM

  if ! download_sh_validated "$url" "$tmp" "$min_bytes"; then
    error "Не удалось скачать целый скрипт: $url"
    rm -f "$tmp"
    _run_remote_sh_restore_traps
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
    _rpid=$!
  else
    sh "$tmp" "$@" &
    _rpid=$!
  fi
  wait "$_rpid" 2>/dev/null || rc=$?
  _rpid=""
  rm -f "$tmp"
  _run_remote_sh_restore_traps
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
MODULES_BUILD="fabdcd0ae4576bed"

# имя модуля и sha256 его файла — заполняется генератором при сборке
MODULES_SUMS="
awg c0bf1f69876bfac4039a7ec2dafc4d0427c417faa9765a35eb72b86a5b7abcea
blobs 530d8593448b237b9047f0989cfe23fd5e5624d610cd75b00fddb7dcb4c12be2
dns b578d5f31120bd252bd72c5dc6913603a2d886d18d191c8b417913857d82e65f
dpi-detector 5f4b4a5d9526684bfb6ea7000c0ac64f29e6d5d211bb3ca45ede712dbbb749c3
hosts 39ad27ea894f085fa0cee572e6b53b27a33d3254789a9518324bce74b145d314
install 2edddbc5f9fd8fe0a392b63fd450d53b5cdce8081ef342cf205fe9272c41069b
lists fe7b63594b5dce18a47e6c837214cc9526a6e36e4e0ccdc070694c2f7e391e18
magitrickle f4644d9a31325a1263320ef0b39df693124e5cb60b7b5df6499b739cdee31163
service 314a7e94506b21d27d44e711e8f61ef41b561feb35ae393aaf4238cd61fa243a
strategy 37b9d622c67859d26f5881721176f065869c6eec0a12f635f06d077d0abcae44
telemt 03a95cd252ecc67df0e1b1441af7452ce941588f04e057a4b258674d7698c3a9
tgws 23b0ea279569cd3a2bf0d260ff763e18da72660fda8924270039211a5615cbd3
"

# Зависимости модуля: что должно быть подключено до него.
module_deps() {
  case "$1" in
    strategy) printf '%s\n' "install" ;;
    lists)    printf '%s\n' "install strategy" ;;
    blobs)    printf '%s\n' "install strategy" ;;
    dns)      printf '%s\n' "install lists" ;;
    *)        : ;;
  esac
}

_modules_stamp_ok() {
  [ -f "${MODULES_DIR}/.version" ] &&
    [ "$(cat "${MODULES_DIR}/.version" 2>/dev/null)" = "$MODULES_BUILD" ]
}

_modules_reset() {
  rm -rf "$MODULES_DIR" 2>/dev/null || true
  mkdir -p "$MODULES_DIR" 2>/dev/null || return 1
  printf '%s\n' "$MODULES_BUILD" > "${MODULES_DIR}/.version" 2>/dev/null || true
  MODULES_LOADED=" "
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
_modules_verify_file() {   # $1 = имя, $2 = путь
  local want got
  want=$(_modules_expected_sha256 "$1" 2>/dev/null || true)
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
  if [ -s "$f" ] && _modules_stamp_ok && ! _modules_verify_file "$name" "$f"; then
    warn "Модуль ${name} в кэше повреждён — перекачиваю"
    rm -f "$f" 2>/dev/null || true
    [ -e "$f" ] && { error "Повреждённый модуль ${name} не удалился из кэша"; return 1; }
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
  if command -v opkg >/dev/null 2>&1; then
    echo "opkg"
  elif command -v apk >/dev/null 2>&1; then
    echo "apk"
  else
    echo "none"
  fi
}

pkg_update() {
  if [ "$(pkg_backend)" = "apk" ]; then
    apk update
  else
    opkg update
  fi
}

pkg_install() {
  if [ "$(pkg_backend)" = "apk" ]; then
    apk --update-cache add "$@"
  else
    opkg install "$@"
  fi
}

# Установка локального файла пакета (.ipk / .apk)
pkg_install_file() {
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
  local key_file="/tmp/nfqws-feed.pub.$$" rc=0
  if ! command -v opkg-key >/dev/null 2>&1; then
    error "opkg-key не найден — установка подписанных пакетов OpenWrt невозможна."
    return 1
  fi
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

# Бэкап файла с меткой времени
backup_file() {
  local f="$1" dest
  [ -f "$f" ] || return 0
  dest="${f}.bak.$(date +%Y%m%d%H%M%S)"
  cp -a "$f" "$dest" && info "Бэкап: $dest"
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

# Нормализация сырого идентификатора → ARCH (mipsel|mips|aarch64|armv7|x86_64|x86).
# Пустой результат = не распознано. mipsel* / mipselsf* проверяются ДО mips*.
_arch_normalize() {
  case "$1" in
    aarch64*|arm64*)                    echo "aarch64" ;;
    armv7*|armv6*|arm*|armhf*)          echo "armv7" ;;
    mipsel*|mipselsf*|mips64el*)        echo "mipsel" ;;
    mips*|mipssf*)                      echo "mips" ;;
    x86_64*|amd64*|x64*)                echo "x86_64" ;;
    i[3-6]86*|x86*|i686*)               echo "x86" ;;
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
    return 0
  fi
  local status="$STATUS_FILE"
  [ -r "$status" ] || status="/usr/lib/opkg/status"
  [ -r "$status" ] || status="/var/lib/opkg/status"
  if [ ! -r "$status" ]; then
    OPKG_INSTALLED_CACHE=""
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
  [ -n "$OPKG_INSTALLED_CACHE" ] || refresh_opkg_cache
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
  local port="$1" ok=1 hex_port
  if [ "$port" = "90" ] && [ -n "$PORT90_CACHE" ]; then
    [ "$PORT90_CACHE" = "1" ]
    return $?
  fi
  if command -v netstat >/dev/null 2>&1; then
    netstat -lnt 2>/dev/null | grep -qE "[.:]${port}[[:space:]]" && ok=0
  elif command -v ss >/dev/null 2>&1; then
    ss -lnt 2>/dev/null | grep -qE "[.:]${port}[[:space:]]" && ok=0
  elif [ -r /proc/net/tcp ] || [ -r /proc/net/tcp6 ]; then
    hex_port=$(printf '%04X' "$port")
    { grep -q ":${hex_port} " /proc/net/tcp 2>/dev/null || \
      grep -q ":${hex_port} " /proc/net/tcp6 2>/dev/null; } && ok=0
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
  local out web_up=0 awg_up=0
  local extras="" rs_ver dpi_ver _awg_ver _tm_ver
  PORT90_CACHE=""
  refresh_opkg_cache
  refresh_proc_cache

  echo
  printf '%s\n' "${BOLD}${LBL_INSTALLED}${NC}"

  # port 90 / awg — один раз
  port_is_open 90 && web_up=1
  service_is_up awg && awg_up=1

  # Внешние tool-версии (не из opkg) — до awk
  if [ -x "${TG_WS_PROXY_RS_BIN:-/usr/bin/tg-ws-proxy-rs}" ]; then
    rs_ver=$(tg_ws_proxy_rs_version 2>/dev/null) || rs_ver="ok"
    extras="${extras}tool|tg-ws-proxy-rs|${rs_ver:-ok}|tg-ws-proxy-rs
"
  fi
  if [ -x "$(dpi_detector_bin)" ] || command -v dpi-detector >/dev/null 2>&1; then
    dpi_ver=$(dpi_detector_version 2>/dev/null) || dpi_ver="ok"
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
      _awg_ver=$(cat /sys/module/amneziawg/version 2>/dev/null | tr -d '\r\n')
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
      if (ver_gt(rem, localv)) return U G rem N
      return ""
    }
    function proc_has(s) { return PROC ~ ("(^|[[:space:]/])" s "([[:space:]]|$)") }

    BEGIN {
      section = "opkg"
      shown = 0
      G = ENVIRON["G"]; N = ENVIRON["N"]; R = ENVIRON["R"]
      U = ENVIRON["U"]; D = ENVIRON["D"]
      WEB_UP = ENVIRON["WEB_UP"] + 0
      AWG_UP = ENVIRON["AWG_UP"] + 0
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

# Версия из raw VERSION (fetch_url → зеркала jsDelivr/ghproxy)
fetch_pkg_version_file() {
  # Только быстрые зеркала, короткие таймауты (без долгого GitHub)
  local repo="$1" ver url _c _m _w
  _c="$CURL_CONNECT_TIMEOUT"; _m="$CURL_MAX_TIME"; _w="$WGET_TIMEOUT"
  CURL_CONNECT_TIMEOUT=4
  CURL_MAX_TIME=10
  WGET_TIMEOUT=10
  ver=""
  for url in \
    "https://ghproxy.net/https://raw.githubusercontent.com/${repo}/master/VERSION" \
    "https://cdn.jsdelivr.net/gh/${repo}@master/VERSION" \
    "https://fastly.jsdelivr.net/gh/${repo}@master/VERSION"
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
    [ "$skip_backup" = "1" ] || { backup_file "$conf"; skip_backup=1; }
    # Вставляем --hostlist=...rkn.list перед закрывающей кавычкой.
    # awk надёжнее busybox sed (пробелы, пустые кавычки, CRLF, single quotes).
    tmp_conf="/tmp/nfqws-mode-$$.conf"
    awk -v arg="$hostlist_arg" '
      BEGIN { done=0 }
      /^[[:space:]]*MODE_LIST=/ && !done {
        line=$0
        sub(/\r$/, "", line)
        # MODE_LIST="content"  → MODE_LIST="content arg"  (или пустые кавычки)
        if (match(line, /^[[:space:]]*MODE_LIST="/)) {
          prefix = substr(line, 1, RSTART+RLENGTH-1)  # включая открывающую "
          rest = substr(line, RSTART+RLENGTH)
          if (match(rest, /"/)) {
            content = substr(rest, 1, RSTART-1)
            gsub(/[ \t]+$/, "", content)
            if (content == "")
              print prefix arg "\""
            else
              print prefix content " " arg "\""
          } else {
            print line " " arg
          }
        } else {
          print line " " arg
        }
        done=1
        next
      }
      { print }
    ' "$conf" > "$tmp_conf" && mv "$tmp_conf" "$conf"
    if grep -qF -- "$hostlist_arg" "$conf" 2>/dev/null; then
      info "В MODE_LIST добавлено: $hostlist_arg"
      mode_ok=1
    else
      warn "Не удалось изменить MODE_LIST автоматически — добавьте вручную:"
      warn "  MODE_LIST=\"... $hostlist_arg\""
      rm -f "$tmp_conf"
    fi
  else
    # MODE_LIST отсутствует — создаём с user.list + rkn
    [ "$skip_backup" = "1" ] || { backup_file "$conf"; skip_backup=1; }
    printf '\nMODE_LIST="--hostlist=%s %s"\n' "$user_list" "$hostlist_arg" >> "$conf"
    info "MODE_LIST создан с user.list и rkn.list"
    mode_ok=1
  fi

  # --- 2) CUSTOM: --hostlist-exclude=.../rkn.list перед --ipset=.../ipset.list или $FLOWSEAL_IPSET_ARGS ---
  # Работаем строго внутри NFQWS_ARGS_CUSTOM="...", по 1 exclude на профиль (--new). Идемпотентно.
  tmp_conf="/tmp/nfqws-rkn-ex-$$.conf"
  if awk -v rkn_ex="$exclude_arg" '
    function add_ex(s) {
      if (index(s, rkn_ex) > 0) { profile_has_rkn=1; return s }
      if (profile_has_rkn || s ~ /ipset-exclude/ || s ~ /ipset_exclude/) return s
      if (match(s, /--ipset=\/[^[:space:]"]*\/ipset\.list/)) {
        profile_has_rkn=1
        return substr(s, 1, RSTART-1) rkn_ex " " substr(s, RSTART)
      }
      if (match(s, /\$FLOWSEAL_IPSET_ARGS/)) {
        profile_has_rkn=1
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
    BEGIN { in_custom=0; profile_has_rkn=0 }
    {
      line=$0
      sub(/\r$/, "", line)

      if (match(line, /^[[:space:]]*NFQWS_ARGS_CUSTOM="/)) {
        in_custom=1
        profile_has_rkn=0
        pfx = substr(line, 1, RLENGTH)
        rest = substr(line, RLENGTH+1)
        print pfx proc_inline(rest)
        if (rest ~ /"[[:space:]]*$/) in_custom=0
        next
      }

      if (in_custom) {
        if (line ~ /^[[:space:]]*--new([[:space:]]|$)/) {
          print proc_inline(line)
        } else if (line ~ /(^|[[:space:]])--new([[:space:]]|$)/) {
          print proc_inline(line)
        } else {
          if (index(line, rkn_ex) > 0) profile_has_rkn=1
          if (!profile_has_rkn && line !~ /ipset-exclude/ && line !~ /ipset_exclude/ &&
              (line ~ /--ipset=\/[^[:space:]"]*\/ipset\.list/ || line ~ /\$FLOWSEAL_IPSET_ARGS/)) {
            indent=line
            sub(/[^ \t].*/, "", indent)
            print indent rkn_ex
            profile_has_rkn=1
          }
          print line
        }
        if (line ~ /"[[:space:]]*$/) in_custom=0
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
      [ "$skip_backup" = "1" ] || { backup_file "$conf"; skip_backup=1; }
      mv "$tmp_conf" "$conf"
      info "В CUSTOM добавлен $exclude_arg (IP-профили)"
    fi
  else
    rm -f "$tmp_conf"
    warn "Не удалось обработать NFQWS_ARGS_CUSTOM для exclude rkn.list"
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
  if [ -x /etc/init.d/dnsmasq ]; then
    /etc/init.d/dnsmasq reload 2>/dev/null || /etc/init.d/dnsmasq restart 2>/dev/null || true
    info "dnsmasq перечитан."
  else
    warn "dnsmasq не найден — перезапустите DNS-сервис вручную."
  fi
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
  local dest tmp="/tmp/nfqws-menu-update-$$.sh"
  dest=$(menu_script_target)
  local remote_ver url

  info "Скачивание nfqws-menu.sh ..."
  rm -f "$tmp"
  url="${RAW_BASE}/nfqws-menu.sh"
  if ! download_file "$url" "$tmp" sh min=50000 connect=5 timeout=40; then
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
  trap - USR1 HUP TERM EXIT 2>/dev/null || true
  trap '' USR1 2>/dev/null || true
  info "Перезапуск меню..."
  exec sh "$dest"
}

# ---------------------------------------------------------------------------
# 10–14. Утилиты
# ---------------------------------------------------------------------------
DPI_DETECTOR_INSTALL_URL="https://raw.githubusercontent.com/Runnin4ik/dpi-detector/rust/install.sh"
AWG_OPENWRT_INSTALL_URL="https://raw.githubusercontent.com/2Grey/awg-openwrt/master/amneziawg-feed-install.sh"
AWG_OPENWRT_CHECK_URL="https://raw.githubusercontent.com/2Grey/awg-openwrt/master/amneziawg-check.sh"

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

is_tg_ws_proxy_rs_installed() { [ -x "$TG_WS_PROXY_RS_BIN" ]; }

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
  if [ -x "$(dpi_detector_bin)" ]; then
    bin=$(dpi_detector_bin)
  elif command -v dpi-detector >/dev/null 2>&1; then
    bin=$(command -v dpi-detector)
  else
    return 1
  fi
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
  read -r choice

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
    read -r schoice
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

# Версия скрипта меню: первые 2 КБ файла через зеркала — 200 КБ тянуть незачем.
upd_menu_version() {
  local url alt tmp ver
  url="${RAW_BASE}/nfqws-menu.sh"
  tmp="/tmp/nfqws-menu-upd-$$"
  if command -v curl >/dev/null 2>&1; then
    for alt in $(github_alt_urls "$url"); do
      curl -fsS -m 8 -r 0-2047 "$alt" -o "$tmp" 2>/dev/null || continue
      ver=$(extract_script_version "$tmp") || ver=""
      if [ -n "$ver" ]; then
        rm -f "$tmp"
        printf '%s' "$ver"
        return 0
      fi
    done
  else
    # Fallback если curl не установлен: читаем заголовки скрипта через HTTP-стек меню
    for alt in $(github_alt_urls "$url"); do
      ver=$(_http_get_stdout "$alt" 2>/dev/null | head -n 30 | extract_script_version -) || ver=""
      if [ -n "$ver" ]; then
        rm -f "$tmp"
        printf '%s' "$ver"
        return 0
      fi
    done
  fi
  rm -f "$tmp"
  return 1
}

# Извлечь тег из GitHub Releases API (работает и с curl, и через _http_get_stdout/wget).
_upd_fetch_release_tag_api() {   # $1 = api_url
  local url alt json tag
  for alt in $(github_alt_urls "$1"); do
    if command -v curl >/dev/null 2>&1; then
      json=$(curl -fsS -m 10 -H 'Accept: application/vnd.github+json' "$alt" 2>/dev/null) || json=""
    else
      json=$(_http_get_stdout "$alt" 2>/dev/null) || json=""
    fi
    [ -n "$json" ] || continue
    tag=$(printf '%s' "$json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
    [ -n "$tag" ] || continue
    printf '%s' "$tag" | sed 's/^v//'
    return 0
  done
  return 1
}

# Тег последнего стабильного релиза: быстрый редирект releases/latest (curl),
# либо fallback на API releases/latest через зеркала (в т.ч. для систем без curl).
upd_release_tag() {   # $1 = owner/repo
  local repo="$1" loc
  if command -v curl >/dev/null 2>&1; then
    loc=$(curl -sS -m 8 -o /dev/null -w '%{redirect_url}' "https://github.com/${repo}/releases/latest" 2>/dev/null) || loc=""
    case "$loc" in
      */releases/tag/*)
        printf '%s' "${loc##*/releases/tag/}" | sed 's/^v//'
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

# Версии с сервера в кэш (работает в фоне). Проверяются только установленные
# пакеты: у остальных сравнивать не с чем.
upd_check_bg() {
  local tmp="${UPD_CACHE}.tmp.$$" ver pair
  mkdir -p "$RUNTIME_CACHE_DIR" 2>/dev/null || true
  : > "$tmp" || return 1
  ver=$(upd_menu_version 2>/dev/null) || ver=""
  [ -n "$ver" ] && printf 'menu %s\n' "$ver" >> "$tmp"
  for pair in \
    nfqws-keenetic:nfqws/nfqws-keenetic \
    nfqws2-keenetic:nfqws/nfqws2-keenetic \
    nfqws-keenetic-web:nfqws/nfqws-keenetic-web
  do
    is_installed "${pair%%:*}" || continue
    ver=$(fetch_pkg_version_file "${pair#*:}" 2>/dev/null) || ver=""
    [ -n "$ver" ] && printf '%s %s\n' "${pair%%:*}" "$ver" >> "$tmp"
  done
  if is_tg_ws_proxy_rs_installed; then
    ver=$(upd_release_tag "valnesfjord/tg-ws-proxy-rs" 2>/dev/null) || ver=""
    [ -n "$ver" ] && printf 'tg-ws-proxy-rs %s\n' "$ver" >> "$tmp"
  fi
  if is_dpi_detector_installed; then
    # все релизы dpi-detector — pre-release; /releases/latest их не видит
    ver=$(upd_release_tag_any "Runnin4ik/dpi-detector" 2>/dev/null) || ver=""
    [ -n "$ver" ] && printf 'dpi-detector %s\n' "$ver" >> "$tmp"
  fi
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

# PID-файл + завершение чужих/осиротевших экземпляров меню.
# После обрыва SSH старый процесс часто крутит read -t вхолостую (100% CPU).
MENU_PIDFILE="/tmp/nfqws-menu.pid"

_menu_is_menu_pid() {
  local p="$1" c
  [ -n "$p" ] && [ -r "/proc/$p/cmdline" ] || return 1
  c=$(tr -d '\0' < "/proc/$p/cmdline" 2>/dev/null)
  # без широкого */nfqws-menu*: под него попадали tail/vim/less на файлах меню
  case "$c" in
    *nfqws-menu.sh*|*'/bin/menu'*|*'/usr/bin/menu'*) return 0 ;;
  esac
  return 1
}

_menu_kill_pid() {
  local p="$1"
  [ -n "$p" ] && [ "$p" != "$$" ] || return 0
  kill -TERM "$p" 2>/dev/null || true
  sleep 1
  kill -KILL "$p" 2>/dev/null || true
}

# Убить другие копии меню (в т.ч. после обрыва сессии).
ensure_single_instance() {
  local old p
  old=$(cat "$MENU_PIDFILE" 2>/dev/null | tr -d ' \t\r\n')
  if [ -n "$old" ] && [ "$old" != "$$" ] && [ "$old" != "$PPID" ] && kill -0 "$old" 2>/dev/null; then
    if _menu_is_menu_pid "$old"; then
      warn "Предыдущее меню (PID $old) — завершаем..."
      _menu_kill_pid "$old"
    fi
  fi
  # Доп. проход: любые nfqws-menu кроме нас (и нашего родителя)
  for p in /proc/[0-9]*; do
    [ -r "$p/cmdline" ] || continue
    p=${p#/proc/}
    [ "$p" = "$$" ] && continue
    [ "$p" = "$PPID" ] && continue
    _menu_is_menu_pid "$p" || continue
    warn "Лишний процесс меню (PID $p) — завершаем..."
    _menu_kill_pid "$p"
    rm -f /tmp/nfqws-*."$p" /tmp/nfqws-*-"$p" /tmp/nfqws-*."$p".* /tmp/nfqws-*-"$p".* 2>/dev/null || true
  done
  mkdir -p "$(dirname "$MENU_PIDFILE")" 2>/dev/null || true
  printf '%s\n' "$$" > "$MENU_PIDFILE"
  return 0
}

upd_cleanup() {
  [ -n "${UPD_JOB:-}" ] && kill "$UPD_JOB" 2>/dev/null
  rm -f "${UPD_CACHE}.tmp.$$" 2>/dev/null
  rm -f "${MENU_PIDFILE:-/tmp/nfqws-menu.pid}" 2>/dev/null
  rm -f /tmp/nfqws-*."$$" /tmp/nfqws-*-"$$" /tmp/nfqws-*."$$".* /tmp/nfqws-*-"$$".* 2>/dev/null || true
  return 0
}

# Один раз при входе в меню: подписка на сигнал и, если кэш устарел, фоновый
# процесс. Кэш свежий — метки рисуются сразу, без единого запроса.
upd_start() {
  MENU_PID=$$
  trap 'UPD_REDRAW=1' USR1 2>/dev/null || true
  trap 'upd_cleanup' EXIT
  # обрыв SSH / kill / Ctrl+C — сразу выходим, не оставляем зомби с 100% CPU
  trap 'upd_cleanup; exit 129' HUP
  trap 'upd_cleanup; exit 130' INT
  trap 'upd_cleanup; exit 143' TERM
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

# Подпись к меткам — только если есть обновления; перечисляет пакеты.
upd_legend() {
  local key rest remote has=0
  [ -f "$UPD_CACHE" ] || return 0
  while read -r key rest; do
    case "$key" in ''|checked) continue ;; esac
    [ -n "$(upd_mark "$key")" ] || continue
    if [ "$has" -eq 0 ]; then
      printf '  %s%s%s\n' "$DIM" "$LBL_UPD_LEGEND" "$NC"
      has=1
    fi
    remote=$(upd_remote "$key")
    printf '  %s  %s → %s%s%s\n' "$DIM" "$key" "$GREEN" "$remote" "$NC"
  done < "$UPD_CACHE"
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
    while true; do
      _check_upd_redraw && return 1
      # сессия умерла (SSH drop) — не крутить CPU
      if [ ! -t 0 ]; then
        READ_RC=2
        return 1
      fi
      # timeout 1 с: 0 = строка введена; иначе таймаут/сигнал → снова цикл
      if read -r -t 1 "$_var" 2>/dev/null; then
        return 0
      fi
      if [ ! -t 0 ]; then
        READ_RC=2
        return 1
      fi
      _check_upd_redraw && return 1
    done
  fi
  # не TTY (pipe/скрипт): обычный блокирующий read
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
# return: 0 ок, 2 выход (0/00), 1 неизвестный пункт.
# Тело пункта лежит в модуле (modules/<name>.sh) и подгружается здесь,
# чтобы ядро оставалось компактным; module_need кэширует загрузку.
run_menu_choice() {
  local choice="$1"
  case "$choice" in
    1)  module_need install || return 1; menu_install_nfqws || true ;;
    2)  module_need strategy || return 1; menu_strategy || true ;;
    3)  module_need lists || return 1; update_ipset_list || true ;;
    4)  module_need lists || return 1; update_rkn_list || true ;;
    5)  module_need lists || return 1; menu_dot_doh || true ;;
    6)  module_need blobs || return 1; menu_change_fake_blob || true ;;
    7)  module_need hosts || return 1; menu_update_hosts || true ;;
    8)  module_need dns || return 1; menu_dns_manage || true ;;
    10) module_need dpi-detector || return 1; menu_dpi_detector || true ;;
    11) module_need awg || return 1; menu_awg_openwrt || true ;;
    12) module_need magitrickle || return 1; menu_magitrickle || true ;;
    # 15/16 — алиасы старой нумерации (совместимость)
    13|15) module_need telemt || return 1; menu_telemt || true ;;
    14|16) module_need tgws || return 1; menu_tg_ws_proxy_rs || true ;;
    S|s) menu_service || true ;;
    U|u) module_need service || return 1; opkg_upgrade_all || true ;;
    77) menu_change_language; return 0 ;;
    88) menu_remove || true ;;
    99) update_self || true ;;
    00|0|"")
      info "$LBL_00."
      return 2
      ;;
    *) warn "${LBL_INVALID:-Invalid menu option}"; return 1 ;;
  esac
  return 0
}

main_menu() {
  ensure_single_instance
  upd_start
  local os_tag="OpenWrt" choice rc
  [ "$ROUTER_OS" = "generic" ] && os_tag="Linux"
  while true; do
    clear 2>/dev/null || true
    echo
    printf '%s\n' "${CYAN}========================================${NC}"
    printf '%s\n' "${CYAN}${BOLD}    NFQWS-MENU ($os_tag)  v${SCRIPT_VERSION}$(upd_mark menu)${NC}"
    printf '%s\n' "${CYAN}========================================${NC}"
    detect_arch
    show_installed
    upd_legend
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

    # При set -e return 1/2 из run_menu_choice не должен прерывать цикл до проверки rc
    rc=0
    run_menu_choice "$choice" || rc=$?
    [ "$rc" = 2 ] && exit 0
    [ "$choice" = "77" ] && continue

    # После внешних установщиков stdin часто «грязный» — чистим перед паузой
    drain_stdin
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
  a=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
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

ensure_menu_symlink

# Не запускаем интерактивное меню, если скрипт подключён как библиотека (тесты)
if [ "${NFQWS_MENU_LIB_ONLY:-0}" = "1" ]; then
  return 0 2>/dev/null || exit 0
fi
if [ -n "${BASH_SOURCE:-}" ] && [ "${BASH_SOURCE[0]}" != "$0" ]; then
  return 0 2>/dev/null || exit 0
fi

if ! command -v opkg >/dev/null 2>&1 && ! command -v apk >/dev/null 2>&1; then
  error "Пакетный менеджер (opkg/apk) не найден."
  exit 1
fi

# Быстрый запуск пункта: menu 14 | menu tgws | menu u | menu S …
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
  ensure_single_instance
  echo
  printf '%s\n' "${CYAN}${BOLD}NFQWS-MENU v${SCRIPT_VERSION}${NC} → $1 ($_arg)"
  echo
  detect_arch 2>/dev/null || true
  rc=0
  run_menu_choice "$_arg" || rc=$?
  [ "$rc" = 2 ] && exit 0
  [ "$rc" = 1 ] && exit 1
  exit 0
fi

main_menu
