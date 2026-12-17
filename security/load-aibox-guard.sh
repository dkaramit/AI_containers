#!/usr/bin/env bash
  set -euo pipefail

  # The IPv4 subnet of aibox (one per line, the first one without ":")


  subnet=$(podman network inspect aibox \
             --format '{{range .Subnets}}{{.Subnet}}{{"\n"}}{{end}}' \
           | grep -v ':' | head -n 1 || true)
 
  if [ -z "$subnet" ]; then
    echo "No IPv4 subnet found for aibox. Is the network there and a container running?" >&2
    exit 1
  fi
#   echo "aibox subnet: $subnet"


  rules="table inet aibox_guard {
    chain forward {
      type filter hook forward priority 0; policy accept;
      ct state established,related accept
      ip daddr $subnet accept
      ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 } drop
      ip6 daddr { fc00::/7, fe80::/10 } drop
    }
  }"



echo "$rules"