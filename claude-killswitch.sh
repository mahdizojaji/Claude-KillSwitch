#!/usr/bin/env bash
# claude-killswitch.sh
#
# Sends all Claude traffic (Claude Desktop, its Code tab, the claude CLI and every
# process they start) through one HTTP proxy, and blocks it from the internet when
# it tries to go around that proxy.
#
# How it works:
#   * Claude runs inside the systemd user slice "claude.slice" (a wrapper for
#     Claude Desktop, systemd drop-ins for the scopes the desktop creates, and a
#     shell alias for the CLI).
#   * An nftables rule lets sockets from that slice reach only loopback and the
#     proxy, and rejects everything else, direct DNS included.
#   * Claude Desktop gets --proxy-server, Claude Code gets HTTP(S)_PROXY in
#     ~/.claude/settings.json.
#
# Linux only: needs systemd, cgroup v2 and nftables. Safe to run again: every run
# rewrites the same files, so running it with a new proxy switches everything over.
#
# Usage:
#   sudo bash claude-killswitch.sh [--yes] http://127.0.0.1:10808
#   sudo bash claude-killswitch.sh --uninstall
#   bash claude-killswitch.sh --dry-run http://127.0.0.1:10808   (no root, changes nothing)
set -euo pipefail

MARK="managed by claude-killswitch"
SLICE=claude.slice
TABLE=claude_ks
SERVICE=claude-killswitch.service
ANCHOR=claude-anchor.service
NFT_FILE=/etc/claude-killswitch.nft
SYS_UNIT=/etc/systemd/system/$SERVICE
WRAPPER=/usr/local/bin/claude-desktop
DROPIN_NAME=10-claude-killswitch.conf
RC_BEGIN="# >>> claude-killswitch >>>"
RC_END="# <<< claude-killswitch <<<"
PROBE_URL=https://1.1.1.1
TEST_URL=https://api.anthropic.com

DRY=0 YES=0 UNINSTALL=0 CHECK=0 PROXY=""

# ---------------------------------------------------------------- helpers

# Colors only on a terminal; NO_COLOR=1 or --no-color turns them off.
for __a in "$@"; do [[ $__a == --no-color ]] && NO_COLOR=1; done
palette() { # palette PREFIX FD
  local on=0 n
  [[ -z ${NO_COLOR:-} && ${TERM:-dumb} != dumb && -t $2 ]] && on=1
  for n in RESET:0 BOLD:1 DIM:2 RED:31 GREEN:32 YELLOW:33 BLUE:34 MAGENTA:35 CYAN:36; do
    if ((on)); then printf -v "$1_${n%%:*}" '\e[%sm' "${n#*:}"; else printf -v "$1_${n%%:*}" ''; fi
  done
}
palette C 1 # stdout
palette E 2 # stderr

info() { printf '%s==>%s %s%s%s\n' "$C_BOLD$C_BLUE" "$C_RESET" "$C_BOLD" "$*" "$C_RESET"; }
note() { printf '    %s\n' "$*"; }
good() { printf '    %s%s%s\n' "$C_GREEN" "$*" "$C_RESET"; }
skip() { printf '    %s%s%s\n' "$C_DIM" "$*" "$C_RESET"; }
action() { printf '    %s%s%s %s\n' "$C_MAGENTA" "$1" "$C_RESET" "${*:2}"; }
kv() { # kv LABEL VALUE: one line of the plan
  local v=$2
  [[ $v == skipped ]] && v="$C_DIM$v$C_RESET"
  printf '    %s%-16s%s %s\n' "$C_CYAN" "$1" "$C_RESET" "$v"
}
warn() { printf '%sWARN:%s %s%s%s\n' "$E_BOLD$E_YELLOW" "$E_RESET" "$E_YELLOW" "$*" "$E_RESET" >&2; }
die() { printf '%sERROR:%s %s%s%s\n' "$E_BOLD$E_RED" "$E_RESET" "$E_RED" "$*" "$E_RESET" >&2; exit 1; }

usage() {
  cat <<EOF
${C_BOLD}Usage:${C_RESET} sudo bash ${0##*/} [OPTIONS] [HTTP_PROXY]

Sends all Claude traffic (Claude Desktop, its Code tab, the claude CLI and every
process they start) through one HTTP proxy, and blocks Claude from the internet
when it tries to go around that proxy (a kill switch).

${C_BOLD}Arguments:${C_RESET}
  ${C_CYAN}HTTP_PROXY${C_RESET}       Proxy URL, http://HOST:PORT or https://HOST:PORT,
                   e.g. http://127.0.0.1:10808. Asked for when left out.

${C_BOLD}Options:${C_RESET}
  ${C_CYAN}-n, --dry-run${C_RESET}    Check the system and show what would change; change nothing.
                   Works without sudo. Files that would be written are saved to
                   a temporary folder so you can read them.
  ${C_CYAN}-y, --yes${C_RESET}        Do not ask for confirmation (missing required paths still
                   stop the script).
      ${C_CYAN}--uninstall${C_RESET}  Remove the kill switch: firewall rule, services, drop-ins,
                   wrapper and alias. The proxy settings themselves are kept.
  ${C_CYAN}-c, --check${C_RESET}      Test that the kill switch works now: services, slice, a
                   direct connection (must fail), the proxy (must work), running
                   Claude processes and the settings. Exits 1 if anything fails.
                   Works without sudo; with sudo it also checks the nft table.
                   Also shows the exit IP: location, network, and whether it is
                   a datacenter or residential address (asks ip-api.com, or
                   ipinfo.io, through the proxy).
      ${C_CYAN}--no-color${C_RESET}   Plain output without colors (same as NO_COLOR=1).
  ${C_CYAN}-h, --help${C_RESET}       Show this help.

Run it again at any time, for example with a new proxy: every run rewrites the
same files and switches everything to the proxy it was given.

${C_BOLD}What it changes:${C_RESET}
  /etc/claude-killswitch.nft, /etc/systemd/system/$SERVICE
  /usr/local/bin/claude-desktop                     (Claude Desktop wrapper)
  ~/.config/systemd/user/$ANCHOR and app-*Claude* drop-ins
  ~/.config/claude-desktop-flags.conf               (--proxy-server)
  ~/.claude/settings.json                           (HTTP_PROXY, HTTPS_PROXY)
  ~/.zshrc, ~/.bashrc or fish config                (claude alias)
  ~/.ssh/config                                     (ssh through the proxy, inside Claude only)

Requires Linux with systemd, cgroup v2 and nftables, and a logged-in session of
the user who runs Claude.

${C_BOLD}Examples:${C_RESET}
  sudo bash ${0##*/} http://127.0.0.1:10808
  bash ${0##*/} --dry-run http://127.0.0.1:10808
  bash ${0##*/} --check
  sudo bash ${0##*/} --uninstall
EOF
  exit "${1:-0}"
}

have_tty() { { : </dev/tty; } 2>/dev/null; }

# ask VAR PROMPT: one line from the terminal; empty when there is no terminal.
ask() {
  local __reply=""
  if have_tty; then
    read -r -p "$2" __reply </dev/tty || __reply=""
  fi
  printf -v "$1" '%s' "$__reply"
}

# confirm PROMPT: true only on an explicit yes.
confirm() {
  local r
  ask r "$C_BOLD$1$C_RESET [y/N] "
  [[ $r =~ ^[Yy]([Ee][Ss])?$ ]]
}

# ask_path VAR WHAT REQUIRED TEST: ask for a path that was not found.
# REQUIRED=1: no answer stops the script before anything was changed.
# REQUIRED=0: no answer skips the parts that need it.
ask_path() {
  local __var=$1 what=$2 required=$3 test_op=$4 p
  while :; do
    if ((required)); then
      warn "$what was not found. Enter its path (empty: stop, nothing is changed)."
    else
      warn "$what was not found. Enter its path, or press Enter to skip what needs it."
    fi
    ask p "    ${C_CYAN}path>${C_RESET} "
    p=${p/#\~/$home}
    if [[ -z $p ]]; then
      ((required)) && die "no path given for $what; nothing was changed"
      printf -v "$__var" '%s' ""
      return 0
    fi
    if test "$test_op" "$p"; then
      printf -v "$__var" '%s' "$p"
      return 0
    fi
    warn "not usable: $p"
  done
}

# find_cmd VAR NAME: a required command, asked for when missing.
find_cmd() {
  local __found
  __found=$(command -v "$2" 2>/dev/null || true)
  if [[ -z $__found ]]; then
    for d in /usr/sbin /sbin /usr/bin /bin; do [[ -x $d/$2 ]] && { __found=$d/$2; break; }; done
  fi
  [[ -n $__found ]] || ask_path __found "the command '$2'" 1 -x
  printf -v "$1" '%s' "$__found"
}

# Run as the target user, with access to their systemd user manager.
as_user() {
  local env=(env "XDG_RUNTIME_DIR=/run/user/$uid" "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus")
  if [[ $(id -un) == "$user" ]]; then
    "${env[@]}" "$@"
  else
    runuser -u "$user" -- "${env[@]}" "$@"
  fi
}

in_slice() { as_user systemd-run --user --scope --quiet --collect --slice="$SLICE" -- "$@"; }

run() {
  if ((DRY)); then action "would run:" "$C_DIM$*$C_RESET"; else "$@"; fi
}

# put DEST MODE OWNER: write stdin to DEST. Symlinks are followed, so dotfiles
# managed elsewhere stay links. In dry-run mode the file goes to $DRY_DIR.
put() {
  local dest=$1 mode=$2 owner=$3 dir tmp
  [[ -L $dest ]] && dest=$(readlink -f "$dest")
  if ((DRY)); then
    mkdir -p "$DRY_DIR$(dirname "$dest")"
    cat >"$DRY_DIR$dest"
    action "would write" "$dest"
    return
  fi
  dir=$(dirname "$dest")
  if [[ ! -d $dir ]]; then
    if [[ $owner == root:* ]]; then mkdir -p "$dir"; else as_user mkdir -p "$dir"; fi
  fi
  tmp=$(mktemp "$dest.XXXXXX")
  cat >"$tmp"
  chmod "$mode" "$tmp"
  chown "$owner" "$tmp"
  mv -f "$tmp" "$dest"
}

remove() {
  local f
  for f in "$@"; do
    [[ -e $f || -L $f ]] || continue
    if ((DRY)); then action "would remove" "$f"; else rm -f -- "$f"; fi
  done
}

# Text of a shell rc file without our block and without aliases left by older
# versions of this setup.
rc_without_block() {
  [[ -f $1 ]] || return 0
  awk -v b="$RC_BEGIN" -v e="$RC_END" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    skip { next }
    /^alias claude=.sudo -n -E -g claude-proxy/ { next }
    /^alias claude=.systemd-run --user --scope --quiet --collect --slice=claude\.slice/ { next }
    { print }' "$1"
}

# ---------------------------------------------------------------- arguments

while (($#)); do
  case $1 in
    -h | --help) usage 0 ;;
    -n | --dry-run) DRY=1 ;;
    -y | --yes) YES=1 ;;
    --uninstall) UNINSTALL=1 ;;
    --no-color) ;;
    -c | --check) CHECK=1 ;;
    -*) warn "unknown option: $1"; usage 1 ;;
    *) [[ -z $PROXY ]] || die "only one proxy can be given"; PROXY=$1 ;;
  esac
  shift
done

if ((EUID != 0)) && ! ((DRY)) && ! ((CHECK)); then
  die "run it with sudo: sudo bash $0 ${*:-<http-proxy>}   (or try --dry-run without sudo)"
fi

# ---------------------------------------------------------------- target user

if [[ -n ${SUDO_USER:-} && $SUDO_USER != root ]]; then
  user=$SUDO_USER
elif [[ -n ${DOAS_USER:-} && $DOAS_USER != root ]]; then
  user=$DOAS_USER
elif [[ -n ${PKEXEC_UID:-} && $PKEXEC_UID != 0 ]]; then
  user=$(id -un "$PKEXEC_UID")
elif ((EUID != 0)); then
  user=$(id -un)
else
  warn "could not tell which user runs Claude (the script was not started with sudo)."
  ask user "    ${C_CYAN}user name${C_RESET} (empty: stop, nothing is changed)${C_CYAN}>${C_RESET} "
  [[ -n $user ]] || die "no user given; nothing was changed"
fi
getent passwd "$user" >/dev/null || die "no such user: $user"
uid=$(id -u "$user")
group=$(id -gn "$user")
home=$(getent passwd "$user" | cut -d: -f6)
login_shell=$(getent passwd "$user" | cut -d: -f7)
cg_path="user.slice/user-${uid}.slice/user@${uid}.service/$SLICE"
unit_dir="$home/.config/systemd/user"

# ---------------------------------------------------------------- check mode

if ((CHECK)); then
  fails=0 warns=0
  ok() { printf '  %sPASS%s  %s\n' "$C_BOLD$C_GREEN" "$C_RESET" "$*"; }
  bad() { printf '  %sFAIL%s  %s%s%s\n' "$C_BOLD$C_RED" "$C_RESET" "$C_RED" "$*" "$C_RESET"; fails=$((fails + 1)); }
  meh() { printf '  %sWARN%s  %s\n' "$C_BOLD$C_YELLOW" "$C_RESET" "$*"; warns=$((warns + 1)); }
  section() { printf '%s%s%s\n' "$C_BOLD$C_CYAN" "$*" "$C_RESET"; }
  proxy_ok=0

  # Flat JSON object -> "key<TAB>value" lines, without needing jq or python.
  json_fields() {
    grep -oE '"[A-Za-z_]+":[[:space:]]*("([^"\\]|\\.)*"|true|false|null|-?[0-9.]+)' <<<"$1" |
      sed -E 's/^"([^"]+)":[[:space:]]*"?(.*)$/\1\t\2/; s/"$//'
  }
  field() { printf '    %s%-10s%s %s\n' "$C_CYAN" "$1" "$C_RESET" "$2"; }

  # Looks up the address the proxy exits from: ip-api.com (has datacenter,
  # mobile and proxy flags), else ipinfo.io. Both see only the proxy's address.
  show_exit_ip() {
    local json src k v type place
    local -A f=()
    json=$(in_slice "$CURL" -s -m 10 -x "$PROXY" \
      'http://ip-api.com/json/?fields=status,message,query,reverse,country,countryCode,regionName,city,timezone,isp,org,as,mobile,proxy,hosting' 2>/dev/null || true)
    if [[ $json == *'"status":"success"'* ]]; then
      src=ip-api.com
    else
      json=$(in_slice "$CURL" -s -m 10 -x "$PROXY" https://ipinfo.io/json 2>/dev/null || true)
      if [[ $json != *'"ip"'* ]]; then
        meh "could not look up the exit IP (ip-api.com and ipinfo.io did not answer)"
        return 0
      fi
      src=ipinfo.io
    fi
    while IFS=$'\t' read -r k v; do f[$k]=$v; done < <(json_fields "$json")

    if [[ $src == ip-api.com ]]; then
      place="${f[city]:-?}, ${f[regionName]:-?}, ${f[country]:-?} (${f[countryCode]:-?})"
      if [[ ${f[hosting]:-} == true ]]; then
        type="${C_YELLOW}datacenter / hosting${C_RESET}"
      elif [[ ${f[mobile]:-} == true ]]; then
        type="${C_GREEN}mobile network${C_RESET}"
      else
        type="${C_GREEN}residential or business ISP${C_RESET} (not listed as hosting)"
      fi
      [[ ${f[proxy]:-} == true ]] && type+=", ${C_YELLOW}listed as proxy / VPN / Tor${C_RESET}"
      field "IP:" "$C_BOLD${f[query]:-?}$C_RESET"
      [[ -n ${f[reverse]:-} ]] && field "Hostname:" "${f[reverse]}"
      field "Location:" "$place"
      field "Timezone:" "${f[timezone]:-?}"
      field "Network:" "${f[as]:-?}"
      field "ISP:" "${f[isp]:-?}${f[org]:+ (org: ${f[org]})}"
      field "Type:" "$type"
    else
      field "IP:" "$C_BOLD${f[ip]:-?}$C_RESET"
      [[ -n ${f[hostname]:-} ]] && field "Hostname:" "${f[hostname]}"
      field "Location:" "${f[city]:-?}, ${f[region]:-?}, ${f[country]:-?}"
      field "Timezone:" "${f[timezone]:-?}"
      field "Network:" "${f[org]:-?}"
      field "Type:" "${C_DIM}unknown (ipinfo.io does not say without a token)${C_RESET}"
    fi
    skip "(looked up through the proxy at $src)"
  }
  CURL=$(command -v curl) || die "curl is needed for --check"

  # The proxy in use: the argument, else the one the wrapper starts Claude with.
  if [[ -z $PROXY ]]; then
    PROXY=$(grep -so -- '--proxy-server=[^ "]*' "$WRAPPER" | head -1 | cut -d= -f2- || true)
  fi
  [[ -z $PROXY ]] && PROXY=$(grep -so -- '--proxy-server=[^ "#]*' "$home/.config/claude-desktop-flags.conf" | head -1 | cut -d= -f2- || true)

  info "Checking the Claude kill switch for user $user${PROXY:+ (proxy $PROXY)}"

  section "Firewall"
  if systemctl is-active --quiet "$SERVICE"; then ok "$SERVICE is active"; else bad "$SERVICE is not active (systemctl status $SERVICE)"; fi
  if ((EUID == 0)); then
    if nft list table inet "$TABLE" >/dev/null 2>&1; then ok "nftables table inet $TABLE is loaded"; else bad "nftables table inet $TABLE is not loaded"; fi
  else
    skip "(run with sudo to also check the nftables table itself)"
  fi

  section "Slice"
  if as_user systemctl --user is-active --quiet "$ANCHOR"; then ok "$ANCHOR is active"; else bad "$ANCHOR is not active (systemctl --user status $ANCHOR)"; fi
  if [[ -d /sys/fs/cgroup/$cg_path ]]; then ok "$SLICE exists"; else bad "$SLICE does not exist"; fi
  if [[ -f "$unit_dir/app-com.anthropic.Claude-.scope.d/$DROPIN_NAME" ]]; then ok "scope drop-ins are installed"; else meh "scope drop-ins are missing; Claude Desktop may leave $SLICE"; fi

  section "Traffic from $SLICE"
  if in_slice "$CURL" -s -o /dev/null -m 5 --noproxy '*' "$PROBE_URL"; then
    bad "a direct connection works: the kill switch does NOT block"
  else
    ok "direct connections are blocked"
  fi
  if [[ -n $PROXY ]]; then
    code=$(in_slice "$CURL" -s -o /dev/null -m 10 -w '%{http_code}' -x "$PROXY" "$TEST_URL" 2>/dev/null || true)
    if [[ $code =~ ^[1-5][0-9][0-9]$ ]]; then
      ok "$TEST_URL answers through the proxy ($code)"
      proxy_ok=1
    else
      bad "no answer through the proxy $PROXY; is it running?"
    fi
  else
    meh "no proxy found to test; pass it: --check http://HOST:PORT"
  fi

  if ((proxy_ok)); then
    section "Exit IP (what Claude's servers see)"
    show_exit_ip
  fi

  section "Running Claude processes"
  n=0 outside=()
  while read -r pid; do
    [[ -r /proc/$pid/cgroup ]] || continue
    n=$((n + 1))
    grep -q "/$SLICE/" "/proc/$pid/cgroup" || outside+=("$pid")
  done < <(pgrep -u "$user" -f '(^|/)claude-desktop( |$)|(^|/)claude( |$)' || true)
  if ((${#outside[@]})); then
    bad "outside $SLICE, so not protected: PIDs ${outside[*]} (restart them)"
  elif ((n)); then
    ok "all $n Claude processes run inside $SLICE"
  else
    skip "(no Claude process is running)"
  fi

  section "Configuration"
  if [[ -x $WRAPPER ]] && grep -qE "$MARK|claude\.slice" "$WRAPPER"; then
    ok "wrapper $WRAPPER is installed"
    menu_path=$(as_user systemctl --user show-environment 2>/dev/null | sed -n 's/^PATH=//p')
    first=$(PATH=${menu_path:-$PATH} command -v claude-desktop || true)
    if [[ $first == "$WRAPPER" ]]; then ok "the app menu finds the wrapper first"; else meh "the app menu starts $first, not the wrapper"; fi
  else
    meh "wrapper $WRAPPER is missing (fine if Claude Desktop is not installed)"
  fi
  flags="$home/.config/claude-desktop-flags.conf"
  fp=$(grep -so -- '--proxy-server=[^ "#]*' "$flags" | head -1 | cut -d= -f2- || true)
  if [[ -n $fp && ( -z $PROXY || $fp == "$PROXY" ) ]]; then ok "Claude Desktop flags use $fp"
  elif [[ -n $fp ]]; then meh "Claude Desktop flags use $fp, not $PROXY"
  else meh "no --proxy-server in $flags"; fi
  settings="$home/.claude/settings.json"
  sp=""
  if command -v jq >/dev/null; then
    sp=$(jq -r '[.env.HTTP_PROXY // "", .env.HTTPS_PROXY // ""] | join(" ")' "$settings" 2>/dev/null || true)
  elif command -v python3 >/dev/null; then
    sp=$(python3 -c 'import json,sys; e=json.load(open(sys.argv[1])).get("env",{}); print(e.get("HTTP_PROXY",""), e.get("HTTPS_PROXY",""))' "$settings" 2>/dev/null || true)
  fi
  if [[ -n $PROXY && $sp == "$PROXY $PROXY" ]] || [[ -z $PROXY && $sp == ?*" "?* ]]; then
    ok "Claude Code settings.json sets HTTP_PROXY and HTTPS_PROXY"
  else
    meh "Claude Code settings.json proxy is '${sp:-not set}'${PROXY:+, expected $PROXY}"
  fi
  rc_found=""
  for rc in "$home/.zshrc" "$home/.bashrc" "$home/.config/fish/config.fish"; do
    [[ -f $rc ]] && grep -qF "$RC_BEGIN" "$rc" && rc_found=$rc
  done
  if [[ -n $rc_found ]]; then ok "claude alias is in $rc_found"; else meh "no claude alias in the shell files (fine without the CLI)"; fi
  if command -v ssh >/dev/null; then
    if in_slice ssh -G github.com 2>/dev/null | grep -qi '^proxycommand '; then
      ok "ssh inside $SLICE goes through the proxy (~/.ssh/config)"
    else
      meh "ssh inside $SLICE has no ProxyCommand, so ssh and git over SSH are blocked there"
    fi
  fi

  skip "Note: DNS lookups through systemd-resolved are not covered; they reveal host names only."
  echo
  if ((fails)); then
    printf '%s==> Result: NOT working%s (%s failed, %s warnings)\n' "$C_BOLD$C_RED" "$C_RESET" "$fails" "$warns"
    exit 1
  fi
  printf '%s==> Result: working%s (%s warnings)\n' "$C_BOLD$C_GREEN" "$C_RESET" "$warns"
  exit 0
fi

# ---------------------------------------------------------------- uninstall

if ((UNINSTALL)); then
  ((DRY)) && DRY_DIR=$(mktemp -d)
  info "Removing the kill switch for user $user"
  run systemctl disable --now "$SERVICE" 2>/dev/null || true
  if ! ((DRY)); then nft delete table inet "$TABLE" 2>/dev/null || true; fi
  remove "$SYS_UNIT" "$NFT_FILE" "/etc/systemd/system/multi-user.target.wants/$SERVICE"
  run systemctl daemon-reload

  run as_user systemctl --user disable --now "$ANCHOR" 2>/dev/null || true
  remove "$unit_dir/$ANCHOR"
  for f in "$unit_dir"/*.d/"$DROPIN_NAME"; do
    [[ -f $f ]] && remove "$f" && { ((DRY)) || rmdir "$(dirname "$f")" 2>/dev/null || true; }
  done
  run as_user systemctl --user daemon-reload

  [[ -f $WRAPPER ]] && grep -qE "$MARK|claude\.slice|claude-proxy" "$WRAPPER" && remove "$WRAPPER"

  for rc in "$home/.zshrc" "$home/.bashrc" "$home/.config/fish/config.fish" "$home/.ssh/config"; do
    if [[ -f $rc ]] && ! cmp -s "$rc" <(rc_without_block "$rc"); then
      rc_without_block "$rc" | put "$rc" "$(stat -c %a "$rc")" "$user:$group"
    fi
  done

  info "Done. The proxy settings themselves were kept: --proxy-server in"
  note "~/.config/claude-desktop-flags.conf and HTTP(S)_PROXY in ~/.claude/settings.json."
  note "Restart Claude Desktop and open new terminals."
  ((DRY)) && note "dry run: nothing was changed; files that would be written are under $DRY_DIR"
  exit 0
fi

# ---------------------------------------------------------------- phase 1: discover
# Nothing is changed in this phase. Every required answer that is missing stops
# the script here.

info "Checking the system (nothing is changed yet)"

# Proxy URL.
if [[ -z $PROXY ]]; then
  ask PROXY "${C_CYAN}HTTP proxy${C_RESET}, e.g. http://127.0.0.1:10808 (empty: stop, nothing is changed)${C_CYAN}>${C_RESET} "
  [[ -n $PROXY ]] || die "no proxy given; nothing was changed"
fi
PROXY=${PROXY%/}
[[ $PROXY =~ ^https?://(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9._-]+):([0-9]{1,5})$ ]] ||
  die "the proxy must look like http://HOST:PORT, got: $PROXY"
proxy_host=${BASH_REMATCH[1]}
proxy_port=${BASH_REMATCH[2]}
((proxy_port >= 1 && proxy_port <= 65535)) || die "bad proxy port: $proxy_port"
proxy_host_bare=${proxy_host#[}
proxy_host_bare=${proxy_host_bare%]}

# Required commands.
find_cmd NFT nft
find_cmd SYSTEMCTL systemctl
find_cmd SYSTEMD_RUN systemd-run
find_cmd CURL curl
find_cmd TIMEOUT timeout
if ((EUID == 0)); then find_cmd _ runuser; fi

# Required system features.
[[ -f /sys/fs/cgroup/cgroup.controllers ]] ||
  die "cgroup v2 is required (unified /sys/fs/cgroup); nothing was changed"
[[ -S /run/user/$uid/bus ]] ||
  die "no running session for $user (missing /run/user/$uid/bus). Log in as $user and run it again; nothing was changed"
as_user systemctl --user show-environment >/dev/null 2>&1 ||
  die "the systemd user manager of $user does not answer; nothing was changed"

# Addresses the slice may reach besides loopback.
proxy_ips=()
case $proxy_host_bare in
  localhost | 127.* | ::1) ;;
  *)
    if [[ $proxy_host_bare =~ ^[0-9.]+$ || $proxy_host_bare == *:* ]]; then
      proxy_ips=("$proxy_host_bare")
    else
      mapfile -t proxy_ips < <(getent ahosts "$proxy_host_bare" | awk '{print $1}' | sort -u)
      ((${#proxy_ips[@]})) || die "cannot resolve the proxy host $proxy_host_bare; nothing was changed"
      warn "the proxy is a host name; the firewall allows its current addresses: ${proxy_ips[*]}"
      warn "run this script again if they change."
    fi
    ;;
esac

# The firewall rule. It needs nftables >= 1.0 and Linux >= 5.13 (socket cgroupv2).
nft_rules() {
  echo "# $MARK"
  echo "# Sockets of processes in $SLICE may reach only loopback and the proxy."
  echo "define claude_cg = \"$cg_path\""
  echo
  echo "table inet $TABLE"
  echo "delete table inet $TABLE"
  echo "table inet $TABLE {"
  echo "  chain output {"
  echo "    type filter hook output priority filter; policy accept;"
  echo "    socket cgroupv2 level 4 \$claude_cg udp dport 53 reject"
  echo "    socket cgroupv2 level 4 \$claude_cg tcp dport 53 reject"
  echo "    socket cgroupv2 level 4 \$claude_cg oifname \"lo\" accept"
  local ip fam
  for ip in "${proxy_ips[@]}"; do
    fam=ip
    [[ $ip == *:* ]] && fam=ip6
    echo "    socket cgroupv2 level 4 \$claude_cg $fam daddr $ip tcp dport $proxy_port accept"
  done
  echo "    socket cgroupv2 level 4 \$claude_cg counter reject"
  echo "  }"
  echo "}"
}

# Can this kernel and nft load the rule? nft resolves the slice path while it
# checks, so a short-lived process holds the slice open meanwhile.
check_nft() {
  local holder i out rc=0 nft_cmd=("$NFT")
  if ((EUID != 0)); then
    if command -v unshare >/dev/null && unshare -rn true 2>/dev/null; then
      nft_cmd=(unshare -rn "$NFT")
    else
      note "(cannot test the firewall rule without root; it is tested on the real run)"
      return 0
    fi
  fi
  in_slice sleep 30 >/dev/null 2>&1 &
  holder=$!
  for i in {1..50}; do [[ -d /sys/fs/cgroup/$cg_path ]] && break; sleep 0.1; done
  out=$("${nft_cmd[@]}" -c -f <(nft_rules) 2>&1) || rc=$?
  kill "$holder" 2>/dev/null || true
  wait "$holder" 2>/dev/null || true
  if ((rc)); then
    printf '%s\n' "$out" >&2
    die "this system cannot load the firewall rule; nothing was changed.
       Needs nftables >= 1.0 (have: $("$NFT" --version 2>/dev/null)) and Linux >= 5.13 (have: $(uname -r)).
       If the kernel was just upgraded, reboot first: its modules are not loaded yet."
  fi
  good "the firewall rule loads on this kernel ($(uname -r))"
}
check_nft

# Is the proxy usable right now?
code=$(as_user "$CURL" -s -o /dev/null -m 10 -w '%{http_code}' -x "$PROXY" "$TEST_URL" 2>/dev/null || true)
if [[ $code =~ ^[1-5][0-9][0-9]$ && $code != 000 ]]; then
  good "proxy works: $TEST_URL answered $code through $PROXY"
else
  warn "no answer from $TEST_URL through $PROXY. Claude will not connect until the proxy works."
  ((YES)) || confirm "    Continue anyway?" || die "stopped; nothing was changed"
fi

# Claude Desktop (optional).
desktop_bin=""
# A wrapper from this script (or its earlier versions) is ours to replace.
if [[ -x $WRAPPER ]] && ! grep -qE "$MARK|claude\.slice|claude-proxy" "$WRAPPER" 2>/dev/null; then
  desktop_bin=$WRAPPER  # someone else's file at our path; handled below
fi
if [[ -z $desktop_bin ]]; then
  for c in /usr/bin/claude-desktop /opt/Claude/claude-desktop /opt/claude-desktop/claude-desktop \
    /usr/lib/claude-desktop/claude-desktop /usr/lib/claude-desktop-bin/claude-desktop; do
    [[ -x $c ]] && { desktop_bin=$c; break; }
  done
fi
# Packaged in a sandbox or as a single file: these start Claude their own way,
# outside the wrapper and the scope names, so they are not covered.
unsupported=()
for d in /var/lib/flatpak/app "$home/.local/share/flatpak/app"; do
  for a in "$d"/*; do [[ ${a##*/} == *[Cc]laude* ]] && unsupported+=("Flatpak ${a##*/}"); done
done
for a in /snap/bin/*; do [[ ${a##*/} == *claude* ]] && unsupported+=("Snap ${a##*/}"); done
while IFS= read -r a; do unsupported+=("AppImage $a"); done < <(
  { find "$home" /opt -maxdepth 3 -iname '*claude*.appimage' 2>/dev/null
    grep -lisE '^Exec=.*claude.*\.appimage' /usr/share/applications/*.desktop "$home"/.local/share/applications/*.desktop
  } | sort -u)
for a in "${unsupported[@]}"; do
  warn "found Claude installed as $a. That kind of install is not covered by this"
  warn "script: it would bypass the proxy and the kill switch. Use the distribution package instead."
done

if [[ -z $desktop_bin ]]; then
  ask_path desktop_bin "Claude Desktop (the claude-desktop launcher)" 0 -x
  [[ -z $desktop_bin ]] && skip "Claude Desktop: skipped"
fi

write_wrapper=0 flags_file="" app_ids=()
if [[ -n $desktop_bin ]]; then
  write_wrapper=1
  if [[ $desktop_bin == "$WRAPPER" ]]; then
    warn "$WRAPPER exists and was not made by this script."
    if ((YES)) || confirm "    Replace it with the kill switch wrapper? It will start /usr/bin/claude-desktop."; then
      desktop_bin=/usr/bin/claude-desktop
      [[ -x $desktop_bin ]] || ask_path desktop_bin "the real Claude Desktop launcher" 0 -x
      [[ -n $desktop_bin ]] || write_wrapper=0
    else
      write_wrapper=0
      warn "not replacing it; Claude Desktop started from the menu may then miss the proxy flag."
    fi
  fi
  if grep -q 'claude-desktop-flags.conf' "$desktop_bin" 2>/dev/null; then
    flags_file="$home/.config/claude-desktop-flags.conf"
  fi
  # Scope names Claude Desktop ends up in: the desktop entry id, used by KDE,
  # GNOME and by Chromium itself (app-<id>-<pid>.scope).
  mapfile -t app_ids < <(
    {
      echo com.anthropic.Claude
      grep -lsE '^Exec=.*claude-desktop' /usr/share/applications/*.desktop \
        /usr/local/share/applications/*.desktop "$home"/.local/share/applications/*.desktop |
        xargs -r -n1 basename | sed 's/\.desktop$//'
    } | sort -u
  )
  exec_line=$(grep -hsE '^Exec=.*claude-desktop' /usr/share/applications/*.desktop \
    "$home"/.local/share/applications/*.desktop | head -1 || true)
  if [[ $exec_line =~ ^Exec=/ && $exec_line != "Exec=$WRAPPER"* ]]; then
    warn "the menu entry starts Claude by full path ($exec_line), so it skips the wrapper's"
    warn "startup check. The firewall still covers it through the scope drop-ins."
  fi
fi

# Claude Code CLI (optional).
# Native installer, npm (global prefix, nvm, volta, pnpm, bun), Homebrew, packages.
cli_bin="" cli_manual=0
for c in "$home/.local/bin/claude" "$home/.claude/local/claude" "$home/.npm-global/bin/claude" \
  "$home/.volta/bin/claude" "$home/.bun/bin/claude" "$home/.local/share/pnpm/claude" \
  "$home"/.nvm/versions/node/*/bin/claude /home/linuxbrew/.linuxbrew/bin/claude \
  /usr/local/bin/claude /usr/bin/claude /opt/claude-code/bin/claude; do
  [[ -x $c ]] && { cli_bin=$c; break; }
done
if [[ -z $cli_bin ]]; then
  # Ask the user's own shell, which knows their PATH.
  cli_bin=$(as_user "$TIMEOUT" 10 "$login_shell" -lic 'command -v claude' 2>/dev/null </dev/null | tail -1 || true)
  [[ $cli_bin == /* && -x $cli_bin ]] || cli_bin=""
fi
if [[ -z $cli_bin ]]; then
  cli_manual=1
  ask_path cli_bin "the Claude Code CLI (claude)" 0 -x
  [[ -z $cli_bin ]] && skip "claude CLI alias: skipped"
fi

rc_file=""
if [[ -n $cli_bin ]]; then
  case $(basename "$login_shell") in
    zsh) rc_file="$home/.zshrc" ;;
    bash) rc_file="$home/.bashrc" ;;
    fish) rc_file="$home/.config/fish/config.fish" ;;
  esac
  if [[ -z $rc_file || ! -f $rc_file ]]; then
    ask_path rc_file "the shell startup file for $login_shell (e.g. ~/.zshrc)" 0 -f
    [[ -z $rc_file ]] && skip "claude CLI alias: skipped"
  fi
fi

[[ -n $desktop_bin || -n $cli_bin ]] ||
  die "neither Claude Desktop nor the Claude Code CLI was found; nothing was changed"

# Claude Code settings (~/.claude/settings.json).
settings="$home/.claude/settings.json"
settings_new=""
if command -v python3 >/dev/null; then
  settings_new=$(python3 - "$settings" "$PROXY" <<'PY'
import json, sys
path, proxy = sys.argv[1], sys.argv[2]
try:
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
except FileNotFoundError:
    data = {}
if not isinstance(data, dict):
    sys.exit("settings.json is not a JSON object")
env = data.setdefault("env", {})
if not isinstance(env, dict):
    sys.exit('"env" in settings.json is not an object')
env["HTTP_PROXY"] = proxy
env["HTTPS_PROXY"] = proxy
for key in ("http_proxy", "https_proxy", "ALL_PROXY", "all_proxy"):
    if key in env:
        env[key] = proxy
print(json.dumps(data, indent=2, ensure_ascii=False))
PY
  ) || settings_new=""
elif command -v jq >/dev/null; then
  settings_new=$({ [[ -f $settings ]] && cat "$settings" || echo '{}'; } | jq --arg p "$PROXY" '
    .env = ((.env // {}) + {HTTP_PROXY: $p, HTTPS_PROXY: $p})
    | reduce ("http_proxy", "https_proxy", "ALL_PROXY", "all_proxy") as $k
        (.; if .env | has($k) then .env[$k] = $p else . end)' 2>/dev/null) || settings_new=""
fi
if [[ -z $settings_new ]]; then
  warn "could not update $settings (no python3/jq, or the file is not valid JSON)."
  warn "add this to it yourself: \"env\": {\"HTTP_PROXY\": \"$PROXY\", \"HTTPS_PROXY\": \"$PROXY\"}"
fi

# SSH does not read HTTP(S)_PROXY, so inside the slice it would be blocked.
# A Match block in ~/.ssh/config sends it through the proxy, but only for
# processes in the slice; ssh outside Claude is left alone.
ssh_config="" ssh_proxy_cmd=""
if command -v ssh >/dev/null; then
  if [[ $PROXY == https://* ]]; then
    warn "ssh through an https:// proxy is not supported; ssh and git over SSH will stay blocked inside Claude."
  elif command -v socat >/dev/null; then
    ssh_proxy_cmd="$(command -v socat) - PROXY:$proxy_host_bare:%h:%p,proxyport=$proxy_port"
  elif command -v ncat >/dev/null; then
    ssh_proxy_cmd="$(command -v ncat) --proxy $proxy_host:$proxy_port --proxy-type http %h %p"
  elif command -v nc >/dev/null && nc -h 2>&1 | grep -q -- '-X proxy_protocol'; then
    ssh_proxy_cmd="$(command -v nc) -X connect -x $proxy_host:$proxy_port %h %p"
  else
    warn "no socat, ncat or OpenBSD nc found; ssh and git over SSH will stay blocked inside Claude."
    warn "install socat and run this script again to route them through the proxy."
  fi
  [[ -n $ssh_proxy_cmd ]] && ssh_config="$home/.ssh/config"
fi

# Leftovers from the earlier group-based version of this setup.
legacy_group=0
getent group claude-proxy >/dev/null && legacy_group=1

# ---------------------------------------------------------------- summary

info "Plan"
kv "user:" "$user (uid $uid)"
kv "proxy:" "$PROXY${proxy_ips:+ (allowed addresses: ${proxy_ips[*]})}"
kv "Claude Desktop:" "${desktop_bin:-skipped}${flags_file:+ (flags file: $flags_file)}"
kv "Claude CLI:" "${cli_bin:-skipped}${rc_file:+ (alias in $rc_file)}"
kv "settings.json:" "$([[ -n $settings_new ]] && echo "$settings" || echo skipped)"
kv "ssh:" "$([[ -n $ssh_config ]] && echo "$ssh_config (through the proxy inside $SLICE only)" || echo skipped)"
kv "firewall:" "$NFT_FILE, $SERVICE"
((legacy_group)) && kv "cleanup:" "remove the old claude-proxy group and sudoers rule"

if ! ((YES)) && ! ((DRY)); then
  confirm "Apply these changes?" || die "stopped; nothing was changed"
fi
((DRY)) && DRY_DIR=$(mktemp -d)

# ---------------------------------------------------------------- phase 2: apply

info "1/7 Remove leftovers of older versions"
if ((legacy_group)); then
  if ((DRY)); then
    note "would give files of group claude-proxy back to $group and delete the group"
  else
    find "$home" /tmp -xdev -group claude-proxy -exec chgrp -h "$group" {} + 2>/dev/null || true
    groupdel claude-proxy || warn "could not delete group claude-proxy"
  fi
fi
[[ -f /etc/sudoers.d/claude-proxy ]] && remove /etc/sudoers.d/claude-proxy
# Old claude aliases in other shell files (the one in use is rewritten in step 6).
for rc in "$home/.zshrc" "$home/.bashrc" "$home/.config/fish/config.fish"; do
  [[ -f $rc && $rc != "$rc_file" ]] || continue
  if ! cmp -s "$rc" <(rc_without_block "$rc"); then
    rc_without_block "$rc" | put "$rc" "$(stat -L -c %a "$rc")" "$user:$group"
  fi
done
remove "/etc/systemd/system/multi-user.target.wants/$SERVICE"

info "2/7 Keep Claude inside $SLICE"
put "$unit_dir/$ANCHOR" 644 "$user:$group" <<EOF
# $MARK
[Unit]
Description=Keep $SLICE present so the nftables kill switch can bind to it

[Service]
Slice=$SLICE
ExecStart=/bin/sh -c 'exec sleep infinity'
Restart=always

[Install]
WantedBy=default.target
EOF
for id in "${app_ids[@]}"; do
  for d in "app-$id-.scope.d" "app-gnome-$id-.scope.d" "app-$id@.service.d"; do
    section=Scope
    [[ $d == *.service.d ]] && section=Service
    put "$unit_dir/$d/$DROPIN_NAME" 644 "$user:$group" <<EOF
# $MARK
# Claude Desktop moves itself into scopes with this name; keep them in $SLICE.
[$section]
Slice=$SLICE
EOF
  done
done
run as_user systemctl --user daemon-reload
run as_user systemctl --user enable "$ANCHOR"
run as_user systemctl --user restart "$ANCHOR"

info "3/7 Firewall rule"
nft_rules | put "$NFT_FILE" 644 root:root

put "$SYS_UNIT" 644 root:root <<EOF
# $MARK
[Unit]
Description=Block direct network access for Claude ($SLICE of user $user)
After=user@$uid.service nftables.service
BindsTo=user@$uid.service
# nftables.service flushes the whole ruleset when it (re)starts; load ours again after it.
PartOf=nftables.service

[Service]
Type=oneshot
RemainAfterExit=yes
# nftables binds the rule to the slice that exists when it loads.
ExecStartPre=$TIMEOUT 60 /bin/sh -c 'until [ -d /sys/fs/cgroup/$cg_path ]; do sleep 1; done'
ExecStart=$NFT -f $NFT_FILE
ExecStop=$NFT delete table inet $TABLE

[Install]
WantedBy=user@$uid.service
EOF
run systemctl daemon-reload
run systemctl reenable "$SERVICE"
run systemctl restart "$SERVICE"

info "4/7 Claude Desktop"
if [[ -z $desktop_bin ]]; then
  skip "skipped"
else
  if [[ -n $flags_file ]]; then
    {
      [[ -f $flags_file ]] && grep -vE '^[[:space:]]*--proxy-server([=[:space:]]|$)' "$flags_file" || true
      echo "--proxy-server=$PROXY  # $MARK"
    } | put "$flags_file" 644 "$user:$group"
  fi
  if ((write_wrapper)); then
    put "$WRAPPER" 755 root:root <<EOF
#!/bin/bash
# $MARK; rewritten on every run of claude-killswitch.sh.
# Starts Claude Desktop inside $SLICE, where nftables allows only loopback and
# the proxy. Refuses to start while a direct connection still works there.
run() { systemd-run --user --scope --quiet --collect --slice=$SLICE -- "\$@"; }

if ! command -v curl >/dev/null || run curl -s -o /dev/null -m 3 --noproxy '*' $PROBE_URL; then
  msg="The Claude kill switch is not active. Claude Desktop was not started."
  notify-send -u critical "Claude" "\$msg" 2>/dev/null || true
  echo "claude-desktop: \$msg" >&2
  exit 1
fi

exec systemd-run --user --scope --quiet --collect --slice=$SLICE -- \\
  $(printf %q "$desktop_bin") --proxy-server=$PROXY "\$@"
EOF
  fi
fi

info "5/7 Claude Code settings"
if [[ -n $settings_new ]]; then
  mode=600
  [[ -f $settings ]] && mode=$(stat -L -c %a "$settings")
  printf '%s\n' "$settings_new" | put "$settings" "$mode" "$user:$group"
else
  skip "skipped"
fi

info "6/7 claude alias"
if [[ -n $cli_bin && -n $rc_file ]]; then
  # By name, so the shell's PATH (and version managers) pick the binary; a path
  # typed in by hand is kept as it is.
  cli_cmd=claude
  ((cli_manual)) && cli_cmd=$(printf %q "$cli_bin")
  if [[ $rc_file == *.fish ]]; then
    alias_line="alias claude 'systemd-run --user --scope --quiet --collect --slice=$SLICE -- $cli_cmd'"
  else
    alias_line="alias claude='systemd-run --user --scope --quiet --collect --slice=$SLICE -- $cli_cmd'"
  fi
  {
    rc_without_block "$rc_file"
    printf '%s\n%s\n%s\n' "$RC_BEGIN" "$alias_line" "$RC_END"
  } | put "$rc_file" "$(stat -c %a "$rc_file")" "$user:$group"
else
  skip "skipped"
fi

info "7/7 ssh through the proxy"
if [[ -n $ssh_config ]]; then
  if [[ ! -d $home/.ssh ]]; then
    if ((DRY)); then action "would create" "$home/.ssh"; else as_user install -d -m 700 "$home/.ssh"; fi
  fi
  ssh_mode=600
  [[ -f $ssh_config ]] && ssh_mode=$(stat -L -c %a "$ssh_config")
  # At the top: for each option ssh uses the first value it finds.
  {
    printf '%s\n' "$RC_BEGIN" \
      "# ssh started inside $SLICE (by Claude) goes through the proxy; elsewhere unchanged." \
      'Match exec "grep -qs /'"$SLICE"'/ /proc/self/cgroup"' \
      "    ProxyCommand $ssh_proxy_cmd" \
      "$RC_END" ""
    rc_without_block "$ssh_config"
  } | put "$ssh_config" "$ssh_mode" "$user:$group"
else
  skip "skipped"
fi

# ---------------------------------------------------------------- check

if ((DRY)); then
  info "Dry run: nothing was changed. Files that would be written are under $DRY_DIR"
  exit 0
fi

info "Check"
if in_slice "$CURL" -s -o /dev/null -m 5 --noproxy '*' "$PROBE_URL"; then
  die "a direct connection from $SLICE still works; the kill switch is NOT active"
fi
good "OK: direct connections from $SLICE are blocked"
code=$(in_slice "$CURL" -s -o /dev/null -m 10 -w '%{http_code}' -x "$PROXY" "$TEST_URL" 2>/dev/null || true)
if [[ $code =~ ^[1-5][0-9][0-9]$ ]]; then
  good "OK: $TEST_URL answered $code through the proxy"
else
  warn "no answer through the proxy from $SLICE; is the proxy running?"
fi

outside=()
while read -r pid; do
  [[ -r /proc/$pid/cgroup ]] || continue
  grep -q "/$SLICE/" "/proc/$pid/cgroup" || outside+=("$pid")
done < <(pgrep -u "$user" -f '(^|/)claude-desktop( |$)|(^|/)claude( |$)' || true)
if ((${#outside[@]})); then
  warn "Claude processes running outside $SLICE (not protected yet): ${outside[*]}"
  warn "quit Claude Desktop completely and close running claude sessions, then start them again."
fi

info "Done. Restart Claude Desktop and open a new terminal so the proxy $PROXY is used everywhere."
