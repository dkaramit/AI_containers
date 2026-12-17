#!/usr/bin/env bash
# Starts a bash shell (or the given command, e.g. opencode) in the agent-safe container, on the private network "aibox".
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
Usage: bash launch_opencode.sh [-h | --help] [--rebuild] [--rebuild-all] [--remove-images] [--project FOLDER] [--models-dir DIR] [--no-llama] [--] [command...]

Starts a container from the image "agent-safe" on the private network "aibox".
Without a command it starts a bash shell. To start OpenCode, give the command
opencode. The project folder is mounted at /workspace.
Put the options before the command. -- ends the options: everything after it
is the command, even words that look like options. Without --, the first word
that is not one of the options below starts the command.

Options:
  -h, --help        show help message
  --rebuild         download the newest Wolfram image, rebuild the image with
                    the newest Python packages, OpenCode, Claude Code and agy
                    (apt packages such as TeX are reused from the build
                    cache), then exit. Refuses while an OpenCode container
                    is running
  --rebuild-all     download the newest Wolfram image, rebuild everything
                    from scratch with the newest versions (long), then exit.
                    Refuses while an OpenCode container is running
  --remove-images   remove the images of this setup, then exit: the image
                    localhost/agent-safe, the Wolfram image, and the base
                    image named in the FROM line of the Containerfile
                    (now ubuntu:24.04); then "podman image prune -f", which
                    removes the cached build steps and ALL other unused
                    unnamed images on this computer, not only this setup's.
                    It does not ask: after its checks it lists the images
                    and removes them at once. If none of the named images
                    is on disk, only the prune runs. Refuses, and removes
                    nothing, if a container (running or stopped) was made
                    from one of the named images, or has the host name
                    opencode. Not with --rebuild or --rebuild-all
  --project FOLDER  folder the agent may work in (overrides PROJECT).
                    --project=FOLDER works too. (This option was called
                    --dir before; --dir now stops with an error.)
  --models-dir DIR  folder that holds the models (overrides MODELS_DIR).
                    It is shown read-only at /cache, and LLAMA_CACHE=/cache
                    is set, so llama_cpp/make_settings.sh finds it there.
                    Not this setup folder, nor a folder that contains it.
                    Without it (and without MODELS_DIR): no models folder.
  --no-llama        start without llama.cpp: make_json.py is not run, so
                    opencode.json is a plain copy of default_opencode.json,
                    without the models of llama.cpp, and there is no warning
                    when the llama container is not running
  --                end of the options: everything after it is the command
                    (nothing after it: a bash shell)

Settings (write them before the command):
  PROJECT   folder the agent may work in                 [current folder]
  MODELS_DIR  same as --models-dir (the option wins)     [none]
  NO_LLAMA=1  same as --no-llama                         [0]
  REBUILD=1 same as --rebuild (newest Wolfram image,
            newest Python packages, OpenCode, Claude
            Code and agy; apt packages from the build
            cache), then exit. Refuses while an
            OpenCode container is running                [0]
  REBUILD=all  same as --rebuild-all (newest Wolfram
            image, everything rebuilt from scratch,
            long), then exit. Refuses while an
            OpenCode container is running
  REMOVE_IMAGES=1  same as --remove-images (remove the
            images of this setup at once, without
            asking), then exit                           [0]
  NAME      name of the llama container to look for      [llama]
  OPENCODE_PODMAN_ARGS  extra options for "podman run", separated by
            spaces                                         [none]

Examples:
  bash launch_opencode.sh                       a bash shell, in the current folder
  bash launch_opencode.sh opencode              OpenCode, in the current folder
  PROJECT=~/my-project bash launch_opencode.sh
  bash launch_opencode.sh --project ~/my-project opencode
                                                OpenCode, in ~/my-project
  bash launch_opencode.sh --no-llama opencode   OpenCode, without the llama.cpp models
  bash launch_opencode.sh --models-dir ~/models bash
                                                a shell, models at /cache
  bash launch_opencode.sh --rebuild             rebuild the image and exit
  bash launch_opencode.sh --rebuild-all         rebuild everything from scratch and exit
  bash launch_opencode.sh --remove-images       remove the images of this setup and exit
  bash launch_opencode.sh opencode --help       help of opencode itself
  bash launch_opencode.sh -- opencode           OpenCode; -- ends the options

Needs build.sh, make_json.py and default_opencode.json in this folder.
opencode.json is made from default_opencode.json at each start (with
--no-llama it is only copied, and make_json.py is not run).
Creates the folders data, wolfram-license, wolfram-kernel, claude-data and
podman-home in this folder, if missing.
No sound is passed into the container (the host's sound socket is never mounted).
Wolfram: the Wolfram image (docker.io/wolframresearch/wolframengine:latest, about
9 GB) is downloaded at start if missing, and shown read-only at /opt/wolfram.
If the download fails, the container starts without Wolfram.
EOF
}

ARGS=()
DIR_ARG=""
MODELS_DIR_ARG=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)  usage; exit 0 ;;
    --rebuild)  REBUILD=1; shift ;;
    --rebuild-all) REBUILD=all; shift ;;
    --remove-images) REMOVE_IMAGES=1; shift ;;
    --project)
      if [ "$#" -lt 2 ]; then
        echo "--project needs a folder, e.g. --project ~/my-project"
        exit 1
      fi
      DIR_ARG="$2"; shift 2 ;;
    --project=*) DIR_ARG="${1#--project=}"; shift ;;
    # The old name: stop with a clear message, instead of running "--dir" as
    # the command in the container.
    --dir|--dir=*)
      echo "--dir was renamed to --project."
      exit 1 ;;
    --no-llama) NO_LLAMA=1; shift ;;
    --models-dir)
      if [ "$#" -lt 2 ]; then
        echo "--models-dir needs a folder, e.g. --models-dir ~/models"
        exit 1
      fi
      MODELS_DIR_ARG="$2"; shift 2 ;;
    --models-dir=*) MODELS_DIR_ARG="${1#--models-dir=}"; shift ;;
    # End of the options: everything after -- is the command, even words that
    # look like options (such as --rebuild). Nothing after it: a bash shell.
    --)         shift; ARGS=("$@"); break ;;
    *)          ARGS=("$@"); break ;;
  esac
done

IMAGE="localhost/agent-safe"
# Wolfram's official image; its files are shown read-only at /opt/wolfram.
WOLFRAM_IMAGE="docker.io/wolframresearch/wolframengine:latest"

AIBOX_GUARD="${AIBOX_GUARD:-$HERE/../security/load-aibox-guard.sh}"
GUARD_HOLD="aibox-guard-hold"

# --remove-images (or REMOVE_IMAGES=1) cannot be combined with a rebuild.
if [ "${REMOVE_IMAGES:-0}" = "1" ] && { [ "${REBUILD:-0}" = "1" ] || [ "${REBUILD:-0}" = "all" ]; }; then
  echo "--remove-images (REMOVE_IMAGES=1) cannot be used together with"
  echo "--rebuild or --rebuild-all (REBUILD=1 or REBUILD=all). Use one of them."
  exit 1
fi

# Build the image, then exit, if --rebuild (or REBUILD=1) is given:
# normal rebuild (apt step from the build cache).
if [ "${REBUILD:-0}" = "1" ]; then
  bash "$HERE/build.sh"
  exit 0
fi
# Full rebuild from scratch, then exit, if --rebuild-all (or REBUILD=all) is given.
if [ "${REBUILD:-0}" = "all" ]; then
  bash "$HERE/build.sh" --all
  exit 0
fi

# Remove the images of this setup, then exit, if --remove-images (or
# REMOVE_IMAGES=1) is given. It runs before the project folder checks, so it
# works from any folder. It never touches the named llama.cpp images, the
# llama.cpp containers, the network aibox, volumes, or any folder or file.
# (The prune can remove unused unnamed images of any setup, llama.cpp too.)
# It does not ask: after the checks below it lists the images and removes
# them at once.
# Order: localhost/agent-safe and the Wolfram image first, then
# "podman image prune -f" (the cached build steps are built on the base
# image, so they must go before it), then the base image.
if [ "${REMOVE_IMAGES:-0}" = "1" ]; then
  # The base image: the first word after FROM in the Containerfile (words
  # starting with "--" are skipped), for example ubuntu:24.04. Podman finds a
  # short name like that among the images on disk by itself.
  BASE_IMAGE=""
  if [ -f "$HERE/Containerfile" ]; then
    BASE_IMAGE="$(awk 'toupper($1) == "FROM" { for (i = 2; i <= NF; i++) if ($i !~ /^--/) { print $i; exit } }' "$HERE/Containerfile")" || BASE_IMAGE=""
  fi
  if [ -z "$BASE_IMAGE" ]; then
    echo "Could not read the base image from $HERE/Containerfile; it is skipped."
  fi

  # Keep only the images that are on disk.
  FOUND=()
  for img in "$IMAGE" "$WOLFRAM_IMAGE" ${BASE_IMAGE:+"$BASE_IMAGE"}; do
    if podman image exists "$img"; then
      FOUND+=("$img")
    else
      echo "Not on disk (or podman could not check), skipped: $img"
    fi
  done
  # Even when none of them is on disk, go on: the prune below can still free
  # the cached build steps.

  # Refuse if any container, running or stopped, was made from one of them.
  USED=0
  for img in ${FOUND[@]+"${FOUND[@]}"}; do
    if ! CONTAINERS="$(podman ps -a --filter "ancestor=$img" --format '{{.ID}} {{.Names}} {{.Status}}')"; then
      echo "Could not check which containers use $img (see the message above)."
      echo "Nothing was removed."
      exit 1
    fi
    if [ -n "$CONTAINERS" ]; then
      echo "These containers (running or stopped) use $img:"
      while read -r line; do
        echo "  $line"
      done <<< "$CONTAINERS"
      USED=1
    fi
  done

  # Also refuse if any container, running or stopped, has the host name
  # opencode. Every OpenCode container of this setup is started with
  # --hostname opencode. After a --rebuild, the name localhost/agent-safe moves
  # to the new image, so an old OpenCode container (which also uses the
  # Wolfram image through its image mount) is not found by the check above.
  if ! ALL_IDS="$(podman ps -a -q)"; then
    echo "Could not list the containers (see the message above)."
    echo "Nothing was removed."
    exit 1
  fi
  OPENCODE_CONTAINERS=""
  while read -r id; do
    if [ -z "$id" ]; then
      continue
    fi
    if ! INFO="$(podman container inspect --format '{{.Config.Hostname}} {{.Name}} {{.State.Status}}' "$id")"; then
      echo "Could not check the host name of container $id (see the message above)."
      echo "Nothing was removed."
      exit 1
    fi
    read -r HOST REST <<< "$INFO"
    if [ "$HOST" = "opencode" ]; then
      OPENCODE_CONTAINERS+="  $id $REST"$'\n'
    fi
  done <<< "$ALL_IDS"
  if [ -n "$OPENCODE_CONTAINERS" ]; then
    echo "These containers (running or stopped) have the host name opencode:"
    printf '%s' "$OPENCODE_CONTAINERS"
    USED=1
  fi

  if [ "$USED" = 1 ]; then
    echo "Nothing was removed. Stop and remove these containers first"
    echo "(podman stop ID, then podman rm ID), then try again."
    exit 1
  fi

  if [ "${#FOUND[@]}" -eq 0 ]; then
    echo "None of these images is on disk."
  else
    echo "These images will be removed:"
    printf '  %s\n' "${FOUND[@]}"
  fi
  echo "Then 'podman image prune -f' removes the cached build steps and ALL other"
  echo "unused unnamed images on this computer, not only this setup's."

  # If one removal fails, say so, go on, and end with exit status 1.
  FAILED=0
  for img in ${FOUND[@]+"${FOUND[@]}"}; do
    if [ "$img" = "$BASE_IMAGE" ]; then
      continue
    fi
    echo "Removing $img"
    if ! podman rmi "$img"; then
      echo "  Could not remove $img (see the message above)."
      FAILED=1
    fi
  done
  echo "Removing unused unnamed images, with the cached build steps (podman image prune -f)"
  if ! podman image prune -f; then
    echo "  Could not remove unused unnamed images (see the message above)."
    FAILED=1
  fi
  for img in ${FOUND[@]+"${FOUND[@]}"}; do
    if [ "$img" != "$BASE_IMAGE" ]; then
      continue
    fi
    echo "Removing the base image $img"
    if ! podman rmi "$img"; then
      echo "  Could not remove $img (see the message above)."
      FAILED=1
    fi
  done

  echo "The next start builds the OpenCode image again (long) and downloads the"
  echo "Wolfram image again (about 9 GB)."
  echo "Not touched: the folders data, wolfram-license, wolfram-kernel, claude-data"
  echo "and podman-home, the network aibox, the named llama.cpp images and the"
  echo "llama.cpp containers. (The prune can remove unused unnamed images of any"
  echo "setup, llama.cpp too.)"
  if [ "$FAILED" != 0 ]; then
    echo "Some images could not be removed; see the messages above."
    exit 1
  fi
  if [ "${#FOUND[@]}" -eq 0 ]; then
    echo "The unused unnamed images were removed."
  else
    echo "All listed images were removed."
  fi
  exit 0
fi

PROJECT_DIR="$(realpath -m "${DIR_ARG:-${PROJECT:-$PWD}}")"
NETWORK="aibox"
NAME="${NAME:-llama}"

if [ ! -d "$PROJECT_DIR" ]; then
  echo "Project folder not found: $PROJECT_DIR"
  exit 1
fi


# This folder holds the Wolfram license and keys and the opencode history, so
# the agent must not be given it (or a folder that contains it) as its project.
P="${PROJECT_DIR%/}/"; H="${HERE%/}/"
if [[ "$H" == "$P"* || "$P" == "$H"* ]]; then
  echo "The project folder ($PROJECT_DIR) contains, or is inside, this setup folder"
  echo "($HERE), which holds your Wolfram license and keys."
  echo "Choose the folder the agent should work in:"
  echo "  PROJECT=~/my-project bash launch_opencode.sh"
  exit 1
fi

# The models folder (optional): --models-dir, else MODELS_DIR, else none.
# It is shown read-only at /cache. The same rule as for the project folder:
# never this setup folder, nor a folder that contains it.
MODELS_DIR="${MODELS_DIR_ARG:-${MODELS_DIR:-}}"
MODELS_ARGS=()
if [ -n "$MODELS_DIR" ]; then
  if [ ! -d "$MODELS_DIR" ]; then
    echo "Models folder not found: $MODELS_DIR"
    echo "Use --models-dir, or set MODELS_DIR, to the folder that holds your models."
    exit 1
  fi
  MODELS_DIR="$(realpath "$MODELS_DIR")"
  M="${MODELS_DIR%/}/"
  if [[ "$H" == "$M"* || "$M" == "$H"* ]]; then
    echo "The models folder ($MODELS_DIR) contains, or is inside, this setup folder"
    echo "($HERE), which holds your Wolfram license and keys."
    echo "Choose the folder that holds only your models:"
    echo "  bash launch_opencode.sh --models-dir ~/models"
    exit 1
  fi
  MODELS_ARGS=(-v "$MODELS_DIR":/cache:ro -e LLAMA_CACHE=/cache)
fi


if [ ! -f "$HERE/default_opencode.json" ]; then
  echo "Missing $HERE/default_opencode.json"
  exit 1
fi

# Make opencode.json from default_opencode.json, with the models from llama.cpp
# (with --no-llama or NO_LLAMA=1: only the copy, without the llama.cpp models)
cp "$HERE/default_opencode.json" "$HERE/opencode.json"
if [ "${NO_LLAMA:-0}" = "1" ]; then
  echo "No llama.cpp (--no-llama): opencode.json is a copy of default_opencode.json, without the models of llama.cpp."
else
  python3 "$HERE/make_json.py"
fi



podman network exists "$NETWORK" || podman network create "$NETWORK"


# Build the image the first time
if ! podman image exists "$IMAGE"; then
  bash "$HERE/build.sh"
fi

# Wolfram: download its image once if missing, then show it read-only at
# /opt/wolfram (an image mount is read-only by default). If the download
# fails, start without Wolfram instead of stopping.
WOLFRAM_ARGS=()
if ! podman image exists "$WOLFRAM_IMAGE"; then
  echo "The Wolfram image is missing. Downloading it now (about 9 GB, only once):"
  echo "  $WOLFRAM_IMAGE"
  if ! podman pull "$WOLFRAM_IMAGE"; then
    echo "Warning: could not download the Wolfram image. The container starts"
    echo "without Wolfram: the commands wolfram and wolframscript will not work."
    echo "To try again later: podman pull $WOLFRAM_IMAGE"
  fi
fi
if podman image exists "$WOLFRAM_IMAGE"; then
  WOLFRAM_ARGS=(--mount "type=image,source=$WOLFRAM_IMAGE,destination=/opt/wolfram")
fi

# Warn (not stop) if the llama container is not running (no warning with
# --no-llama or NO_LLAMA=1)
if [ "${NO_LLAMA:-0}" != "1" ] && [ "$(podman inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || echo false)" != "true" ]; then
  echo "Note: the container '$NAME' is not running. Start it with: bash llama_cpp/launch_llama.sh SETTINGS_FILE"
fi

mkdir -p "$HERE/data" "$HERE/wolfram-license" "$HERE/wolfram-kernel" "$HERE/claude-data" "$HERE/podman-home"

# Extra options for podman run, if any (words separated by spaces)
read -r -a EXTRA <<< "${OPENCODE_PODMAN_ARGS:-}"

# Sound: on purpose, the host's sound socket is NOT passed into the container.
# That socket leads to the sound server, a program that runs as you on this
# computer, so it would be a way out of the container. Sound is not used.

echo "Project folder: $PROJECT_DIR  ->  /workspace in the container"
if [ -n "$MODELS_DIR" ]; then
  echo "Models folder: $MODELS_DIR  ->  /cache in the container (read-only)"
fi

# --mac-address "$MAC_ADDRESS" fixes the mac address, otherwise Wolfram thinks this is another computer.
 MAC_FILE="$HERE/mac_address"
  if [ ! -s "$MAC_FILE" ]; then
    echo "Missing or empty: $MAC_FILE (run setup.sh to create it)"
    exit 1
  fi
  MAC_ADDRESS="$(< "$MAC_FILE")"
  MAC_ADDRESS="${MAC_ADDRESS//[[:space:]]/}"
  if ! [[ "$MAC_ADDRESS" =~ ^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$ ]]; then
    echo "Not a valid MAC address in $MAC_FILE: '$MAC_ADDRESS'"
    exit 1
  fi

# Firewall: the rules live only while a container runs on aibox, so a small
# holder container keeps them alive until this script ends. If the rules
# cannot be loaded, OpenCode is not started.
podman rm -f "$GUARD_HOLD" > /dev/null 2>&1 || true
podman run -d --rm --name "$GUARD_HOLD" --network "$NETWORK" \
  --cap-drop=ALL --security-opt=no-new-privileges \
  "$IMAGE" sleep infinity > /dev/null
trap 'podman rm -f "$GUARD_HOLD" > /dev/null 2>&1 || true' EXIT
echo "== Firewall =="
if ! bash "$AIBOX_GUARD"; then
  echo "Could not load the firewall rules ($AIBOX_GUARD). OpenCode is not started."
  exit 1
fi



# if gdb has problems add(after --cap-drop=ALL)
# --cap-add=SYS_PTRACE \
podman run -it --rm \
  --hostname opencode \
  --mac-address "$MAC_ADDRESS" \
  --network "$NETWORK" \
  --security-opt=label=disable \
  --security-opt=no-new-privileges \
  --cap-drop=ALL \
  -v "$PROJECT_DIR":/workspace \
  ${MODELS_ARGS[@]+"${MODELS_ARGS[@]}"} \
  ${WOLFRAM_ARGS[@]+"${WOLFRAM_ARGS[@]}"} \
  -v "$HERE/opencode.json":/root/.config/opencode/opencode.json:ro \
  -v "$HERE/data":/root/.local/share/opencode \
  -v "$HERE/wolfram-license":/root/.WolframEngine/Licensing \
  -v "$HERE/wolfram-license":/root/.Mathematica/Licensing \
  -v "$HERE/wolfram-kernel":/root/.WolframEngine/Kernel \
  -v "$HERE/claude-data":/root/.claude-data \
  -v "$HERE/podman-home":/root \
  -e CLAUDE_CONFIG_DIR=/root/.claude-data \
  ${EXTRA[@]+"${EXTRA[@]}"} \
  -e TERM=xterm-256color -e COLORTERM=truecolor -e LANG=C.UTF-8 \
  "$IMAGE" "${ARGS[@]:-bash}"
