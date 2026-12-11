#!/usr/bin/env bash
# Builds the OpenCode image "localhost/agent-safe" from the Containerfile in
# this folder, and removes build data that would otherwise stay on the disk.
#
# Usage: bash build.sh [--all]
#
# Two modes:
#   bash build.sh        normal rebuild. The first steps of the Containerfile
#                        (Ubuntu base image and apt packages: TeX, compilers,
#                        and so on) are reused from the cache when they did
#                        not change. The Python packages of setup-envs.sh,
#                        OpenCode, Claude Code and agy are always installed
#                        again, so they are the newest. This is done by giving
#                        the build a new value of CACHE_BUST (the current time;
#                        see the Containerfile). The Ubuntu base image is not
#                        downloaded again if it is already on disk.
#   bash build.sh --all  full rebuild: the newest version of everything. The
#                        build downloads the Ubuntu base image again
#                        ("--pull=always") and does every step again without
#                        the cache ("--no-cache"). This takes the full build
#                        time.
# Anything else prints the usage and ends with exit status 1.
#
# First it checks for RUNNING OpenCode containers: containers made from
# localhost/agent-safe, and containers with the host name opencode (every
# OpenCode container of this setup has it). If it finds one, it lists it,
# does nothing (nothing removed, downloaded or built) and ends with exit
# status 1. The same happens if podman cannot do the check. Reason: the build
# downloads the newest Wolfram image, the old one loses its name, and
# "podman image prune -f" could then remove it while that container still
# uses it through its image mount. Stopped containers and the llama container
# do not stop the build.
#
# Before the build it removes data left by earlier stopped builds:
#   - leftover build containers (see below),
#   - unnamed images that nothing uses any more ("podman image prune -f").
# Then it downloads the newest Wolfram image
# (docker.io/wolframresearch/wolframengine:latest). The build does not use it
# (Wolfram is not copied into this image, it is shown to the container at
# start), so if the download fails the script only prints a warning, the old
# Wolfram image (if any) stays in use, and the build goes on.
# After the build (finished, failed, or stopped with Ctrl+C) it first makes
# sure its own build has stopped, then removes:
#   - leftover build containers (see below),
#   - unnamed images that nothing uses any more ("podman image prune -f").
#     This usually includes the old Wolfram image, if a newer one was
#     downloaded. The build refuses to start while an OpenCode container is
#     running (see above), so no OpenCode container is using the old one.
#     Do not start OpenCode while the build runs.
#
# "Build containers" are ALL Buildah working containers, which
# "podman ps -a --external" shows with the status "Storage". That includes
# ones from other builds and ones made by hand with "buildah from", not only
# the ones from this build. They are left alone while any image build is
# running, or when that cannot be checked ("pgrep", package procps).
#
# It never removes normal containers or named images. The script ends with
# the build's exit status.
#
# The cached steps that a normal rebuild reuses are unnamed images that the
# named image localhost/agent-safe is built on (they have a "child" image), so
# "podman image prune -f" keeps them: it removes only unnamed images that
# nothing is built on. (TODO: owner, check after two normal rebuilds that the
# second one prints "Using cache" for the apt steps and NOT for the
# setup-envs.sh, OpenCode, Claude Code and agy steps.)
set -euo pipefail

# Locate the directory containing build.sh
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Mode: "normal" (no argument) or "all" (--all). Checked before anything is
# removed or downloaded.
usage() {
  echo "Usage: bash build.sh [--all]"
  echo "  (no option)  reuse the cached apt step; always install the newest"
  echo "               Python packages, OpenCode, Claude Code and agy"
  echo "  --all        build everything again from scratch, with the newest"
  echo "               Ubuntu base image (takes the full build time)"
}
MODE="normal"
if [ "$#" -gt 1 ]; then
  usage
  exit 1
fi
if [ "$#" -eq 1 ]; then
  if [ "$1" = "--all" ]; then
    MODE="all"
  else
    usage
    exit 1
  fi
fi

# Refuse to build while an OpenCode container is running (see the header).
# This runs before "trap cleanup EXIT" is set, so a refusal removes, downloads
# and builds nothing. Only running containers count ("podman ps" without -a).
# Two checks:
#   - running containers made from localhost/agent-safe (only if that image is
#     on disk; on the first build it is not);
#   - running containers with the host name opencode. After an earlier
#     rebuild, the name localhost/agent-safe points to the newer image, so an
#     old running OpenCode container is not found by the first check.
# If a podman command fails, the build is not started either.
cannot_check() {
  echo "Could not check for running OpenCode containers ($1; see the message above)."
  echo "The build was not started. Nothing was removed, downloaded or built."
  exit 1
}
# One line per container found: "  ID NAME".
RUNNING_OPENCODE=""

# podman image exists: 0 = on disk, 1 = not on disk, anything else = error.
image_rc=0
podman image exists localhost/agent-safe || image_rc=$?
if [ "$image_rc" -eq 0 ]; then
  if ! FROM_IMAGE="$(podman ps --filter ancestor=localhost/agent-safe --format '{{.ID}} {{.Names}}')"; then
    cannot_check "podman ps failed"
  fi
  while read -r id name; do
    if [ -n "$id" ]; then
      RUNNING_OPENCODE+="  $id $name"$'\n'
    fi
  done <<< "$FROM_IMAGE"
elif [ "$image_rc" -ne 1 ]; then
  cannot_check "podman image exists failed"
fi

if ! ALL_RUNNING="$(podman ps --format '{{.ID}} {{.Names}}')"; then
  cannot_check "podman ps failed"
fi
while read -r id name; do
  if [ -z "$id" ]; then
    continue
  fi
  if ! HOST="$(podman container inspect --format '{{.Config.Hostname}}' "$id")"; then
    cannot_check "podman container inspect $id failed"
  fi
  # Add it, unless the first check already found it.
  if [ "$HOST" = "opencode" ] && [[ "$RUNNING_OPENCODE" != *"  $id "* ]]; then
    RUNNING_OPENCODE+="  $id $name"$'\n'
  fi
done <<< "$ALL_RUNNING"

if [ -n "$RUNNING_OPENCODE" ]; then
  echo "These OpenCode containers are running (ID, name):"
  printf '%s' "$RUNNING_OPENCODE"
  echo "The build was not started: a running OpenCode container uses the Wolfram"
  echo "image, and the build could remove that image while it is in use."
  echo "Nothing was removed, downloaded or built."
  echo "Leave OpenCode in that container (or run 'podman stop ID'), then run the"
  echo "command again."
  exit 1
fi

# Command lines of image builds: podman build, podman image build,
# buildah build, buildah bud. Builds started with global options before the
# subcommand (for example "podman --log-level=debug build") do not match and
# are not detected.
BUILD_PATTERN='(podman|buildah)( image)? (build|bud)'

# Process ID of this script's own "podman build", while it runs.
BUILD_PID=""

# Returns 0 if build containers may be removed. Otherwise prints why not and
# returns 1: an image build is running (for example in another terminal, and
# its build containers are still in use), or it cannot be checked.
# Every matching process counts, also helpers left by this script's own build:
# when in doubt, the build containers stay. (This script's own build has
# already ended here: stop_build waits for it.)
build_containers_may_be_removed() {
  local pids rc
  if ! command -v pgrep >/dev/null 2>&1; then
    echo "Cannot check for other image builds: 'pgrep' is missing (package procps)."
    return 1
  fi
  pids="$(pgrep -f -- "$BUILD_PATTERN")" && rc=0 || rc=$?
  # pgrep: 0 = found, 1 = nothing found, anything else = error
  if [ "$rc" -gt 1 ]; then
    echo "Cannot check for other image builds (pgrep failed)."
    return 1
  fi
  if [ "$rc" -eq 0 ]; then
    echo "An image build is running (process ${pids//$'\n'/ })."
    return 1
  fi
  return 0
}

# Removes leftover build containers. Only containers whose status is exactly
# "Storage" are removed; normal containers (Up, Created, Exited) never are.
# TODO: owner, check that this prints your leftover build containers with
# "Storage" as the last word:
#   podman ps -a --external --format '{{.ID}} {{.Names}} {{.Status}}'
remove_build_containers() {
  if ! build_containers_may_be_removed; then
    echo "  Build containers are left alone. When no build is running, remove them by hand:"
    echo "  list them with 'podman ps -a --external' (status Storage), then 'podman rm ID'."
    return 0
  fi
  local list id name status found=0
  if ! list="$(podman ps -a --external --format '{{.ID}} {{.Names}} {{.Status}}')"; then
    echo "Could not list build containers (see the message above)."
    return 0
  fi
  while read -r id name status; do
    [ "$status" = "Storage" ] || continue
    found=1
    echo "Removing leftover build container $name ($id)"
    podman rm -- "$id" >/dev/null || echo "  Could not remove $id (see the message above)."
  done <<< "$list"
  if [ "$found" = 0 ]; then
    echo "No leftover build containers."
  fi
}

# If this script's build is still running, stops it and waits until it has
# ended, so its build containers are no longer in use. The build runs in the
# background, where Ctrl+C may not reach it, so the stop signal (TERM) is
# sent to it here. Ctrl+C while it stops sends KILL instead.
stop_build() {
  [ -n "$BUILD_PID" ] || return 0
  trap 'kill -KILL "$BUILD_PID" 2>/dev/null' INT
  if kill -TERM "$BUILD_PID" 2>/dev/null; then
    echo "Stopping the image build (process $BUILD_PID). Press Ctrl+C again to force it, or from another terminal: kill -KILL $BUILD_PID"
  fi
  # The first wait ends when the build ends, or early on a second Ctrl+C.
  # The second wait then waits for the forced stop (it returns at once if
  # the build has already ended).
  wait "$BUILD_PID" 2>/dev/null
  wait "$BUILD_PID" 2>/dev/null
  BUILD_PID=""
}

# Runs when the script ends, for any reason. Each step may fail without
# stopping the others. The script still ends with the build's exit status.
cleanup() {
  local status=$?
  set +e
  trap '' TERM
  stop_build
  # From here on, Ctrl+C and stop signals are ignored, so the cleanup is not
  # stopped half-way.
  trap '' INT TERM
  echo "== Cleaning up build data =="
  remove_build_containers
  echo "Removing unused unnamed images (podman image prune -f)"
  podman image prune -f || echo "  Could not remove unused images."
  echo "Cleanup finished; see the messages above."
  if [ "$status" -eq 0 ]; then
    echo "Build completed successfully."
  else
    echo "Build failed or was stopped (exit status $status)."
  fi
  exit "$status"
}

# Before building: remove build containers left by earlier interrupted builds,
# and the unnamed images they kept alive.
echo "== Removing data left by earlier builds =="
remove_build_containers
podman image prune -f || echo "  Could not remove unused images."

# From here on, clean up when the script ends: after success, after a failed
# build, and after Ctrl+C (130) or a stop signal (143).
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Download the newest Wolfram image. The build does not need it, so a failed
# download does not stop the build or change the script's exit status.
WOLFRAM_IMAGE="docker.io/wolframresearch/wolframengine:latest"
echo "== Downloading the newest Wolfram image $WOLFRAM_IMAGE =="
if ! podman pull "$WOLFRAM_IMAGE"; then
  echo "Warning: could not download the Wolfram image. The old Wolfram image,"
  echo "if there is one, stays in use. The build goes on."
  echo "To try again later: podman pull $WOLFRAM_IMAGE"
fi

# Build options for each mode.
# Both: a new CACHE_BUST value (the current time in seconds), so the
# setup-envs.sh step and every step after it run again (see the Containerfile).
# --all only: "--pull=always" downloads the newest base image; "--no-cache"
# does every step again, so the newest packages and programs are installed.
BUILD_OPTIONS=(--build-arg "CACHE_BUST=$(date +%s)")
if [ "$MODE" = "all" ]; then
  BUILD_OPTIONS+=(--pull=always --no-cache)
  echo "== Building the OpenCode image localhost/agent-safe (full rebuild, no cache) =="
else
  echo "== Building the OpenCode image localhost/agent-safe (apt step from the cache if unchanged) =="
fi

# Build the image. It runs in the background so that this script knows its
# process ID and can stop it and wait for it (see stop_build).
# "<&0" keeps the terminal as its input (a background command would otherwise
# read from /dev/null), so Podman can still ask questions, such as which
# registry to use for "ubuntu:24.04".
podman build \
    "${BUILD_OPTIONS[@]}" \
    -f "$SCRIPT_DIR/Containerfile" \
    -t localhost/agent-safe \
    "$SCRIPT_DIR" <&0 &
BUILD_PID=$!

# Wait for the build and keep its exit status. Ctrl+C or a stop signal ends
# this wait at once and runs the traps above.
build_status=0
wait "$BUILD_PID" || build_status=$?
BUILD_PID=""
exit "$build_status"
