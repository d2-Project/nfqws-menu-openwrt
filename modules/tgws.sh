#!/bin/sh
# shellcheck shell=busybox
# modules/tgws.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/tgws.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# ---------------------------------------------------------------------------
# TG WS Proxy (Rust) — константы, конфиг и выбор параметров
# ---------------------------------------------------------------------------
: "${TG_WS_PROXY_RS_BIN:=/usr/bin/tg-ws-proxy-rs}"
: "${TG_WS_PROXY_RS_INIT:=/etc/init.d/tg-ws-proxy-rs}"
TG_WS_PROXY_RS_CONF_DIR="/etc/tg-ws-proxy-rs"
TG_WS_PROXY_RS_LOG="/var/log/tg-ws-proxy-rs.log"
TG_WS_PROXY_RS_CONF="$TG_WS_PROXY_RS_CONF_DIR/config.conf"
TG_WS_PROXY_RS_SECRET="$TG_WS_PROXY_RS_CONF_DIR/secret.conf"
TG_WS_PROXY_RS_REPO="valnesfjord/tg-ws-proxy-rs"
TG_WS_PROXY_RS_DC_TARGETS="2:149.154.167.220,4:149.154.167.220"
TG_WS_PROXY_RS_TOP_DOMAINS=4
TG_WS_PROXY_RS_FRONTING_DOMAIN="sprinthost.ru"
TG_WS_PROXY_RS_LAST_MS=""
TG_WS_PROXY_RS_RESULTS=""
TG_WS_PROXY_RS_PICK=""
TG_WS_PROXY_RS_BEST_IDX=""

# config.conf — шелл-присваивания, читаем/пишем через общие _conf_get_kv / _conf_set_kv.
tg_ws_proxy_rs_conf_get() { _conf_get_kv "$TG_WS_PROXY_RS_CONF" "$1"; }

tg_ws_proxy_rs_conf_set() {
  _conf_set_kv "$TG_WS_PROXY_RS_CONF" "$1" "$2" "append" '"' "" 0600
}

# Бэкапы отключены для экономии flash: удаляем config.conf.bak.* и install-*
tg_ws_proxy_rs_prune_backups() {
  local dir="$TG_WS_PROXY_RS_CONF_DIR" f
  [ -d "$dir" ] && rm -f "$dir"/config.conf.bak.* 2>/dev/null || true
  for f in /tmp/tg-ws-proxy-backups /var/backups/tg-ws-proxy "$dir"/install-*; do
    [ -e "$f" ] && rm -rf "$f"
  done
  return 0
}

# Портативный запуск команды с таймаутом (POSIX timeout N CMD или старый BusyBox -t N).
_tgws_exec_timeout() {
  local secs="$1"
  shift
  if command -v timeout >/dev/null 2>&1; then
    if timeout 1 true 2>/dev/null; then
      timeout "$secs" "$@"
    else
      timeout -t "$secs" "$@"
    fi
  else
    "$@"
  fi
}

# Проба своего слушателя появилась в 2.4.5 — у более старого бинаря её нет.
tg_ws_proxy_rs_supports_check_listener() {
  "$TG_WS_PROXY_RS_BIN" --help 2>&1 | grep -q -- '--check-listener'
}

# Однократный снимок всех слушающих TCP-портов (0A в /proc/net/tcp{,6} или netstat/ss).
_tgws_listening_ports() {
  local files=""
  if [ -r /proc/net/tcp ] || [ -r /proc/net/tcp6 ]; then
    [ -r /proc/net/tcp ] && files="/proc/net/tcp"
    [ -r /proc/net/tcp6 ] && files="${files}${files:+ }/proc/net/tcp6"
    # shellcheck disable=SC2086
    awk '
      function hex2dec(h,   i, d, c, v) {
        h = toupper(h); v = 0
        for (i = 1; i <= length(h); i++) {
          c = substr(h, i, 1)
          d = index("0123456789ABCDEF", c) - 1
          if (d < 0) return -1
          v = v * 16 + d
        }
        return v
      }
      NR > 1 && $4 == "0A" {
        idx = index($2, ":")
        if (idx > 0) {
          p = hex2dec(substr($2, idx + 1))
          if (p > 0 && !seen[p]++) out = (out == "" ? p : out " " p)
        }
      }
      END { print out }
    ' $files 2>/dev/null
    return 0
  fi
  if command -v netstat >/dev/null 2>&1; then
    netstat -lnt 2>/dev/null
  elif command -v ss >/dev/null 2>&1; then
    ss -lnt 2>/dev/null
  fi | awk '
    {
      for (i = 1; i <= NF; i++) {
        if ($i ~ /:[0-9]+$/) {
          p = $i; sub(/.*:/, "", p)
          if (p ~ /^[0-9]+$/ && !seen[p]++) out = (out == "" ? p : out " " p)
          break
        }
      }
    }
    END { print out }
  '
}

# Свободный порт для пробного запуска: сервис держит свой, а проба поднимает
# собственный слушатель. Начинаем с порта сервиса + 1.
tg_ws_proxy_rs_free_port() {
  local base port busy
  base=$(tg_ws_proxy_rs_conf_get PORT); [ -n "$base" ] || base=1443
  busy=" $(_tgws_listening_ports) "
  port=$((base + 1))
  while [ "$port" -lt $((base + 20)) ]; do
    case "$busy" in
      *" ${port} "*) port=$((port + 1)) ;;
      *) echo "$port"; return 0 ;;
    esac
  done
  return 1
}

# Предпочтительные порты слушателя (клиенты → прокси): 1443 → 5443 → 8443,
# иначе по порядку после 1443 (1444…1600). Если текущий PORT свободен или
# на нём уже запущен наш tg-ws-proxy-rs — оставляем.
tg_ws_proxy_rs_pick_listen_port() {
  local cur p busy cur_busy=0
  cur=$(tg_ws_proxy_rs_conf_get PORT 2>/dev/null) || cur=''
  [ -n "$cur" ] || cur=1443

  refresh_proc_cache
  busy=" $(_tgws_listening_ports) "
  case "$busy" in *" ${cur} "*) cur_busy=1 ;; esac
  if [ "$cur_busy" -eq 1 ] && proc_running tg-ws-proxy-rs; then
    echo "$cur"
    return 0
  fi
  if [ "$cur_busy" -eq 0 ]; then
    echo "$cur"
    return 0
  fi

  for p in 1443 5443 8443; do
    case "$busy" in *" ${p} "*) ;; *) echo "$p"; return 0 ;; esac
  done
  p=1444
  while [ "$p" -le 1600 ]; do
    case "$p" in 5443|8443) p=$((p + 1)); continue ;; esac
    case "$busy" in *" ${p} "*) p=$((p + 1)) ;; *) echo "$p"; return 0 ;; esac
  done
  echo "1443"
  return 1
}

# После install/upgrade: если PORT занят чужим процессом — переключить
# на предпочтительный свободный и перезапустить сервис OpenWrt.
tg_ws_proxy_rs_ensure_listen_port() {
  local cur need
  [ -f "$TG_WS_PROXY_RS_CONF" ] || return 0
  cur=$(tg_ws_proxy_rs_conf_get PORT)
  [ -n "$cur" ] || cur=1443
  need=$(tg_ws_proxy_rs_pick_listen_port) || need="$cur"

  refresh_proc_cache
  if proc_running tg-ws-proxy-rs && port_is_open "$cur" && [ "$need" = "$cur" ]; then
    return 0
  fi

  if [ "$need" != "$cur" ]; then
    warn "Порт $cur занят — переключаем слушатель на $need (приоритет: 1443, 5443, 8443)."
    tg_ws_proxy_rs_conf_set PORT "$need" || return 1
    tg_ws_proxy_rs_restart || true
    info "PORT=$need (обновите tg:// ссылку на клиентах, если порт сменился)."
    return 0
  fi

  if ! port_is_open "$cur"; then
    tg_ws_proxy_rs_restart || true
  fi
  return 0
}

# Имя релизного архива — то, что инсталлер скачает и распакует. Меню нужно оно
# до установки, чтобы показать размер.
tg_ws_proxy_rs_target() {
  local best
  best=$(_arch_from_opkg)
  [ -n "$best" ] || best="${DISTRIB_ARCH_VAL:-$ARCH_RAW}"
  [ -n "$best" ] || best=$(uname -m 2>/dev/null) || return 1
  case "$best" in
    aarch64*)        printf '%s' aarch64-unknown-linux-musl ;;
    armv7*|arm_cortex-a[7-9]*|arm_cortex-a1[0-5]*) printf '%s' armv7-unknown-linux-musleabihf ;;
    mipsel*)         printf '%s' mipsel-unknown-linux-musl ;;
    mips*)           printf '%s' mips-unknown-linux-musl ;;
    x86_64*|x64*|amd64*) printf '%s' x86_64-unknown-linux-musl ;;
    *) return 1 ;;
  esac
}

tg_ws_proxy_rs_mb() {  # $1 = байты, $2 = знаков после точки (1 или 2); чистая арифметика без awk
  local b="$1" d="${2:-2}" whole rem frac
  case "$b" in ''|*[!0-9]*) return 1 ;; esac
  whole=$((b / 1048576))
  rem=$((b % 1048576))
  if [ "$d" = "1" ]; then
    frac=$(((rem * 10 + 524288) / 1048576))
    if [ "$frac" -ge 10 ]; then whole=$((whole + 1)); frac=$((frac - 10)); fi
    printf '%d.%d МБ' "$whole" "$frac"
  else
    frac=$(((rem * 100 + 524288) / 1048576))
    if [ "$frac" -ge 100 ]; then whole=$((whole + 1)); frac=$((frac - 100)); fi
    printf '%d.%02d МБ' "$whole" "$frac"
  fi
}

# Размер распакованного бинаря: релиз кладёт его в .tar.gz, и на флеш ложится
# заметно больше архива (у обычной сборки — примерно вдвое). Числа сняты с
# релиза v2.4.5 и больше не перемеряются: от релиза к релизу они гуляют на
# десятые доли процента (v2.5.0 поменял второй знак в трёх ячейках из десяти),
# а таблица нужна, чтобы сравнивать сборки между собой, а не как точный размер.
# Формат: <target> <обычная> <upx>.
TG_WS_PROXY_RS_BIN_SIZES="
aarch64-unknown-linux-musl 3846224 1441272
armv7-unknown-linux-musleabihf 3687132 1347496
mipsel-unknown-linux-musl 4930100 1471168
mips-unknown-linux-musl 4909616 1447848
x86_64-unknown-linux-musl 4588192 1707600
"

# Размер бинаря для цели; пусто — цели нет в таблице (показываем только архив).
tg_ws_proxy_rs_bin_size() {
  local t plain upx size=""
  while read -r t plain upx; do
    [ "$t" = "$1" ] || continue
    if [ "$2" = "upx" ]; then size="$upx"; else size="$plain"; fi
    break
  done <<EOF
$TG_WS_PROXY_RS_BIN_SIZES
EOF
  case "$size" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$size"
}

# Потребление памяти: RSS сразу после старта сервиса, без трафика. Замерено на
# mipsel с релизом v2.4.5 (разброс между прогонами ±0.2 МБ). Формат:
# <target> <обычная> <upx>, в килобайтах. Цель без строки — память покажем
# словами, без чисел, чтобы не выдумывать чужие замеры.
TG_WS_PROXY_RS_RAM_SIZES="
mipsel-unknown-linux-musl 2688 3248
"

tg_ws_proxy_rs_ram_size() {  # $1 = target, $2 = plain|upx
  local t plain upx size=""
  while read -r t plain upx; do
    [ "$t" = "$1" ] || continue
    if [ "$2" = "upx" ]; then size="$upx"; else size="$plain"; fi
    break
  done <<EOF
$TG_WS_PROXY_RS_RAM_SIZES
EOF
  case "$size" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$size"
}

# Обычная сборка или компактная. Разница — флеш против ОЗУ: UPX-бинарь
# распаковывается в память целиком, и вытеснить её ядро не может (у обычного
# кода страницы файловые, их ядро освобождает под давлением, а на роутере нет
# даже свопа). Поэтому по умолчанию — обычная, а компактная для тех боксов, где
# флеша в обрез.
tg_ws_proxy_rs_choose_variant() {
  local target plain_bin upx_bin plain_ram upx_ram answer image tries
  local plain_flash plain_mem plain_evict upx_flash upx_mem upx_evict
  TG_WS_PROXY_RS_UPX=0
  target=$(tg_ws_proxy_rs_target 2>/dev/null) || target=''
  plain_bin=''; upx_bin=''; plain_ram=''; upx_ram=''
  if [ -n "$target" ]; then
    plain_bin=$(tg_ws_proxy_rs_bin_size "$target" plain 2>/dev/null) || plain_bin=''
    upx_bin=$(tg_ws_proxy_rs_bin_size "$target" upx 2>/dev/null) || upx_bin=''
    plain_ram=$(tg_ws_proxy_rs_ram_size "$target" plain 2>/dev/null) || plain_ram=''
    upx_ram=$(tg_ws_proxy_rs_ram_size "$target" upx 2>/dev/null) || upx_ram=''
    # Таблица в килобайтах (как /proc), форматтер ждёт байты.
    [ -n "$plain_ram" ] && plain_ram=$((plain_ram * 1024))
    [ -n "$upx_ram" ] && upx_ram=$((upx_ram * 1024))
  fi
  # Ячейки таблицы — только ASCII, а «МБ» стоит в заголовке: printf в BusyBox
  # считает ширину в байтах, и кириллица в ячейке сломала бы выравнивание.
  plain_flash='—'; plain_mem='—'; plain_evict='код вытесняемый'
  upx_flash='—'; upx_mem='—'; upx_evict='образ в ОЗУ, не вытесняется'
  if [ -n "$plain_bin" ]; then
    plain_flash=$(tg_ws_proxy_rs_mb "$plain_bin"); plain_flash="${plain_flash% МБ}"
  fi
  if [ -n "$upx_bin" ]; then
    upx_flash=$(tg_ws_proxy_rs_mb "$upx_bin"); upx_flash="${upx_flash% МБ}"
  fi
  if [ -n "$plain_ram" ]; then
    plain_mem=$(tg_ws_proxy_rs_mb "$plain_ram" 1); plain_mem="~${plain_mem% МБ}"
    plain_evict='1.6 МБ — код читается с флеша'
  fi
  if [ -n "$upx_ram" ]; then
    upx_mem=$(tg_ws_proxy_rs_mb "$upx_ram" 1); upx_mem="~${upx_mem% МБ}+"
    upx_evict='нет — образ распакован в ОЗУ'
  elif [ -n "$plain_bin" ]; then
    upx_evict="образ ≈$(tg_ws_proxy_rs_mb "$plain_bin") в ОЗУ, не вытесняется"
  fi
  echo
  info "Какую сборку поставить?"
  echo
  echo "                      флеш, МБ память, МБ вытесняемых"
  printf '  1) Обычная          %-9s%-11s%s\n' "$plain_flash" "$plain_mem" "$plain_evict"
  printf '  2) Компактная (UPX) %-9s%-11s%s\n' "$upx_flash" "$upx_mem" "$upx_evict"
  echo
  echo "  Рекомендуется обычная сборка; компактная — если флеш-памяти мало."
  # Ответ не из списка не принимаем молча: сюда легко попасть нажатием «n» на
  # предыдущий вопрос, и тогда на экране «n», а поставлено будет что-то другое.
  tries=0
  while [ "$tries" -lt 3 ]; do
    ask "${LBL_YOUR_CHOICE} [0]: "
    read_menu answer || break
    case "$answer" in
      1|"") TG_WS_PROXY_RS_UPX=0; break ;;
      2) TG_WS_PROXY_RS_UPX=1; break ;;
      *) warn "Ответ не распознан — введите 1 или 2." ;;
    esac
    tries=$((tries + 1))
  done
  if [ "$TG_WS_PROXY_RS_UPX" = "1" ]; then
    image=''
    [ -n "$plain_bin" ] && image=" (≈$(tg_ws_proxy_rs_mb "$plain_bin"))"
    info "Компактная сборка: образ$image распаковывается в ОЗУ целиком и не вытесняется — флеш экономится за счёт постоянной памяти."
  fi
  return 0
}

tg_ws_proxy_rs_install() {
  local url="https://raw.githubusercontent.com/${TG_WS_PROXY_RS_REPO}/main/install.sh"
  local script out rc upx_arg='' bin_size size_text esc
  tg_ws_proxy_rs_choose_variant || return 1
  [ "$TG_WS_PROXY_RS_UPX" = "1" ] && upx_arg='--upx'
  script=$(menu_mktemp tgws-install) || return 1
  if ! download_sh_validated "$url" "$script" 20000; then
    rm -f "$script"
    error "Не удалось скачать целый install.sh — проверьте доступ к GitHub / зеркалам."
    return 1
  fi
  info "Установка из релиза…"
  # --platform openwrt задаём явно; вывод показываем под отступом и без строк,
  # которые дальше повторяет меню или относятся к бэкапам (мы их сразу сносим).
  out=$(sh "$script" --platform openwrt $upx_arg 2>&1)
  rc=$?
  rm -f "$script"
  esc=$(printf '\033')
  printf '%s\n' "$out" \
    | sed "s/${esc}\[[0-9;]*m//g" \
    | grep -v -e '^Proxy link:' -e '^Rollback backup:' -e '^Backup:' \
    | sed 's/^/    /'
  if [ "$rc" -ne 0 ]; then
    error "install.sh завершился с ошибкой."
    return 1
  fi
  is_tg_ws_proxy_rs_installed || { error "Бинарь не найден: $TG_WS_PROXY_RS_BIN"; return 1; }
  bin_size=$(wc -c < "$TG_WS_PROXY_RS_BIN" 2>/dev/null | tr -d ' \r\n') || bin_size=''
  size_text=$(tg_ws_proxy_rs_mb "$bin_size" 2>/dev/null) || size_text=''
  if [ -n "$size_text" ]; then
    info "Установлено: $(tg_ws_proxy_rs_version), $size_text"
  else
    info "Установлено: $(tg_ws_proxy_rs_version)"
  fi
  tg_ws_proxy_rs_prune_backups || true
  tg_ws_proxy_rs_ensure_listen_port || true
  return 0
}

# Перезапуск без вывода init-скрипта: в этом пункте он только шумит, а факт
# перезапуска сообщает одна строка.
tg_ws_proxy_rs_restart() {
  [ -x "$TG_WS_PROXY_RS_INIT" ] || return 0
  if "$TG_WS_PROXY_RS_INIT" restart >/dev/null 2>&1; then
    info "Сервис перезапущен."
    return 0
  fi
  warn "Сервис не перезапустился — смотрите лог: $TG_WS_PROXY_RS_LOG"
  return 1
}

# Замер CF-доменов: --check печатает строку на домен, но WARN-строки лога
# влезают в ту же строку, поэтому результат берём из [OK ] в строке.
# На выходе «ms домен» по возрастанию, только ответившие.
tg_ws_proxy_rs_measure_domains() {
  local line dom ms
  # Короткие таймауты: иначе мёртвые CF-домены тянут замер минутами.
  (
    export TG_WS_CONNECT_TIMEOUT=2
    export TG_CF_CONNECT_TIMEOUT=2
    export TG_UPSTREAM_CONNECT_TIMEOUT=2
    export TG_HANDSHAKE_TIMEOUT=3
    _tgws_exec_timeout 40 "$TG_WS_PROXY_RS_BIN" --check --default-domains 2>&1
  ) | while IFS= read -r line; do
    case "$line" in
      *"[OK ]"*) ;;
      *) continue ;;
    esac
    dom="${line#*kws2.}"
    if [ "$dom" != "$line" ]; then dom="${dom%% *}"; else dom=""; fi
    ms="${line#*"[OK ]"}"
    ms="${ms#"${ms%%[! ]*}"}"
    ms="${ms%%ms*}"
    case "$ms" in ''|*[!0-9]*) ms="" ;; esac
    [ -n "$dom" ] && [ -n "$ms" ] && printf '%s %s\n' "$ms" "$dom"
  done | sort -n | awk '!seen[$2]++ { print $2 }'
}

# Сквозная проверка штатной пробой бинаря: он поднимает слушатель на свободном
# порту с тем же секретом, маршрутами и тирами, что и сервис, и требует resPQ от
# DC Telegram. Конфиг читается так же, как его читает init-скрипт — через
# переменные окружения (с той же чисткой CR, что и там: файл мог побывать в
# редакторе на Windows).
# Запуск пробы без записи вариантов на flash:
# [$1=override_dc] [$2=override_args] [$3=use_override: 0|1] [$4=override_cf_domain]
tg_ws_proxy_rs_probe() {
  local override_dc="${1:-}" override_args="${2:-}" use_override="${3:-0}" override_cf="${4:-}"
  local port out section verdict
  port=$(tg_ws_proxy_rs_free_port) || {
    warn "Нет свободного порта для проверки (заняты порты рядом с сервисным)."
    return 1
  }

  out=$(
    probe_args=""
    tmp_tgws_conf=$(mktemp /tmp/tgws-conf.XXXXXX) || exit 1
    trap 'rm -f "$tmp_tgws_conf"' EXIT INT TERM
    scrub_and_source() {
      [ -r "$1" ] || return 0
      tr -d '\r' < "$1" > "$tmp_tgws_conf" 2>/dev/null || return 0
      # Generated at runtime from the local service configuration.
      # shellcheck source=/dev/null
      . "$tmp_tgws_conf" 2>/dev/null || true
    }
    scrub_and_source "$TG_WS_PROXY_RS_CONF" 2>/dev/null
    scrub_and_source "$TG_WS_PROXY_RS_SECRET" 2>/dev/null

    if [ "$use_override" = "1" ]; then
      DC_IP="$override_dc"
      EXTRA_ARGS="$override_args"
      [ -n "$override_cf" ] && CF_DOMAIN="$override_cf"
      export DC_IP
    fi

    [ -n "${HOST:-}" ] && export TG_HOST="$HOST"
    [ -n "${LINK_IP:-}" ] && export TG_LINK_IP="$LINK_IP"
    [ -n "${SECRET:-}" ] && export TG_SECRET="$SECRET"
    [ -n "${CF_DOMAIN:-}" ] && export TG_CF_DOMAIN="$CF_DOMAIN"
    [ -n "${CF_WORKER_DOMAIN:-}" ] && export TG_CF_WORKER_DOMAIN="$CF_WORKER_DOMAIN"
    [ -n "${MTPROTO_PROXY:-}" ] && export TG_MTPROTO_PROXY="$MTPROTO_PROXY"

    probe_args="${EXTRA_ARGS:-}"
    if [ -n "${CF_DOMAIN:-}" ]; then
      _pa=""
      for _tok in $probe_args; do
        [ "$_tok" = "--default-domains" ] && continue
        _pa="${_pa:+$_pa }$_tok"
      done
      probe_args="$_pa"
    fi

    export TG_WS_CONNECT_TIMEOUT=2
    export TG_CF_CONNECT_TIMEOUT=3
    export TG_UPSTREAM_CONNECT_TIMEOUT=2
    export TG_HANDSHAKE_TIMEOUT=3
    export TG_WS_FAIL_PROBE_TIMEOUT=2
    export TG_TCP_FALLBACK_TIMEOUT=2

    # shellcheck disable=SC2086 # EXTRA_ARGS — список аргументов, как его пишет инсталлер
    _tgws_exec_timeout 30 "$TG_WS_PROXY_RS_BIN" --port "$port" --check-listener $probe_args 2>&1
  )

  section=$(printf '%s\n' "$out" | sed -n '/Own listener/,/^=\{10,\}/p')
  verdict=$(printf '%s\n' "$section" | grep -o '\[\(OK \|FAIL\|SKIP\)\]' | head -1)
  TG_WS_PROXY_RS_LAST_MS=$(printf '%s\n' "$section" | grep -o '[0-9][0-9]*ms' | head -1 | tr -d 'ms')
  [ "$verdict" = "[OK ]" ]
}

# Варианты лестницы: индекс → DC_IP | EXTRA_ARGS | описание.
# С 21.11.2026 у многих провайдеров помогает --cf-disable-tls (plaintext ws://:80
# проходит, когда CF TLS режут), поэтому ставим эти варианты первыми.
tg_ws_proxy_rs_variant() {
  case "$1" in
    1) printf '%s|%s|%s\n' "$TG_WS_PROXY_RS_DC_TARGETS" \
         "--default-domains --cf-disable-tls --pinned-upstream cfproxy,cfworker,ws" \
         "cfproxy ws://:80 (без TLS CF) — часто единственный рабочий" ;;
    2) printf '%s|%s|%s\n' "$TG_WS_PROXY_RS_DC_TARGETS" \
         "--default-domains --cf-disable-tls --pinned-upstream cfworker,cfproxy,ws" \
         "cfworker→cfproxy по ws://:80 (без TLS CF)" ;;
    3) printf '%s|%s|%s\n' "$TG_WS_PROXY_RS_DC_TARGETS" \
         "--default-domains --pinned-upstream cfworker,cfproxy,ws,tcp" \
         "CF-first TLS: cfworker → cfproxy → ws" ;;
    4) printf '%s|%s|%s\n' "$TG_WS_PROXY_RS_DC_TARGETS" \
         "--default-domains --pinned-upstream cfproxy,ws,tcp" \
         "cfproxy → ws → tcp (TLS)" ;;
    5) printf '%s|%s|%s\n' "$TG_WS_PROXY_RS_DC_TARGETS" \
         "--default-domains --pinned-upstream ws,cfproxy,tcp" \
         "прямой WebSocket (ws → cfproxy → tcp)" ;;
    6) printf '%s|%s|%s\n' "$TG_WS_PROXY_RS_DC_TARGETS" \
         "--default-domains --pinned-upstream ws,cfproxy,tcp --fronting-domain $TG_WS_PROXY_RS_FRONTING_DOMAIN" \
         "прямой WebSocket с фронтингом SNI" ;;
    *) return 1 ;;
  esac
}

# Проверяет каждый вариант пробой в памяти без записи на flash.
# [$1=override_cf_domain]
tg_ws_proxy_rs_probe_variants() {
  local override_cf="${1:-}" i row dc args label ms total=6
  TG_WS_PROXY_RS_RESULTS=""
  info "Проверяю варианты (до ~30 с на каждый, всего $total; сначала без TLS CF)…"
  i=1
  while row=$(tg_ws_proxy_rs_variant "$i"); do
    IFS='|' read -r dc args label <<EOF
$row
EOF
    info "  [$i/$total] $label …"
    if tg_ws_proxy_rs_probe "$dc" "$args" 1 "$override_cf"; then
      ms="$TG_WS_PROXY_RS_LAST_MS"; [ -n "$ms" ] || ms=0
      info "  [$i/$total] OK ${ms}ms"
      TG_WS_PROXY_RS_RESULTS="$TG_WS_PROXY_RS_RESULTS$i|$ms|OK|$label
"
    else
      info "  [$i/$total] FAIL"
      TG_WS_PROXY_RS_RESULTS="$TG_WS_PROXY_RS_RESULTS$i|999999|FAIL|$label
"
    fi
    i=$((i + 1))
  done
  return 0
}

# Печатает список проверенных путей с пометкой быстрейшего OK.
tg_ws_proxy_rs_show_variants() {
  local rows
  rows=$(printf '%s' "$TG_WS_PROXY_RS_RESULTS" | grep -v '^$')
  [ -n "$rows" ] || return 1

  TG_WS_PROXY_RS_BEST_IDX=$(printf '%s\n' "$rows" | awk -F'|' '$3 == "OK" { print $2 " " $1 }' | sort -n | awk 'NR == 1 { print $2 }')

  echo
  printf '%s\n' "${BOLD}Проверенные пути:${NC}"
  printf '%s\n' "$rows" | awk -F'|' -v best="$TG_WS_PROXY_RS_BEST_IDX" '
    {
      mark = ($1 == best) ? "   <- быстрейший" : ""
      if ($3 == "OK") printf "  [%d] OK   %5sms  %s%s\n", $1, $2, $4, mark
      else            printf "  [%d] FAIL         %s\n", $1, $4
    }'
  return 0
}

# Спрашивает, какой путь взять. Пишет индекс в TG_WS_PROXY_RS_PICK;
# пустая строка означает «оставить как было».
tg_ws_proxy_rs_ask_variant() {
  local pick tries=0 r_idx r_ms r_verdict r_label found
  TG_WS_PROXY_RS_PICK=""

  while [ "$tries" -lt 3 ]; do
    if [ -n "$TG_WS_PROXY_RS_BEST_IDX" ]; then
      ask "Какой путь взять? [Enter = быстрейший, 0 = не менять]: "
    else
      ask "Ни один путь не ответил. [Enter = не менять]: "
    fi
    read_menu pick || return 0

    case "$pick" in
      "")
        [ -n "$TG_WS_PROXY_RS_BEST_IDX" ] && TG_WS_PROXY_RS_PICK="$TG_WS_PROXY_RS_BEST_IDX"
        return 0
        ;;
      0) return 0 ;;
      *[!0-9]*) warn "Нужен номер из списка." ;;
      *)
        found=0
        while IFS='|' read -r r_idx r_ms r_verdict r_label; do
          [ "$r_idx" = "$pick" ] || continue
          found=1
          if [ "$r_verdict" = "OK" ]; then
            TG_WS_PROXY_RS_PICK="$r_idx"
            return 0
          fi
          warn "Этот путь не ответил — выберите другой."
          break
        done <<EOF
$TG_WS_PROXY_RS_RESULTS
EOF
        [ "$found" -eq 1 ] || warn "Нет такого номера."
        ;;
    esac
    tries=$((tries + 1))
  done
  return 0
}

# Отвечал ли вариант с такими параметрами: по нему решается, считать ли
# оставленный конфиг проверенным.
tg_ws_proxy_rs_variant_ok_for() {
  local i=1 row v_dc v_args v_rest r_idx r_ms r_verdict r_label
  while :; do
    row=$(tg_ws_proxy_rs_variant "$i") || return 1
    IFS='|' read -r v_dc v_args v_rest <<EOF
$row
EOF
    if [ "$v_dc" = "$1" ] && [ "$v_args" = "$2" ]; then
      while IFS='|' read -r r_idx r_ms r_verdict r_label; do
        [ "$r_idx" = "$i" ] && [ "$r_verdict" = "OK" ] && return 0
      done <<EOF
$TG_WS_PROXY_RS_RESULTS
EOF
      return 1
    fi
    i=$((i + 1))
  done
}

# Подбор параметров под сеть: замер в памяти, запись на flash только при выборе.
tg_ws_proxy_rs_tune() {
  local domains best="" cur_cf orig_dc orig_args row new_dc new_args new_label cf_changed=0
  orig_dc=$(tg_ws_proxy_rs_conf_get DC_IP)
  orig_args=$(tg_ws_proxy_rs_conf_get EXTRA_ARGS)
  cur_cf=$(tg_ws_proxy_rs_conf_get CF_DOMAIN)
  TG_WS_PROXY_RS_RESULTS=""
  TG_WS_PROXY_RS_PICK=""
  TG_WS_PROXY_RS_BEST_IDX=""
  info "Замер CF-доменов…"
  domains=$(tg_ws_proxy_rs_measure_domains | head -"$TG_WS_PROXY_RS_TOP_DOMAINS")
  if [ -z "$domains" ]; then
    warn "Ни один CF-домен не ответил — оставляем список по умолчанию."
    warn "Если CF/workers режет провайдер: добавьте cloudflare.com и workers.dev"
    warn "в hostlist nfqws2 (или свой --cf-domain в Cloudflare, SSL Flexible)."
  else
    local _d
    best=""
    while IFS= read -r _d; do
      [ -n "$_d" ] && best="${best:+$best,}$_d"
    done <<EOF
$domains
EOF
    info "CF-домены: $best"
  fi

  # Все варианты проверяются пробой без записи во flash на каждой попытке
  tg_ws_proxy_rs_probe_variants "$best"
  tg_ws_proxy_rs_show_variants
  tg_ws_proxy_rs_ask_variant

  if [ -n "$best" ] && [ "$best" != "$cur_cf" ]; then
    tg_ws_proxy_rs_conf_set CF_DOMAIN "$best"
    cf_changed=1
  fi

  if [ -n "$TG_WS_PROXY_RS_PICK" ]; then
    row=$(tg_ws_proxy_rs_variant "$TG_WS_PROXY_RS_PICK")
    IFS='|' read -r new_dc new_args new_label <<EOF
$row
EOF
    tg_ws_proxy_rs_conf_set DC_IP "$new_dc"
    tg_ws_proxy_rs_conf_set EXTRA_ARGS "$new_args"
    tg_ws_proxy_rs_restart
    info "Путь: $new_label"
    return 0
  fi

  [ "$cf_changed" -eq 1 ] && tg_ws_proxy_rs_restart

  if tg_ws_proxy_rs_variant_ok_for "$orig_dc" "$orig_args"; then
    info "Оставлены прежние параметры — этот путь отвечает."
    return 0
  fi
  warn "Путь не изменён, но прежние параметры в списке не отвечали."
  return 1
}

tg_ws_proxy_rs_print_link() {
  local link
  echo
  link=$(sed -n 's/.*\(tg:\/\/proxy?[^ ]*\).*/\1/p' "$TG_WS_PROXY_RS_LOG" 2>/dev/null | tail -1)
  if [ -n "$link" ]; then
    printf '%s\n' "${BOLD}Ссылка для клиентов:${NC}"
    printf '%s\n' "${BOLD}  $link${NC}"
  else
    warn "Ссылки в логе нет — сервис, похоже, не запущен."
    [ -x "$TG_WS_PROXY_RS_INIT" ] && "$TG_WS_PROXY_RS_INIT" status
  fi
  echo
  printf '%s\n' "  config: $TG_WS_PROXY_RS_CONF_DIR/config.conf (секрет — secret.conf рядом)"
  printf '%s\n' "  init:   $TG_WS_PROXY_RS_INIT"
}

menu_tg_ws_proxy_rs() {
  local fresh=0
  echo

  if is_tg_ws_proxy_rs_installed; then
    info "TG WS Proxy Rust — установлено $(tg_ws_proxy_rs_version)"
    tg_ws_proxy_rs_prune_backups 2>/dev/null || true
    if confirm_yes "Переустановить/обновить из последнего релиза?"; then
      tg_ws_proxy_rs_install || return 1
    fi
  else
    info "TG WS Proxy Rust (tg-ws-proxy-rs)"
    confirm_yes "Установить tg-ws-proxy-rs?" || return 0
    tg_ws_proxy_rs_install || return 1
    fresh=1
  fi

  echo
  if ! tg_ws_proxy_rs_supports_check_listener; then
    warn "У этого бинаря нет пробы своего слушателя — нужна версия 2.4.5 или новее."
    warn "Обновить: перезапустите этот пункт и подтвердите переустановку."
    tg_ws_proxy_rs_print_link
    return 0
  fi

  # На чистой установке подбор не спрашивают: только что поставили — незачем
  # оставлять прокси невыверенным. Спрашиваем при повторном заходе.
  if [ "$fresh" = "1" ] || confirm_yes "Подобрать параметры и проверить?"; then
    tg_ws_proxy_rs_prune_backups || true
    if tg_ws_proxy_rs_tune; then
      echo
      info "Связь проверена: resPQ от DC Telegram."
      tg_ws_proxy_rs_print_link
      return 0
    fi
    echo
    warn "Связь не подтвердилась — с этой сети до Telegram пути нет."
    warn "tg-ws-proxy без рабочего CF/DC/MTProto бесполезен (только память/CPU)."
    tail -n 6 "$TG_WS_PROXY_RS_LOG" 2>/dev/null | sed 's/^/    /'
    echo
    if confirm_yes "Удалить tg-ws-proxy-rs (бинарь + конфиг)?"; then
      remove_tg_ws_proxy_rs force
      return 0
    fi
    warn "Оставлен как есть. Ссылка, скорее всего, в Telegram не заработает."
  fi

  tg_ws_proxy_rs_print_link
}

# $1=force — без вопросов снести и конфиг (после провала всех путей)
remove_tg_ws_proxy_rs() {
  local force="${1:-}"
  is_tg_ws_proxy_rs_installed || { warn "tg-ws-proxy-rs не установлен."; return 0; }
  if [ -x "$TG_WS_PROXY_RS_INIT" ]; then
    "$TG_WS_PROXY_RS_INIT" stop 2>/dev/null || true
    "$TG_WS_PROXY_RS_INIT" disable 2>/dev/null || true
  fi
  rm -f "$TG_WS_PROXY_RS_INIT" "$TG_WS_PROXY_RS_BIN"
  info "tg-ws-proxy-rs удалён."
  if [ -d "$TG_WS_PROXY_RS_CONF_DIR" ]; then
    if [ "$force" = "force" ] || confirm_no "Удалить конфиг и секрет ($TG_WS_PROXY_RS_CONF_DIR)?"; then
      rm -rf "$TG_WS_PROXY_RS_CONF_DIR"
      info "Каталог $TG_WS_PROXY_RS_CONF_DIR удалён."
    else
      info "Конфиг и секрет оставлены в $TG_WS_PROXY_RS_CONF_DIR."
    fi
  fi
  tg_ws_proxy_rs_prune_backups || true
  return 0
}
