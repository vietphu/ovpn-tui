#!/bin/bash
# VPN management script using OpenVPN
# Usage: ./vpn.sh {connect|disconnect|status|logs [raw]}

SCRIPT_DIR="$(dirname "$(realpath "$0")")"

# Config resolution: env var → first *.ovpn in script dir → error
OVPN_CONFIG="${VPN_CONFIG:-$(ls "$SCRIPT_DIR"/*.ovpn 2>/dev/null | head -1)}"

# Credentials file: same base name as config, or env var override
CREDS_FILE="${VPN_CREDS:-${OVPN_CONFIG%.ovpn}.credentials}"
[ -z "${VPN_CREDS:-}" ] && CREDS_FILE="$SCRIPT_DIR/credentials.txt"

# Derive a safe daemon/file name from the config filename (no hardcoded user)
_VPN_NAME="vpn-$(basename "${OVPN_CONFIG%.ovpn}" 2>/dev/null || echo 'session')"

PID_FILE="$SCRIPT_DIR/${_VPN_NAME}.pid"
LOG_FILE="$SCRIPT_DIR/${_VPN_NAME}.log"

# ── Colour palette ─────────────────────────────────────────────────────────────
if [ -t 1 ] && [ "$(tput colors 2>/dev/null)" -ge 8 ] 2>/dev/null; then
  # Primary
  C_CYAN="\033[38;5;81m"      # bright sky-blue  — TCP / accent
  C_GREEN="\033[38;5;84m"     # mint green       — success / ICMP
  C_YELLOW="\033[38;5;220m"   # amber            — warning / UDP
  C_RED="\033[38;5;203m"      # soft red         — error
  C_MAGENTA="\033[38;5;177m"  # lavender         — labels / IPs
  # Structural
  C_BORDER="\033[38;5;240m"   # dark grey        — box borders
  C_HEAD="\033[38;5;255m"     # near-white       — header text
  C_DIM="\033[38;5;242m"      # mid-grey         — secondary text
  C_BOLD="\033[1m"
  C_RESET="\033[0m"
else
  C_CYAN="" C_GREEN="" C_YELLOW="" C_RED="" C_MAGENTA=""
  C_BORDER="" C_HEAD="" C_DIM="" C_BOLD="" C_RESET=""
fi

# ── Inline message helpers ─────────────────────────────────────────────────────
ok()   { printf "%b\n" "  ${C_GREEN}✔${C_RESET}  $*${C_RESET}"; }
fail() { printf "%b\n" "  ${C_RED}✘${C_RESET}  $*${C_RESET}"; }
warn() { printf "%b\n" "  ${C_YELLOW}⚠${C_RESET}  $*${C_RESET}"; }
info() { printf "%b\n" "  ${C_CYAN}›${C_RESET}  $*${C_RESET}"; }

# ── Repeat a UTF-8 character N times (tr breaks on multi-byte chars) ──────────
_rep() { local i; for ((i=0; i<$2; i++)); do printf '%s' "$1"; done; }

# ── Connectivity helpers ───────────────────────────────────────────────────────
is_running() {
  [ -f "$PID_FILE" ] || return 1
  local pid
  pid="$(cat "$PID_FILE" 2>/dev/null)"
  [ -n "$pid" ] && ps -p "$pid" > /dev/null 2>&1
}

tun_is_up() {
  ip link show tun0 &>/dev/null && ip link show tun0 | grep -q "UP"
}

require_openvpn() {
  if ! command -v openvpn &>/dev/null; then
    fail "openvpn is not installed.  Run: ${C_CYAN}sudo apt install openvpn"
    exit 1
  fi
  if [ -z "$OVPN_CONFIG" ] || [ ! -f "$OVPN_CONFIG" ]; then
    fail "No .ovpn config file found."
    info "Place your .ovpn file in the same directory as vpn.sh, or:"
    info "  ${C_CYAN}VPN_CONFIG=/path/to/your.ovpn ./vpn.sh connect"
    exit 1
  fi
  if [ ! -f "$CREDS_FILE" ]; then
    fail "Credentials file not found: ${C_CYAN}${CREDS_FILE}"
    info "Create it with two lines: username on line 1, password on line 2."
    info "  See ${C_CYAN}credentials.example${C_RESET} for the format."
    exit 1
  fi
}

# ── connect ────────────────────────────────────────────────────────────────────
cmd_connect() {
  require_openvpn

  if is_running; then
    warn "VPN is already running (PID: $(cat "$PID_FILE")).  Use '${C_CYAN}./vpn.sh status${C_YELLOW}' for details."
    exit 0
  fi

  # Remove old files potentially owned by root from a previous run
  sudo rm -f "$PID_FILE" "$LOG_FILE"
  # Pre-create with user ownership so root-run openvpn can write and we can read
  touch "$LOG_FILE" "$PID_FILE"
  chmod 644 "$LOG_FILE" "$PID_FILE"

  info "Connecting to VPN…"

  sudo openvpn \
    --config         "$OVPN_CONFIG" \
    --auth-user-pass "$CREDS_FILE"  \
    --log            "$LOG_FILE"    \
    --writepid       "$PID_FILE"    \
    --daemon         "$_VPN_NAME"

  # Poll up to 15 s for tun0 to come up
  local elapsed=0
  while [ "$elapsed" -lt 15 ]; do
    if tun_is_up; then
      ok "VPN connected!"
      cmd_status
      return 0
    fi
    sleep 1
    elapsed=$(( elapsed + 1 ))
    printf "  ${C_DIM}Waiting for tunnel…  %ds${C_RESET}\r" "$elapsed"
  done

  printf "\n"
  fail "Connection timed out after 15 seconds."
  printf "\n"
  warn "Last 5 log lines:"
  tail -n 5 "$LOG_FILE" 2>/dev/null | sed "s/^/    ${C_DIM}/"
  printf "%b\n" "${C_RESET}"
  exit 1
}

# ── disconnect ─────────────────────────────────────────────────────────────────
cmd_disconnect() {
  if ! is_running; then
    warn "No active VPN connection found."
    exit 0
  fi

  local pid
  pid="$(cat "$PID_FILE")"
  info "Stopping VPN process (PID: ${C_CYAN}${pid}${C_RESET})…"

  sudo kill "$pid" 2>/dev/null || true

  local elapsed=0
  while ps -p "$pid" > /dev/null 2>&1 && [ "$elapsed" -lt 5 ]; do
    sleep 1
    elapsed=$(( elapsed + 1 ))
  done

  rm -f "$PID_FILE"
  ok "VPN disconnected."
}

# ── status ─────────────────────────────────────────────────────────────────────
cmd_status() {
  local W
  W=$(tput cols 2>/dev/null || echo 52)
  [ "$W" -gt 60 ] && W=60
  local IW=$(( W - 2 ))

  # helpers scoped to status
  _st_top(){ printf "%b╭%s╮\n${C_RESET}" "${C_BORDER}" "$(_rep '─' $IW)"; }
  _st_bot(){ printf "%b╰%s╯\n${C_RESET}" "${C_BORDER}" "$(_rep '─' $IW)"; }
  _st_row(){                                   # _st_row "Label" "value" [color]
    local lbl="$1" val="$2" vc="${3:-${C_RESET}}"
    local inner="  ${C_DIM}${lbl}${C_RESET}  ${vc}${val}${C_RESET}"
    local vis_len=$(( ${#lbl} + ${#val} + 4 ))
    local pad=$(( IW - vis_len - 1 ))
    [ $pad -lt 0 ] && pad=0
    printf "%b" "${C_BORDER}│${C_RESET}${inner}"
    printf "%*s" "$pad" ""
    printf "%b\n" "${C_BORDER}│${C_RESET}"
  }
  _st_sep(){ printf "%b├%s┤\n${C_RESET}" "${C_BORDER}" "$(_rep '─' $IW)"; }

  printf "\n"
  _st_top

  # Title row
  local title="  VPN Status"
  local tpad=$(( IW - ${#title} - 1 ))
  [ $tpad -lt 0 ] && tpad=0
  printf "%b│%b%b" "${C_BORDER}" "${C_RESET}" "${C_BOLD}${C_HEAD}${title}${C_RESET}"
  printf "%*s" "$tpad" ""
  printf "%b\n" "${C_BORDER}│${C_RESET}"

  _st_sep

  if is_running && tun_is_up; then
    local pid vpn_ip public_ip
    pid="$(cat "$PID_FILE")"
    vpn_ip="$(ip addr show tun0 2>/dev/null | awk '/inet /{print $2}' | head -1)"
    public_ip="$(curl -s --max-time 5 ifconfig.me 2>/dev/null || echo "N/A")"

    _st_row "State    " "● Connected" "${C_GREEN}${C_BOLD}"
    _st_row "PID      " "${pid}"
    _st_row "VPN IP   " "${vpn_ip:-N/A}"  "${C_MAGENTA}"
    _st_row "Public IP" "${public_ip}"     "${C_MAGENTA}"
  elif is_running; then
    _st_row "State    " "◌ Connecting…" "${C_YELLOW}"
    _st_row "PID      " "$(cat "$PID_FILE")"
  else
    _st_row "State    " "○ Disconnected" "${C_RED}"
  fi

  _st_bot
  printf "\n"
}

# ── usage ──────────────────────────────────────────────────────────────────────
usage() {
  printf "\n"
  printf "%b" "  ${C_BOLD}${C_HEAD}Usage:${C_RESET}  $(basename "$0") <command>\n\n"
  printf "%b" "  ${C_CYAN}connect${C_RESET}       Connect to VPN\n"
  printf "%b" "  ${C_CYAN}disconnect${C_RESET}    Disconnect from VPN\n"
  printf "%b" "  ${C_CYAN}status${C_RESET}        Show connection status\n"
  printf "%b" "  ${C_CYAN}logs${C_RESET}          Live traffic dashboard  ${C_DIM}(default)${C_RESET}\n"
  printf "%b" "  ${C_CYAN}logs raw${C_RESET}      Tail the raw OpenVPN log\n"
  printf "\n"
}

# ── logs ───────────────────────────────────────────────────────────────────────
cmd_logs() {
  local mode="${1:-dashboard}"

  # ── raw mode ───────────────────────────────────────────────────────────────
  if [ "$mode" = "raw" ]; then
    if [ ! -f "$LOG_FILE" ]; then
      warn "No log file found.  Run '${C_CYAN}./vpn.sh connect${C_YELLOW}' first."
      exit 0
    fi
    info "Streaming OpenVPN log  ${C_DIM}(Ctrl+C to quit)${C_RESET}"
    printf "\n"
    tail -f "$LOG_FILE"
    return
  fi

  # ── dashboard mode ─────────────────────────────────────────────────────────
  if ! tun_is_up; then
    warn "VPN is not connected — nothing to monitor."
    [ -f "$LOG_FILE" ] && info "Use '${C_CYAN}./vpn.sh logs raw${C_YELLOW}' to inspect the connection log."
    exit 1
  fi

  if ! command -v tcpdump &>/dev/null; then
    fail "tcpdump is not installed.  Run: ${C_CYAN}sudo apt install tcpdump"
    exit 1
  fi

  local raw_file TCPDUMP_PID=""
  raw_file="$(mktemp /tmp/vpn_dash_XXXXXX)"

  _dash_cleanup() {
    [ -n "$TCPDUMP_PID" ] && sudo kill "$TCPDUMP_PID" 2>/dev/null
    rm -f "$raw_file"
    tput rmcup 2>/dev/null
    tput cnorm 2>/dev/null
    printf "\n"
    info "Traffic monitoring stopped."
  }
  trap _dash_cleanup EXIT INT TERM

  tput smcup 2>/dev/null
  tput civis 2>/dev/null

  sudo tcpdump -i tun0 -n -l -q 2>/dev/null > "$raw_file" &
  TCPDUMP_PID=$!

  local vpn_ip public_ip start=$SECONDS
  vpn_ip="$(ip addr show tun0 2>/dev/null | awk '/inet /{print $2}' | head -1)"
  public_ip="$(curl -s --max-time 3 ifconfig.me 2>/dev/null || echo 'N/A')"

  local SVC_MAP="20:FTP-data,21:FTP,22:SSH,23:Telnet,25:SMTP,53:DNS,67:DHCP,68:DHCP,80:HTTP,110:POP3,123:NTP,143:IMAP,443:HTTPS,465:SMTPS,587:SMTP,993:IMAPS,995:POP3S,1194:OpenVPN,3306:MySQL,3389:RDP,5432:PostgreSQL,6379:Redis,8080:HTTP-alt,8443:HTTPS-alt,9200:ES-HTTP,27017:MongoDB"

  # colour escapes passed into awk
  local A_TCP="\033[38;5;81m" A_UDP="\033[38;5;220m" \
        A_ICM="\033[38;5;84m" A_RST="\033[0m"

  while true; do
    local W H IW
    W=$(tput cols  2>/dev/null || echo 120)
    H=$(tput lines 2>/dev/null || echo 40)
    IW=$(( W - 2 ))

    # ── parse raw capture ─────────────────────────────────────────────────────
    local stats
    stats="$(tail -n 3000 "$raw_file" 2>/dev/null | awk \
      -v smap="$SVC_MAP" \
      'BEGIN {
        n=split(smap,pairs,",")
        for(i=1;i<=n;i++){split(pairs[i],kv,":");svc[kv[1]]=kv[2]}
        tcp=0; udp=0; icmp=0; total=0; rn=0
      }
      function gi(r, a,n){ n=split(r,a,"."); return a[1]"."a[2]"."a[3]"."a[4] }
      function gp(r, a,n){ n=split(r,a,"."); return a[n]+0 }
      function gs(p)      { return (p in svc) ? svc[p] : "" }
      /^[0-9][0-9]:[0-9][0-9]:[0-9][0-9]/ && ($2=="IP"||$2=="IP6") {
        t=$1; sub(/\..*/,"",t)
        sr=$3; dr=$5; sub(/:$/,"",dr)
        si=gi(sr); sp=gp(sr); di=gi(dr); dp=gp(dr)
        sa=si":"sp; da=di":"dp
        lb=gs(dp); if(lb=="") lb=gs(sp)
        pr="???"
        if     ($0~/[[:space:]]tcp[[:space:]]/) pr="TCP"
        else if($0~/[Uu][Dd][Pp]/)              pr="UDP"
        else if($0~/[Ii][Cc][Mm][Pp]/)          pr="ICMP"
        if(pr=="TCP") tcp++; else if(pr=="UDP") udp++; else if(pr=="ICMP") icmp++
        total++
        ck=sa"|"da; cc[ck]++; cp[ck]=pr; cs[ck]=lb
        if(rn<15){ rv[rn]=t"|"pr"|"sa"|"da"|"lb; rn++ }
        else{ for(i=0;i<14;i++) rv[i]=rv[i+1]; rv[14]=t"|"pr"|"sa"|"da"|"lb }
      }
      END {
        print "TCP:"tcp; print "UDP:"udp; print "ICMP:"icmp; print "TOTAL:"total
        for(k in cc) print "CONN:"k"|"cp[k]"|"cs[k]"|"cc[k]
        for(i=0;i<rn;i++) print "RECENT:"rv[i]
      }')"

    local cnt_tcp cnt_udp cnt_icmp cnt_total
    cnt_tcp=$(  grep -m1 '^TCP:'   <<<"$stats" | cut -d: -f2); cnt_tcp=${cnt_tcp:-0}
    cnt_udp=$(  grep -m1 '^UDP:'   <<<"$stats" | cut -d: -f2); cnt_udp=${cnt_udp:-0}
    cnt_icmp=$( grep -m1 '^ICMP:'  <<<"$stats" | cut -d: -f2); cnt_icmp=${cnt_icmp:-0}
    cnt_total=$(grep -m1 '^TOTAL:' <<<"$stats" | cut -d: -f2); cnt_total=${cnt_total:-0}

    local now elapsed uptime
    now=$(date '+%H:%M:%S')
    elapsed=$(( SECONDS - start ))
    uptime=$(printf '%02d:%02d:%02d' \
      $((elapsed/3600)) $(( (elapsed%3600)/60 )) $((elapsed%60)))

    # ── box-drawing primitives ────────────────────────────────────────────────

    # Full-width borders
    _top()  { printf "%b╭%s╮\n${C_RESET}" "${C_BORDER}" "$(_rep '─' $IW)"; }
    _bot()  { printf "%b╰%s╯\n${C_RESET}" "${C_BORDER}" "$(_rep '─' $IW)"; }
    _sep()  { printf "%b├%s┤\n${C_RESET}" "${C_BORDER}" "$(_rep '─' $IW)"; }

    # Section header row: ├─── ▸ TITLE ────────────────────────────────────────────────────────┤
    _sec() {
      local title=" ▸ $1 "
      local fill=$(( IW - ${#title} - 2 ))
      [ $fill -lt 0 ] && fill=0
      local lpad=2 rpad=$(( fill - lpad ))
      [ $rpad -lt 0 ] && rpad=0
      printf "%b├" "${C_BORDER}"
      _rep '─' $lpad
      printf "%b%s%b" "${C_CYAN}${C_BOLD}" "${title}" "${C_BORDER}"
      _rep '─' $rpad
      printf "┤\n${C_RESET}"
    }

    # Content row: │ <ansi_content> <padding> │
    # _ln "ansi_string" visible_char_count
    _ln() {
      local pad=$(( IW - $2 - 2 ))
      [ $pad -lt 0 ] && pad=0
      printf "%b│%b " "${C_BORDER}" "${C_RESET}"
      printf "%b" "$1"
      printf "%*s" "$pad" ""
      printf "%b│\n${C_RESET}" "${C_BORDER}"
    }

    # Progress bar: _bar filled total bar_width → "████░░░░ 73%"
    _bar() {
      local f=$1 t=$2 bw=$3 bar="" i
      [ "$t" -eq 0 ] && t=1
      local pct=$(( f * 100 / t ))
      local fill=$(( f * bw / t ))
      for ((i=0; i<bw; i++)); do
        [ $i -lt $fill ] && bar+="█" || bar+="░"
      done
      printf '%s %3d%%' "$bar" "$pct"
    }

    # ── render ────────────────────────────────────────────────────────────────
    tput cup 0 0

    # ╭ Header bar ╮
    _top
    local htitle="  VPN Traffic Monitor"
    local hright="${C_DIM}tun0  ${C_RESET}${now}  "
    local hpad=$(( IW - ${#htitle} - ${#now} - 9 ))
    [ $hpad -lt 0 ] && hpad=0
    printf "%b│%b%b%b" "${C_BORDER}" "${C_RESET}" \
      "${C_BOLD}${C_HEAD}${htitle}${C_RESET}" \
      "${C_DIM}"
    printf "%*s" "$hpad" ""
    printf "%b\n" "tun0  ${C_RESET}${C_BOLD}${now}  ${C_RESET}${C_BORDER}│${C_RESET}"

    # ╭ Status row ╮
    _sep
    local sv="  ● Connected   ${vpn_ip:-N/A}   ${public_ip}   up ${uptime}"
    local sa="  ${C_GREEN}${C_BOLD}●${C_RESET} Connected   ${C_MAGENTA}${vpn_ip:-N/A}${C_RESET}   ${C_MAGENTA}${public_ip}${C_RESET}   ${C_DIM}up ${C_RESET}${uptime}"
    _ln "$sa" ${#sv}

    # ╭ Protocol Stats ╮
    _sec "Protocol Statistics"

    local bw=$(( (IW - 66) / 3 ))
    [ $bw -lt 5  ] && bw=5
    [ $bw -gt 18 ] && bw=18

    local tb ub ib
    tb=$(_bar "$cnt_tcp"  "$cnt_total" $bw)
    ub=$(_bar "$cnt_udp"  "$cnt_total" $bw)
    ib=$(_bar "$cnt_icmp" "$cnt_total" $bw)

    # Visible: "  TCP  ████░ 73%  n    UDP  ████░ 21%  n    ICMP ████░ 06%  n    Total: n"
    local psv
    psv=$(printf "  TCP  %s  %-7d  UDP  %s  %-7d  ICMP %s  %-7d  Total: %d" \
      "$tb" "$cnt_tcp" "$ub" "$cnt_udp" "$ib" "$cnt_icmp" "$cnt_total")
    local pslen=${#psv}

    printf "%b│%b " "${C_BORDER}" "${C_RESET}"
    printf "  %b%-3s%b  %b%s%b  %-7d  %b%-3s%b  %b%s%b  %-7d  %b%-4s%b  %b%s%b  %-7d  %bTotal: %d%b" \
      "${A_TCP}"  "TCP"  "${A_RST}" "${A_TCP}"  "$tb"  "${A_RST}" "$cnt_tcp" \
      "${A_UDP}"  "UDP"  "${A_RST}" "${A_UDP}"  "$ub"  "${A_RST}" "$cnt_udp" \
      "${A_ICM}" "ICMP"  "${A_RST}" "${A_ICM}"  "$ib"  "${A_RST}" "$cnt_icmp" \
      "${C_BOLD}" "$cnt_total" "${C_RESET}"
    printf "%*s" $(( IW - pslen - 2 )) ""
    printf "%b│\n${C_RESET}" "${C_BORDER}"

    # ╭ Active Connections ╮
    _sec "Active Connections  (top 8 by packets)"

    # Column header
    local chv
    chv=$(printf "  %-22s  %-4s  %-22s  %-14s  %6s" \
      "Source" "Proto" "Destination" "Service" "Pkts")
    printf "%b│%b " "${C_BORDER}" "${C_RESET}"
    printf "%b%-22s  %-4s  %-22s  %-14s  %6s%b" \
      "${C_BOLD}${C_DIM}" "Source" "Proto" "Destination" "Service" "Pkts" "${C_RESET}"
    printf "%*s" $(( IW - ${#chv} - 2 )) ""
    printf "%b│\n${C_RESET}" "${C_BORDER}"

    while IFS='|' read -r src dst proto svc_name pkts; do
      [ -z "$src" ] && continue
      local clv pc ac
      clv=$(printf "  %-22s  %-4s  %-22s  %-14s  %6s" \
        "$src" "$proto" "$dst" "$svc_name" "$pkts")
      pc="${C_RESET}"; ac="${C_RESET}"
      [ "$proto" = "TCP"  ] && pc="${A_TCP}"  && ac="${A_TCP}"
      [ "$proto" = "UDP"  ] && pc="${A_UDP}"  && ac="${A_UDP}"
      [ "$proto" = "ICMP" ] && pc="${A_ICM}"  && ac="${A_ICM}"
      printf "%b│%b " "${C_BORDER}" "${C_RESET}"
      printf "  %-22s  %b%-4s%b  %-22s  %b%-14s%b  %b%6s%b" \
        "$src" \
        "$pc" "$proto" "${C_RESET}" \
        "$dst" \
        "${C_MAGENTA}" "$svc_name" "${C_RESET}" \
        "${C_BOLD}" "$pkts" "${C_RESET}"
      printf "%*s" $(( IW - ${#clv} - 2 )) ""
      printf "%b│\n${C_RESET}" "${C_BORDER}"
    done < <(grep '^CONN:' <<<"$stats" | sed 's/^CONN://' \
             | sort -t'|' -k5 -rn | head -8)

    # ╭ Recent Traffic ╮
    _sec "Recent Traffic  (last 15 events)"

    # Column header
    local rhv
    rhv=$(printf "  %-8s  %-4s  %-22s  %-22s  %-13s" \
      "Time" "Proto" "Source" "Destination" "Service")
    printf "%b│%b " "${C_BORDER}" "${C_RESET}"
    printf "%b%-8s  %-4s  %-22s  %-22s  %-13s%b" \
      "${C_BOLD}${C_DIM}" "Time" "Proto" "Source" "Destination" "Service" "${C_RESET}"
    printf "%*s" $(( IW - ${#rhv} - 2 )) ""
    printf "%b│\n${C_RESET}" "${C_BORDER}"

    while IFS='|' read -r rtime rproto rsrc rdst rsvc; do
      [ -z "$rtime" ] && continue
      local rlv rpc
      rlv=$(printf "  %-8s  %-4s  %-22s  %-22s  %-13s" \
        "$rtime" "$rproto" "$rsrc" "$rdst" "$rsvc")
      rpc="${C_RESET}"
      [ "$rproto" = "TCP"  ] && rpc="${A_TCP}"
      [ "$rproto" = "UDP"  ] && rpc="${A_UDP}"
      [ "$rproto" = "ICMP" ] && rpc="${A_ICM}"
      printf "%b│%b " "${C_BORDER}" "${C_RESET}"
      printf "  %b%-8s%b  %b%-4s%b  %-22s  %-22s  %b%-13s%b" \
        "${C_DIM}" "$rtime" "${C_RESET}" \
        "$rpc" "$rproto" "${C_RESET}" \
        "$rsrc" "$rdst" \
        "${C_MAGENTA}" "$rsvc" "${C_RESET}"
      printf "%*s" $(( IW - ${#rlv} - 2 )) ""
      printf "%b│\n${C_RESET}" "${C_BORDER}"
    done < <(grep '^RECENT:' <<<"$stats" | sed 's/^RECENT://' | tail -15)

    _bot

    # Footer hint
    printf "%b  Ctrl+C to quit  ·  refreshes every 1 s%b\n" "${C_DIM}" "${C_RESET}"

    sleep 1
  done
}

# ── main ───────────────────────────────────────────────────────────────────────
case "${1:-}" in
  connect)    cmd_connect    ;;
  disconnect) cmd_disconnect ;;
  status)     cmd_status     ;;
  logs)       cmd_logs "${2:-}" ;;
  *)          usage; exit 1  ;;
esac
