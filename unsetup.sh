#!/usr/bin/env bash
# Removes the Hugging Face downloader hf that setup.sh installed: logs out of
# Hugging Face (deletes the saved token), removes ~/.local/share/hf-venv and
# the link ~/.local/bin/hf (only if it points there). Asks before it removes the LLAMA_CACHE line from
# ~/.bashrc. Your downloaded models are NOT deleted. The images, the NVIDIA
# toolkit and llama_cpp/settings.ini are not removed either.
set -euo pipefail

VENV="$HOME/.local/share/hf-venv"

if [ -x "$VENV/bin/hf" ]; then
  "$VENV/bin/hf" auth logout || true         # deletes the saved Hugging Face token
fi
rm -rf "$VENV"
if [ "$(readlink ~/.local/bin/hf 2>/dev/null || true)" = "$VENV/bin/hf" ]; then
  rm ~/.local/bin/hf
fi

read -r -p "Also remove the LLAMA_CACHE line from ~/.bashrc? The launch scripts use it [y/N]: " ANSWER || ANSWER=""
if [[ "$ANSWER" == [Yy]* ]]; then
  sed -i.bak '/^export LLAMA_CACHE=/d' ~/.bashrc    # old copy: ~/.bashrc.bak
fi
echo "Done. The models in your models folder are still there."