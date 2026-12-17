#!/usr/bin/env bash
# Loads the firewall table aibox_guard into Podman's rootless network area
# (the private network namespace where the network aibox lives).
# It blocks the containers on aibox from reaching the home network and this
# computer. Traffic between containers on aibox (llama <-> opencode) and the
# internet keep working.
#
#   bash load-aibox-guard.sh          load (or reload) the rules
#   bash load-aibox-guard.sh --undo   remove the rules
#
# The rules disappear by themselves when the last container on aibox stops
# (the network area is removed then). Needs nft installed on this computer.
# Written for rootless Podman. UNTESTED.
set -euo pipefail

TABLE="aibox_guard"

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

# "add" then "delete" first: loading again replaces the table instead of
# adding the same rules a second time.
#  forward: traffic from the containers to other places. Allowed: aibox
#           itself, answers to allowed traffic, and the internet. Dropped:
#           private and local addresses (home network, VPNs, the address
#           that host.containers.internal points to).
#  input:   traffic to the network area itself. Allowed: DNS (port 53, the
#           aibox gateway answers container names such as "llama"). Dropped:
#           everything else from aibox.
rules="add table inet $TABLE
delete table inet $TABLE
table inet $TABLE {
  chain forward {
    type filter hook forward priority 0; policy accept;
    ct state established,related accept
    ip daddr $subnet accept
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
