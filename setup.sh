#!/usr/bin/env bash
# First-time setup in one run. It calls the other scripts of this folder:
#   Requirements check (see check_requirements): it looks for the programs
#      that setup and the scripts it runs need (and, without --cpu, the ones
#      the NVIDIA step needs). If any is missing, it lists all of them and
#      stops before the question below, so nothing is asked or changed.
#   0. If MODELS_DIR already exists: it stops at once, without a question,
#      if the folder cannot be read, or if there is no terminal to answer
#      (piped answers are not accepted). Otherwise it warns that the
#      containers will be able to read everything in it (read-only), and
#      that the OpenCode container can reach the network, and asks whether
#      to use it [y/N]. Any answer not starting with y or Y stops setup
#      before anything is changed.
#   1. nvidia-toolkit/install.sh (GPU access for Podman; uses sudo). Skipped with --cpu.
#   2. makes the empty folders that OpenCode mounts (in opencode/) if missing,
#      makes opencode/mac_address with a random address if missing or empty,
#      makes MODELS_DIR, installs hf in its own environment, sets LLAMA_CACHE
#      in ~/.bashrc. Downloads a model only if REPOSITORY is given; without
#      REPOSITORY nothing is downloaded.
#   3. llama_cpp/launch_llama.sh --rebuild (with --cpu: the CPU image).
#   4. opencode/launch_opencode.sh --rebuild (builds the OpenCode image and
#      downloads the Wolfram image, about 9 GB).
#   5. llama_cpp/make_settings.sh --write (makes llama_cpp/settings.ini, or adds
#      the new models to it). Only if MODELS_DIR has a model (.gguf file);
#      otherwise skipped, and setup prints how to add a model later.
# Stops at the first error.
# Usage: bash setup.sh MODELS_DIR [REPOSITORY [PATTERN]] [--cpu]
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
Usage: bash setup.sh MODELS_DIR [REPOSITORY [PATTERN]] [--cpu]
       bash setup.sh -h | --help

Does the whole first-time setup, in this order. It stops at the first error.
  First, setup checks that the programs it needs are installed: podman,
  python3 with its venv module, realpath, od, tr, find and sed, and
  without --cpu also nvidia-smi, sudo and apt-get (step 1 needs them). If
  any is missing, it lists all missing ones and stops before anything is
  asked or changed. It does not check the internet connection, which is
  also needed.
  Next, if MODELS_DIR already exists: setup stops at once, without a
  question and before anything is changed, if the folder cannot be read,
  or if there is no terminal to answer (piped or redirected input, such as
  "echo y | bash setup.sh DIR", is not accepted); it then prints only why
  it stopped. Otherwise it says that the folder exists (and whether it is
  empty or how many .gguf files it holds). It warns that launch_ai.sh and
  llama_cpp/launch_llama.sh will show this folder read-only to the
  containers, at /cache, when no --models-dir is given (llama.cpp, and
  with launch_ai.sh also OpenCode, where the AI agent works), so they can
  read everything in it, not only the models. The OpenCode container can
  reach the network, so do not use a folder that holds anything private.
  Then it asks if you want to use it as the models folder [y/N]. Only an
  answer starting with y or Y goes on. Any other answer, or an empty
  answer, stops setup before anything is changed.
  1. Lets Podman containers use the NVIDIA cards (nvidia-toolkit/install.sh).
     It uses sudo, so it asks for your password. It stops if nvidia-smi
     fails. Skipped with --cpu.
  2. Makes the empty folders that OpenCode mounts (in opencode/) if missing.
     Makes opencode/mac_address (a MAC address for the OpenCode container)
     with a random address if it is missing or empty. A file that has an
     address is never changed.
     Makes MODELS_DIR if missing, installs the Hugging Face downloader hf
     (in ~/.local/share/hf-venv, with a link in ~/.local/bin), writes
     LLAMA_CACHE=MODELS_DIR in ~/.bashrc (in place of an older LLAMA_CACHE
     line; the old file is saved as ~/.bashrc.bak). Only if REPOSITORY is
     given, it downloads a model from it into MODELS_DIR. Without
     REPOSITORY nothing is downloaded.
  3. Downloads the llama.cpp image (llama_cpp/launch_llama.sh --rebuild):
     the GPU image, or with --cpu the CPU image. Then it runs
     "podman image prune -f", which removes ALL unused unnamed images on
     this computer, not only this setup's.
  4. Builds the OpenCode image localhost/agent-safe and downloads the Wolfram
     image, about 9 GB (opencode/launch_opencode.sh --rebuild). This is long
     and uses a lot of disk space. It refuses while an OpenCode container is
     running; setup then stops: leave OpenCode and run setup.sh again. On a
     second run the models folder already exists (the first run made it),
     so setup asks about it: answer y. If only the Wolfram download fails,
     it warns and goes on. Before and after the build it also runs
     "podman image prune -f" (ALL unused unnamed images on this computer)
     and removes ALL leftover build containers (status Storage), also ones
     made by hand with "buildah from". See "Update the images" in README.md.
  5. Makes the settings file llama_cpp/settings.ini from the models in
     MODELS_DIR (llama_cpp/make_settings.sh --write). If the file exists, it
     only adds the new models, after saving a copy as settings.ini.bak (an
     older settings.ini.bak is replaced). This step runs only if MODELS_DIR
     has at least one model (a .gguf file whose name does not start with
     mmproj). Otherwise it is skipped, and setup prints how to download a
     model and make the settings file later.

Arguments:
  MODELS_DIR   folder for the models (made if missing; if it exists, setup
               asks first, see above)
  REPOSITORY   Hugging Face repository of a model. If given, a model is
               downloaded from it; if not, nothing is downloaded.
  PATTERN      which files of REPOSITORY to download (used only when
               REPOSITORY is given)  [default: *IQ4_XS*.gguf]

Options (before or after the arguments):
  --cpu        no GPU: skip step 1 and download the CPU image of llama.cpp
  -h, --help   show this text

Examples:
  bash setup.sh ~/models
  bash setup.sh ~/models --cpu
  bash setup.sh ~/models unsloth/Qwen3.6-35B-A3B-GGUF "*IQ4_XS*.gguf"
  bash setup.sh ~/models REPOSITORY "*PATTERN*.gguf"

The first two examples download no model. The third downloads the
*IQ4_XS*.gguf files of unsloth/Qwen3.6-35B-A3B-GGUF.

Afterwards: run "source ~/.bashrc". If no model was downloaded, download one
and make llama_cpp/settings.ini first (setup prints the commands). Then start
with launch_ai.sh (add --cpu in CPU mode). The first start of OpenCode asks
you to activate Wolfram.
EOF
}

# Checks that the programs needed by setup.sh and by the scripts it runs or
# prepares for are installed. It only looks (command -v, and one python3
# import); it changes nothing. It collects everything that is missing, prints
# one list, and stops setup. Uses CPU: without --cpu, the programs of step 1
# (nvidia-toolkit/install.sh) are checked too.
check_requirements() {
  local missing=() item cmd hint gpu_missing=0
  # Each item is "command|hint". The hint is printed after a missing command.
  # Package names are given only for Debian/Ubuntu, where they are certain.
  local needed=(
    "podman|on Debian/Ubuntu: package podman"
    "python3|on Debian/Ubuntu: package python3"
    "realpath|on Debian/Ubuntu: package coreutils"
    "od|on Debian/Ubuntu: package coreutils"
    "tr|on Debian/Ubuntu: package coreutils"
    "find|on Debian/Ubuntu: package findutils"
    "sed|on Debian/Ubuntu: package sed"
  )
  if [ "$CPU" = 0 ]; then
    needed+=(
      "nvidia-smi|comes with the NVIDIA driver"
      "sudo|on Debian/Ubuntu: package sudo"
      "apt-get|the GPU step needs an apt-based system (Debian/Ubuntu); use --cpu otherwise"
    )
  fi
  for item in "${needed[@]}"; do
    cmd="${item%%|*}"
    hint="${item#*|}"
    if ! command -v "$cmd" > /dev/null 2>&1; then
      missing+=("$cmd ($hint)")
      case "$cmd" in
        nvidia-smi|sudo|apt-get) gpu_missing=1 ;;
      esac
    fi
  done
  # Step 2 runs "python3 -m venv", which needs the modules venv and ensurepip.
  # On Debian/Ubuntu they are missing until python3-venv is installed.
  # -I: Python ignores the current folder, so a file there cannot replace them.
  # -B: Python writes no __pycache__ files, so this check changes nothing on disk.
  if command -v python3 > /dev/null 2>&1 \
     && ! python3 -I -B -c 'import venv, ensurepip' > /dev/null 2>&1; then
    missing+=("the Python module venv (on Debian/Ubuntu: package python3-venv)")
  fi
  if [ "${#missing[@]}" -gt 0 ]; then
    {
      echo "These programs (or parts of them) are needed but were not found:"
      printf '  - %s\n' "${missing[@]}"
      if [ "$gpu_missing" = 1 ]; then
        echo "(nvidia-smi, sudo and apt-get are needed only for step 1, the NVIDIA step;"
        echo "with --cpu that step is skipped and they are not checked.)"
      fi
      echo "Setup stopped: nothing was changed. Install the missing programs and run setup.sh again."
    } >&2
    exit 1
  fi
  echo "Requirements: OK (all needed programs were found)."
}

CPU=0
POSITIONAL=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --cpu)     CPU=1; shift ;;
    -*)        echo "Unknown option: $1"; echo; usage; exit 1 ;;
    *)         POSITIONAL+=("$1"); shift ;;
  esac
done

if [ "${#POSITIONAL[@]}" -lt 1 ] || [ "${#POSITIONAL[@]}" -gt 3 ]; then
  usage
  exit 1
fi

# Before anything is asked or changed (after the help and usage errors above,
# so --help works without any of these programs).
check_requirements

# No default for REPO: without REPOSITORY no model is downloaded.
REPO="${POSITIONAL[1]:-}"
PATTERN="${POSITIONAL[2]:-*IQ4_XS*.gguf}"

# The models folder as a full path (a ~ at the start means your home folder).
# realpath -m changes nothing on disk. It is worked out here, before step 1,
# so that setup can ask about an existing folder before it changes anything.
DIR="$(realpath -m "${POSITIONAL[0]/#\~/$HOME}")"
# Ask only if DIR is an existing folder. A missing folder is made in step 2,
# without a question. (A path that exists but is not a folder: no question;
# mkdir in step 2 then fails.)
if [ -d "$DIR" ]; then
  # A folder that you cannot read (-r) or enter (-x) stops setup, without a
  # question: setup could not say what it holds.
  if [ ! -r "$DIR" ] || [ ! -x "$DIR" ]; then
    echo "Setup stopped: the models folder $DIR exists but cannot be read (check its owner and permissions). Nothing was changed." >&2
    exit 1
  fi
  # The answer must come from a person at a terminal. Piped or redirected
  # input (for example "echo y | bash setup.sh DIR") is not accepted. This is
  # checked before the lines below, so such a run prints only this message.
  if [ ! -t 0 ]; then
    echo "Setup stopped: the models folder $DIR exists and setup must ask you about it, but there is no terminal to answer (input is piped or redirected). Run setup.sh in a terminal. Nothing was changed." >&2
    exit 1
  fi
  echo "The models folder $DIR already exists."
  # Only to inform you. Subfolders that cannot be read are skipped (2>/dev/null, || true).
  if [ -z "$(find "$DIR" -mindepth 1 -print -quit 2>/dev/null || true)" ]; then
    echo "It is empty."
  else
    GGUF_COUNT="$(find "$DIR" \( -type f -o -type l \) -iname '*.gguf' -print 2>/dev/null | wc -l || true)"
    echo "It holds ${GGUF_COUNT// /} .gguf file(s) (links to them count too)."
  fi
  # What using this folder means (see the -v ...:/cache:ro lines in
  # llama_cpp/launch_llama.sh and opencode/launch_opencode.sh, and how
  # launch_ai.sh passes the folder on).
  echo "If you use it, setup writes LLAMA_CACHE=$DIR in ~/.bashrc. Then launch_ai.sh and"
  echo "llama_cpp/launch_llama.sh (without --models-dir) show this folder read-only at /cache to the"
  echo "llama.cpp container, and launch_ai.sh also to the OpenCode container, where the AI agent works."
  echo "They can read EVERYTHING in it (also subfolders and files that are not models), but not change it."
  echo "The OpenCode container can reach the network, so do not use a folder that holds anything private."
  # End of input (Ctrl+D) or a read error counts as No.
  read -r -p "Are you sure you want to use it as the models folder? [y/N]: " ANSWER || ANSWER=""
  case "$ANSWER" in
    [yY]*) ;;
    *)
      echo "Setup stopped: nothing was changed. Run setup.sh again with another MODELS_DIR, or answer y."
      exit 1
      ;;
  esac
fi

# Step 1 first, so a driver problem stops the script before the long downloads.
if [ "$CPU" = 1 ]; then
  echo "== Setup step 1 of 5: NVIDIA toolkit: skipped (--cpu) =="
else
  echo "== Setup step 1 of 5: letting Podman use the NVIDIA cards (uses sudo) =="
  bash "$HERE/nvidia-toolkit/install.sh"
fi

echo "== Setup step 2 of 5: OpenCode folders, models folder, hf, LLAMA_CACHE, model download (only with REPOSITORY) =="
# The same folders as in opencode/launch_opencode.sh; -p: no error and no change if they exist.
mkdir -p "$HERE/opencode/data" "$HERE/opencode/wolfram-license" "$HERE/opencode/wolfram-kernel" "$HERE/opencode/claude-data" "$HERE/opencode/podman-home"
# The OpenCode container's MAC address (the Wolfram license is tied to it
# and to the host name opencode). A random one is made only if the file is
# missing or empty; a file that has an address is never changed.
MAC_FILE="$HERE/opencode/mac_address"
if [ ! -s "$MAC_FILE" ]; then
  # 02 = locally administered, unicast; then 5 random bytes in lowercase hex.
  NEW_MAC="02$(od -An -N5 -tx1 /dev/urandom | tr -d ' \n' | sed 's/../:&/g')"
  printf '%s\n' "$NEW_MAC" > "$MAC_FILE"
  echo "Wrote the OpenCode container's MAC address to $MAC_FILE: $NEW_MAC"
fi
# DIR was worked out before step 1.
mkdir -p "$DIR"

# Own folder: the newest huggingface_hub would conflict with transformers in the system Python
VENV="$HOME/.local/share/hf-venv"; HF="$VENV/bin/hf"
python3 -m venv "$VENV" && "$VENV/bin/pip" install -q -U huggingface_hub
mkdir -p ~/.local/bin && ln -sf "$HF" ~/.local/bin/hf

touch ~/.bashrc; sed -i.bak '/^export LLAMA_CACHE=/d' ~/.bashrc     # old copy: ~/.bashrc.bak
echo "export LLAMA_CACHE=\"$DIR\"" >> ~/.bashrc

if [ -n "$REPO" ]; then
  "$HF" download "$REPO" --include "$PATTERN" --cache-dir "$DIR"
else
  echo "No REPOSITORY given: no model is downloaded."
fi

if [ "$CPU" = 1 ]; then
  echo "== Setup step 3 of 5: downloading the llama.cpp CPU image =="
  bash "$HERE/llama_cpp/launch_llama.sh" --rebuild --cpu
else
  echo "== Setup step 3 of 5: downloading the llama.cpp GPU image =="
  bash "$HERE/llama_cpp/launch_llama.sh" --rebuild
fi

echo "== Setup step 4 of 5: building the OpenCode image and downloading the Wolfram image (long, about 9 GB for Wolfram) =="
bash "$HERE/opencode/launch_opencode.sh" --rebuild

# Step 5 runs only if MODELS_DIR has a model, because make_settings.sh --write
# stops with an error when it finds none and there is no settings.ini yet.
# The test is close to how make_settings.sh looks for models: any .gguf file
# or link to one (Hugging Face downloads are links), in any subfolder, but not
# files whose name starts with mmproj (they get no section). Like
# make_settings.sh, find does not go into links to folders. A folder that
# cannot be read is skipped silently (2>/dev/null, || true).
HAS_MODEL="$(find "$DIR" \( -type f -o -type l \) -iname '*.gguf' ! -iname 'mmproj*' -print -quit 2>/dev/null || true)"
SETTINGS_MADE=0
if [ -n "$HAS_MODEL" ]; then
  # LLAMA_CACHE is given here because ~/.bashrc is not read again in this script.
  echo "== Setup step 5 of 5: making the settings file llama_cpp/settings.ini =="
  LLAMA_CACHE="$DIR" bash "$HERE/llama_cpp/make_settings.sh" --write
  SETTINGS_MADE=1
else
  echo "== Setup step 5 of 5: settings file: skipped (no model in $DIR) =="
  echo "To add a model later, download it, then make the settings file:"
  echo "  hf download REPOSITORY --include \"PATTERN\" --cache-dir \"$DIR\""
  echo "  bash \"$HERE/llama_cpp/make_settings.sh\" --write"
fi

CPU_FLAG=""
if [ "$CPU" = 1 ]; then CPU_FLAG=" --cpu"; fi
echo
echo "Setup done. Next:"
echo "  1. In this terminal run:  source ~/.bashrc"
N=2
if [ "$SETTINGS_MADE" = 0 ]; then
  cat <<EOF
  2. No model is in $DIR, so step 5 was skipped. launch_ai.sh cannot start
     before you download a model and make llama_cpp/settings.ini:
       hf download REPOSITORY --include "PATTERN" --cache-dir "$DIR"
       bash "$HERE/llama_cpp/make_settings.sh" --write
     For example REPOSITORY unsloth/Qwen3.6-35B-A3B-GGUF and PATTERN *IQ4_XS*.gguf.
EOF
  N=3
fi
cat <<EOF
  $N. Start llama.cpp and OpenCode, for example:
       bash "$HERE/launch_ai.sh" "$HERE/llama_cpp/settings.ini"$CPU_FLAG --project ~/my-project -- opencode
  $((N + 1)). The first start of OpenCode asks you to activate Wolfram. When that
     works, switch off its internet access:
       bash "$HERE/opencode/wolfram_no_internet.sh"
EOF
