#!/usr/bin/env bash
# Makes a llama.cpp settings file from the models (.gguf files) in the models
# folder (the folder launch_llama.sh mounts at /cache).
# If the settings file does not exist, it makes a new one. If it exists, it
# only adds a section at the end for each model that is not in it yet, and it
# never changes the lines that are already there.
# Without --write it only prints the result. With --write it writes the file
# (for a file that exists: after saving a copy as SETTINGS_FILE.bak).
# It reads only the models folder: no server, no network.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: bash make_settings.sh [SETTINGS_FILE] [--models-dir DIR] [--write]
       bash make_settings.sh -h | --help

Looks for models (.gguf files) in the models folder and makes a llama.cpp
settings file with one section per model.

SETTINGS_FILE is the file to make or to add to.
[default: settings.ini in the folder of this script]

  - If SETTINGS_FILE does not exist, a new file is made: "version = 1", a
    short explanation, a [*] section for the settings every model shares,
    and one section per model. If the folder has no model, nothing is
    written and the script stops with an error.
  - If SETTINGS_FILE exists, only the models that are not in it yet are
    added, at the end. A model is in it if its path is in a "model =" line
    (active or commented out), or if its section name is already used.
    The lines already in the file are never changed. If the file holds only
    empty lines or spaces, the new text is the same as for a new file.

Without --write it only prints the result and writes nothing.

How the models folder is read:
  - All subfolders are searched. Links to folders are not followed. Links to
    files are used (Hugging Face downloads are such links; TODO: confirm).
  - Links must be relative and stay inside the models folder (as Hugging
    Face makes them); other links are skipped, because they would not work
    in the container. Broken links are skipped too. A folder that cannot be
    read is skipped with a note.
  - Of a split model (name-00001-of-00003.gguf) only the first part is used.
  - The section name is the file name without .gguf (and without
    -00001-of-0000N). If two files give the same name, the folder name is
    put in front (folder/name). For a Hugging Face download, in
    models--A--B/snapshots/<hash>/, the folder name is A/B, never the hash.
    If that is still the same, -2, -3... is added.
  - If one Hugging Face download (models--A--B) has .gguf files in more than
    one snapshot folder, a warning names it. All its files are still used.
  - Files whose name starts with "mmproj" get no section. If a folder has
    one mmproj file, each model in that folder gets an "mmproj =" line. If
    it has more, they are written commented out, so you can pick one.
  - Each model section gets its own active ctx-size (the value from [*],
    else 32768), and n-gpu-layers and n-cpu-moe commented out.

Options:
  --models-dir DIR  folder that holds the models (the folder launch_llama.sh
                    mounts at /cache). It must exist.
                    [default: $LLAMA_CACHE, else ~/.cache/llama.cpp]
  --write           write the file. A new file is simply made. A file that
                    exists is first copied to SETTINGS_FILE.bak (an older
                    .bak is replaced), then the new sections are added at
                    the end. Nothing is written if there is nothing new.
  -h, --help        show this text

Variables (write them before the command):
  LLAMA_CACHE  same as --models-dir (the option wins)

This script reads only the models folder. It does not need the server and
uses no network.

Examples:
  bash make_settings.sh            print the new settings.ini, or, if it
                                   exists, only the sections it would add
  bash make_settings.sh --write    write it
  bash make_settings.sh my_setup.ini --models-dir /data/models --write
Then start the server with your file, for example:
  bash launch_llama.sh settings.ini      (or: bash launch_llama.sh my_setup.ini)
EOF
}

HERE="$(dirname "$(realpath "$0")")"
SETTINGS=""
MODELS_DIR=""
WRITE=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --write)   WRITE=1; shift ;;
    --models-dir)
      if [ "$#" -lt 2 ]; then echo "--models-dir needs a folder."; exit 1; fi
      MODELS_DIR="$2"; shift 2 ;;
    -*)        echo "Unknown option: $1"; echo; usage; exit 1 ;;
    *)
      if [ -n "$SETTINGS" ]; then
        echo "Only one settings file is allowed (got $SETTINGS and $1)."
        exit 1
      fi
      SETTINGS="$1"; shift ;;
  esac
done

# No file given: settings.ini next to this script.
SETTINGS="${SETTINGS:-$HERE/settings.ini}"

if [ -e "$SETTINGS" ] && [ ! -f "$SETTINGS" ]; then
  echo "Not a normal file: $SETTINGS"
  exit 1
fi

# Same choice as launch_llama.sh: the option, else LLAMA_CACHE, else the default.
MODELS_DIR="${MODELS_DIR:-${LLAMA_CACHE:-$HOME/.cache/llama.cpp}}"
if [ ! -d "$MODELS_DIR" ]; then
  echo "Models folder not found: $MODELS_DIR"
  echo "Use --models-dir, or set LLAMA_CACHE, to the folder that holds your models."
  exit 1
fi
MODELS_DIR="$(realpath "$MODELS_DIR")"

command -v python3 > /dev/null || { echo "python3 is needed for this script."; exit 1; }

# -I: Python ignores the current folder and PYTHON* variables, so a file here
# cannot replace one of its modules. The three variables below still pass.
SETTINGS="$SETTINGS" MODELS_DIR="$MODELS_DIR" WRITE="$WRITE" \
  python3 -I - <<'PY'
import datetime, os, re, shutil

SETTINGS = os.environ["SETTINGS"]
MODELS_DIR = os.environ["MODELS_DIR"]
WRITE = os.environ["WRITE"] == "1"
EXISTS = os.path.exists(SETTINGS)
DEFAULT_CTX = "32768"
TODAY = datetime.date.today().isoformat()
# A part of a split model: name-00002-of-00003.gguf
SHARD = re.compile(r"-(\d+)-of-\d+\.gguf$", re.IGNORECASE)
# A commented-out "model = ..." line, such as "; model = /cache/x.gguf".
COMMENTED_MODEL = re.compile(r"^[;#]\s*model\s*=\s*(\S+)")

# TODO: confirm that "mmproj" is the right preset key (the presets use the
# llama-server option names without "--").
MMPROJ_TODO = '; TODO: confirm that "mmproj" is the right preset key.'
# TODO: if llama-server also lists models it downloaded itself under their
# own name (owner/repo:QUANT), they may appear twice: once under that name
# and once under the section name made here; check with: podman logs llama


def strip_comment(value):
    """Drops a comment after a value: "999 ; all layers" becomes "999"."""
    return re.split(r"\s[;#]", value)[0].strip()


def hf_repo(folder):
    """For a Hugging Face download folder .../models--A--B/snapshots/<hash>,
    returns (the models--A--B folder, "A/B"). Otherwise (None, None)."""
    parts = folder.split(os.sep)
    if (len(parts) >= 3 and parts[-2] == "snapshots"
            and parts[-3].startswith("models--")):
        repo = parts[-3][len("models--"):].replace("--", "/", 1)
        if repo:
            return os.sep.join(parts[:-2]), repo
    return None, None


def inside_models_dir(path):
    """True if the real file (after following links) is in the models folder."""
    real = os.path.realpath(path)
    return os.path.commonpath([real, MODELS_DIR]) == MODELS_DIR


# Most link steps to follow for one file (Linux also stops at 40).
MAX_LINK_STEPS = 40


def works_in_container(path):
    """True if every link on the way to the file also works inside the
    container, where the models folder is /cache and nothing above it exists.
    Follows the links one step at a time with os.readlink, using the path as
    it is under /cache. False if a link is absolute (it names a host path),
    if a step goes above the models folder (even if it comes back by name,
    as in ../models/blobs/x), or after MAX_LINK_STEPS steps (a loop)."""
    todo = os.path.relpath(path, MODELS_DIR).split(os.sep)  # parts still to walk
    done = []   # parts walked so far (no links in them), below MODELS_DIR
    steps = 0
    while todo:
        part = todo.pop(0)
        if part in ("", "."):
            continue
        if part == "..":
            if not done:
                return False  # would go above the models folder (/cache)
            done.pop()
            continue
        here = os.path.join(MODELS_DIR, *done, part)
        if not os.path.islink(here):
            done.append(part)
            continue
        steps += 1
        if steps > MAX_LINK_STEPS:
            return False
        try:
            target = os.readlink(here)
        except OSError:
            return False
        if os.path.isabs(target):
            return False
        # A relative target starts from the link's own folder, which is "done".
        todo = target.split("/") + todo
    return True


def cannot_read(err):
    """Called by os.walk for a folder it cannot read."""
    print(f"Note: cannot read the folder {err.filename} ({err.strerror}); "
          "it is skipped.")


# 1. If the settings file exists, read it with simple line parsing (not
#    configparser: the names contain "/" and ":", and "version = 1" comes
#    before any section).
text = ""
sections = set()     # names of the existing [sections]
model_paths = set()  # values of the "model = ..." lines, active or commented out
star_ctx = ""        # ctx-size in the [*] section, if set
if EXISTS:
    try:
        with open(SETTINGS, encoding="utf-8") as f:
            text = f.read()
    except (OSError, UnicodeDecodeError) as e:
        print(f"Cannot read {SETTINGS} ({e}). Nothing was written.")
        raise SystemExit(1)
    current = None
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith((";", "#")):
            # A commented-out "model = ..." line still counts as known, so
            # it is not offered again. A commented-out [section] header does
            # not count as a section.
            cm = COMMENTED_MODEL.match(line)
            if cm:
                model_paths.add(strip_comment(cm.group(1)))
            continue
        if not line:
            continue
        if line.startswith("[") and line.endswith("]"):
            current = line[1:-1].strip()
            sections.add(current)
            continue
        key, eq, value = line.partition("=")
        if not eq:
            continue
        key, value = key.strip(), value.strip()
        if key == "model":
            model_paths.add(value)
            # Also the path alone, if a comment follows it on the same line.
            model_paths.add(strip_comment(value))
        if current == "*" and key == "ctx-size":
            star_ctx = strip_comment(value)
CTX = star_ctx or DEFAULT_CTX
# A file that exists but holds only spaces or empty lines gets the same text
# as a new file. It is still written like a file that exists (.bak, then added
# at the end).
EMPTY = EXISTS and not text.strip()

# 2. Look for .gguf files in the models folder and its subfolders.
#    os.walk does not go into links to folders. Links to files are listed,
#    and their path stays the path of the link (not of the file it points to).
models = []   # one dict per model file
mmproj = {}   # folder -> the /cache paths of its mmproj files
hf_snaps = {}  # models--A--B folder -> ("A/B", its snapshot folders with .gguf)
n_shard = n_broken = n_outside = n_bad_link = 0
for root, dirs, files in os.walk(MODELS_DIR, onerror=cannot_read):
    dirs.sort()
    repo_dir, repo = hf_repo(root)
    for name in sorted(files):
        low = name.lower()
        if not low.endswith(".gguf"):
            continue
        full = os.path.join(root, name)
        if not os.path.isfile(full):
            n_broken += 1  # a broken link
            continue
        if not inside_models_dir(full):
            n_outside += 1  # a link to a file the container cannot see
            continue
        if not works_in_container(full):
            n_bad_link += 1  # an absolute or out-and-back link (or a loop)
            continue
        if repo_dir:
            hf_snaps.setdefault(repo_dir, (repo, set()))[1].add(root)
        rel = os.path.relpath(full, MODELS_DIR)
        cache_path = "/cache/" + rel.replace(os.sep, "/")
        if low.startswith("mmproj"):
            mmproj.setdefault(root, []).append(cache_path)
            continue
        m = SHARD.search(name)
        if m and int(m.group(1)) != 1:
            n_shard += 1
            continue
        base = name[:m.start()] if m else name[:-len(".gguf")]
        models.append({"base": base or name[:-len(".gguf")],
                       # For a Hugging Face download: "A/B", never the hash.
                       "parent": repo or os.path.basename(root) or "models",
                       "folder": root,
                       "path": cache_path})

for repo_dir in sorted(hf_snaps):
    repo, snaps = hf_snaps[repo_dir]
    if len(snaps) > 1:
        print(f"Warning: the Hugging Face download {repo} has .gguf files in "
              f"{len(snaps)} snapshot folders ({repo_dir}/snapshots). "
              "All are listed.")

if not models and not EXISTS:
    print(f"No model (.gguf file) found in {MODELS_DIR}. Nothing was written.")
    raise SystemExit(1)

# 3. Give each model a section name that no other model has. The names are
#    worked out over all files, so they do not clash.
count = {}
for mo in models:
    count[mo["base"]] = count.get(mo["base"], 0) + 1
used = set()
for mo in models:
    name = mo["base"]
    if count[name] > 1:
        name = f"{mo['parent']}/{name}"
    final, n = name, 1
    while final in used:
        n += 1
        final = f"{name}-{n}"
    used.add(final)
    mo["name"] = final

# 4. Keep only the models that are not in the settings file yet.
new = []
n_known = n_taken = 0
for mo in models:
    if mo["path"] in model_paths:
        n_known += 1
    elif mo["name"] in sections:
        n_taken += 1
    else:
        new.append(mo)

total_mmproj = sum(len(v) for v in mmproj.values())
skipped = []
if total_mmproj:
    skipped.append(f"{total_mmproj} mmproj file(s) (no section of their own)")
if n_shard:
    skipped.append(f"{n_shard} extra part(s) of split models")
if n_broken:
    skipped.append(f"{n_broken} broken link(s)")
if n_outside:
    skipped.append(f"{n_outside} link(s) outside the models folder")
if n_bad_link:
    skipped.append(f"{n_bad_link} absolute or out-and-back link(s)")
if n_known:
    skipped.append(f"{n_known} file(s) already in a \"model =\" line")
if n_taken:
    skipped.append(f"{n_taken} file(s) whose section name is already used")
if skipped:
    print("Models folder: skipped " + ", ".join(skipped) + ".")

if not new:
    print(f"Nothing to add to {SETTINGS}. Nothing was written.")
    raise SystemExit(0)


# 5. Make the text. Keep each comment line to about 80 characters.
def section(mo):
    out = ["", f"[{mo['name']}]", f"model = {mo['path']}"]
    projs = mmproj.get(mo["folder"], [])
    if len(projs) == 1:
        out += [MMPROJ_TODO, f"mmproj = {projs[0]}"]
    elif projs:
        out += [MMPROJ_TODO,
                '; This folder has more than one mmproj file. Remove the ";" from one.']
        out += [f"; mmproj = {p}" for p in projs]
    out += ["; This ctx-size is active and replaces the [*] value for this model.",
            '; To use n-gpu-layers or n-cpu-moe for this model only, remove the ";".',
            f"ctx-size = {CTX}",
            "; n-gpu-layers = 999",
            "; n-cpu-moe = 20"]
    return out


if EXISTS and not EMPTY:
    lines = [f"; Added by make_settings.sh on {TODAY}"]
else:
    lines = [
        "version = 1",
        f"; Made by make_settings.sh on {TODAY}.",
        '; A line starting with ";" does nothing.',
        '; Write each setting as "name = value", using the llama.cpp option names',
        '; without "--".',
        "; Do not write a comment after a value on the same line.",
        "; If you rename a section, opencode sees it as a new model; also change",
        "; default_opencode.json if it names that model.",
        "; Run make_settings.sh again to add new models.",
        "",
        "[*]",
        "; launch_llama.sh does not pass it; keep it on.",
        "flash-attn = on",
        "; Context size in tokens; bigger uses more memory.",
        f"ctx-size = {DEFAULT_CTX}",
        "; If n-gpu-layers and n-cpu-moe are left out, llama.cpp measures the free",
        '; memory and decides by itself ("fit"). 999 = all layers on the graphics',
        "; cards. n-cpu-moe is only for mixture-of-experts models.",
        "; n-gpu-layers = 999",
        "; n-cpu-moe = 20",
        "; About the number of real processor cores.",
        "; threads = 12",
        "; Context memory in a smaller format, about half the memory; needs flash-attn.",
        "; cache-type-k = q8_0",
        "; cache-type-v = q8_0",
    ]
for mo in new:
    lines += section(mo)
block = "\n".join(lines) + "\n"

# 6. Print it, or write it.
if not WRITE:
    if EXISTS:
        print(f"--- This would be added at the end of {SETTINGS} ({len(new)} section(s)):")
    else:
        print(f"--- This would be the new file {SETTINGS} ({len(new)} model section(s)):")
    print(block, end="")
    print("--- end")
    print("Nothing was written. To write it, run the same command with --write.")
    raise SystemExit(0)

if not EXISTS:
    folder = os.path.dirname(os.path.abspath(SETTINGS))
    if not os.path.isdir(folder):
        print(f"Folder not found: {folder}. Nothing was written.")
        raise SystemExit(1)
    try:
        # "x": make the file, but never replace one that appeared meanwhile.
        with open(SETTINGS, "x", encoding="utf-8") as f:
            f.write(block)
    except OSError as e:
        print(f"Cannot make {SETTINGS} ({e}). Nothing was written.")
        raise SystemExit(1)
    print(f"Made {SETTINGS} with {len(new)} model section(s).")
    raise SystemExit(0)

# Start on a new line, with one empty line before the block.
lead = "\n" if text.endswith("\n") or not text else "\n\n"
if EMPTY:
    # Nothing to keep apart from: "version = 1" starts on the first free line.
    lead = "\n" if text and not text.endswith("\n") else ""
try:
    shutil.copyfile(SETTINGS, SETTINGS + ".bak")
except OSError as e:
    print(f"Cannot save the copy {SETTINGS}.bak ({e}). {SETTINGS} was not changed.")
    raise SystemExit(1)
try:
    with open(SETTINGS, "a", encoding="utf-8") as f:
        f.write(lead + block)
except OSError as e:
    print(f"Cannot add to {SETTINGS} ({e}). The copy from before is {SETTINGS}.bak;")
    print("compare the two files.")
    raise SystemExit(1)
print(f"Saved a copy: {SETTINGS}.bak")
print(f"Added to {SETTINGS}: {len(new)} section(s).")
PY
