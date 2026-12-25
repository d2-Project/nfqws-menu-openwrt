#!/bin/sh
# shellcheck shell=busybox
# modules/service.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/service.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

# ---------------------------------------------------------------------------
# 88. Удаление
# ---------------------------------------------------------------------------
remove_backups() {
  local dirs="$CONF_BASE_DIR/nfqws $CONF_BASE_DIR/nfqws2 $CONF_BASE_DIR/nfqws2/lists"
  local d f count=0 found="" nl st_file
  nl='
'

  echo
  info "Поиск резервных копий (.bak.* , *.conf-opkg , *.list-opkg , opkg .bak)..."
  for d in $dirs; do
    [ -d "$d" ] || continue
    for f in "$d"/*.bak.* "$d"/*.conf-opkg "$d"/*.list-opkg; do
      [ -f "$f" ] || continue
      found="${found}${f}${nl}"
    done
  done
  for d in /etc/opkg /opt/etc/opkg; do
    [ -d "$d" ] || continue
    for f in "$d"/*.bak; do
      [ -f "$f" ] || continue
      found="${found}${f}${nl}"
    done
  done
  st_file=$(_opkg_status_path 2>/dev/null || true)
  if [ -n "$st_file" ]; then
    for f in "${st_file}".bak.corrupt.*; do
      [ -f "$f" ] || continue
      found="${found}${f}${nl}"
    done
  fi
  if [ -z "$found" ]; then
    info "Резервные копии не найдены."
    return 0
  fi
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    echo "  $f"
    count=$((count + 1))
  done <<EOF
$found
EOF
  echo
  if confirm_no "Удалить найденные файлы ($count шт.)?"; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      if rm -f "$f"; then info "  удалён: $f"; else warn "  не удалось: $f"; fi
    done <<EOF
$found
EOF
    info "Готово."
  else
    info "Отменено."
  fi
}

# Удаление пакета nfqws* с предварительным kill
remove_nfqws_pkg() {
  local pkg="$1"
  case "$pkg" in
    nfqws2-keenetic)
      info "Остановка nfqws2 перед удалением..."
      _stop_nfqws_hard 2
      ;;
    nfqws-keenetic)
      info "Остановка nfqws перед удалением..."
      _stop_nfqws_hard 1
      ;;
  esac
  pkg_remove "$pkg"
  # хвосты после remove
  case "$pkg" in
    nfqws2-keenetic) _stop_nfqws_hard 2 ;;
    nfqws-keenetic)  _stop_nfqws_hard 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# Сервисные утилиты (S / U)
# ---------------------------------------------------------------------------
# opkg/apk без простыни вывода (при ошибке печатается хвост лога).
_opkg_quiet() {
  local log rc=0
  log=$(menu_mktemp opkg-quiet) || return 1
  if "$@" >"$log" 2>&1; then
    rm -f "$log"
    return 0
  fi
  rc=$?
  warn "команда завершилась с ошибкой ($rc): $*"
  tail -25 "$log" 2>/dev/null || true
  rm -f "$log"
  return "$rc"
}

opkg_upgrade_all() {
  local skipped="" dpi_loc="" dpi_rem=""
  echo
  info "$LBL_U"
  if [ "$(pkg_backend)" = "apk" ]; then
    warn "Массовое обновление через apk upgrade затрагивает системные пакеты OpenWrt."
    confirm_no "Выполнить apk upgrade для всех пакетов?" || { info "Отменено."; return 0; }
    info "apk update && apk upgrade ..."
    if ! _opkg_quiet pkg_update; then
      error "apk update не удался."
      return 1
    fi
    if ! _opkg_quiet apk upgrade; then
      error "apk upgrade не удался."
      return 1
    fi
  else
    warn "Массовое обновление системных пакетов OpenWrt небезопасно для kernel/kmod-*."
    confirm_no "Обновить пользовательские пакеты (исключая kernel/kmod-*)?" || { info "Отменено."; return 0; }
    info "opkg update ..."
    if ! _opkg_quiet opkg update; then
      error "opkg update не удался."
      return 1
    fi
    local upgrades package
    upgrades=$(opkg list-upgradable) || return 1
    set --
    while read -r package _; do
      case "$package" in
        "") continue ;;
        kernel|kmod-*) skipped="$skipped $package" ;;
        *) set -- "$@" "$package" ;;
      esac
    done <<EOF
$upgrades
EOF
    if [ -n "$skipped" ]; then
      warn "Пропущены ядерные пакеты (обновляйте через sysupgrade):$skipped"
    fi
    if [ "$#" -gt 0 ]; then
      info "Обновление доступных пакетов: $*"
      if ! _opkg_quiet opkg upgrade "$@"; then
        error "opkg upgrade не удался."
        return 1
      fi
    else
      info "Все пользовательские пакеты opkg уже обновлены."
    fi
  fi
  refresh_opkg_cache
  info "Обновление пакетов завершено."

  # dpi-detector ставится не через opkg — обновляем, если локальная версия устарела
  if [ -x "$(dpi_detector_bin)" ]; then
    dpi_loc=$(dpi_detector_version 2>/dev/null || true)
    dpi_rem=$(upd_release_tag_any "Runnin4ik/dpi-detector" 2>/dev/null || true)
    if [ -n "$dpi_loc" ] && [ -n "$dpi_rem" ] && ! ver_gt "$dpi_rem" "$dpi_loc"; then
      info "dpi-detector ${dpi_loc} — актуален."
    else
      info "Обновление dpi-detector${dpi_loc:+ ($dpi_loc → ${dpi_rem:-latest})}..."
      export DPI_INSTALL_DIR="/usr/bin"
      if run_remote_sh "${DPI_DETECTOR_INSTALL_URL:-https://raw.githubusercontent.com/Runnin4ik/dpi-detector/rust/install.sh}"; then
        _dpi_detector_promote || true
        info "dpi-detector обновлён."
      else
        warn "Не удалось обновить dpi-detector."
      fi
    fi
  fi
}

# UPX не может переписать файл запущенного процесса (ETXTBSY) — сервисы
# останавливаются на время сжатия и запускаются обратно.
upx_resume() {
  local init rc=0
  for init in $UPX_STOPPED; do
    service_restart "$init" || { error "Не удалось запустить $init"; rc=1; }
  done
  UPX_STOPPED=""
  return "$rc"
}

service_upx_compress() {
  echo
  info "$LBL_S1"
  local targets="" b init_upx stop_svc=0 runnable="" log="" log_one="" n_err=0 failed_n=0
  local err_re='Exception|FAILED|error:|NotCompressible|CantPack|UnknownExecutable|IOException'
  UPX_STOPPED=""
  for b in /usr/bin/nfqws /usr/bin/nfqws2 /usr/bin/tg-ws-proxy-rs /usr/bin/dpi-detector /usr/bin/telemt /usr/bin/magitrickle /usr/sbin/magitrickle /usr/bin/awg; do
    if [ -f "$b" ] && [ ! -L "$b" ] && [ -x "$b" ]; then
      targets="$targets $b"
    fi
  done
  if [ -z "$targets" ]; then
    warn "Не найдено установленных бинарников для сжатия."
    return 0
  fi
  warn "UPX сожмёт установленные бинарники:${targets}"
  warn "Уже сжатые бинарники UPX пропускает; сбой на отдельном файле не критичен."
  if ! confirm_yes "Продолжить?"; then
    info "Отменено."
    return 0
  fi
  if ! command -v upx >/dev/null 2>&1; then
    info "Установка upx..."
    pkg_update 2>/dev/null || true
    if ! pkg_install upx; then
      error "Не удалось установить upx."
      return 1
    fi
  fi

  # Бинарники с init-скриптом останавливаем; dpi-detector / awg — не сервисы.
  refresh_proc_cache
  if confirm_no "Остановить запущенные сервисы на время сжатия?"; then
    stop_svc=1
  fi
  for b in $targets; do
    init_upx=""
    case "$b" in
      /usr/bin/nfqws)          init_upx=$(nfqws_init_path 1) ;;
      /usr/bin/nfqws2)         init_upx=$(nfqws_init_path 2) ;;
      /usr/bin/tg-ws-proxy-rs) init_upx="$TG_WS_PROXY_RS_INIT" ;;
      /usr/bin/telemt)         init_upx="/etc/init.d/telemt" ;;
      /usr/bin/magitrickle|/usr/sbin/magitrickle) init_upx="/etc/init.d/magitrickle" ;;
    esac
    if [ -n "$init_upx" ] && [ -x "$init_upx" ] && proc_running "${b##*/}"; then
      if [ "$stop_svc" -eq 1 ]; then
        if "$init_upx" stop; then
          UPX_STOPPED="${UPX_STOPPED:+$UPX_STOPPED }$init_upx"
          runnable="$runnable $b"
        else
          warn "Не удалось остановить $init_upx, пропускаем $b"
        fi
      else
        warn "  пропуск $b: сервис запущен — сжимайте после его остановки."
      fi
    else
      runnable="$runnable $b"
    fi
  done
  [ -z "$UPX_STOPPED" ] || info "Сервисы остановлены на время сжатия."

  if [ -z "$runnable" ]; then
    warn "Сжимать нечего: все кандидаты — запущенные сервисы."
  else
    (
      log=$(mktemp /tmp/upx-menu.XXXXXX 2>/dev/null) || log=""
      log_one=$(menu_mktemp upx-one 2>/dev/null) || log_one=""
      trap '[ -z "$log_one" ] || rm -f "$log_one"' EXIT
      trap 'exit 1' HUP INT TERM
      [ -z "$log" ] || : > "$log"
      info "Сжатие (может занять несколько минут)..."
      for b in $runnable; do
        info "UPX: $b"
        if [ -n "$log_one" ]; then
          if upx --lzma --best "$b" > "$log_one" 2>&1; then
            cat "$log_one"
          else
            cat "$log_one"
            warn "UPX не сжал $b (не критично)."
            failed_n=$((failed_n + 1))
          fi
          [ -z "$log" ] || cat "$log_one" >> "$log"
        elif ! upx --lzma --best "$b"; then
          warn "UPX не сжал $b (не критично)."
          failed_n=$((failed_n + 1))
        fi
      done
      [ -z "$log_one" ] || rm -f "$log_one"
      if [ -n "$log" ]; then
        n_err=$(grep -cE "$err_re" "$log" 2>/dev/null || true)
        case "$n_err" in ''|*[!0-9]*) n_err=0 ;; esac
        if [ "$n_err" -gt 0 ] || [ "$failed_n" -gt 0 ]; then
          echo
          if [ "$n_err" -gt 0 ]; then
            warn "Файлы с ошибками UPX ($n_err):"
            grep -E "$err_re" "$log" 2>/dev/null | sed 's/^/  /' || true
          else
            warn "UPX завершился с ошибкой на $failed_n файл(ах)."
          fi
          info "Полный лог: $log"
        else
          rm -f "$log" 2>/dev/null || true
        fi
      fi
    ) || true
  fi

  upx_resume || return 1
  info "Готово."
}

# ---------------------------------------------------------------------------
# Зеркала репозиториев OpenWrt (opkg / apk)
# ---------------------------------------------------------------------------
mirror_get_repo_files() {
  local f files=""
  if [ "$(pkg_backend)" = "apk" ]; then
    [ -f /etc/apk/repositories ] && files="/etc/apk/repositories"
    if [ -d "$APK_REPO_DIR" ]; then
      for f in "$APK_REPO_DIR"/*.list; do
        [ -f "$f" ] && files="${files:+${files} }$f"
      done
    fi
  else
    [ -f "$OPKG_CONF_DIR/distfeeds.conf" ] && files="$OPKG_CONF_DIR/distfeeds.conf"
    [ -f "$OPKG_CONF_DIR/customfeeds.conf" ] && files="${files:+${files} }$OPKG_CONF_DIR/customfeeds.conf"
    [ -f "$OPKG_CONF_DIR/opkg.conf" ] && files="${files:+${files} }$OPKG_CONF_DIR/opkg.conf"
    if [ -d "$OPKG_CONF_DIR" ]; then
      for f in "$OPKG_CONF_DIR"/*.conf; do
        [ -f "$f" ] || continue
        case "$f" in
          */distfeeds.conf|*/customfeeds.conf|*/opkg.conf) ;;
          *) files="${files:+${files} }$f" ;;
        esac
      done
    fi
  fi
  echo "$files"
}

mirror_get_current() {
  local f cur=""
  for f in $(mirror_get_repo_files); do
    [ -f "$f" ] || continue
    cur=$(awk '
      {
        for (i = 1; i <= NF; i++) {
          if ($i ~ /^https?:\/\//) {
            u = $i
            idx = index(u, "/releases")
            if (idx == 0) idx = index(u, "/snapshots")
            if (idx > 0) {
              print substr(u, 1, idx - 1)
              exit
            }
          }
        }
      }
    ' "$f" 2>/dev/null)
    if [ -n "$cur" ]; then
      echo "$cur"
      return 0
    fi
  done
  echo "https://downloads.openwrt.org"
}

mirror_apply() {
  local new="$1" cur files f count=0 yr
  [ -n "$new" ] || return 1
  new="${new%/}"
  case "$new" in
    http://*|https://*) ;;
    *)
      error "Некорректный URL зеркала (требуется префикс http:// или https://): $new"
      return 1
      ;;
  esac

  cur=$(mirror_get_current)
  if [ "$cur" = "$new" ]; then
    info "Выбранное зеркало уже установлено: $cur"
    if confirm_yes "Проверить доступность репозиториев (pkg_update)?"; then
      pkg_update || warn "Ошибка при обновлении списка пакетов."
    fi
    return 0
  fi

  files=$(mirror_get_repo_files)
  if [ -z "$files" ]; then
    error "Конфигурационные файлы репозиториев не найдены."
    return 1
  fi

  yr=$(date +%Y 2>/dev/null || echo 1970)
  if [ "$yr" -lt 2024 ] && [ "${new#https://}" != "$new" ]; then
    warn "Внимание: системные часы роутера ($(date)) могут быть не синхронизированы!"
    warn "HTTPS-запросы могут завершаться ошибкой проверки SSL-сертификатов (NTP)."
  fi

  info "Переключение зеркала репозиториев OpenWrt:"
  info "  Текущее: $cur"
  info "  Новое:   $new"

  local mtmp
  for f in $files; do
    [ -f "$f" ] || continue
    if grep -qF "$cur" "$f" 2>/dev/null; then
      [ -f "${f}.orig" ] || cp -p "$f" "${f}.orig"
      cp -p "$f" "${f}.bak"
      mtmp="${f}.tmp.$$"
      if ! awk -v old="$cur" -v rep="$new" '
        {
          line = $0
          out = ""
          while ((pos = index(line, old)) > 0) {
            out = out substr(line, 1, pos - 1) rep
            line = substr(line, pos + length(old))
          }
          print out line
        }
      ' "$f" > "$mtmp" || ! mv -f "$mtmp" "$f"; then
        rm -f "$mtmp"
        return 1
      fi
      count=$((count + 1))
      info "  Обновлён файл: $f"
    fi
  done

  if [ "$count" -eq 0 ]; then
    warn "Ни в одном файле репозиториев не обнаружено вхождений '$cur'."
    return 1
  fi

  info "Файлы обновлены ($count). Проверяем доступность репозиториев (pkg_update)..."
  if pkg_update; then
    for f in $files; do
      rm -f "${f}.bak" 2>/dev/null || true
    done
    info "Успешно! Репозитории доступны через зеркало: $new"
    refresh_opkg_cache
  else
    error "Не удалось обновить список пакетов через зеркало: $new"
    if confirm_yes "Откатить изменения назад на $cur?"; then
      for f in $files; do
        if [ -f "${f}.bak" ]; then
          mv -f "${f}.bak" "$f"
        fi
      done
      pkg_update >/dev/null 2>&1 || true
      info "Изменения откатаны."
    else
      for f in $files; do
        rm -f "${f}.bak" 2>/dev/null || true
      done
      warn "Изменения сохранены. При необходимости выберите другое зеркало или восстановите оригинал."
    fi
  fi
}

mirror_toggle_ssl() {
  local cur new
  cur=$(mirror_get_current)
  case "$cur" in
    https://*)
      new="http://${cur#https://}"
      info "Переключение с HTTPS на HTTP: $new"
      ;;
    http://*)
      new="https://${cur#http://}"
      info "Переключение с HTTP на HTTPS: $new"
      ;;
    *)
      error "Не удалось определить протокол для $cur"
      return 1
      ;;
  esac
  mirror_apply "$new"
}

mirror_restore_original() {
  local f files restored=0
  files=$(mirror_get_repo_files)
  for f in $files; do
    if [ -f "${f}.orig" ]; then
      cp -f "${f}.orig" "$f"
      restored=$((restored + 1))
      info "  Восстановлен: $f (из ${f}.orig)"
    fi
  done
  if [ "$restored" -gt 0 ]; then
    info "Оригинальные конфигурационные файлы восстановлены ($restored)."
    pkg_update || warn "pkg_update завершился с предупреждением."
    refresh_opkg_cache
  else
    info "Резервные копии .orig не найдены. Устанавливаем официальный upstream: https://downloads.openwrt.org"
    mirror_apply "https://downloads.openwrt.org"
  fi
}

service_mirror_menu() {
  local cur mchoice custom_url
  while true; do
    cur=$(mirror_get_current)
    echo
    printf '%s\n' "${BOLD}${CYAN}[::]  ${LBL_S2}${NC}"
    echo "      Текущий источник: ${YELLOW}${cur}${NC}"
    echo
    echo "      1. Официальный (downloads.openwrt.org)"
    echo "      2. Alibaba Cloud (mirrors.aliyun.com/openwrt — быстрый CDN в РФ)"
    echo "      3. Tsinghua TUNA (mirrors.tuna.tsinghua.edu.cn/openwrt)"
    echo "      4. USTC (mirrors.ustc.edu.cn/openwrt)"
    echo "      5. Accum.se (mirror.accum.se/mirror/openwrt.org — Швеция/EU)"
    echo "      6. Ввести свой URL зеркала вручную"
    echo "      7. Проверить доступность репозиториев (pkg_update)"
    echo "      8. Переключить протокол (HTTPS ↔ HTTP)"
    echo "      9. Восстановить оригинальные настройки (.orig)"
    echo "      0. ${LBL_BACK_ITEM}"
    echo
    ask "${LBL_YOUR_CHOICE} [0]: "
    read_menu mchoice || return 0
    case "$mchoice" in
      1) mirror_apply "https://downloads.openwrt.org" ;;
      2) mirror_apply "https://mirrors.aliyun.com/openwrt" ;;
      3) mirror_apply "https://mirrors.tuna.tsinghua.edu.cn/openwrt" ;;
      4) mirror_apply "https://mirrors.ustc.edu.cn/openwrt" ;;
      5) mirror_apply "https://mirror.accum.se/mirror/openwrt.org" ;;
      6)
        echo
        ask "Введите базовый URL зеркала (например: https://mirrors.aliyun.com/openwrt): "
        read_menu custom_url || custom_url=""
        if [ -n "$custom_url" ]; then
          mirror_apply "$custom_url"
        else
          warn "URL не указан."
        fi
        ;;
      7)
        echo
        info "Проверка доступности репозиториев через $cur..."
        if pkg_update; then
          info "Репозитории успешно обновлены!"
        else
          error "Ошибка при обновлении репозиториев."
        fi
        ;;
      8) mirror_toggle_ssl ;;
      9) mirror_restore_original ;;
      0|"") return 0 ;;
      *) warn "Неверный выбор." ;;
    esac
  done
}

_opkg_status_path() {
  local candidate
  for candidate in /usr/lib/opkg/status /var/lib/opkg/status; do
    if [ -f "$candidate" ]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 1
}

# Починить базу OPKG status: NUL-байты и склеенные записи (из-за аварийного отключения питания) -> segfault opkg
_opkg_repair_status() {
  local st="${1:-}" bak fixed n0 n1 nuls
  if [ -z "$st" ]; then
    st=$(_opkg_status_path 2>/dev/null || true)
  fi
  [ -n "$st" ] && [ -f "$st" ] || {
    return 0
  }

  nuls=$(tr -cd '\000' < "$st" 2>/dev/null | wc -c | tr -d ' \n')
  case "$nuls" in ''|*[!0-9]*) nuls=0 ;; esac
  if [ "$nuls" -eq 0 ]; then
    return 0
  fi

  warn "Повреждён $st ($nuls NUL-байт) — восстанавливаю..."
  bak="${st}.bak.corrupt.$(date +%Y%m%d%H%M%S)"
  cp -a "$st" "$bak" 2>/dev/null || true
  info "  Бэкап: $bak"
  fixed=$(menu_mktemp opkg-status) || return 1
  read -r n0 n1 <<EOF || true
$(tr -d '\000' < "$st" 2>/dev/null | awk -v out="$fixed" '
  BEGIN { RS=""; ORS="\n\n" }
  /Package:[[:space:]]*/ { n0++ }
  /^Package: / && /Status: / { print > out; n1++ }
  END { close(out); print n0 + 0, n1 + 0 }
')
EOF
  case "$n0" in ''|*[!0-9]*) n0=0 ;; esac
  case "$n1" in ''|*[!0-9]*) n1=0 ;; esac
  if [ ! -s "$fixed" ]; then
    error "  Не удалось восстановить базу $st"
    rm -f "$fixed"
    return 1
  fi
  if ! replace_file "$fixed" "$st"; then
    rm -f "$fixed"
    return 1
  fi
  info "  База opkg восстановлена: записей ~$n0 -> $n1 (NUL-байты удалены)."
  rm -f "$fixed"
  return 0
}

service_opkg_repair() {
  echo
  info "$LBL_S3"
  if [ "$(pkg_backend)" = "apk" ]; then
    info "Обнаружен пакетный менеджер apk (OpenWrt 25.x) — база opkg/status не используется."
    info "Проверка целостности базы apk..."
    if apk list --installed >/dev/null 2>&1; then
      info "APK работает штатно."
    else
      warn "apk сообщает об ошибке."
    fi
    pause_press_enter
    return 0
  fi
  local st
  st=$(_opkg_status_path 2>/dev/null || true)
  if [ -z "$st" ]; then
    error "Файл базы opkg status не найден."
    pause_press_enter
    return 1
  fi

  info "Проверка базы: $st"
  if _opkg_repair_status; then
    info "База проверена."
  fi
  info "Проверка целостности вызовом opkg list-installed..."
  if opkg list-installed >/dev/null 2>&1; then
    info "OPKG работает штатно."
  else
    warn "opkg всё ещё сообщает об ошибке."
  fi
  pause_press_enter
}
