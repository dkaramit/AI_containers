#!/usr/bin/env python3
"""Puts the models of the running llama.cpp server into opencode.json, with the
context size of each model taken from the server too (no settings file).

Usage:  python3 make_json.py [--port N] [--context N] [--output-tokens N] [--debug]
"""
import argparse, json, os, re, sys, urllib.parse, urllib.request

ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
ap.add_argument("--port", type=int, default=int(os.environ.get("PORT", 9931)),
                help="port of the llama.cpp server [9931]")
ap.add_argument("--context", type=int, default=32768,
                help="context for a model whose size the server does not tell [32768]")
ap.add_argument("--output-tokens", type=int, default=4096,
                help="most tokens in one answer [4096]")
ap.add_argument("--debug", action="store_true",
                help="print what the server answers, write nothing")
args = ap.parse_args()

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "opencode.json")
BASE = f"http://127.0.0.1:{args.port}"


def die(msg):
    print(msg + "\nNothing was changed.", file=sys.stderr)
    sys.exit(0)



def get(path):
    """JSON answer of the server, or None."""
    try:
        with urllib.request.urlopen(BASE + path, timeout=10) as r:
            return json.load(r)
    except Exception:
        return None


def as_int(v):
    try:
        n = int(v)
    except (TypeError, ValueError):
        return None
    return n if n > 0 else None


def find_ctx(obj):
    """Looks for a context size anywhere inside what the server said about a model:
    a field n_ctx / ctx-size, a command line ["--ctx-size", "32768"], or a
    settings text "ctx-size = 32768"."""
    if isinstance(obj, dict):
        for k, v in obj.items():
            if k in ("n_ctx", "ctx_size", "ctx-size") and as_int(v):
                return as_int(v)
        for v in obj.values():
            n = find_ctx(v)
            if n:
                return n
    elif isinstance(obj, list):
        for i, x in enumerate(obj):
            x = str(x)
            if x in ("-c", "--ctx-size") and i + 1 < len(obj) and as_int(obj[i + 1]):
                return as_int(obj[i + 1])
            m = re.match(r"^(?:-c|--ctx-size)=(\d+)$", x)
            if m and as_int(m.group(1)):
                return as_int(m.group(1))
        for x in obj:
            n = find_ctx(x)
            if n:
                return n
    elif isinstance(obj, str):
        m = re.search(r"(?m)^\s*(?:ctx-size|c)\s*=\s*(\d+)", obj)
        if m:
            return as_int(m.group(1))
    return None


def friendly(mid):
    repo, _, quant = mid.partition(":")
    base = re.sub(r"\.gguf$", "", repo.split("/")[-1], flags=re.I)
    base = re.sub(r"[-_]?GGUF$", "", base, flags=re.I)
    return f"{base} ({quant})" if quant else base


# 1. The models of the server
data = get("/v1/models")
if not isinstance(data, dict) or not data.get("data"):
    die(f"Cannot read the model list from {BASE}/v1/models\n"
        "Is llama.cpp running? Start it first with llama_cpp/launch_llama.sh (or launch_ai.sh).")
entries = [m for m in data["data"] if isinstance(m, dict) and m.get("id")]
if args.debug:
    print(f"GET /v1/models ->\n{json.dumps(data, indent=2)}")

# 2. The context size of each model, as the server tells it
found = {}  # id -> (context, where it came from)
for e in entries:
    mid = e["id"]
    ctx = find_ctx({k: v for k, v in e.items() if k != "id"})
    if ctx:
        found[mid] = (ctx, "/v1/models")
        continue
    # /props: only for a model that is already loaded (asking for an unloaded
    # model could make the server load it, which takes memory and time)
    status = e.get("status")
    state = status.get("value") if isinstance(status, dict) else status
    if state is None:                      # a server with one model: no router
        props = get("/props")
    elif state == "loaded":
        props = get("/props?model=" + urllib.parse.quote(mid, safe=""))
    else:
        props = None
    if args.debug and props is not None:
        print(f"GET /props ({mid}) ->\n{json.dumps(props, indent=2)}")
    ctx = find_ctx(props) if props else None
    if ctx:
        found[mid] = (ctx, "/props")
if args.debug:
    sys.exit(0)

# 3. opencode.json: keep everything except the llama models
cfg, old_text = {}, ""
if os.path.exists(OUT):
    old_text = open(OUT, encoding="utf-8").read()
    try:
        cfg = json.loads(old_text)
    except ValueError as e:
        die(f"{OUT} is not valid JSON ({e}).")
cfg.setdefault("$schema", "https://opencode.ai/config.json")
prov = cfg.setdefault("provider", {}).setdefault("llama", {})
prov.setdefault("npm", "@ai-sdk/openai-compatible")
prov.setdefault("name", "llama.cpp (local)")
prov.setdefault("options", {})["baseURL"] = f"http://llama:{args.port}/v1"

old_models = prov.get("models") if isinstance(prov.get("models"), dict) else {}
models, unknown = {}, []
for e in entries:
    mid = e["id"]
    m = old_models.get(mid) if isinstance(old_models.get(mid), dict) else {}
    m.setdefault("name", friendly(mid))
    lim = m["limit"] = m.get("limit") if isinstance(m.get("limit"), dict) else {}
    if mid in found:
        ctx, source = found[mid]
        source = f"from the server, {source}"
    elif as_int(lim.get("context")):
        ctx, source = lim["context"], "not told by the server: kept from opencode.json"
    else:
        ctx, source = args.context, "not told by the server: default"
        unknown.append(mid)
    lim["context"] = ctx
    lim.setdefault("output", min(args.output_tokens, max(ctx // 2, 256)))
    print(f"  {mid}  ->  context {ctx}  ({source})")
    models[mid] = m
prov["models"] = models

if unknown:
    print("\nThe server did not tell the context of the model(s) marked 'default'.")
    print("Load them once (use them in the web page), then run this again, or give")
    print("--context N, or edit the number in opencode.json. To see what the server")
    print("answers:  python3 make_json.py --debug")

# 4. Write (the old file is saved as opencode.json.bak)
new_text = json.dumps(cfg, indent=2, ensure_ascii=False) + "\n"
if new_text == old_text:
    print("\nopencode.json is already up to date.")
    sys.exit(0)
if old_text:
    open(OUT + ".bak", "w", encoding="utf-8").write(old_text)
open(OUT, "w", encoding="utf-8").write(new_text)
print(f"\nWritten: {OUT}")