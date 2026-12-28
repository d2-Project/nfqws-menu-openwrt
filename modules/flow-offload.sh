#!/bin/sh
# shellcheck shell=busybox
# modules/flow-offload.sh — часть nfqws-menu.sh, подключается по требованию.
# Напрямую не запускать: файл читается через . (source) из nfqws-menu.sh,
# поэтому пользуется его переменными, цветами и хелперами.
# Зависимости: нет
# Bash needs exit when invoked directly, return when sourced.
# shellcheck disable=SC2317
[ -n "${NFQWS_MENU_CORE:-}" ] || { echo "modules/flow-offload.sh: подключается только из nfqws-menu.sh" >&2; return 1 2>/dev/null || exit 1; }

FLOW_OFFLOAD_TEMPLATE="${FLOW_OFFLOAD_TEMPLATE:-/usr/share/firewall4/templates/ruleset.uc}"
FLOW_OFFLOAD_FIREWALL_INIT="${FLOW_OFFLOAD_FIREWALL_INIT:-/etc/init.d/firewall}"
FLOW_OFFLOAD_DEFAULT_PACKETS=128
FLOW_OFFLOAD_PLAIN_RULE='meta l4proto { tcp, udp } flow offload @ft;'

flow_offload_supported() {
  [ "$(id -u 2>/dev/null || echo 1)" = "0" ] && [ -f "$FLOW_OFFLOAD_TEMPLATE" ]
}

# Максимальные окна connbytes из правил nfqws2: "original reply".
flow_offload_limits() {
  {
    iptables -t mangle -S 2>/dev/null || true
    ip6tables -t mangle -S 2>/dev/null || true
  } | awk '
    {
      if ($1 == "-A" && tolower($2) !~ /nfqws/) next
      dir = "original"
      for (i = 1; i <= NF; i++) {
        if ($i == "--connbytes-dir" && i < NF && $(i + 1) == "reply") dir = "reply"
      }
      for (i = 1; i <= NF; i++) {
        if ($i == "--connbytes" && i < NF) {
          split($(i + 1), a, ":")
          v = a[2] + 0
          if (dir == "reply") {
            if (v > r) r = v
          } else if (v > o) {
            o = v
          }
        }
      }
    }
    END { printf "%d %d\n", o + 0, r + 0 }
  '
}

flow_offload_thresholds() {
  local o r limits
  limits="$(flow_offload_limits)"
  o="${limits%% *}"
  r="${limits#* }"
  if [ "$o" -le 0 ] && [ "$r" -le 0 ]; then
    printf '%s %s\n' "$FLOW_OFFLOAD_DEFAULT_PACKETS" "$FLOW_OFFLOAD_DEFAULT_PACKETS"
    return 0
  fi
  [ "$o" -gt 0 ] || o=0
  [ "$r" -gt 0 ] || r=0
  printf '%s %s\n' "$((o + 1))" "$((r + 1))"
}

flow_offload_current_rule() {
  [ -f "$FLOW_OFFLOAD_TEMPLATE" ] || return 0
  awk '
    index($0, "meta l4proto { tcp, udp }") && index($0, "flow offload @ft;") {
      sub(/^[[:space:]]*/, "")
      print
      exit
    }
  ' "$FLOW_OFFLOAD_TEMPLATE" 2>/dev/null || true
}

flow_offload_is_patched() {
  case "$(flow_offload_current_rule)" in
    *"ct original packets ge "*) return 0 ;;
    *) return 1 ;;
  esac
}

flow_offload_write_rule() {
  local rule="$1" tmp
  [ -f "$FLOW_OFFLOAD_TEMPLATE" ] || {
    error "Не найден шаблон firewall4: $FLOW_OFFLOAD_TEMPLATE"
    return 1
  }
  tmp="${FLOW_OFFLOAD_TEMPLATE}.nfqws-menu.$$"
  cp -p "$FLOW_OFFLOAD_TEMPLATE" "$tmp" 2>/dev/null || {
    error "Не удалось подготовить временный файл $tmp"
    return 1
  }
  if ! awk -v rule="$rule" '
    index($0, "meta l4proto { tcp, udp }") && index($0, "flow offload @ft;") {
      match($0, /^[[:space:]]*/)
      indent = substr($0, RSTART, RLENGTH)
      print indent rule
      found = 1
      next
    }
    { print }
    END { exit(found ? 0 : 2) }
  ' "$FLOW_OFFLOAD_TEMPLATE" > "$tmp"; then
    rm -f "$tmp"
    error "В шаблоне firewall4 не найдено правило flow offload @ft"
    return 1
  fi
  if ! mv -f "$tmp" "$FLOW_OFFLOAD_TEMPLATE"; then
    rm -f "$tmp"
    error "Не удалось заменить $FLOW_OFFLOAD_TEMPLATE"
    return 1
  fi
  flow_offload_restart_firewall
}

flow_offload_restart_firewall() {
  [ -x "$FLOW_OFFLOAD_FIREWALL_INIT" ] || {
    error "Не найден init-скрипт firewall: $FLOW_OFFLOAD_FIREWALL_INIT"
    return 1
  }
  if ! "$FLOW_OFFLOAD_FIREWALL_INIT" restart >/dev/null 2>&1; then
    error "Не удалось перезапустить firewall"
    return 1
  fi
}

flow_offload_apply_rule() {
  local orig reply rule limits
  limits="$(flow_offload_thresholds)"
  orig="${limits%% *}"
  reply="${limits#* }"
  rule="meta l4proto { tcp, udp } ct original packets ge $orig ct reply packets ge $reply flow offload @ft;"
  flow_offload_write_rule "$rule" || return 1
  info "Задержка flow offload применена: original >= $orig, reply >= $reply"
}

flow_offload_remove_rule() {
  flow_offload_write_rule "$FLOW_OFFLOAD_PLAIN_RULE" || return 1
  info "Правило flow offload возвращено к стандартному виду firewall4"
}

flow_offload_show_status() {
  local current orig reply sw hw limits
  current="$(flow_offload_current_rule)"
  sw="$(uci -q get firewall.@defaults[0].flow_offloading 2>/dev/null || echo "?")"
  hw="$(uci -q get firewall.@defaults[0].flow_offloading_hw 2>/dev/null || echo "?")"
  limits="$(flow_offload_limits)"
  orig="${limits%% *}"
  reply="${limits#* }"
  printf '  Шаблон: %s\n' "$FLOW_OFFLOAD_TEMPLATE"
  if [ -z "$current" ]; then
    printf '  Правило: %b\n' "${RED}не найдено${NC}"
  elif flow_offload_is_patched; then
    printf '  Правило: %b\n' "${GREEN}${current}${NC}"
  else
    printf '  Правило: %b\n' "${YELLOW}${current}${NC}"
  fi
  if [ "$orig" -gt 0 ] || [ "$reply" -gt 0 ]; then
    printf '  Окна nfqws2: original=%s, reply=%s → порог %s/%s\n' "$orig" "$reply" "$((orig + 1))" "$((reply + 1))"
  else
    printf '  Окна nfqws2: не найдены → порог по умолчанию %s/%s\n' "$FLOW_OFFLOAD_DEFAULT_PACKETS" "$FLOW_OFFLOAD_DEFAULT_PACKETS"
  fi
  printf '  Flow offloading: software=%s, hardware=%s\n' "$sw" "$hw"
  if [ "$sw" != "1" ] && [ "$hw" != "1" ]; then
    printf '  %b\n' "${YELLOW}Flow offloading выключен: правило начнёт работать после включения в LuCI.${NC}"
  fi
}

menu_flow_offload() {
  local choice
  if ! flow_offload_supported; then
    error "Нужен root на OpenWrt с firewall4: не найден $FLOW_OFFLOAD_TEMPLATE"
    return 1
  fi
  while :; do
    echo
    printf '%s\n' "${BOLD}${CYAN}Задержка flow offload для nfqws2 (OpenWrt fw4)${NC}"
    flow_offload_show_status
    echo
    echo "  [1] Применить / обновить задержку flow offload"
    echo "  [2] Вернуть стандартное правило firewall4"
    echo "  [0] ${LBL_BACK_ITEM}"
    echo
    ask "${LBL_YOUR_CHOICE} [0]: "
    read_menu choice || return 0
    case "$choice" in
      1)
        if confirm_no "Изменить шаблон firewall4 и перезапустить firewall?"; then
          flow_offload_apply_rule || true
          pause_press_enter
        fi
        ;;
      2)
        if confirm_no "Вернуть стандартное правило flow offload и перезапустить firewall?"; then
          flow_offload_remove_rule || true
          pause_press_enter
        fi
        ;;
      0|"") return 0 ;;
      *) warn "${LBL_INVALID:-Invalid menu option}" ;;
    esac
  done
}
