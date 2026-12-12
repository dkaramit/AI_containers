#!/usr/bin/env bash
# Finds, for one context size, load settings (n-gpu-layers, n-cpu-moe) that
# work on this computer for each model in a llama.cpp settings file, and
# writes them to a NEW settings file. The input file is never changed.
# Each try starts a fresh container "llama-tune" (GPU image, never
# downloaded), loads one model with a short chat request and waits for the
# answer. If it fails, it lowers the GPU memory used by about 10% and tries
# again. The container and the temporary folder are removed at the end, also
# after Ctrl+C. It uses no internet itself and downloads nothing.
set -euo pipefail

# TODO: confirm whether setting n-gpu-layers turns off llama.cpp's automatic fit.
usage() {
  cat <<'EOF'
Usage: bash tune_settings.sh SETTINGS_FILE --ctx-size N [--models-dir DIR]
                             [--out FILE] [--only SECTION]... [--step PERCENT]
                             [--timeout SECONDS]
       bash tune_settings.sh -h | --help

Finds, for the context size N, load settings that work on this computer for
each model in SETTINGS_FILE (a llama.cpp settings file, see make_settings.sh),
and writes them to a NEW settings file. SETTINGS_FILE is never changed.

How it works:
  - It refuses while another "llama-tune" container runs (another run of
    this script).
  - It makes the network "aibox" if it is missing (as launch_llama.sh does).
  - For each model, it starts a fresh llama.cpp container "llama-tune" with
    only that model, loads the model with a short chat request and waits for
    the answer.
  - If loading fails, it removes the container, lowers the GPU memory used by
    about STEP percent and tries again:
      normal model: n-gpu-layers starts at all layers (the layer count + 1)
        and goes down by STEP% of the layers each time, down to 0.
      mixture-of-experts model: n-gpu-layers stays at all layers and
        n-cpu-moe starts at 0 and goes up by STEP% of the layers, up to all
        layers. If that still fails, n-cpu-moe stays at all layers and
        n-gpu-layers goes down as for a normal model.
  - The layer count, and whether the model is mixture-of-experts, are read
    from the .gguf file. If they cannot be read, the model is skipped
    ("layer count unknown, not tuned"). A model whose file is not a normal
    file inside the models folder is skipped too ("model file not inside
    the models folder or not a normal file, not tuned").
  - A try is OK when the server answers with HTTP 200 and at least one
    choice within SECONDS. It fails on an error answer, when the container
    stops, or when the time is up.
  - If no try works, the model "did not load at ctx-size N".
It prints one line per try and a summary table at the end.

The new file is SETTINGS_FILE with, in each tuned section that loaded:
"ctx-size = N", "n-gpu-layers = X" and, for mixture-of-experts, also
"n-cpu-moe = Y", below one comment line
"; tune_settings.sh DATE: loaded at ctx-size N". These lines replace the
active ctx-size line and the active or commented-out n-gpu-layers (and
n-cpu-moe) lines of that section. A model that did not load, or was skipped,
keeps its lines and gets one comment line that says so. An older comment
line from this script in a tuned section is replaced. All other lines and
sections stay as they are. The file is written only at the end, after all
tries; if you stop the script with Ctrl+C, nothing is written.

Options:
  --ctx-size N       context size in tokens to tune for (required)
  --models-dir DIR   folder that holds the models. It is mounted read-only.
                     [default: $LLAMA_CACHE, else ~/.cache/llama.cpp]
  --out FILE         the new settings file. If it exists, it is first copied
                     to FILE.bak (an older .bak is replaced). Neither FILE
                     nor FILE.bak can be SETTINGS_FILE. If FILE.bak is a
                     link (symbolic link), the script refuses.
                     [default: SETTINGS_FILE without .ini, plus .tuned.ini,
                     in the same folder: settings.ini -> settings.tuned.ini]
  --only SECTION     tune only this model section. Give it more than once
                     for more sections. [default: every section except [*]
                     that has a "model =" line]
  --step PERCENT     how much to lower each time, in percent of the layers
                     (1 to 100) [default: 10]
  --timeout SECONDS  time limit of one try, from the start of the container
                     to the answer [default: 600]
  -h, --help         show this text

Variables (write them before the command):
  TUNE_PORT    port of the llama-tune server, on 127.0.0.1 only    [9932]
  LLAMA_CACHE  same as --models-dir (the option wins)

Good to know:
  - It takes a while: each try loads the model again.
  - GPU only: --cpu and LLAMA_CPU=1 are refused (nothing to tune on CPU).
  - It needs the llama.cpp GPU image on this computer and never downloads it
    (get it with: bash launch_llama.sh --rebuild). It downloads no model and
    uses no internet itself.
  - The llama container must not run, so that the GPU memory is free. Stop
    it first with: bash launch_llama.sh --stop
  - The values found are for this computer, with this much free GPU memory.
  - If n-gpu-layers and n-cpu-moe are left out, llama.cpp chooses by itself
    ("fit").
  - Needs python3.

Examples:
  bash tune_settings.sh settings.ini --ctx-size 65536
  bash tune_settings.sh settings.ini --ctx-size 32768 --only ProC-3b --step 5
Then start the server with the new file, for example:
  bash launch_llama.sh settings.tuned.ini
EOF
}

# Full path of this folder, used for the launch_llama.sh commands we show.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

NETWORK="aibox"
# The normal server container. It must not run while we tune.
MAIN_NAME="llama"
# The container of each try.
NAME="llama-tune"
# The same GPU image as launch_llama.sh.
IMAGE="ghcr.io/ggml-org/llama.cpp:server-cuda"

SETTINGS=""
CTX=""
MODELS_DIR=""
OUT=""
ONLY=()
STEP=10
TIMEOUT=600
CPU=0
if [ "${LLAMA_CPU:-0}" = 1 ]; then CPU=1; fi

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --cpu)     CPU=1; shift ;;
    --ctx-size)
      if [ "$#" -lt 2 ]; then echo "--ctx-size needs a number."; exit 1; fi
      CTX="$2"; shift 2 ;;
    --models-dir)
      if [ "$#" -lt 2 ]; then echo "--models-dir needs a folder."; exit 1; fi
      MODELS_DIR="$2"; shift 2 ;;
    --out)
      if [ "$#" -lt 2 ]; then echo "--out needs a file name."; exit 1; fi
      OUT="$2"; shift 2 ;;
    --only)
      if [ "$#" -lt 2 ]; then echo "--only needs a section name."; exit 1; fi
      ONLY+=("$2"); shift 2 ;;
    --step)
      if [ "$#" -lt 2 ]; then echo "--step needs a number."; exit 1; fi
      STEP="$2"; shift 2 ;;
    --timeout)
      if [ "$#" -lt 2 ]; then echo "--timeout needs a number."; exit 1; fi
      TIMEOUT="$2"; shift 2 ;;
    -*)        echo "Unknown option: $1"; echo; usage; exit 1 ;;
    *)
      if [ -n "$SETTINGS" ]; then
        echo "Only one settings file is allowed (got $SETTINGS and $1)."
        exit 1
      fi
      SETTINGS="$1"; shift ;;
  esac
done

if [ "$CPU" = 1 ]; then
  echo "CPU mode (--cpu or LLAMA_CPU=1) is not supported: there is nothing to"
  echo "tune on the processor. This script tunes the GPU settings only."
  exit 1
fi

if [ -z "$SETTINGS" ]; then
  echo "A settings file is required."
  echo; usage; exit 1
fi
if [ ! -f "$SETTINGS" ]; then
  echo "Settings file not found: $SETTINGS"
  exit 1
fi

# A whole number above 0 (no sign, no leading 0), with at most 9 digits, so
# a huge number is refused here and not by a failing comparison below.
is_number() { [[ "$1" =~ ^[1-9][0-9]*$ ]] && [ "${#1}" -le 9 ]; }

if [ -z "$CTX" ]; then
  echo "--ctx-size N is required: the context size to tune for."
  exit 1
fi
if ! is_number "$CTX"; then
  echo "--ctx-size must be a whole number above 0 (got: $CTX)."
  exit 1
fi
if ! is_number "$STEP" || [ "$STEP" -gt 100 ]; then
  echo "--step must be a whole number from 1 to 100 (got: $STEP)."
  exit 1
fi
if ! is_number "$TIMEOUT"; then
  echo "--timeout must be a whole number of seconds above 0 (got: $TIMEOUT)."
  exit 1
fi
TUNE_PORT="${TUNE_PORT:-9932}"
if ! is_number "$TUNE_PORT" || [ "$TUNE_PORT" -gt 65535 ]; then
  echo "TUNE_PORT must be a port number from 1 to 65535 (got: $TUNE_PORT)."
  exit 1
fi

# Default output: settings.ini -> settings.tuned.ini, in the same folder.
OUT="${OUT:-${SETTINGS%.ini}.tuned.ini}"
if [ -e "$OUT" ] && [ ! -f "$OUT" ]; then
  echo "Not a normal file: $OUT"
  exit 1
fi
if [ ! -d "$(dirname "$OUT")" ]; then
  echo "Folder not found: $(dirname "$OUT")"
  exit 1
fi
SETTINGS_FILE="$(realpath "$SETTINGS")"
OUT_FILE="$(realpath -m "$OUT")"
# -ef: the same file on disk, also through a link (symbolic or hard).
if [ "$OUT_FILE" = "$SETTINGS_FILE" ] \
   || [ "$OUT_FILE" -ef "$SETTINGS_FILE" ]; then
  echo "--out cannot be the settings file itself:" \
       "this script never changes it."
  exit 1
fi
# An existing --out file is first copied to FILE.bak: that copy must not
# overwrite the settings file either.
if [ "$(realpath -m "$OUT_FILE.bak")" = "$SETTINGS_FILE" ] \
   || [ "$OUT_FILE.bak" -ef "$SETTINGS_FILE" ]; then
  echo "--out FILE.bak would be the settings file:" \
       "this script never changes it."
  exit 1
fi
# The copy to FILE.bak would be written through a link to wherever it points:
# refuse a FILE.bak that is a link.
if [ -L "$OUT_FILE.bak" ]; then
  echo "$OUT_FILE.bak is a link. This script does not write through a link."
  echo "Remove the link, or choose another --out file."
  exit 1
fi

# Same choice as launch_llama.sh: the option, else LLAMA_CACHE, else the
# default.
MODELS_DIR="${MODELS_DIR:-${LLAMA_CACHE:-$HOME/.cache/llama.cpp}}"
if [ ! -d "$MODELS_DIR" ]; then
  echo "Models folder not found: $MODELS_DIR"
  echo "Use --models-dir, or set LLAMA_CACHE, to the folder that holds" \
       "your models."
  exit 1
fi
MODELS_DIR="$(realpath "$MODELS_DIR")"

if ! command -v python3 > /dev/null; then
  echo "python3 is needed for this script."
  exit 1
fi

# Never download the image: if it is not on this computer, stop now.
if ! podman image exists "$IMAGE"; then
  {
    echo "The llama.cpp GPU image $IMAGE is not on this computer"
    echo "(or podman could not check it). This script does not download it."
    echo "Download it first with:"
    echo "  bash \"$HERE/launch_llama.sh\" --rebuild"
  } >&2
  exit 1
fi

# The GPU memory must be free: refuse while the normal server runs.
# "true" if it runs; "false" (or podman's answer) if not or if it is missing.
MAIN_RUNNING="$(podman inspect -f '{{.State.Running}}' "$MAIN_NAME" \
                2>/dev/null || echo false)"
if [ "$MAIN_RUNNING" = "true" ]; then
  echo "The $MAIN_NAME container is running. It uses the GPU memory, so the"
  echo "results would be wrong. Stop it first with:"
  echo "  bash \"$HERE/launch_llama.sh\" --stop"
  exit 1
fi

# A running llama-tune container means another run of this script.
TUNE_RUNNING="$(podman inspect -f '{{.State.Running}}' "$NAME" \
                2>/dev/null || echo false)"
if [ "$TUNE_RUNNING" = "true" ]; then
  echo "A $NAME container is running: is tune_settings.sh already running"
  echo "in another terminal? If not, remove it with: podman rm -f $NAME"
  exit 1
fi

# The temporary folder and settings file of each try. They stay empty until
# mktemp below has made the folder, so the cleanup knows what to remove.
TUNE_DIR=""
PRESET=""

# On every exit (end, error, Ctrl+C): remove the try container and the
# temporary folder. Set before the first mktemp, so nothing is left behind.
# Ctrl+C is ignored during this cleanup, so it is not stopped half-way.
# The folder is removed only if it was made: never an empty path or "/".
cleanup() {
  trap '' INT TERM
  podman rm -f "$NAME" > /dev/null 2>&1 || true
  if [ -n "${TUNE_DIR:-}" ] && [ "${TUNE_DIR:-}" != "/" ]; then
    rm -rf "${TUNE_DIR:-}"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# A private folder (mode 700: only we can enter it), so no other user can
# swap the file for a link. The settings file inside gets mode 644, so the
# container can read it, whatever user it runs as. It holds only settings,
# no secrets.
# TODO: confirm that rootless podman mounts a file from inside a 700 folder.
TUNE_DIR="$(mktemp -d)"
chmod 700 "$TUNE_DIR"
PRESET="$TUNE_DIR/settings.ini"
: > "$PRESET"
chmod 644 "$PRESET"

# --only names, one per line (a section name cannot hold a line break).
ONLY_LIST=""
if [ "${#ONLY[@]}" -gt 0 ]; then ONLY_LIST="$(printf '%s\n' "${ONLY[@]}")"; fi

# -I: Python ignores the current folder and PYTHON* variables, so a file here
# cannot replace one of its modules. The variables below still pass.
SETTINGS="$SETTINGS_FILE" OUT="$OUT_FILE" CTX="$CTX" STEP="$STEP" \
TIMEOUT="$TIMEOUT" PORT="$TUNE_PORT" MODELS_DIR="$MODELS_DIR" \
PRESET="$PRESET" NAME="$NAME" NETWORK="$NETWORK" IMAGE="$IMAGE" \
ONLY="$ONLY_LIST" HERE="$HERE" \
  python3 -I - <<'PY'
import datetime, json, math, os, re, shutil, struct, subprocess, tempfile, time
import urllib.error, urllib.request

SETTINGS = os.environ["SETTINGS"]
OUT = os.environ["OUT"]
CTX = int(os.environ["CTX"])
STEP = int(os.environ["STEP"])
TIMEOUT = int(os.environ["TIMEOUT"])
PORT = os.environ["PORT"]
MODELS_DIR = os.environ["MODELS_DIR"]
PRESET = os.environ["PRESET"]
NAME = os.environ["NAME"]
NETWORK = os.environ["NETWORK"]
IMAGE = os.environ["IMAGE"]
HERE = os.environ["HERE"]
ONLY = [s for s in os.environ["ONLY"].split("\n") if s]
TODAY = datetime.date.today().isoformat()
BASE = f"http://127.0.0.1:{PORT}"
TAG = "; tune_settings.sh "   # start of the comment lines this script writes
MAX_ANSWER = 1 << 20   # read at most 1 MB of any server answer


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """Refuses HTTP redirects: an answer that sends us to another address
    becomes an error (HTTPError) and is never followed."""
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


# No proxy: the requests go only to the container on this computer.
# No redirects: they could lead away from it.
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                     NoRedirect())


def say(text=""):
    print(text, flush=True)


def strip_comment(value):
    """Drops a comment after a value: "999 ; all layers" becomes "999"."""
    return re.split(r"\s[;#]", value)[0].strip()


def is_header(line):
    s = line.strip()
    return (s.startswith("[") and s.endswith("]")
            and not s.startswith((";", "#")))


def active(line, key):
    """True for an active "key = ..." line."""
    return re.match(rf"\s*{re.escape(key)}\s*=", line) is not None


def commented(line, key):
    """True for a commented-out "; key = ..." line."""
    return re.match(rf"\s*[;#]\s*{re.escape(key)}\s*=", line) is not None


# ---- 1. Read the settings file (simple line parsing, as make_settings.sh).
try:
    with open(SETTINGS, encoding="utf-8") as f:
        text = f.read()
except (OSError, UnicodeDecodeError) as e:
    say(f"Cannot read {SETTINGS} ({e}). Nothing was written.")
    raise SystemExit(1)
lines = text.split("\n")

# Each section: name -> (index of its [header] line, index after its last line)
sections = {}
order = []
current = None
for i, line in enumerate(lines):
    if is_header(line):
        if current is not None:
            sections[current] = (sections[current][0], i)
        current = line.strip()[1:-1].strip()
        if current in sections:
            say(f"The section [{current}] appears twice in {SETTINGS}. "
                "Nothing was written.")
            raise SystemExit(1)
        sections[current] = (i, len(lines))
        order.append(current)

# Model sections: every section except [*] with an active "model =" line.
model_path = {}
for name in order:
    if name == "*":
        continue
    start, end = sections[name]
    for line in lines[start + 1:end]:
        if active(line, "model"):
            model_path[name] = strip_comment(line.split("=", 1)[1])
            break

if ONLY:
    bad = [s for s in ONLY if s not in model_path]
    if bad:
        say("Not a model section of the settings file: "
            + ", ".join(f"[{s}]" for s in bad))
        say("Model sections: " + ", ".join(f"[{s}]" for s in model_path))
        raise SystemExit(1)
    todo = [n for n in order if n in ONLY]
else:
    todo = [n for n in order if n in model_path]
if not todo:
    say(f"No model section (with a \"model =\" line) in {SETTINGS}.")
    raise SystemExit(1)

star = []
if "*" in sections:
    start, end = sections["*"]
    star = lines[start:end]


# ---- 2. Read the layer count from the .gguf header.
# GGUF value types and their sizes in bytes (strings and arrays vary).
SIZES = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}
INTS = {0: "<B", 1: "<b", 2: "<H", 3: "<h", 4: "<I", 5: "<i",
        10: "<Q", 11: "<q"}
# Limits against broken files: a real model has far fewer keys, array
# elements and string bytes. Above a limit the layer count is "unknown".
MAX_STRING = 1 << 24       # a longer key or value means a broken file
MAX_KEYS = 100000          # more keys in the header means a broken file
MAX_ARRAY = 10000000       # more elements in one array means a broken file


def gguf_info(path):
    """Returns (block_count, expert_count) from the GGUF header, or None.
    For a split model the first part (the one in "model =") has them."""
    try:
        with open(path, "rb") as f:
            def read(n):
                b = f.read(n)
                if len(b) != n:
                    raise ValueError("the file ends too early")
                return b

            def u32():
                return struct.unpack("<I", read(4))[0]

            def u64():
                return struct.unpack("<Q", read(8))[0]

            def string():
                n = u64()
                if n > MAX_STRING:
                    raise ValueError("string too long")
                return read(n).decode("utf-8", "replace")

            def skip(t):
                if t in SIZES:
                    f.seek(SIZES[t], 1)
                elif t == 8:
                    f.seek(u64(), 1)
                elif t == 9:   # array: element type, count, elements
                    et, n = u32(), u64()
                    if n > MAX_ARRAY:   # broken file: layer count unknown
                        raise ValueError("array too long")
                    if et in SIZES:
                        f.seek(SIZES[et] * n, 1)
                    elif et == 8:
                        for _ in range(n):
                            f.seek(u64(), 1)
                    else:
                        raise ValueError("array type not handled")
                else:
                    raise ValueError("unknown value type")

            if read(4) != b"GGUF":
                return None
            if u32() < 2:   # version 1 used other sizes; not handled
                return None
            u64()           # number of tensors (not needed)
            n_keys = u64()
            if n_keys > MAX_KEYS:   # broken file: layer count unknown
                return None
            arch, values = None, {}
            for _ in range(n_keys):
                key, t = string(), u32()
                if key == "general.architecture" and t == 8:
                    arch = string()
                elif (key.endswith((".block_count", ".expert_count"))
                      and t in INTS):
                    values[key] = struct.unpack(INTS[t], read(SIZES[t]))[0]
                else:
                    skip(t)
    except (OSError, ValueError, struct.error, OverflowError):
        return None
    if not arch:
        return None
    blocks = values.get(f"{arch}.block_count")
    if not isinstance(blocks, int) or not 1 <= blocks <= 10000:
        return None
    return blocks, values.get(f"{arch}.expert_count", 0)


def host_path(path):
    """/cache/x.gguf (path in the container) -> the file on this computer."""
    if not path.startswith("/cache/"):
        return None
    return os.path.join(MODELS_DIR, path[len("/cache/"):])


def safe_model_file(path):
    """The real path of the model file, or None if it is not a normal file
    inside MODELS_DIR. Links are followed first (Hugging Face models are
    links inside the folder). This stops the script from reading files
    outside the models folder, and from waiting forever on a named pipe."""
    real = os.path.realpath(path)
    try:
        inside = os.path.commonpath([real, MODELS_DIR]) == MODELS_DIR
    except ValueError:
        inside = False
    if inside and real != MODELS_DIR and os.path.isfile(real):
        return real
    return None


def plan(layers, moe):
    """The tries, in order: a list of (n_gpu_layers, n_cpu_moe or None)."""
    step = max(1, math.ceil(layers * STEP / 100))
    # All layers = block_count + 1: llama.cpp counts the output layer as one
    # more layer, so this puts the whole model on the GPU.
    full = layers + 1
    tries = []
    if moe:
        y = 0
        while True:
            tries.append((full, y))
            if y >= layers:
                break
            y = min(y + step, layers)
        ncm, x = layers, max(full - step, 0)
    else:
        ncm, x = None, full
    while True:
        tries.append((x, ncm))
        if x == 0:
            break
        x = max(x - step, 0)
    return tries


# ---- 3. One try: a fresh container with one model section.
def section_body(name, moe):
    """The lines of the section without the keys this script sets."""
    start, end = sections[name]
    keys = ["ctx-size", "n-gpu-layers"] + (["n-cpu-moe"] if moe else [])
    return [ln for ln in lines[start + 1:end]
            if not any(active(ln, k) for k in keys)]


def write_preset(name, moe, ngl, ncm):
    out = ["version = 1", ""] + star + ["", f"[{name}]"]
    out += section_body(name, moe)
    out += [f"ctx-size = {CTX}", f"n-gpu-layers = {ngl}"]
    if ncm is not None:
        out.append(f"n-cpu-moe = {ncm}")
    with open(PRESET, "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")


def podman(*args):
    return subprocess.run(["podman", *args], stdin=subprocess.DEVNULL,
                          capture_output=True, text=True)


def remove_container():
    podman("rm", "-f", NAME)
    time.sleep(2)   # give the GPU memory a moment to be freed


def running():
    r = podman("inspect", "-f", "{{.State.Running}}", NAME)
    return r.returncode == 0 and r.stdout.strip() == "true"


def start_container():
    """Starts the container like launch_llama.sh does. Stops the whole run
    if podman cannot start it (that would fail for every try)."""
    r = podman("run", "-d", "--pull=never",
               "--name", NAME,
               "--network", NETWORK,
               "--device", "nvidia.com/gpu=all",
               "--security-opt=label=disable",
               "-p", f"127.0.0.1:{PORT}:{PORT}",
               "-v", f"{MODELS_DIR}:/cache:ro",
               "-v", f"{PRESET}:/presets/settings.ini:ro",
               "-e", "LLAMA_CACHE=/cache",
               IMAGE,
               "--host", "0.0.0.0", "--port", PORT, "--jinja",
               "--models-preset", "/presets/settings.ini")
    if r.returncode != 0:
        say(f"podman could not start the {NAME} container:")
        say("  " + (r.stderr.strip() or r.stdout.strip()))
        say("Stopped. Nothing was written.")
        raise SystemExit(1)


def http(path, body=None, timeout=5):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(BASE + path, data=data,
                                 headers={"Content-Type": "application/json"})
    with OPENER.open(req, timeout=timeout) as r:
        return r.status, r.read(MAX_ANSWER).decode("utf-8", "replace")


def short(message, limit=100):
    message = " ".join(str(message).split())
    return message if len(message) <= limit else message[:limit] + "..."


def one_try(name):
    """Starts the container and asks the model. Returns "" if it answered,
    else the reason it failed."""
    remove_container()
    start_container()
    deadline = time.monotonic() + TIMEOUT
    # Wait until the server answers at all (as launch_llama.sh does).
    while True:
        if not running():
            return "the container stopped"
        try:
            http("/v1/models")
            break
        except Exception:
            pass
        if time.monotonic() >= deadline:
            return f"the server did not answer within {TIMEOUT} s"
        time.sleep(2)
    # Ask the model: this loads it.
    left = max(1, deadline - time.monotonic())
    try:
        status, answer = http("/v1/chat/completions",
                              {"model": name, "max_tokens": 8,
                               "messages": [{"role": "user",
                                             "content": "Say OK."}]},
                              timeout=left)
    except urllib.error.HTTPError as e:
        try:
            msg = json.loads(e.read(MAX_ANSWER).decode("utf-8", "replace"))
            msg = msg.get("error", {}).get("message", "") or msg
        except Exception:
            msg = ""
        why = f"the server answered HTTP {e.code}"
        return f"{why}: {short(msg)}" if msg else why
    except TimeoutError:
        return f"no answer within {TIMEOUT} s"
    except Exception as e:
        if not running():
            return "the container stopped"
        if time.monotonic() >= deadline:
            return f"no answer within {TIMEOUT} s"
        return f"no answer ({short(e)})"
    if status != 200:
        return f"the server answered HTTP {status}"
    try:
        if json.loads(answer).get("choices"):
            return ""
    except Exception:
        pass
    return "the answer had no choice"


# ---- 4. Tune every model.
# name -> dict(state, ngl, ncm, tries, layers, moe); a skipped model also
# has "why", the reason written in its comment line.
results = {}
try:
    say("== Making sure the private network exists ==")
    if podman("network", "exists", NETWORK).returncode != 0:
        r = podman("network", "create", NETWORK)
        if r.returncode != 0:
            say(f"Cannot make the network {NETWORK}: {r.stderr.strip()}")
            say("Stopped. Nothing was written.")
            raise SystemExit(1)
    say(f"Tuning {len(todo)} model(s) for ctx-size {CTX}. "
        "Each try loads the model again; this takes a while.")
    for name in todo:
        say()
        res = {"state": "skipped", "ngl": None, "ncm": None, "tries": 0,
               "layers": None, "moe": False}
        results[name] = res
        path = host_path(model_path[name])
        if path:
            path = safe_model_file(path)
            if path is None:
                res["why"] = ("model file not inside the models folder "
                              "or not a normal file, not tuned")
                say(f"== [{name}]: model file not inside the models folder "
                    f"or not a normal file, not tuned ({model_path[name]})")
                continue
        info = gguf_info(path) if path else None
        if info is None:
            res["why"] = "layer count unknown, not tuned"
            say(f"== [{name}]: layer count unknown, not tuned "
                f"(cannot read it from {model_path[name]})")
            continue
        layers, experts = info
        moe = experts > 1
        res["layers"], res["moe"] = layers, moe
        tries = plan(layers, moe)
        kind = "mixture of experts" if moe else "normal model"
        say(f"== [{name}]: {layers} layers, {kind}; at most {len(tries)} tries")
        res["state"] = "failed"
        for n, (ngl, ncm) in enumerate(tries, 1):
            values = f"n-gpu-layers={ngl}"
            if ncm is not None:
                values += f" n-cpu-moe={ncm}"
            write_preset(name, moe, ngl, ncm)
            began = time.monotonic()
            why = one_try(name)
            secs = round(time.monotonic() - began)
            res["tries"] = n
            if not why:
                say(f"[{name}] try {n}: {values}: OK ({secs} s)")
                res.update(state="ok", ngl=ngl, ncm=ncm)
                break
            say(f"[{name}] try {n}: {values}: failed, {why} ({secs} s)")
        remove_container()
        if res["state"] != "ok":
            say(f"== [{name}] did not load at ctx-size {CTX}.")
except KeyboardInterrupt:
    say()
    say("Stopped by Ctrl+C. Nothing was written.")
    raise SystemExit(130)

# ---- 5. Summary.
say()
say(f"=== Summary (ctx-size {CTX})")
w = max(len(n) for n in todo + ["model"])
say(f"{'model':<{w}}  {'result':<14}  {'n-gpu-layers':>12}  "
    f"{'n-cpu-moe':>9}  {'tries':>5}")
LABEL = {"ok": "loaded", "failed": "did not load", "skipped": "not tuned"}
for name in todo:
    r = results[name]
    ngl = "-" if r["ngl"] is None else str(r["ngl"])
    ncm = "-" if r["ncm"] is None else str(r["ncm"])
    say(f"{name:<{w}}  {LABEL[r['state']]:<14}  {ngl:>12}  {ncm:>9}  "
        f"{r['tries']:>5}")


# ---- 6. Write the new file: the input text, changed only in tuned sections.
def new_section(name):
    start, end = sections[name]
    r = results[name]
    body = [ln for ln in lines[start + 1:end] if not ln.startswith(TAG)]
    if r["state"] != "ok":
        if r["state"] == "skipped":
            note = f"{TAG}{TODAY}: {r['why']}"
        else:
            note = f"{TAG}{TODAY}: did not load at ctx-size {CTX}"
        return [lines[start], note] + body
    keys = ["n-gpu-layers"] + (["n-cpu-moe"] if r["moe"] else [])
    block = [f"{TAG}{TODAY}: loaded at ctx-size {CTX}",
             f"ctx-size = {CTX}", f"n-gpu-layers = {r['ngl']}"]
    if r["moe"]:
        block.append(f"n-cpu-moe = {r['ncm']}")
    kept, place = [], None
    for ln in body:
        if active(ln, "ctx-size") or any(active(ln, k) or commented(ln, k)
                                         for k in keys):
            if place is None:
                place = len(kept)
            continue
        kept.append(ln)
    if place is None:
        # No such line: put the block after the last line that is not empty.
        place = len(kept)
        while place > 0 and not kept[place - 1].strip():
            place -= 1
    return [lines[start]] + kept[:place] + block + kept[place:]


out = list(lines)
# From the last section to the first, so the line numbers stay right.
for name in sorted(todo, key=lambda n: sections[n][0], reverse=True):
    start, end = sections[name]
    out[start:end] = new_section(name)

say()
# Write to a temporary file in the same folder, then put it in place of OUT
# in one step (os.replace). So a write error never leaves half a file in OUT;
# the temporary file is removed on any error.
tmp = None
try:
    if os.path.exists(OUT):
        shutil.copyfile(OUT, OUT + ".bak")
        say(f"Saved a copy of the old {OUT}: {OUT}.bak")
        mode = os.stat(OUT).st_mode & 0o777   # keep the old file's mode
    else:
        umask = os.umask(0)
        os.umask(umask)
        mode = 0o666 & ~umask                 # as open(OUT, "w") would make it
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(OUT),
                               prefix="." + os.path.basename(OUT) + ".",
                               suffix=".tmp")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("\n".join(out))
    os.chmod(tmp, mode)
    os.replace(tmp, OUT)
    tmp = None
except OSError as e:
    say(f"Cannot write {OUT} ({e}).")
    raise SystemExit(1)
finally:
    if tmp is not None:
        try:
            os.remove(tmp)
        except OSError:
            pass
say(f"Wrote {OUT}")
say(f"{SETTINGS} was not changed.")
say("Start the server with it:")
say(f"  bash \"{HERE}/launch_llama.sh\" \"{OUT}\"")
PY
