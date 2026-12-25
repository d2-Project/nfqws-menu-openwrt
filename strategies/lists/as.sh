#!/bin/sh
# shellcheck shell=busybox

# Settings
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONF_FILE="${SCRIPT_DIR}/as.conf"
LISTS_DIR="/etc/nfqws2/lists"
[ -d /opt/etc/nfqws2/lists ] && LISTS_DIR="/opt/etc/nfqws2/lists"
#DOWNLOAD_URL="https://sw.ext.io/asw/%s?v4"
AS_BASE_URL="https://asn.web2core.workers.dev"
DOWNLOAD_URL_Z2K="https://raw.githubusercontent.com/necronicle/z2k/refs/heads/z2k-enhanced/files/lists/tcp16_nets.txt"
DOWNLOAD_URL_FLOWSEAL="https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/refs/heads/main/.service/ipset-service.txt"

if [ "${AS_LIB_ONLY:-0}" != 1 ]; then
  SUB_IDX=$(mktemp /tmp/sub_as_index.XXXXXX) || exit 1
  PROV_IDX=$(mktemp /tmp/prov_index.XXXXXX) || { rm -f "$SUB_IDX"; exit 1; }
  trap 'rm -f "$SUB_IDX" "$PROV_IDX" "${LISTS_DIR}"/*.tmp.$$ "${LISTS_DIR}"/*.new.$$ "${LISTS_DIR}"/*.part.$$ 2>/dev/null' EXIT
  trap 'exit 1' HUP INT TERM
else
  SUB_IDX=""
  PROV_IDX=""
fi

update_conf_status() {
    local mode="$1" t_prov="${2:-}" t_as="${3:-}" new_val="${4:-}" conf_tmp
    conf_tmp="${CONF_FILE}.tmp.$$"
    awk -v mode="$mode" -v tp="$t_prov" -v ta="$t_as" -v nv="$new_val" '
      /^#/ || /^[[:space:]]*$/ { print; next }
      {
        line = $0
        c = index(line, ":")
        e = index(line, "=")
        if (c > 0 && e > c) {
          prov = substr(line, 1, c - 1)
          asn = substr(line, c + 1, e - c - 1)
          st = substr(line, e + 1)
          if (mode == "all") {
            print prov ":" asn "=" nv; next
          } else if (mode == "prov" && prov == tp) {
            print prov ":" asn "=" nv; next
          } else if (mode == "one" && prov == tp && asn == ta) {
            print prov ":" asn "=" nv; next
          }
        }
        print line
      }
    ' "$CONF_FILE" > "$conf_tmp" && mv -f "$conf_tmp" "$CONF_FILE"
    rm -f "$conf_tmp"
}

# Check installed utils and fetch stdout safely
fetch_url() {
    local url="$1"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 10 -m 30 "$url"
    elif command -v uclient-fetch >/dev/null 2>&1; then
        uclient-fetch -q -T 10 -O - "$url"
    elif command -v wget >/dev/null 2>&1; then
        # BusyBox wget only supports -T N (GNU --timeout=30 breaks on OpenWrt)
        wget -q -T 10 -O - "$url"
    else
        return 1
    fi
}

if [ "${AS_LIB_ONLY:-0}" != 1 ] && ! command -v curl >/dev/null 2>&1 && ! command -v uclient-fetch >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    echo "Error: please install curl, uclient-fetch, or wget" >&2
    exit 1
fi

USE_MASK16=0

# Colors
if [ -t 1 ]; then
  ESC=$(printf '\033')
  RED="${ESC}[0;31m"
  GREEN="${ESC}[0;32m"
  YELLOW="${ESC}[0;33m"
  NC="${ESC}[0m"
else
  RED='' GREEN='' YELLOW='' NC=''
fi

# Script header
draw_header() {
    clear
    echo "=================================================="
    echo "            IPSet AS List Generator            "
    echo "=================================================="
    echo ""
}

# Make simple merge cidr after sorted
merge_cidrs() {
    awk '
    BEGIN {
        pow2[32] = 1
        for (k = 31; k >= 0; k--) pow2[k] = 2 * pow2[k+1]
    }
    function ip2dec(ip,   a) {
        split(ip, a, ".")
        return (a[1] * 16777216) + (a[2] * 65536) + (a[3] * 256) + a[4]
    }
    function dec2ip(dec) {
        return int(dec / 16777216) "." int((dec % 16777216) / 65536) "." int((dec % 65536) / 256) "." (dec % 256)
    }
    {
        ip = $1; mask = 32
        if (index(ip, "/") > 0) {
            split(ip, a, "/")
            ip = a[1]; mask = int(a[2])
        }
        sz = pow2[mask]
        s = int(ip2dec(ip) / sz) * sz
        e = s + sz - 1

        if (c == 0) { cs = s; ce = e; c = 1; next }

        if (s <= ce + 1) {
            if (e > ce) ce = e
        } else {
            out(cs, ce)
            cs = s; ce = e
        }
    }
    END { if (c > 0) out(cs, ce) }

    function out(s, e,   cur, m, sz) {
        cur = s
        while (cur <= e) {
            for (m = 0; m <= 32; m++) {
                sz = pow2[m]
                if (cur % sz == 0 && cur + sz - 1 <= e) break
            }
            print dec2ip(cur) "/" m
            cur += pow2[m]
        }
    }
    '
}

menu_detail_as() {
    local target_prov="$1" i mark choice target as_name curr_st new_st prov status

    while true; do
        draw_header
        echo " Edit AS: $target_prov"
        echo " --------------------------------------------------"

        i=1
        rm -f "$SUB_IDX"

        while IFS=':=' read -r prov as_name status || [ -n "$prov" ]; do
            [ "$prov" != "$target_prov" ] && continue

            mark="[ ]"
            [ "$status" = "1" ] && mark="[*]"

            printf " %2d) %s %s\n" "$i" "$mark" "$as_name"
            echo "${i}:${as_name}:${status}" >> "$SUB_IDX"
            i=$((i + 1))
        done < "$CONF_FILE"

        echo " --------------------------------------------------"
        echo "$GREEN  A) Enable all$NC    ${RED}D) Disable all$NC"
        echo "  0) Back"
        echo ""
        printf " Enter number AS for On/Off "
        read -r choice || { rm -f "$SUB_IDX"; break; }

        case "$choice" in
            0) rm -f "$SUB_IDX"; break ;;
            [aA])
                update_conf_status "prov" "$target_prov" "" "1"
                ;;
            [dD])
                update_conf_status "prov" "$target_prov" "" "0"
                ;;
            [0-9]*)
                target=""
                case "$choice" in
                    *[!0-9]*|"") ;;
                    *) target=$(grep -F "${choice}:" "$SUB_IDX" 2>/dev/null | awk -F':' -v id="$choice" '$1 == id { print; exit }') ;;
                esac
                if [ -n "$target" ]; then
                    as_name=$(echo "$target" | cut -d':' -f2)
                    curr_st=$(echo "$target" | cut -d':' -f3)

                    if [ "$curr_st" = "1" ]; then
                        new_st="0"
                    else
                        new_st="1"
                    fi

                    update_conf_status "one" "$target_prov" "$as_name" "$new_st"
                fi
                ;;
        esac
    done
}

menu_providers() {
    local i choice target p_name st_code num
    while true; do
        draw_header
        echo " AS:"
        echo " --------------------------------------------------"

        rm -f "$PROV_IDX"
        awk -F'[:=]' '
          !/^[[:space:]]*(#|$)/ && $1 != "" {
            if (!seen[$1]++) order[++np] = $1
            if ($3 == "1") on[$1] = 1
            else if ($3 == "0") off[$1] = 1
          }
          END {
            for (i = 1; i <= np; i++) {
              p = order[i]
              if (on[p] && off[p]) { mark = "[-]"; st = "mix" }
              else if (on[p])      { mark = "[*]"; st = "on" }
              else                 { mark = "[ ]"; st = "off" }
              printf " %2d) %s %s\n", i, mark, p
              print i ":" p ":" st > idx
            }
          }
        ' idx="$PROV_IDX" "$CONF_FILE"

        echo " --------------------------------------------------"
        echo "$GREEN  A) Enable all$NC    ${RED}D) Disable all$NC"
        echo "  0) Menu"
        echo ""
        printf " Enter AS (<number> — Edit, t<number> — On/Off): "
        read -r choice || { rm -f "$PROV_IDX"; break; }

        case "$choice" in
            0) rm -f "$PROV_IDX"; break ;;
            [aA])
                update_conf_status "all" "" "" "1"
                ;;
            [dD])
                update_conf_status "all" "" "" "0"
                ;;
            t*)
                num=${choice#t}
                target=""
                case "$num" in
                    *[!0-9]*|"") ;;
                    *) target=$(awk -F':' -v id="$num" '$1 == id { print; exit }' "$PROV_IDX" 2>/dev/null) ;;
                esac
                if [ -n "$target" ]; then
                    p_name=$(echo "$target" | cut -d':' -f2)
                    st_code=$(echo "$target" | cut -d':' -f3)

                    if [ "$st_code" = "on" ]; then
                        update_conf_status "prov" "$p_name" "" "0"
                    else
                        update_conf_status "prov" "$p_name" "" "1"
                    fi
                fi
                ;;
            *)
                target=""
                case "$choice" in
                    *[!0-9]*|"") ;;
                    *) target=$(awk -F':' -v id="$choice" '$1 == id { print; exit }' "$PROV_IDX" 2>/dev/null) ;;
                esac
                if [ -n "$target" ]; then
                    p_name=$(echo "$target" | cut -d':' -f2)
                    menu_detail_as "$p_name"
                fi
                ;;
        esac
    done
}

_as_pause() {
    local _
    echo " ------------------------------------------------"
    printf " Press Enter for Menu..."
    read -r _ || return 0
}

_as_commit_list() {
    local new_file="$1" output_file="$2" ok_prefix="$3" err_msg="$4" ip_count
    if [ -s "$new_file" ] && mv -f "$new_file" "$output_file"; then
        ip_count=$(wc -l < "$output_file")
        echo "$GREEN"" [✓] ${ok_prefix}: $(basename "$output_file") ($ip_count cidr)""$NC"
    else
        rm -f "$new_file"
        echo "$RED [X] $err_msg$NC" >&2
        return 1
    fi
}

# Get ipset as list from z2k
run_download_z2k() {
    local output_file temp_file new_file
    draw_header
    mkdir -p "$LISTS_DIR"
    output_file="${LISTS_DIR}/ipset_as.list"
    temp_file="${output_file}.tmp.$$"
    new_file="${output_file}.new.$$"

    echo " Download from Z2K..."
    echo " ------------------------------------------------"

    fetch_url "$DOWNLOAD_URL_Z2K" > "$output_file.part.$$" || { rm -f "$output_file.part.$$"; return 1; }
    awk '
      function valid_cidr(s,   a, b, i) {
        if (s !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/) return 0
        split(s, a, "/")
        if (a[2] != "" && (int(a[2]) < 0 || int(a[2]) > 32)) return 0
        split(a[1], b, ".")
        for (i = 1; i <= 4; i++) if (int(b[i]) > 255) return 0
        return 1
      }
      !/^[[:space:]]*(#|$)/ && !/:/ {
        tok = (NF >= 2 && valid_cidr($2)) ? $2 : $1
        if (valid_cidr(tok)) print tok
      }
    ' "$output_file.part.$$" > "$temp_file" || return 1
    rm -f "$output_file.part.$$"
    _as_aggregate_cidrs "$temp_file" "$new_file" || return 1
    rm -f "$temp_file"
    _as_commit_list "$new_file" "$output_file" "Done! Full file" "Error: Downloaded file is empty! Old file untouched."
    _as_pause
}

_as_aggregate_cidrs() {
    local raw_file="$1" out_file="$2"
    local normalized="$out_file.norm.tmp.$$" sorted="$out_file.sort.tmp.$$"
    rm -f "$out_file"
    [ -s "$raw_file" ] || return 1
    # Normalize before sorting. Equal IPv4 addresses can have distinct masks.
    awk -v widen="${USE_MASK16:-0}" '
      BEGIN { size_by_mask[32]=1; for (k=31;k>=0;k--) size_by_mask[k]=2*size_by_mask[k+1] }
      {
        while (match($0, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?/)) {
          token=substr($0,RSTART,RLENGTH)
          $0=substr($0,RSTART+RLENGTH)
          split(token,a,"/")
          mask=(a[2]=="" ? 32 : int(a[2]))
          split(a[1],b,".")
          if (mask>32 || b[1]>255 || b[2]>255 || b[3]>255 || b[4]>255) continue
          if (widen && mask>16) mask=16
          size=size_by_mask[mask]
          ip=int((((b[1]*256+b[2])*256+b[3])*256+b[4])/size)*size
          printf "%d.%d.%d.%d/%d\n",int(ip/16777216),int(ip/65536)%256,int(ip/256)%256,ip%256,mask
        }
      }
    ' "$raw_file" > "$normalized" &&
      [ -s "$normalized" ] &&
      sort -t . -k 1,1n -k 2,2n -k 3,3n -k 4,4n "$normalized" > "$sorted" &&
      merge_cidrs < "$sorted" > "$out_file" && [ -s "$out_file" ] || {
        rm -f "$normalized" "$sorted" "$out_file"
        return 1
      }
    rm -f "$normalized" "$sorted"
}

run_download_flowseal() {
    local output_file temp_file new_file
    draw_header
    mkdir -p "$LISTS_DIR"
    output_file="${LISTS_DIR}/ipset_as.list"
    temp_file="${output_file}.tmp.$$"
    new_file="${output_file}.new.$$"

    echo " Download from Flowseal..."
    echo " ------------------------------------------------"

    fetch_url "$DOWNLOAD_URL_FLOWSEAL" > "$temp_file" && _as_aggregate_cidrs "$temp_file" "$new_file" || return 1
    rm -f "$temp_file"
    _as_commit_list "$new_file" "$output_file" "Done! Full file" "Error: Downloaded file is empty! Old file untouched."
    _as_pause
}

# Download all as
_as_download_group() {
    local output="$1" group="$2" as tmp="$1.tmp.$$" part="$1.part.$$" new="$1.new.$$"
    [ -n "$group" ] || return 1
    : > "$tmp" || return 1
    for as in $group; do
        echo " Download $as..."
        if ! fetch_url "$AS_BASE_URL/$as?v4" > "$part" ||
           ! _as_aggregate_cidrs "$part" "$new" ||
           ! cat "$new" >> "$tmp"; then
            echo "Incomplete AS $as, old list retained" >&2
            rm -f "$tmp" "$part" "$new"
            return 1
        fi
    done
    rm -f "$part"
    _as_aggregate_cidrs "$tmp" "$new" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    _as_commit_list "$new" "$output" "Done" "Cannot replace $output"
}

run_download_all_as() {
    local output_file all_as_list
    draw_header
    mkdir -p "$LISTS_DIR"
    output_file="${LISTS_DIR}/ipset_as.list"

    echo " Download all AS..."
    echo " ------------------------------------------------"

# Select all providers
    all_as_list=$(awk -F'[:=]' '/^[^#[:space:]]+:[^=]+=/ {print $2}' "$CONF_FILE" | sort -u)
    _as_download_group "$output_file" "$all_as_list" || return 1
    _as_pause
}

# Download selected as
run_download_providers() {
    local active_providers prov output_file as_list
    draw_header
    mkdir -p "$LISTS_DIR"
    echo " Download selected AS..."
    echo " --------------------------------------------------"

    active_providers=$(grep '=1$' "$CONF_FILE" | cut -d':' -f1 | sort -u)

    if [ -z "$active_providers" ]; then
        echo "$YELLOW"" [!] Warning: AS not selected!""$NC"
    else
        for prov in $active_providers; do
            output_file="${LISTS_DIR}/ipset_as_${prov}.list"
            as_list=$(awk -F'[:=]' -v p="$prov" '$1 == p && $3 == "1" { print $2 }' "$CONF_FILE")

            echo " Download: $prov"
            _as_download_group "$output_file" "$as_list" || return 1
            echo ""
        done
    fi

    _as_pause
}

# Main menu
[ "${AS_LIB_ONLY:-0}" != 1 ] || return 0
while true; do
    draw_header
    mask_lbl="OFF (exact CIDR)"
    [ "$USE_MASK16" = "1" ] && mask_lbl="ON (/16 widen)"
    echo " 1) Download all AS Z2K ipset_as.list"
    echo " 2) Download all AS FLOWSEAL ipset_as.list"
    echo " 3) Download all AS ipset_as.list"
    echo " 4) Download ipset_as_<provider>.list"
    echo " 5) Select AS"
    echo " 6) Toggle /16 aggregation [$mask_lbl]"
    echo " 0) Exit"
    echo ""
    printf " Enter: "
    read -r main_choice || break

    case "$main_choice" in
        1) run_download_z2k ;;
        2) run_download_flowseal ;;
        3) run_download_all_as ;;
        4) run_download_providers ;;
        5) menu_providers ;;
        6) [ "$USE_MASK16" = "1" ] && USE_MASK16=0 || USE_MASK16=1 ;;
        0) clear; exit 0 ;;
    esac
done
