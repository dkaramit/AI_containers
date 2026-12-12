#!/usr/bin/env bash
# Undoes parts of setup.sh.
# Usage: bash unsetup.sh [--remove-models]   (bash unsetup.sh --help shows the help)
#   1. Removes the Hugging Face downloader hf that setup.sh installed: logs out
#      of Hugging Face (deletes the saved token), removes ~/.local/share/hf-venv
#      and the link ~/.local/bin/hf (only if it points there).
#   2. Asks before it removes the LLAMA_CACHE line from ~/.bashrc.
#      With --remove-models: lists the downloaded models in the models folder
#      and their size, then asks once whether to delete them AND remove the
#      LLAMA_CACHE line (see remove_models below). If it refuses or finds no
#      model, it asks the normal step 2 question instead.
#   3. Asks before it removes the Podman objects of this setup:
#      - stopped containers with the host name opencode (podman rm),
#      - the llama container (llama_cpp/launch_llama.sh --stop; it stops the
#        container first if it runs),
#      - the OpenCode images (opencode/launch_opencode.sh --remove-images, which
#        lists them and removes them without asking again). Its
#        "podman image prune -f" removes ALL
#        unused unnamed images on this computer, not only this setup's,
#      - the llama.cpp images ghcr.io/ggml-org/llama.cpp:server and
#        ghcr.io/ggml-org/llama.cpp:server-cuda, and the NVIDIA test image
#        docker.io/nvidia/cuda:12.3.0-base-ubuntu22.04 (each only if on disk),
#      - the network aibox (only if it exists).
#      If an OpenCode container is running (or paused), step 3 does not ask
#      and removes nothing: leave OpenCode first, then run unsetup.sh again.
#      In step 3 a failed removal prints a message and the script goes on.
# Never deleted: llama_cpp/settings.ini, the folders opencode/data,
# wolfram-license, wolfram-kernel, claude-data and podman-home, the files
# opencode/mac_address and opencode/opencode.json, the NVIDIA toolkit and
# anything under /etc. No Podman volume is touched. Your downloaded models are
# deleted only with --remove-models and only after you answer y.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
Usage: bash unsetup.sh [--remove-models]
       bash unsetup.sh -h | --help

Undoes parts of setup.sh, in three steps:
  1. Removes the Hugging Face downloader hf: logs out of Hugging Face
     (deletes the saved token), removes ~/.local/share/hf-venv and the link
     ~/.local/bin/hf (only if it points there). It asks nothing here.
  2. Asks before it removes the LLAMA_CACHE line from ~/.bashrc (old copy:
     ~/.bashrc.bak).
     With --remove-models it asks one question instead: delete the
     downloaded models AND remove the LLAMA_CACHE line (see below).
  3. Asks before it removes the Podman containers, images and network of
     this setup, after it lists them. If an OpenCode container is running,
     it does not ask and removes nothing.
Every question is [y/N]: only an answer starting with y or Y goes on.

Options:
  --remove-models  also delete the downloaded models. This cannot be undone.
  -h, --help       show this text

What --remove-models does:
  The models folder is the one in the last "export LLAMA_CACHE=" line of
  ~/.bashrc; if there is no such line, the variable LLAMA_CACHE. Only these
  are deleted, and only inside that folder:
    - folders named models--* directly in it (Hugging Face downloads),
    - .locks/models--* directly in it,
    - .gguf files (any upper or lower case) and links to them, in any
      subfolder (links to folders are not followed).
  Then .locks and the models folder are removed, but only if they are empty.
  Nothing else in the folder is touched.
  If the models folder is given as a link, the link itself is not removed;
  if the folder it points to is removed, the link points nowhere.
  Before it deletes anything, it lists what will be deleted and its total
  size, and asks. A link to a .gguf file counts in the total as the link
  only, not as the file it points to, so the total may be too small.
  The answer defaults to No: then no model is deleted and ~/.bashrc is not
  changed.
  It deletes no model, and asks the normal step 2 question instead, if:
    - no models folder is set, or the folder does not exist,
    - the LLAMA_CACHE line in ~/.bashrc is empty (export LLAMA_CACHE="");
      the variable LLAMA_CACHE is then not used,
    - ~/.bashrc and the variable LLAMA_CACHE name different folders,
    - the folder is /, your home folder or a folder that contains it, this
      setup folder or a folder that contains it, or the folder opencode/
      of this setup, a folder inside it or a folder that contains it,
    - the llama container is running or paused (stop it first with
      bash llama_cpp/launch_llama.sh --stop), or podman could not check it,
    - no model file is found in the folder.
  If podman is not installed, the llama container check is skipped.

Never deleted: llama_cpp/settings.ini, the folders data, wolfram-license,
wolfram-kernel, claude-data and podman-home in opencode/,
opencode/mac_address, opencode/opencode.json, Podman volumes, the NVIDIA
toolkit and anything under /etc. Your models are deleted only with
--remove-models.

Examples:
  bash unsetup.sh
  bash unsetup.sh --remove-models
EOF
}

REMOVE_MODELS=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)       usage; exit 0 ;;
    --remove-models) REMOVE_MODELS=1; shift ;;
    *)               echo "Unknown option: $1"; echo; usage; exit 1 ;;
  esac
done

VENV="$HOME/.local/share/hf-venv"

# The same names as in llama_cpp/launch_llama.sh, opencode/launch_opencode.sh
# and nvidia-toolkit/install.sh.
NETWORK="aibox"
NAMED_IMAGES=(
  ghcr.io/ggml-org/llama.cpp:server                # llama.cpp, CPU
  ghcr.io/ggml-org/llama.cpp:server-cuda           # llama.cpp, GPU
  docker.io/nvidia/cuda:12.3.0-base-ubuntu22.04    # test image of nvidia-toolkit/install.sh
)
LLAMA_NAME="llama"    # container name (NAME in llama_cpp/launch_llama.sh)

# Set by remove_models (step 2 with --remove-models):
#   ASK_LINE_QUESTION  1 = ask the normal step 2 question about the
#                      LLAMA_CACHE line; 0 = remove_models already asked.
#   MODELS_STATE       kept (no model deleted), removed (all listed models
#                      deleted) or partly (some deletions failed).
#   MODELS_FOLDER      the models folder, once models were deleted.
ASK_LINE_QUESTION=1
MODELS_STATE="kept"
MODELS_FOLDER=""

if [ -x "$VENV/bin/hf" ]; then
  "$VENV/bin/hf" auth logout || true         # deletes the saved Hugging Face token
fi
rm -rf "$VENV"
if [ "$(readlink ~/.local/bin/hf 2>/dev/null || true)" = "$VENV/bin/hf" ]; then
  rm ~/.local/bin/hf
fi

# Step 2 with --remove-models: delete the downloaded models and the
# LLAMA_CACHE line, after one question. It is a function so that "return 0"
# can stop it; every return before the question leaves ASK_LINE_QUESTION=1,
# so the normal step 2 question below is asked instead. Every command that
# can fail is checked, so a failure prints a message and the script goes on.
remove_models() {
  local line="" from_bashrc="" from_env="${LLAMA_CACHE:-}" given dir
  local real_bashrc real_env here_real home_real opencode_real rc status size="" t rel
  local question answer g
  local targets=()

  # The models folder is read before anything changes ~/.bashrc: the last
  # "export LLAMA_CACHE=" line (setup.sh writes export LLAMA_CACHE="DIR").
  if [ -f ~/.bashrc ]; then
    line="$(grep '^export LLAMA_CACHE=' ~/.bashrc | tail -n 1 || true)"
  fi
  if [ -n "$line" ]; then
    from_bashrc="${line#export LLAMA_CACHE=}"
    # Strip one pair of surrounding double or single quotes.
    case "$from_bashrc" in
      \"*\"|\'*\') from_bashrc="${from_bashrc:1:${#from_bashrc}-2}" ;;
    esac
    # Expand a leading ~ to the home folder.
    case "$from_bashrc" in
      "~")   from_bashrc="$HOME" ;;
      "~/"*) from_bashrc="$HOME/${from_bashrc#"~/"}" ;;
    esac
  fi

  # An empty value in ~/.bashrc (for example export LLAMA_CACHE="") means
  # "no models folder set": the variable LLAMA_CACHE is then not used.
  if [ -n "$line" ] && [ -z "$from_bashrc" ]; then
    echo "Models not deleted: the LLAMA_CACHE line in ~/.bashrc is empty, so no"
    echo "models folder is set:"
    echo "  $line"
    return 0
  fi

  if [ -n "$from_bashrc" ] && [ -n "$from_env" ]; then
    real_bashrc="$(realpath -m -- "$from_bashrc" 2>/dev/null || true)"
    real_env="$(realpath -m -- "$from_env" 2>/dev/null || true)"
    if [ "$real_bashrc" != "$real_env" ]; then
      echo "Models not deleted: ~/.bashrc and the variable LLAMA_CACHE name different folders:"
      echo "  in ~/.bashrc: $from_bashrc"
      echo "  LLAMA_CACHE:  $from_env"
      return 0
    fi
  fi

  given="${from_bashrc:-$from_env}"
  if [ -z "$given" ]; then
    echo "Models not deleted: no models folder is set (no LLAMA_CACHE line in"
    echo "~/.bashrc and no variable LLAMA_CACHE)."
    return 0
  fi
  dir="$(realpath -m -- "$given" 2>/dev/null || true)"
  if [ -z "$dir" ] || [ ! -d "$dir" ]; then
    echo "Models not deleted: the models folder does not exist: $given"
    return 0
  fi

  here_real="$(realpath -m -- "$HERE" 2>/dev/null || true)"
  home_real="$(realpath -m -- "$HOME" 2>/dev/null || true)"
  opencode_real="$(realpath -m -- "$HERE/opencode" 2>/dev/null || true)"
  # "$X/" starts with "$dir/" when dir is the folder X or a folder that
  # contains it; "$dir/" starts with "$opencode_real/" when dir is inside
  # opencode/ (the same rule as in opencode/launch_opencode.sh).
  if [ "$dir" = "/" ] || [ -z "$home_real" ] || [ -z "$here_real" ] \
     || [ -z "$opencode_real" ] \
     || [[ "$home_real/" == "$dir/"* ]] \
     || [[ "$here_real/" == "$dir/"* ]] \
     || [[ "$opencode_real/" == "$dir/"* ]] \
     || [[ "$dir/" == "$opencode_real/"* ]]; then
    echo "Models not deleted: the models folder $dir is one of these:"
    echo "  /, your home folder or a folder that contains it,"
    echo "  this setup folder or a folder that contains it,"
    echo "  the folder opencode/ of this setup, a folder inside it, or a folder"
    echo "  that contains it."
    return 0
  fi

  # The llama container reads the models while it runs.
  if command -v podman > /dev/null 2>&1; then
    rc=0
    podman container exists "$LLAMA_NAME" || rc=$?
    if [ "$rc" = 0 ]; then
      if ! status="$(podman container inspect --format '{{.State.Status}}' "$LLAMA_NAME")"; then
        echo "Models not deleted: could not check the $LLAMA_NAME container (see the message above)."
        return 0
      fi
      if [ "$status" = "running" ] || [ "$status" = "paused" ]; then
        echo "Models not deleted: the $LLAMA_NAME container is $status and may use them."
        echo "Stop it first with:  bash llama_cpp/launch_llama.sh --stop"
        echo "Then run:            bash unsetup.sh --remove-models"
        return 0
      fi
    elif [ "$rc" != 1 ]; then
      echo "Models not deleted: could not check the $LLAMA_NAME container (see the message above)."
      return 0
    fi
  else
    echo "Podman not found: the check for a running $LLAMA_NAME container is skipped."
  fi

  # What gets deleted, only inside the models folder. find does not follow
  # links to folders.
  while IFS= read -r -d '' t; do
    targets+=("$t")
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -type d -name 'models--*' -print0)
  if [ -d "$dir/.locks" ] && [ ! -L "$dir/.locks" ]; then
    while IFS= read -r -d '' t; do
      targets+=("$t")
    done < <(find "$dir/.locks" -mindepth 1 -maxdepth 1 -name 'models--*' -print0)
  fi
  while IFS= read -r -d '' t; do
    # Skip the files inside the folders already listed above.
    rel="${t#"$dir"/}"
    case "$rel" in
      models--*/*|.locks/models--*/*) continue ;;
    esac
    targets+=("$t")
  done < <(find "$dir" \( -type f -o -type l \) -iname '*.gguf' -print0)

  if [ "${#targets[@]}" -eq 0 ]; then
    echo "No model files were found in $dir: no model is deleted."
    return 0
  fi

  echo
  echo "--remove-models: this deletes, in $dir (it cannot be undone):"
  printf '  %s\n' "${targets[@]}"
  if size="$(du -sch -- "${targets[@]}" 2>/dev/null | tail -n 1 | cut -f1)" && [ -n "$size" ]; then
    echo "Total size: $size (a link to a .gguf file counts as the link only, not as"
    echo "the file it points to, so this total may be too small)"
  fi
  echo "Then .locks and $dir are removed only if they are empty."
  # The folder as given, without any trailing slashes (so "link//" is tested
  # as "link"). Only this note uses it; it changes nothing that is deleted.
  g="$given"
  while [ "$g" != "/" ] && [ "${g%/}" != "$g" ]; do g="${g%/}"; done
  if [ "$g" != "$dir" ] && [ -L "$g" ]; then
    echo "$given is a link to $dir. The link itself is not removed; if $dir"
    echo "is removed, the link points nowhere."
  fi
  echo "Nothing else in $dir is touched."
  if [ -n "$line" ]; then
    echo "The LLAMA_CACHE line is also removed from ~/.bashrc (old copy: ~/.bashrc.bak)."
    question="Delete these models and remove the LLAMA_CACHE line? [y/N]: "
  else
    echo "~/.bashrc has no LLAMA_CACHE line, so it is not changed."
    question="Delete these models? [y/N]: "
  fi
  ASK_LINE_QUESTION=0
  read -r -p "$question" answer || answer=""
  if [[ "$answer" != [Yy]* ]]; then
    echo "Skipped: no model was deleted and ~/.bashrc was not changed."
    return 0
  fi

  MODELS_STATE="removed"
  MODELS_FOLDER="$dir"
  for t in "${targets[@]}"; do
    [ -n "$t" ] || continue
    if ! rm -rf -- "$t"; then
      echo "  Could not delete $t (see the message above)."
      MODELS_STATE="partly"
    fi
  done
  rmdir -- "$dir/.locks" 2>/dev/null || true
  rmdir -- "$dir" 2>/dev/null || true

  if [ -n "$line" ]; then
    if ! sed -i.bak '/^export LLAMA_CACHE=/d' ~/.bashrc; then    # old copy: ~/.bashrc.bak
      echo "  Could not remove the LLAMA_CACHE line from ~/.bashrc (see the message above)."
    fi
  fi
}

if [ "$REMOVE_MODELS" = 1 ]; then
  remove_models
  if [ "$ASK_LINE_QUESTION" = 1 ]; then
    echo "No model was deleted. The normal question about the LLAMA_CACHE line follows."
  fi
fi

if [ "$ASK_LINE_QUESTION" = 1 ]; then
  read -r -p "Also remove the LLAMA_CACHE line from ~/.bashrc? The launch scripts use it [y/N]: " ANSWER || ANSWER=""
  if [[ "$ANSWER" == [Yy]* ]]; then
    sed -i.bak '/^export LLAMA_CACHE=/d' ~/.bashrc    # old copy: ~/.bashrc.bak
  fi
fi

# Step 3 (optional): remove the Podman containers, images and network of this
# setup. It is a function so that "return 0" can skip the rest of the step;
# the script then goes on to its last message. Every podman command is checked
# here, so a failure prints a message instead of stopping the script
# (set -e would otherwise stop it without a word).
remove_podman_objects() {
  local all_ids id info host status name answer img
  local running="" stopped_list=""
  local stopped_ids=()

  if ! command -v podman > /dev/null 2>&1; then
    echo "Podman not found: the Podman step is skipped."
    return 0
  fi

  # Find the containers with the host name opencode, running or stopped. Every
  # OpenCode container of this setup is started with --hostname opencode (and
  # with --rm, so a stopped one is rare). The same check as in
  # opencode/build.sh and opencode/launch_opencode.sh.
  if ! all_ids="$(podman ps -a -q)"; then
    echo "Could not list the containers (see the message above): the Podman step is skipped."
    return 0
  fi
  while read -r id; do
    [ -n "$id" ] || continue
    if ! info="$(podman container inspect --format '{{.Config.Hostname}} {{.State.Status}} {{.Name}}' "$id")"; then
      echo "Could not check container $id (see the message above): the Podman step is skipped."
      return 0
    fi
    read -r host status name <<< "$info"
    [ "$host" = "opencode" ] || continue
    # A running or paused container is in use: it is never stopped here.
    if [ "$status" = "running" ] || [ "$status" = "paused" ]; then
      running+="  $id $name ($status)"$'\n'
    else
      stopped_ids+=("$id")
      stopped_list+="      $id $name ($status)"$'\n'
    fi
  done <<< "$all_ids"

  if [ -n "$running" ]; then
    echo
    echo "These OpenCode containers are running (ID, name, status):"
    printf '%s' "$running"
    echo "Leave OpenCode first, then run unsetup.sh again to remove the Podman"
    echo "containers, images and the network. This step removed nothing."
    return 0
  fi

  echo
  echo "Optional: remove the Podman objects of this setup. This removes:"
  if [ -n "$stopped_list" ]; then
    echo "  - these stopped OpenCode containers (host name opencode):"
    printf '%s' "$stopped_list"
  fi
  echo "  - the llama container (stopped first if it runs)"
  echo "  - the OpenCode images: localhost/agent-safe, the Wolfram image and the"
  echo "    base image named in opencode/Containerfile. This is done by"
  echo "    opencode/launch_opencode.sh --remove-images, which lists them and"
  echo "    removes them without asking again. It then runs \"podman image prune -f\","
  echo "    which removes ALL unused unnamed images on this computer, not only"
  echo "    this setup's."
  echo "  - these images, if on disk:"
  printf '      %s\n' "${NAMED_IMAGES[@]}"
  echo "  - the network $NETWORK, if it exists"
  if [ "$MODELS_STATE" = "kept" ]; then
    echo "Kept: your models folder, llama_cpp/settings.ini, the folders data,"
  else
    echo "Kept: llama_cpp/settings.ini, the folders data,"
  fi
  echo "wolfram-license, wolfram-kernel, claude-data and podman-home in opencode/,"
  echo "opencode/mac_address, opencode/opencode.json, Podman volumes, the NVIDIA"
  echo "toolkit and everything under /etc."
  read -r -p "Remove these Podman containers, images and the network? [y/N]: " answer || answer=""
  if [[ "$answer" != [Yy]* ]]; then
    echo "Skipped: no Podman container, image or network was removed."
    return 0
  fi

  for id in ${stopped_ids[@]+"${stopped_ids[@]}"}; do
    echo "Removing the stopped OpenCode container $id"
    if ! podman rm "$id" > /dev/null; then
      echo "  Could not remove container $id (see the message above)."
    fi
  done

  echo "Removing the llama container (llama_cpp/launch_llama.sh --stop)"
  if ! bash "$HERE/llama_cpp/launch_llama.sh" --stop; then
    echo "  Could not remove the llama container (see the message above)."
  fi

  # launch_opencode.sh --remove-images does not ask: the answer above is the
  # only question. It ends with exit status 1 when it refuses or when a
  # removal fails; unsetup.sh says so and goes on.
  echo "Removing the OpenCode images (opencode/launch_opencode.sh --remove-images)"
  if ! bash "$HERE/opencode/launch_opencode.sh" --remove-images; then
    echo "  opencode/launch_opencode.sh --remove-images refused, or could not remove"
    echo "  every image (see the messages above). unsetup.sh goes on."
  fi

  for img in "${NAMED_IMAGES[@]}"; do
    if podman image exists "$img"; then
      echo "Removing $img"
      if ! podman rmi "$img"; then
        echo "  Could not remove $img (see the message above)."
      fi
    else
      echo "Not on disk (or podman could not check), skipped: $img"
    fi
  done

  if podman network exists "$NETWORK"; then
    echo "Removing the network $NETWORK"
    if ! podman network rm "$NETWORK" > /dev/null; then
      echo "  Could not remove the network $NETWORK (see the message above)."
    fi
  else
    echo "Not found (or podman could not check), skipped: the network $NETWORK"
  fi
}

remove_podman_objects

case "$MODELS_STATE" in
  removed) echo "Done. The downloaded models were deleted from $MODELS_FOLDER." ;;
  partly)  echo "Done. Some models in $MODELS_FOLDER could not be deleted (see the messages above)." ;;
  *)       echo "Done. The models in your models folder are still there." ;;
esac
