#!/usr/bin/env bash
# Starts the llama.cpp server and the OpenCode container together, from one settings file.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LLAMA_DIR="${LLAMA_DIR:-$HERE/llama_cpp}"
OPENCODE_DIR="${OPENCODE_DIR:-$HERE/opencode}"
LLAMA_CONTAINER="llama"

usage() {
  cat <<'EOF'
Usage: bash launch_ai.sh SETTINGS_FILE [options] [-- command]
       bash launch_ai.sh --stop

Does two things, in this order:
  1. starts the llama.cpp server and waits until it answers;
  2. starts the OpenCode container on the same private network. Without a
     command it starts a bash shell there; "-- opencode" starts OpenCode.
When you leave the container, the llama.cpp server is stopped too.

SETTINGS_FILE is required. It is the llama.cpp settings file (see
llama_cpp/settings.ini, made by llama_cpp/make_settings.sh): one section per
model, and a [*] section with the settings shared by all of them (context
size, GPU layers, threads...).
Context, GPU layers and the like are NOT options of this script: put them in
the file. Use a different file for a different setup (fast.ini, big.ini...).

OPTIONS
  -h, --help        show this text
  --stop            stop the llama.cpp server, then exit (no file needed)
  --stop-llama      another name for --stop
  --project DIR     folder the agent may work in      [the current folder]
                    (not this setup folder, nor a folder that contains it)
  --models-dir DIR  folder that holds the models      [$LLAMA_CACHE, else
                                                       ~/.cache/llama.cpp]
                    OpenCode sees it too, read-only, at /cache (with
                    LLAMA_CACHE=/cache), so llama_cpp/make_settings.sh can
                    be run there. Not the opencode folder, nor a folder
                    that contains it.
  --port N          port of the server and web page   [9931]
  --cpu             run llama.cpp on the processor only, no GPU
  -- command...     run this command in the OpenCode container instead of
                    a bash shell, for example:  -- opencode

EXAMPLES
  bash launch_ai.sh llama_cpp/settings.ini
  bash launch_ai.sh llama_cpp/fast.ini --project ~/work/my-code
  bash launch_ai.sh llama_cpp/settings.ini -- opencode
  bash launch_ai.sh --stop

NOTES
  default_opencode.json (in the opencode folder) is NOT made by this script. Edit it
  yourself. It is used to make opencode.json, which also includes the llama models.
  The two helper scripts have their own help:
    bash llama_cpp/launch_llama.sh --help
    bash opencode/launch_opencode.sh --help
EOF
}

SETTINGS_FILE=""
LLAMA_ARGS=()
MODELS_DIR_ARG=""
CMD=()

need() { [ "$#" -ge 2 ] || { echo "Option $1 needs a value."; exit 1; }; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)    usage; exit 0 ;;
    --stop|--stop-llama)
      exec bash "$LLAMA_DIR/launch_llama.sh" --stop ;;
    --project)    need "$@"; export PROJECT="$2"; shift 2 ;;
    --models-dir) need "$@"; MODELS_DIR_ARG="$2"; LLAMA_ARGS+=(--models-dir "$2"); shift 2 ;;
    --port)       need "$@"; export PORT="$2"; shift 2 ;;
    --cpu)        export LLAMA_CPU=1; shift ;;
    --)           shift; CMD=("$@"); break ;;
    -*) echo "Unknown option: $1"
        echo "(Context, GPU layers and the like are set in the settings file.)"
        echo; usage; exit 1 ;;
    *)
      if [ -z "$SETTINGS_FILE" ]; then
        SETTINGS_FILE="$1"; shift
      else
        echo "Unexpected argument: $1 (the settings file is already $SETTINGS_FILE;"
        echo "write -- before a command to run in the container)."
        exit 1
      fi ;;
  esac
done

if [ -z "$SETTINGS_FILE" ]; then
  echo "A settings file is required."
  echo "Usage: bash launch_ai.sh SETTINGS_FILE [options] [-- command]   (see --help)"
  exit 1
fi
if [ ! -f "$SETTINGS_FILE" ]; then
  echo "Settings file not found: $SETTINGS_FILE"
  exit 1
fi
SETTINGS_FILE="$(realpath "$SETTINGS_FILE")"
export PORT="${PORT:-9931}"
# The models folder, chosen as launch_llama.sh does: the option, else
# LLAMA_CACHE, else the default. OpenCode gets it too (read-only, at /cache).
MODELS_DIR="${MODELS_DIR_ARG:-${LLAMA_CACHE:-$HOME/.cache/llama.cpp}}"

for f in "$LLAMA_DIR/launch_llama.sh" \
         "$OPENCODE_DIR/launch_opencode.sh" \
         "$OPENCODE_DIR/default_opencode.json"; do
  if [ ! -f "$f" ]; then
    echo "Not found: $f"
    echo "(LLAMA_DIR and OPENCODE_DIR can point to the two folders.)"
    exit 1
  fi
done

# 1. llama.cpp (it replaces an old llama container, so the file is always applied)
echo
echo "== llama.cpp =="
# Stop llama.cpp when this script ends (also on Ctrl+C).
trap 'echo "Stopping the llama container..."; bash "$LLAMA_DIR/launch_llama.sh" --stop > /dev/null 2>&1 || true' EXIT
bash "$LLAMA_DIR/launch_llama.sh" "$SETTINGS_FILE" --no-browser ${LLAMA_ARGS[@]+"${LLAMA_ARGS[@]}"}

llama_running() {
  [ "$(podman inspect -f '{{.State.Running}}' "$LLAMA_CONTAINER" 2>/dev/null || echo false)" = "true" ]
}

llama_ready() {
  if curl -sf -o /dev/null "http://127.0.0.1:$PORT/v1/models" 2>/dev/null; then return 0; fi
  case "$(podman logs "$LLAMA_CONTAINER" 2>&1 || true)" in *listening*) return 0 ;; esac
  return 1
}

echo "Waiting for llama.cpp to answer (up to about 2 minutes)..."
ready=0
for _ in $(seq 1 60); do
  if ! llama_running; then
    echo "The llama container stopped. See: podman logs $LLAMA_CONTAINER"
    trap - EXIT                 # leave the container in place, to read its log
    exit 1
  fi
  if llama_ready; then ready=1; break; fi
  sleep 2
done
if [ "$ready" != 1 ]; then
  echo "llama.cpp did not answer in time. See: podman logs $LLAMA_CONTAINER"
  trap - EXIT
  exit 1
fi
# echo "llama.cpp is ready: http://localhost:$PORT"
# xdg-open "http://localhost:$PORT" > /dev/null 2>&1 || true


# 2. OpenCode (not "exec", so that the trap above can run afterwards)
echo
echo "== OpenCode =="
# The models folder goes through the setting MODELS_DIR, not an option, so it
# cannot be mixed up with the command after --.
MODELS_DIR="$MODELS_DIR" bash "$OPENCODE_DIR/launch_opencode.sh" ${CMD[@]+"${CMD[@]}"}