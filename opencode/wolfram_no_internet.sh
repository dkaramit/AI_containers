#!/usr/bin/env bash
# Turns off internet access for the Wolfram Engine in the OpenCode container.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$HERE/wolfram-kernel"
echo '$AllowInternet = False;' > "$HERE/wolfram-kernel/init.m"
echo "Done. The Wolfram Engine will not use the internet from now on."