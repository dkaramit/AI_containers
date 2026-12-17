#!/usr/bin/env bash
# Loads the firewall table aibox_guard into Podman's rootless network area
# (the private network namespace where the network aibox lives).
# It blocks the containers on aibox from reaching the home network and this
# computer, and the addresses and domains listed in blacklist.txt (next to
# this script). Traffic between containers on aibox (llama <-> opencode) and
# the rest of the internet keep working.
#
#   bash load-aibox-guard.sh          load (or reload) the rules
#   bash load-aibox-guard.sh --undo   remove the rules
#
# Settings (write them before the command):
#   BLACKLIST=FILE   another list instead of blacklist.txt next to this script
#
# The rules disappear by themselves when the last container on aibox stops
# (the network area is removed then). Needs nft installed on this computer.
# Written for rootless Podman. UNTESTED.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TABLE="aibox_guard"
BLACKLIST="${BLACKLIST:-$HERE/blacklist.txt}"

if ! command -v nft > /dev/null 2>&1; then
  echo "The command nft is missing (on Debian/Ubuntu/Mint: package nftables)." >&2
  exit 1
fi

# Run nft inside Podman's rootless network area (no sudo needed).
run_nft() { podman unshare --rootless-netns nft "$@"; }

if [ "${1:-}" = "--undo" ]; then
  echo "Removing the firewall table $TABLE (if it is there)."
  run_nft delete table inet "$TABLE" 2>/dev/null || true
  echo "Firewall table $TABLE removed."
  exit 0
fi

if [ "$#" -gt 0 ]; then
  echo "Unknown option: $1 (use no option to load the rules, or --undo)" >&2
  exit 1
fi

# The IPv4 subnet of aibox (the first one without ":")
subnet=$(podman network inspect aibox \
           --format '{{range .Subnets}}{{.Subnet}}{{"\n"}}{{end}}' \
         | grep -v ':' | head -n 1 || true)

if [ -z "$subnet" ]; then
  echo "No IPv4 subnet found for aibox. Is the network there and a container running?" >&2
  exit 1
fi

# ---- The blacklist ----
# Each line: an IPv4 address or range, an IPv6 address or range, or a domain.
# Domains are turned into addresses here, on this computer (getent).
IPV4_RE='^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$'
IPV6_RE='^[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*(/[0-9]{1,3})?$'
DOMAIN_RE='^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+\.?$'

block4=()
block6=()
if [ -f "$BLACKLIST" ]; then
  echo "Blacklist: $BLACKLIST"
  lineno=0
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line="${line%%#*}"                # drop the comment
    entry="" extra=""
    read -r entry extra <<< "$line" || true
    if [ -z "$entry" ]; then
      continue
    fi
    if [ -n "$extra" ]; then
      echo "$BLACKLIST line $lineno: one entry per line, found: $entry $extra" >&2
      exit 1
    fi
    if [[ "$entry" =~ $IPV4_RE ]]; then
      block4+=("$entry")
      echo "  $entry"
    elif [[ "$entry" =~ $IPV6_RE ]]; then
      block6+=("$entry")
      echo "  $entry"
    elif [[ "$entry" =~ $DOMAIN_RE ]]; then
      name="${entry%.}"
      # Addresses of the name, each once. "::ffff:..." are IPv4 addresses
      # written as IPv6 (getent gives them when the name has no IPv6
      # address); the IPv4 list already has them.
      mapfile -t a4 < <(getent ahostsv4 "$name" | awk '{print $1}' | sort -u || true)
      mapfile -t a6 < <(getent ahostsv6 "$name" | awk '$1 !~ /^::ffff:/ {print $1}' | sort -u || true)
      if [ "${#a4[@]}" -eq 0 ] && [ "${#a6[@]}" -eq 0 ]; then
        echo "  Warning: $name gave no address; it is NOT blocked." >&2
        continue
      fi
      echo "  $name -> ${a4[*]+${a4[*]}} ${a6[*]+${a6[*]}}"
      block4+=(${a4[@]+"${a4[@]}"})
      block6+=(${a6[@]+"${a6[@]}"})
    else
      echo "$BLACKLIST line $lineno: not an address, range or domain: $entry" >&2
      exit 1
    fi
  done < "$BLACKLIST"
else
  echo "No blacklist ($BLACKLIST not found): only the standard rules are loaded."
fi

# Remove repeated entries (nft refuses some of them in one list).
if [ "${#block4[@]}" -gt 0 ]; then
  mapfile -t block4 < <(printf '%s\n' "${block4[@]}" | sort -u)
fi
if [ "${#block6[@]}" -gt 0 ]; then
  mapfile -t block6 < <(printf '%s\n' "${block6[@]}" | sort -u)
fi

# "a, b, c" for nft
join_list() { local IFS=","; echo "$*"; }

# The two lists as nft sets. "interval" allows ranges; "auto-merge" joins
# ranges that overlap. An empty set has no "elements" line.
elements4=""
elements6=""
if [ "${#block4[@]}" -gt 0 ]; then
  elements4="elements = { $(join_list "${block4[@]}") }"
fi
if [ "${#block6[@]}" -gt 0 ]; then
  elements6="elements = { $(join_list "${block6[@]}") }"
fi

# "add" then "delete" first: loading again replaces the table instead of
# adding the same rules a second time.
#  blocked4, blocked6: the addresses from the blacklist.
#  forward: traffic from the containers to other places. Allowed: aibox
#           itself, answers to allowed traffic, and the internet. Dropped:
#           the blacklist, and private and local addresses (home network,
#           VPNs, the address that host.containers.internal points to).
#           aibox is allowed before the blacklist is checked, so the list
#           can never cut OpenCode off from llama.
#  input:   traffic to the network area itself. Allowed: DNS (port 53, the
#           aibox gateway answers container names such as "llama"). Dropped:
#           everything else from aibox.
rules="add table inet $TABLE
delete table inet $TABLE
table inet $TABLE {
  set blocked4 {
    type ipv4_addr; flags interval; auto-merge;
    $elements4
  }
  set blocked6 {
    type ipv6_addr; flags interval; auto-merge;
    $elements6
  }
  chain forward {
    type filter hook forward priority 0; policy accept;
    ct state established,related accept
    ip daddr $subnet accept
    ip daddr @blocked4 drop
    ip6 daddr @blocked6 drop
    ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 } drop
    ip6 daddr { fc00::/7, fe80::/10 } drop
  }
  chain input {
    type filter hook input priority 0; policy accept;
    ct state established,related accept
    ip saddr $subnet udp dport 53 accept
    ip saddr $subnet tcp dport 53 accept
    ip saddr $subnet drop
  }
}"

echo "aibox subnet: $subnet"
echo "These rules will be loaded into Podman's rootless network area:"
echo "$rules"
printf '%s\n' "$rules" | run_nft -f -
echo "Firewall table $TABLE loaded."
echo "Check: podman unshare --rootless-netns nft list table inet $TABLE"
echo "Undo:  bash $0 --undo"
