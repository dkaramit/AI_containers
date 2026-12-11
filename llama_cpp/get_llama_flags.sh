#!/usr/bin/env bash
# Shows the options each llama.cpp model is really started with.
# For every model: loads it with a tiny request, reads the options from the
# server log, shows the GPU memory, then unloads it.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: bash get_llama_flags.sh [--no-load] [--keep] [-h | --help]

Shows, for every model the server knows, the options it was started with
(context, GPU layers, CPU MOE, threads and all the others), plus GPU memory.

  --no-load   do not load anything: only show models already started since
              the container began
  --keep      do not unload each model after checking it

Settings (write them before the command):
  PORT   port of the server        [9931]
  NAME   name of the container     [llama]

The container must be running (start it with: bash launch_llama.sh settings.ini).
Loading every model one after the other can take several minutes.
EOF
}

PORT="${PORT:-9931}"
NAME="${NAME:-llama}"
MODE_LOAD=1
KEEP=0

for a in "$@"; do
  case "$a" in
    -h|--help) usage; exit 0 ;;
    --no-load) MODE_LOAD=0 ;;
    --keep) KEEP=1 ;;
    *) echo "Unknown option: $a"; echo; usage; exit 1 ;;
  esac
done

if [ "$(podman inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || echo false)" != "true" ]; then
  echo "The container '$NAME' is not running. Start it with: bash launch_llama.sh"
  exit 1
fi

command -v python3 > /dev/null || { echo "python3 is needed for this script."; exit 1; }

PORT="$PORT" NAME="$NAME" MODE_LOAD="$MODE_LOAD" KEEP="$KEEP" python3 - <<'PY'
import json, os, re, subprocess, sys, time, urllib.request

PORT = os.environ["PORT"]
NAME = os.environ["NAME"]
LOAD = os.environ["MODE_LOAD"] == "1"
KEEP = os.environ["KEEP"] == "1"
BASE = f"http://localhost:{PORT}"
HIDDEN = {"--host", "--port", "--log-colors", "--alias"}
FLAG = re.compile(r"^-{1,2}[A-Za-z]")


def http(path, body=None, timeout=30):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(BASE + path, data=data,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        text = r.read().decode()
        return json.loads(text) if text else None


def gpu_memory():
    try:
        out = subprocess.run(
            ["nvidia-smi", "--query-gpu=memory.used", "--format=csv,noheader,nounits"],
            capture_output=True, text=True, check=True).stdout.split()
        return [int(x) for x in out]
    except Exception:
        return None


def read_args():
    """Reads the log and returns the latest start options of each model."""
    log = subprocess.run(["podman", "logs", NAME], stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, text=True)
    result, name, collecting, args = {}, None, False, []
    for ln in log.stdout.splitlines():
        m = re.search(r"spawning server instance with name=(.+?) on port", ln)
        if m:
            if collecting and name:
                result[name] = args
            name, collecting, args = m.group(1), False, []
            continue
        if "spawning server instance with args:" in ln:
            collecting, args = True, []
            continue
        if collecting:
            m = re.search(r"\bload:\s{3}(\S.*)$", ln)
            if m:
                args.append(m.group(1).strip())
            else:
                if name:
                    result[name] = args
                collecting = False
    if collecting and name:
        result[name] = args
    return result


def pairs(args):
    out, i = [], 0
    while i < len(args):
        a = args[i]
        if FLAG.match(a) and i + 1 < len(args) and not FLAG.match(args[i + 1]):
            out.append((a, args[i + 1]))
            i += 2
        else:
            out.append((a, ""))
            i += 1
    return out


def pick(pl, names):
    for f, v in pl:
        if f in names:
            return v or "on"
    return "-"


try:
    models = [m["id"] for m in http("/v1/models")["data"]]
except Exception as e:
    print(f"Cannot reach the server at {BASE}: {e}")
    sys.exit(1)

if not models:
    print("The server lists no models.")
    sys.exit(1)

rows = []
for model in models:
    print(f"\n=== {model}")
    before = gpu_memory()
    status = "not loaded by this script"
    if LOAD:
        print("Loading it with a tiny request (this can take a while)...")
        try:
            http("/v1/chat/completions",
                 {"model": model, "max_tokens": 1,
                  "messages": [{"role": "user", "content": "Hi"}]}, timeout=900)
            status = "loaded OK"
        except Exception as e:
            status = f"FAILED to load or answer ({e}). See: podman logs {NAME}"
        time.sleep(2)
    mem = gpu_memory()
    print("Status:", status)
    if mem:
        line = f"GPU memory used (MiB), per card: {', '.join(map(str, mem))} (total {sum(mem)})"
        if LOAD and before:
            line += f", change from before: {sum(mem) - sum(before):+d}"
        print(line)

    args = read_args().get(model)
    if args is None:
        print("No start record in the log: this model has not been started since the container began.")
        rows.append((model, "-", "-", "-", "-"))
    else:
        pl = [(f, v) for f, v in pairs(args) if f.startswith("-") and f not in HIDDEN]
        print("Options it was started with:")
        for f, v in pl:
            print(f"  {f} {v}".rstrip())
        rows.append((model,
                     pick(pl, ("--ctx-size", "-c")),
                     pick(pl, ("--n-gpu-layers", "-ngl")),
                     pick(pl, ("--n-cpu-moe",)),
                     pick(pl, ("--threads", "-t"))))

    if LOAD and not KEEP:
        try:
            http("/models/unload", {"model": model}, timeout=120)
            time.sleep(3)
        except Exception:
            print("(could not unload it automatically)")

print('\n=== Summary ("-" = not set, so the llama.cpp default applies)')
w = max(len(r[0]) for r in rows)
print(f"{'model':<{w}}  {'context':>8}  {'gpu layers':>10}  {'cpu moe':>8}  {'threads':>8}")
for r in rows:
    print(f"{r[0]:<{w}}  {r[1]:>8}  {r[2]:>10}  {r[3]:>8}  {r[4]:>8}")
PY