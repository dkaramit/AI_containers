#!/usr/bin/env bash
# Starts the llama.cpp server and the OpenCode container together, from one settings file.
# With --no-llama it starts only the OpenCode container (no settings file).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LLAMA_DIR="${LLAMA_DIR:-$HERE/llama_cpp}"
OPENCODE_DIR="${OPENCODE_DIR:-$HERE/opencode}"
LLAMA_CONTAINER="llama"

usage() {
  cat <<'EOF'
Usage: bash launch_ai.sh SETTINGS_FILE [options] [-- command]
       bash launch_ai.sh --no-llama [options] [-- command]
       bash launch_ai.sh --stop

Does two things, in this order:
  1. starts the llama.cpp server and waits until it answers;
  2. starts the OpenCode container on the same private network. Without a
     command it starts a bash shell there; "-- opencode" starts OpenCode.
When you leave the container, the llama.cpp server is stopped too.
With --no-llama it does only step 2 (see OPTIONS).

SETTINGS_FILE is required, except with --no-llama (then none is allowed).
It is the llama.cpp settings file (see llama_cpp/settings.ini, made by
llama_cpp/make_settings.sh): one section per model, and a [*] section with
the settings shared by all of them (context size, GPU layers, threads...).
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
  --no-llama        start only OpenCode, without llama.cpp. llama.cpp is not
                    started, not waited for and not stopped; a llama
                    container that already runs is left alone. OpenCode gets
                    no llama.cpp models (opencode.json is a plain copy of
                    default_opencode.json). A settings file, --cpu or --port
                    is refused with it. --models-dir, --project and
                    -- command work as usual. The models folder is still
                    shown at /cache, so it must exist.
  -- command...     run this command in the OpenCode container instead of
                    a bash shell, for example:  -- opencode
                    Words after -- are never taken as options, even ones
                    that look like options (such as --rebuild).

EXAMPLES
  bash launch_ai.sh llama_cpp/settings.ini
  bash launch_ai.sh llama_cpp/fast.ini --project ~/work/my-code
  bash launch_ai.sh llama_cpp/settings.ini -- opencode
  bash launch_ai.sh --no-llama --project ~/work/my-code -- opencode
  bash launch_ai.sh --stop

NOTES
  default_opencode.json (in the opencode folder) is NOT made by this script. Edit it
  yourself. It is used to make opencode.json, which also includes the llama models
  (not with --no-llama).
  The llama.cpp image must already be on this computer (not needed with
  --no-llama): this script does not download it. setup.sh downloads it
  (step 3), or run:
    bash llama_cpp/launch_llama.sh --rebuild    (add --cpu for the CPU image)
  If it is missing, the start stops and shows that command, with the full
  path of launch_llama.sh.
  A start that stops before the old llama container is replaced (for
  example: image, settings file or models folder missing) does not touch a
  llama container that is already running (also one you started with
  llama_cpp/launch_llama.sh). If starting the new container fails, the old
  one is already removed, and a new container, if one was made, is removed
  too.
  When you leave OpenCode (or press Ctrl+C), the llama container this run
  started is stopped and removed.
  The two helper scripts have their own help:
    bash llama_cpp/launch_llama.sh --help
    bash opencode/launch_opencode.sh --help
EOF
}

SETTINGS_FILE=""
LLAMA_ARGS=()
MODELS_DIR_ARG=""
CMD=()
NO_LLAMA_OPT=0   # 1 = --no-llama was given
CPU_GIVEN=0      # 1 = --cpu was given (refused with --no-llama)
PORT_GIVEN=0     # 1 = --port was given (refused with --no-llama)

need() { [ "$#" -ge 2 ] || { echo "Option $1 needs a value."; exit 1; }; }

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)    usage; exit 0 ;;
    --stop|--stop-llama)
      exec bash "$LLAMA_DIR/launch_llama.sh" --stop ;;
    --project)    need "$@"; export PROJECT="$2"; shift 2 ;;
    --models-dir) need "$@"; MODELS_DIR_ARG="$2"; LLAMA_ARGS+=(--models-dir "$2"); shift 2 ;;
    --port)       need "$@"; export PORT="$2"; PORT_GIVEN=1; shift 2 ;;
    --cpu)        export LLAMA_CPU=1; CPU_GIVEN=1; shift ;;
    --no-llama)   NO_LLAMA_OPT=1; shift ;;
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

# The models folder, chosen as launch_llama.sh does: the option, else
# LLAMA_CACHE, else the default. OpenCode gets it too (read-only, at /cache).
MODELS_DIR="${MODELS_DIR_ARG:-${LLAMA_CACHE:-$HOME/.cache/llama.cpp}}"

# --no-llama: start only OpenCode. llama.cpp is not started, not waited for
# and not stopped (no trap), so a running llama container is left alone.
if [ "$NO_LLAMA_OPT" = 1 ]; then
  if [ -n "$SETTINGS_FILE" ] || [ "$CPU_GIVEN" = 1 ] || [ "$PORT_GIVEN" = 1 ]; then
    echo "--no-llama starts only OpenCode, without llama.cpp, so it takes no"
    echo "settings file, no --cpu and no --port."
    if [ -n "$SETTINGS_FILE" ]; then
      echo "Remove the settings file ($SETTINGS_FILE), or remove --no-llama."
    fi
    exit 1
  fi
  for f in "$OPENCODE_DIR/launch_opencode.sh" \
           "$OPENCODE_DIR/default_opencode.json"; do
    if [ ! -f "$f" ]; then
      echo "Not found: $f"
      echo "(OPENCODE_DIR can point to the opencode folder.)"
      exit 1
    fi
  done
  echo
  echo "== OpenCode (without llama.cpp) =="
  # Both go through settings, not options. The -- tells launch_opencode.sh
  # that everything after it is the command, so a command word such as
  # --rebuild is not taken as one of its options (nothing after --: a bash
  # shell). launch_opencode.sh stops with "Models folder not found: DIR" if
  # MODELS_DIR does not exist.
  MODELS_DIR="$MODELS_DIR" NO_LLAMA=1 bash "$OPENCODE_DIR/launch_opencode.sh" -- ${CMD[@]+"${CMD[@]}"}
  exit 0
fi

if [ -z "$SETTINGS_FILE" ]; then
  echo "A settings file is required."
  echo "Usage: bash launch_ai.sh SETTINGS_FILE [options] [-- command]   (see --help)"
  echo "   or: bash launch_ai.sh --no-llama [options] [-- command]   (only OpenCode)"
  exit 1
fi
if [ ! -f "$SETTINGS_FILE" ]; then
  echo "Settings file not found: $SETTINGS_FILE"
  exit 1
fi
SETTINGS_FILE="$(realpath "$SETTINGS_FILE")"
export PORT="${PORT:-9931}"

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
# Prints the ID of the llama container, or nothing if there is none.
llama_id() {
  podman container inspect -f '{{.Id}}' "$LLAMA_CONTAINER" 2>/dev/null || true
}

# The llama container that runs before this start (empty if none). It is left
# alone if the start fails before launch_llama.sh replaces it.
OLD_LLAMA_ID="$(llama_id)"

# Runs when this script ends (also on Ctrl+C). It stops the llama container
# only if this run made it: a llama container exists and its ID is not the
# one recorded above.
stop_new_llama() {
  local now_id
  now_id="$(llama_id)"
  if [ -n "$now_id" ] && [ "$now_id" != "$OLD_LLAMA_ID" ]; then
    echo "Stopping the llama container..." || true
    bash "$LLAMA_DIR/launch_llama.sh" --stop > /dev/null 2>&1 || true
  fi
}
trap stop_new_llama EXIT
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
# The models folder goes through the setting MODELS_DIR, not an option. The --
# tells launch_opencode.sh that everything after it is the command, so a
# command word such as --rebuild is not taken as one of its options (nothing
# after --: a bash shell).
MODELS_DIR="$MODELS_DIR" bash "$OPENCODE_DIR/launch_opencode.sh" -- ${CMD[@]+"${CMD[@]}"}