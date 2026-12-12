#!/usr/bin/env bash
# Starts the llama.cpp server in a container on the private network "aibox".
# All model settings come from one settings file (see settings.ini, made by
# make_settings.sh).
# Safe to run more than once: it replaces the old container.
# A normal start never downloads the llama.cpp image: if the image is not on
# this computer, the script stops before it changes anything and shows the
# --rebuild command that downloads it.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: bash launch_llama.sh SETTINGS_FILE [--models-dir DIR] [--cpu] [--no-browser]
       bash launch_llama.sh --rebuild [--cpu]
       bash launch_llama.sh --stop
       bash launch_llama.sh -h | --help

Starts the llama.cpp server in a container on the private network "aibox".

SETTINGS_FILE is a llama.cpp preset file (see settings.ini, made by
make_settings.sh): one section per model, and a [*] section for the
settings every model shares. Context size, GPU layers, threads and
everything else are set there, and nowhere else.
Put "flash-attn = on" in the [*] section: this script does not pass it.

Options:
  --models-dir DIR  folder that holds the models. It is mounted read-only.
                    [default: $LLAMA_CACHE, else ~/.cache/llama.cpp]
  --cpu             run llama.cpp on the processor only, no GPU
  --rebuild         download the newest llama.cpp image, then exit
                    (with --cpu: the CPU image). The image is not
                    downloaded by a normal start: if it is missing, the
                    script stops and shows this command.
  --stop            stop and remove the llama container, then exit.
  --no-browser      do not open the web page in the browser. By default it
                    opens by itself as soon as the server answers (this
                    script does not wait for it: it returns at once).
  -h, --help        show this text

Variables (write them before the command):
  PORT         port of the server and the web page    [9931]
  LLAMA_CACHE  same as --models-dir (the option wins)
  NO_BROWSER=1 same as --no-browser
  LLAMA_CPU=1  CPU-only mode

Examples:
  bash launch_llama.sh settings.ini
  bash launch_llama.sh settings.ini --models-dir /data/models
  bash launch_llama.sh --stop
EOF
}

# Full path of this script, shown in the message when the image is missing.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SELF="$HERE/$(basename "${BASH_SOURCE[0]}")"

NETWORK="aibox"
NAME="llama"

ACTION="run"
SETTINGS=""
MODELS_DIR=""
OPEN_BROWSER=1
if [ "${NO_BROWSER:-0}" = 1 ]; then OPEN_BROWSER=0; fi


# CPU=0: the GPU image of llama.cpp; CPU=1: the CPU image (downloaded only by --rebuild)
CPU=0
if [ "${LLAMA_CPU:-0}" = 1 ]; then CPU=1; fi


# --rebuild sets REBUILD=1: download the newest llama.cpp image, then exit.
# (REBUILD cannot be set from outside: this line always starts it at 0.)
REBUILD=0


#Option loop
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)    usage; exit 0 ;;
    --stop)       ACTION="stop"; shift ;;
    --no-browser) OPEN_BROWSER=0; shift ;;
    --cpu)        CPU=1; shift ;;
    --rebuild)    REBUILD=1; shift ;;
    --models-dir)
      if [ "$#" -lt 2 ]; then echo "--models-dir needs a folder."; exit 1; fi
      MODELS_DIR="$2"; shift 2 ;;
    -*)           echo "Unknown option: $1"; echo; usage; exit 1 ;;
    *)
      if [ -n "$SETTINGS" ]; then
        echo "Only one settings file is allowed (got $SETTINGS and $1)."
        exit 1
      fi
      SETTINGS="$1"; shift ;;
  esac
done

#stop llama if --stop is passed
if [ "$ACTION" = "stop" ]; then
  if podman container exists "$NAME"; then
    podman rm -f "$NAME" > /dev/null
    echo "The $NAME container is stopped and removed."
  else
    echo "There is no $NAME container."
  fi
  exit 0
fi

# choose the image (--rebuild downloads it; a normal start only uses it)
if [ "$CPU" = 1 ]; then
  IMAGE="ghcr.io/ggml-org/llama.cpp:server"
else
  IMAGE="ghcr.io/ggml-org/llama.cpp:server-cuda"
fi

#download/update IMAGE if --rebuild is passed
if [ "$REBUILD" = 1 ]; then
  echo "== Downloading the newest $IMAGE =="
  podman pull "$IMAGE"
  podman image prune -f > /dev/null
  echo "Image updated. Start llama.cpp again without --rebuild."
  exit 0
fi

if [ "$ACTION" = "run" ] && [ -z "$SETTINGS" ]; then
  echo "A settings file is required."
  echo; usage; exit 1
fi

if [ -n "$SETTINGS" ] && [ ! -f "$SETTINGS" ]; then
  echo "Settings file not found: $SETTINGS"
  exit 1
fi

MODELS_DIR="${MODELS_DIR:-${LLAMA_CACHE:-$HOME/.cache/llama.cpp}}"
if [ ! -d "$MODELS_DIR" ]; then
  echo "Models folder not found: $MODELS_DIR"
  echo "Use --models-dir, or set LLAMA_CACHE, to the folder that holds your models."
  exit 1
fi
MODELS_DIR="$(realpath "$MODELS_DIR")"


SETTINGS_FILE="$(realpath "$SETTINGS")"
PORT="${PORT:-9931}"

# Never download the image here: "podman run" would download a missing image
# by itself. If the image is not on this computer (or podman cannot check),
# stop now, before the network is made or the old container is removed.
if ! podman image exists "$IMAGE"; then
  if [ "$CPU" = 1 ]; then
    KIND="CPU"; CPU_FLAG=" --cpu"
  else
    KIND="GPU"; CPU_FLAG=""
  fi
  {
    echo "The llama.cpp $KIND image $IMAGE is not on this computer"
    echo "(or podman could not check it). This script does not download it."
    echo "Download it first with:"
    echo "  bash \"$SELF\" --rebuild$CPU_FLAG"
  } >&2
  exit 1
fi

echo "== Making sure the private network exists =="
podman network exists "$NETWORK" || podman network create "$NETWORK"

echo "== Replacing the old llama container, if any =="
podman rm -f "$NAME" > /dev/null 2>&1 || true

GPU_ARGS=()
if [ "$CPU" = 0 ]; then GPU_ARGS=(--device nvidia.com/gpu=all); fi



echo "== Starting llama.cpp =="
podman run -d \
  --name "$NAME" \
  --network "$NETWORK" \
  "${GPU_ARGS[@]}" \
  --security-opt=label=disable \
  -p 127.0.0.1:"$PORT":"$PORT" \
  -v "$MODELS_DIR":/cache:ro \
  -v "$SETTINGS_FILE":/presets/settings.ini:ro \
  -e LLAMA_CACHE=/cache \
  "$IMAGE" \
  --host 0.0.0.0 --port "$PORT" --jinja \
  --models-preset /presets/settings.ini > /dev/null

echo "llama.cpp container started. It may still be loading."
echo "Settings file: $SETTINGS_FILE"
echo "Models folder: $MODELS_DIR"
echo "Web interface: http://localhost:$PORT"

# Open the web page in the browser as soon as the server answers. This runs in
# the background, so the script returns at once. It gives up after about 2
# minutes, or when the container stops.
if [ "$OPEN_BROWSER" = 1 ]; then
  (
    for _ in $(seq 1 60); do
      if [ "$(podman inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || echo false)" != "true" ]; then
        exit 0
      fi
      if curl -sf -o /dev/null "http://127.0.0.1:$PORT/v1/models" 2>/dev/null; then
        xdg-open "http://localhost:$PORT" > /dev/null 2>&1 || true
        exit 0
      fi
      sleep 2
    done
  ) > /dev/null 2>&1 &
  disown
fi