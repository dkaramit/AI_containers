# Local AI box

A local setup that runs a language model (llama.cpp) and a coding agent
(OpenCode 2) in two separate containers on one computer. llama.cpp is started
from one settings file, and OpenCode finds the models by asking the running
llama.cpp server.

    your computer
    ├── container "llama"     runs the models (uses the graphics cards, or the CPU)
    └── container with host name "opencode"
                              runs the agent (can only work in ONE project folder)
        both are on the private network "aibox" and talk to each other

Tested on: Linux Mint 22.1, Podman 4.9.3 (rootless), two NVIDIA cards
(12 GB + 8 GB), 64 GB RAM.


## Words used here

- **Container**: a program running in its own sealed box. It sees only the
  folders you give it.
- **Image**: the ready-made package a container is started from.
- **Podman**: the program that builds and runs containers (like Docker).
- **Model / GGUF**: the file with the "brain" of the AI. GGUF is the format
  llama.cpp reads.
- **Hugging Face**: the website the models are downloaded from. Each model
  there has a repository name `OWNER/NAME`, for example
  `unsloth/Qwen3.6-35B-A3B-GGUF`. Its downloader (`hf`) saves a model in its
  own folder layout: `models--OWNER--NAME/snapshots/...`.
- **Context**: how much text the model can see at once, counted in tokens
  (about 3/4 of a word each). A bigger context uses more memory.
- **VRAM**: the memory of the graphics cards. Models run much faster in it
  than in the normal computer memory (RAM).
- **Mixture of experts (MoE)**: a model that uses only part of itself for each
  word, so it stays fast even when part of it is in RAM.
- **Layer**: a model is a stack of layers. The setting `n-gpu-layers` says
  how many of them go on the graphics cards; the rest stay in RAM. For a
  mixture-of-experts model, `n-cpu-moe` says in how many layers the expert
  parts stay in RAM. Fewer layers on the cards use less VRAM but run slower.
  `llama_cpp/tune_settings.sh` looks for values that load on this computer.
- **mmproj**: an extra `.gguf` file (its name starts with `mmproj`) that lets
  a model read images. It belongs to the model in the same folder.
- **Split model**: a model stored in several `.gguf` files
  (`name-00001-of-00003.gguf`, `name-00002-of-00003.gguf`...). llama.cpp is
  given only the first part.
- **Settings file**: a text file (`.ini`) with one section per model. It
  decides context, threads, where the model sits, and so on. Only llama.cpp
  reads it.
- **Agent**: a program that uses a model to read, write and run things on its
  own. Here the agent is OpenCode.
- **sudo**: runs one command as the administrator (root) of this computer;
  it asks for your password. `nvidia-toolkit/install.sh` uses it; `setup.sh`
  itself does not.
- **CPU mode**: llama.cpp runs on the processor only, without the graphics
  cards. Slower, but it needs no GPU.
- **Build container**: a temporary container that Podman (through its helper
  Buildah) makes while it builds an image. A stopped build can leave it
  behind; `podman ps -a --external` shows it with the status `Storage`.
  Containers made by hand with `buildah from` look the same.
- **Build cache**: the results of earlier build steps, which Podman keeps as
  unnamed images. When a step and everything before it did not change,
  Podman reuses the saved result ("Using cache") instead of running the step
  again.
- **Image mount**: an image whose files are shown inside a container as a
  folder, read-only, without copying them into the container's own image.
  Here the Wolfram image is shown to the OpenCode container at `/opt/wolfram`.
- **Base image**: the image a new image is built on, named in the `FROM`
  line of a `Containerfile`. For the OpenCode image it is now `ubuntu:24.04`.
- **Dangling image**: an image without a name (shown as `<none>`), usually
  left over from an earlier build. `podman image prune -f` removes the ones
  nothing uses.
- **Host name and MAC address**: the name and the network card address a
  container shows to the programs inside it. The OpenCode container always
  gets the same ones, because the Wolfram license is tied to them: the host
  name `opencode`, and the MAC address stored in `opencode/mac_address`.
  `setup.sh` makes that file the first time (when it is missing or empty),
  with a random address that is locally administered: it starts with `02`,
  which marks an address made up on this computer, not one of a real network
  card. A file that already holds an address is never changed afterwards.
  `launch_opencode.sh` reads the address from that file and gives it to the
  container (`podman run --mac-address`); it stops if the file is missing,
  empty, or does not hold a valid MAC address.
- **Port**: the number of a door through which a program on a computer can be
  reached, for example 9931 for llama.cpp.
- **Sound socket**: the file through which programs send sound to this
  computer's sound system (PulseAudio or PipeWire), usually
  `$XDG_RUNTIME_DIR/pulse/native`. This setup does not give it to the
  OpenCode container (see "Security: what is and is not done").
- **Network namespace**: a separate copy of the network settings (addresses,
  routes, firewall rules). Rootless Podman keeps the network `aibox` in its
  own network namespace, so firewall rules for `aibox` must be loaded there.
- **nft (nftables)**: the Linux firewall program. A **table** holds the
  rules; a **chain** is a list of rules checked one after the other.

## What you need

`setup.sh` first checks the programs in the first two points below. If one
is missing, it lists all missing ones and stops before it asks or changes
anything ("Setup stopped: nothing was changed. ...").

- Linux with these commands: `podman` (rootless), `python3` with its `venv`
  module (on Debian/Ubuntu: package `python3-venv`), `realpath`, `od` and
  `tr` (package `coreutils`), `find` (package `findutils`) and `sed`.
  `setup.sh`, `launch_opencode.sh`, `llama_cpp/make_settings.sh`,
  `llama_cpp/get_llama_flags.sh` and `llama_cpp/tune_settings.sh` call the
  command `python3`.
- Except in CPU mode: `nvidia-smi` (it comes with the NVIDIA driver, and it
  must work), `sudo` and `apt-get` (an apt-based system such as
  Debian/Ubuntu). `nvidia-toolkit/install.sh` uses them to set up the NVIDIA
  container toolkit for Podman, so a container can use the graphics cards
  (see `nvidia-toolkit/README.md`; `setup.sh` runs it for you). On another
  system, use `--cpu`.
- Internet access (not checked by `setup.sh`): setup downloads `hf`, the
  images and, if you name a repository, a model.
- Free disk space for the images: the Wolfram image alone is about 9 GB, and
  the OpenCode image is large too. TODO: total size, to be measured by the
  owner with `podman system df` after the first setup.
- Optional (not checked): `xdg-open`, to open the llama.cpp page in the
  browser. Without it, the page is simply not opened. `curl`: `launch_ai.sh`
  uses it to see that llama.cpp answers (without it, it reads the container
  log instead), and `launch_llama.sh` uses it before it opens the page
  (without it, the page is not opened).
- A folder with your `.gguf` models. Set it with `LLAMA_CACHE=/path` or with
  `--models-dir`. Default: `~/.cache/llama.cpp`.
- For Wolfram: your Wolfram Engine keys, in `opencode/wolfram_keys`. No script
  reads this file: it is only a safe place to keep them.

## Folders and files

    Quick-guide.md          short guide: build or download the images, make a
                            settings file, start, stop, remove the images, help
    launch_ai.sh            starts llama.cpp and OpenCode (terminal)
    setup.sh                first-time setup in one run: NVIDIA toolkit (not
                            with --cpu), the Hugging Face downloader (hf) in its
                            own environment, LLAMA_CACHE, a model (only if you
                            name a repository), the llama.cpp and OpenCode
                            images, the settings file (only if the models
                            folder has a model)
    unsetup.sh              removes hf and the saved Hugging Face login; asks
                            before it removes the LLAMA_CACHE line; asks
                            before it removes the containers, images and
                            network of this setup. Models stay, unless you
                            give --remove-models (then it asks before it
                            deletes them). It never removes the NVIDIA
                            toolkit, llama_cpp/settings.ini or the private
                            folders in opencode/
    nvidia-toolkit/         install.sh: lets Podman containers use the NVIDIA cards;
                            README.md: more about it
    llama_cpp/
      launch_llama.sh       starts / stops the llama.cpp container; --cpu, --rebuild,
                            --stop, --no-browser, --models-dir
      get_llama_flags.sh    shows the options each model really runs with
      make_settings.sh      makes a settings file from the models folder, or
                            adds the new models to one
      tune_settings.sh      finds, for one context size, the GPU layers that
                            load each model, and writes a new settings file
      settings.ini          your settings file, made by make_settings.sh
      README.md             more about the llama.cpp part
    opencode/
      Containerfile         recipe of the OpenCode image: Ubuntu 24.04 with TeX,
                            pandoc, compilers, Python, OpenCode 2,
                            the Claude and Antigravity (agy) command-line
                            agents, and the commands wolfram and wolframscript
                            (the Wolfram Engine itself is not in the image: it
                            comes from the Wolfram image, shown read-only at
                            /opt/wolfram)
      .containerignore      keeps every file except setup-envs.sh out of the
                            image build
      build.sh              builds the image "localhost/agent-safe"; --all
                            builds it again from scratch
      setup-envs.sh         makes the Python environment /opt/python inside the
                            image (numpy, scipy, matplotlib...)
      launch_opencode.sh    starts the OpenCode container; --rebuild,
                            --rebuild-all, --remove-images, --project,
                            --models-dir, --no-llama
      make_json.py          asks the llama.cpp server for its models and their
                            context sizes, and puts them in opencode.json
      default_opencode.json YOUR OpenCode settings (the one you edit)
      opencode.json         generated on every start: do not edit
      opencode.json.bak     written by make_json.py, only when it changes
                            opencode.json: the opencode.json from just before.
                            After a normal start it is a copy of
                            default_opencode.json; after running
                            python3 opencode/make_json.py by hand, it is the
                            previous opencode.json. It is not written when
                            nothing changes or the server cannot be read
      wolfram_no_internet.sh switches off internet access of the Wolfram Engine
      data/                 OpenCode history and logins (private)
      wolfram-license/      Wolfram activation (private)
      wolfram-kernel/       Wolfram startup file made by wolfram_no_internet.sh (private)
      claude-data/          Claude CLI settings, at /root/.claude-data in the
                            container (private)
      podman-home/          the container's home folder, /root (private; git
                            keeps only its .bashrc, .ps1 and .tmux.conf)
      wolfram_keys          your Wolfram keys (private; no script reads it)
      mac_address           made by setup.sh: the MAC address the OpenCode
                            container gets. The Wolfram license is tied to
                            it, so do not change or delete it
    security/
      load-aibox-guard.sh   loads the firewall rules for aibox (see "The
                            firewall" below); --undo removes them
      blacklist.txt         addresses and domains the containers must not
                            reach; read by load-aibox-guard.sh
    bcp/, test/             backups and test files (not in git)

## First time

1. Do the whole setup with one command (it works from any folder):

       bash setup.sh ~/models            # with NVIDIA cards, no model download
       bash setup.sh ~/models --cpu      # CPU mode, no graphics card, no model download
       bash setup.sh ~/models unsloth/Qwen3.6-35B-A3B-GGUF "*IQ4_XS*.gguf"   # also downloads this model

   `setup.sh` downloads a model only if you give a Hugging Face repository
   (REPOSITORY) after the models folder. There is no default repository.

   `bash setup.sh --help` shows its help. It stops at the first error. It
   takes long and uses a lot of disk space. It does these steps, in this
   order (each one is explained below, with the command to do it on its own):

   First, `setup.sh` checks that the programs it needs are installed (see
   "What you need"; with `--cpu` it does not check `nvidia-smi`, `sudo` and
   `apt-get`). If any is missing, it lists all missing ones and stops before
   anything is asked or changed. It does not check the internet connection.

   Next, if the models folder (MODELS_DIR) already exists, `setup.sh`
   stops at once, without a question and before anything is changed, if
   the folder cannot be read (check its owner and permissions), or if there
   is no terminal to answer: piped or redirected input (for example
   `echo y | bash setup.sh ~/models`) is not accepted, so run `setup.sh` in
   a terminal. In these cases it prints only why it stopped. Otherwise it
   says that the folder exists (and whether it is empty or how many `.gguf`
   files it holds). It warns that `launch_ai.sh` and
   `llama_cpp/launch_llama.sh` will show this folder read-only at `/cache`,
   when no `--models-dir` is given, to the llama.cpp container, and
   `launch_ai.sh` also to the OpenCode container (where the agent works):
   they can read everything in it, not only the models, but cannot change
   it. The OpenCode container can reach the network, so do not use a folder
   that holds anything private. Then it asks
   "Are you sure you want to use it as the models folder? [y/N]". The
   default is No. Only an answer starting with `y` or `Y` goes on. Any other
   answer, or an empty answer, stops setup before anything is changed.
   If the folder does not exist, there is no question.

   1. Lets Podman use the NVIDIA cards (`nvidia-toolkit/install.sh`, see
      "NVIDIA toolkit" below). It uses `sudo`, so it asks for your password,
      and it stops if `nvidia-smi` fails. Skipped with `--cpu`.
   2. Makes the empty folders that OpenCode mounts (in `opencode/`) if
      missing. Makes `opencode/mac_address` (the MAC address of the OpenCode
      container) with a random address if it is missing or empty; a file
      that has an address is never changed (see "Host name and MAC address"
      in "Words used here"). Then it sets the models folder and, only if
      you gave a repository, downloads a model (see "Get a model" below).
      Without a repository it prints "No REPOSITORY given: no model is
      downloaded."
   3. Downloads the llama.cpp image: the GPU image, or with `--cpu` the CPU
      image (see "Download the images" below). Then it runs
      `podman image prune -f`, which removes ALL unused unnamed images on
      this computer, not only this setup's.
   4. Builds the OpenCode image and downloads the Wolfram image (about 9 GB)
      (see "Download the images" below). It refuses while an OpenCode
      container is running; `setup.sh` then stops: leave OpenCode and run
      `setup.sh` again. On a second run the models folder already exists
      (the first run made it), so setup asks about it: answer y. Before and
      after the build it also runs `podman image prune -f` (ALL unused
      unnamed images on this computer) and removes ALL leftover build
      containers (status `Storage`), also ones made by hand with
      `buildah from`. Details in "Update the images".
   5. Makes the settings file `llama_cpp/settings.ini` (see "Make your
      settings file" below). If it exists, only the new models are added,
      after a copy is saved as `settings.ini.bak` (an older
      `settings.ini.bak` is replaced). This step runs only if the models
      folder has at least one model (a `.gguf` file, or a link to one, whose
      name does not start with `mmproj`). Otherwise it is skipped, and
      `setup.sh` prints how to download a model and make the settings file
      later (see "Get a model" below).
      TODO: owner to check what hf download does when PATTERN matches no file.

   A model from any repository: `bash setup.sh ~/models REPOSITORY "*PATTERN*.gguf"`
   (`--cpu` may go before or after these). PATTERN may be left out; its
   default is `*IQ4_XS*.gguf`. At the end it prints what to do next. Then run
   `source ~/.bashrc`. If no model was downloaded, `launch_ai.sh` cannot start
   until you download a model and make `llama_cpp/settings.ini`.

   `bash unsetup.sh` removes `hf` and the saved Hugging Face login. Then it
   asks two questions (`[y/N]`; only an answer starting with `y` or `Y` goes
   on):

   1. Remove the `LLAMA_CACHE` line from `~/.bashrc`?
   2. Remove the Podman objects of this setup? Before it asks, it lists what
      would be removed and what is kept:
      - stopped containers with the host name `opencode` (`podman rm`);
      - the `llama` container (`llama_cpp/launch_llama.sh --stop`; it stops
        the container first if it runs);
      - the OpenCode images, with `opencode/launch_opencode.sh
        --remove-images` (see "Remove the images"). It lists them and
        removes them without asking again. Its `podman image prune -f`
        removes ALL unused unnamed images on this computer, not only this
        setup's;
      - the images `ghcr.io/ggml-org/llama.cpp:server`,
        `ghcr.io/ggml-org/llama.cpp:server-cuda` and the NVIDIA test image
        `docker.io/nvidia/cuda:12.3.0-base-ubuntu22.04`, if on disk;
      - the network `aibox`, if it exists.

      If an OpenCode container is running (or paused), it does not ask this
      question and removes nothing: leave OpenCode first, then run
      `unsetup.sh` again. If one removal fails (or `--remove-images`
      refuses), it prints a message and goes on.

   It never deletes `llama_cpp/settings.ini`, the folders
   `data`, `wolfram-license`, `wolfram-kernel`, `claude-data` and
   `podman-home` in `opencode/`, `opencode/mac_address`,
   `opencode/opencode.json`, Podman volumes, the NVIDIA toolkit or anything
   under `/etc`. For the NVIDIA toolkit, see `nvidia-toolkit/README.md`.
   Your models are deleted only with `--remove-models`.

   `bash unsetup.sh --remove-models` also deletes your downloaded models.
   This cannot be undone. It replaces question 1 above by one question
   that covers both the models and the `LLAMA_CACHE` line:

   - The models folder is the one in the last `export LLAMA_CACHE=` line of
     `~/.bashrc`; if there is no such line, the variable `LLAMA_CACHE`.
   - Only these are deleted, and only inside that folder: the folders named
     `models--*` directly in it (Hugging Face downloads), `.locks/models--*`
     directly in it (Hugging Face's lock files for them), and `.gguf` files
     (any upper or lower case) and links to them in any subfolder (links to
     folders are not followed). Then `.locks` and the models folder itself
     are removed, but only if they are empty. Nothing else in the folder is
     touched.
   - If the models folder is given as a link, the link itself is not
     removed; if the folder it points to is removed, the link points
     nowhere.
   - Before it deletes anything, it lists what will be deleted and its total
     size. A link to a `.gguf` file counts in the total as the link only,
     not as the file it points to, so the total may be too small. If
     `~/.bashrc` has a `LLAMA_CACHE` line, it says that the line is removed
     too (old copy: `~/.bashrc.bak`). Then it asks once (`[y/N]`). The
     default is No: then no model is deleted and `~/.bashrc` is not changed.
   - It deletes no model if no models folder is set, the `LLAMA_CACHE` line
     in `~/.bashrc` is empty (`export LLAMA_CACHE=""`; the variable
     `LLAMA_CACHE` is then not used), the folder does not exist,
     `~/.bashrc` and the variable `LLAMA_CACHE` name different folders, the
     folder is `/`, your home folder or a folder that contains it, this
     setup folder or a folder that contains it, or the folder `opencode/` of
     this setup, a folder inside it or a folder that contains it, or the
     `llama` container is running or paused (or podman could not check it).
     Stop llama.cpp first with `bash llama_cpp/launch_llama.sh --stop`. If
     podman is not installed, that check is skipped. In all these cases,
     and when no model file is found, it says why and asks the normal
     question 1 instead.
   - If one deletion fails, it prints a message and goes on.

   `bash unsetup.sh --help` shows its help. Any other option or word is
   refused.

   To do a step on its own:

   - **NVIDIA toolkit:** `bash nvidia-toolkit/install.sh` (more in
     `nvidia-toolkit/README.md`).

   - **Get a model:** step 2 of `setup.sh` makes the folder if missing (if
     it already existed, `setup.sh` asked first, see above),
     installs `hf` (in `~/.local/share/hf-venv`, with a link in
     `~/.local/bin`), writes `LLAMA_CACHE` in `~/.bashrc` (in place of an
     older `LLAMA_CACHE` line; the old file is saved as `~/.bashrc.bak`) and,
     only if you gave REPOSITORY, downloads one model (public models need no
     login; the script does not log in). There is no default model. The
     model goes into the folder in Hugging Face's own layout
     (`models--OWNER--NAME/snapshots/...`); `make_settings.sh` finds it
     there. To download a model after setup (after `source ~/.bashrc`):

         hf download REPOSITORY --include "PATTERN" --cache-dir MODELS_DIR
         bash llama_cpp/make_settings.sh --write

     For example REPOSITORY `unsloth/Qwen3.6-35B-A3B-GGUF` and PATTERN
     `*IQ4_XS*.gguf`.
     TODO: owner to check that `~/.local/bin` is in PATH in a new terminal,
     so the command `hf` is found.

   - **Download the images** (llama.cpp is downloaded, OpenCode is built,
     which takes a while and a lot of disk space):

         bash llama_cpp/launch_llama.sh --rebuild
         bash opencode/launch_opencode.sh --rebuild

     For CPU mode add `--cpu` to the first command. Do not skip the first
     command: `launch_llama.sh` (and so `launch_ai.sh`) never downloads the
     llama.cpp image at a normal start. If the image is missing, the start
     stops and shows this `--rebuild` command. The first OpenCode build has
     no build cache to reuse, so it does every step. The second command also
     downloads the Wolfram image (about 9 GB). If you skip the second
     command, `launch_opencode.sh` builds the OpenCode image (and downloads
     the Wolfram image) at its first start. If the Wolfram download fails
     (`--rebuild` tries it before building, and only warns if it fails), it
     is tried again at the start of OpenCode; to fetch it by hand:

         podman pull docker.io/wolframresearch/wolframengine:latest

   - **Make your settings file:** see step 2 below. `setup.sh` runs
     `LLAMA_CACHE=MODELS_DIR bash llama_cpp/make_settings.sh --write`.

2. Make your settings file, with one section per model found in the models
   folder (`setup.sh` already made `llama_cpp/settings.ini` if the models
   folder had a model; use this to make it now, to make another file, or to
   add models you download later):

       bash llama_cpp/make_settings.sh llama_cpp/my_setup.ini           # print it
       bash llama_cpp/make_settings.sh llama_cpp/my_setup.ini --write   # write it

   Without a file name it uses `llama_cpp/settings.ini`. It reads the models
   folder `$LLAMA_CACHE` (else `~/.cache/llama.cpp`); add `--models-dir DIR`
   for another one (`-h` shows its help). If the file does not exist yet
   and the folder has no model, it writes nothing and stops with an error.
   If you rename a
   `[section]`, opencode sees it as a new model; also change
   `opencode/default_opencode.json` if it names that model. After you
   download a new model, run the same command again: it only adds the new
   models (with `--write` it first saves the old file with `.bak` added; an
   older `.bak` file is replaced).
   More in `llama_cpp/README.md`.

3. Start llama.cpp and OpenCode (see "Every day"), with the settings file
   `setup.sh` made; in CPU mode add `--cpu`:

       bash launch_ai.sh llama_cpp/settings.ini --project ~/my-project -- opencode
       bash launch_ai.sh llama_cpp/settings.ini --cpu --project ~/my-project -- opencode

   The first start of OpenCode asks you to activate Wolfram (`setup.sh`
   cannot do this for you). When that works, switch off its internet access:

       bash opencode/wolfram_no_internet.sh

   It writes `opencode/wolfram-kernel/init.m` (and replaces that file if it
   is already there). To undo it, delete `opencode/wolfram-kernel/init.m`.

## Every day

OpenCode in this terminal window:

    bash launch_ai.sh llama_cpp/settings.ini --project ~/my-project -- opencode

Here `llama_cpp/settings.ini` is the settings file `setup.sh` made; give
another file if you made one. Without `-- opencode` you get a bash shell in
the OpenCode container instead.

Each start: the llama.cpp image is never downloaded here. If it is not on
this computer, the start stops and shows the command that downloads it
(`bash llama_cpp/launch_llama.sh --rebuild`, with `--cpu` in CPU mode),
with the full path of `launch_llama.sh`.
A start that stops before the old `llama` container is replaced (for
example: image, settings file or models folder missing) does not touch a
`llama` container that is already running (also one you started with
`llama_cpp/launch_llama.sh`). If starting the new container fails, the old
one is already removed, and a new container, if one was made, is removed
too.
If all goes well, llama.cpp starts and the script waits for it (up to
about 2 minutes: 60 checks, 2 seconds apart). If the llama container stops
or does not answer in time, the script stops and leaves the container in
place, so you can read `podman logs llama`.
Then `default_opencode.json` is copied to `opencode.json`, the models and
their context sizes are read from the running server and added, the network
`aibox` and the OpenCode image are made if missing, the Wolfram image is
downloaded if missing (about 9 GB, only once), the private folders
(`data`, `wolfram-license`, `wolfram-kernel`, `claude-data`, `podman-home`) are
made in `opencode/` if missing, and the OpenCode container starts.
`launch_ai.sh` starts a bash shell in it unless you give a command
(`-- opencode` starts OpenCode). When you leave the container (or press
Ctrl+C), the `llama` container this run started is stopped and removed too.

OpenCode without llama.cpp (no settings file needed):

    bash launch_ai.sh --no-llama --project ~/work/my-code -- opencode

With `--no-llama`, llama.cpp is not started, not waited for and not stopped;
a `llama` container that already runs is left alone. `opencode.json` is a
copy of `default_opencode.json`, without the models of llama.cpp
(`make_json.py` is not run). The models folder is still shown at `/cache`,
so it must exist: without `--models-dir` it is `$LLAMA_CACHE`, else
`~/.cache/llama.cpp`, and if that folder is missing the start stops with
"Models folder not found". A settings file, `--cpu` or `--port` together
with `--no-llama` is refused.

Options of `launch_ai.sh`:

| Option | Meaning |
|---|---|
| `-h`, `--help` | show the script's help and exit |
| `--project DIR` | the only folder the agent can work in (default: where you run it) |
| `--models-dir DIR` | folder with the models (default: `$LLAMA_CACHE`, else `~/.cache/llama.cpp`; OpenCode sees it too, read-only, at `/cache`) |
| `--port N` | port of llama.cpp (default 9931); not with `--no-llama` |
| `--cpu` | run llama.cpp on the processor only; not with `--no-llama` |
| `--no-llama` | start only OpenCode, without llama.cpp: no settings file (none is allowed), and OpenCode gets no llama.cpp models (see above) |
| `--stop` | stop the llama.cpp container and exit (`--stop-llama` is another name for `--stop`) |
| `-- command` | run this in the container instead of a bash shell (the default), e.g. `-- opencode`. Words after `--` are never taken as options, even ones that look like options (such as `--rebuild`). |

Settings written before the command: `PORT` (same as `--port`), `PROJECT`
(same as `--project`; the option wins), `LLAMA_CACHE` (the models folder when
`--models-dir` is not given), `LLAMA_CPU=1` (same as `--cpu`), `LLAMA_DIR`
and `OPENCODE_DIR` (the `llama_cpp` and `opencode` folders; default: the
ones next to the script).

Only llama.cpp, without OpenCode:

    bash llama_cpp/launch_llama.sh llama_cpp/settings.ini      # opens the page when ready
    bash llama_cpp/launch_llama.sh llama_cpp/settings.ini --cpu
    bash llama_cpp/launch_llama.sh --stop

`launch_llama.sh` returns at once; the page opens by itself when the server
answers (it stops trying after about 2 minutes, or when the container
stops). The models folder must exist. The llama.cpp image must be on this
computer: a normal start does not download it; if it is missing, the script
stops before it changes anything and shows the `--rebuild` command. Its
options: `--models-dir DIR`, `--cpu`, `--no-browser` (do not open the page),
`--rebuild`, `--stop`, `-h`/`--help`. Settings written before the
command: `PORT` (default 9931), `LLAMA_CACHE`, `NO_BROWSER=1`, `LLAMA_CPU=1`.
See `llama_cpp/README.md`.

Only the OpenCode container (llama.cpp must already run, or OpenCode has no
llama models; with `--no-llama` it does not look for llama.cpp at all):

    bash opencode/launch_opencode.sh                          # a bash shell
    bash opencode/launch_opencode.sh --project ~/my-project opencode

| Option or setting | Meaning |
|---|---|
| `-h`, `--help` | show the help and exit |
| `--rebuild` (or `REBUILD=1`) | download the newest Wolfram image, rebuild the image with the newest Python packages, OpenCode, Claude Code and agy (apt packages such as TeX are reused from the build cache), then exit. Refuses while an OpenCode container is running (see "Update the images") |
| `--rebuild-all` (or `REBUILD=all`) | download the newest Wolfram image, rebuild everything from scratch with the newest versions (long), then exit. Refuses while an OpenCode container is running (see "Update the images") |
| `--remove-images` (or `REMOVE_IMAGES=1`) | remove the images of this setup at once, without asking, then exit (see "Remove the images"). Not with `--rebuild` or `--rebuild-all` |
| `--project FOLDER` (or `PROJECT=FOLDER`) | the only folder the agent can work in (default: where you run it; the option wins). `--project=FOLDER` works too. This option was called `--dir`; `--dir` now stops with "--dir was renamed to --project." |
| `--models-dir DIR` (or `MODELS_DIR=DIR`) | models folder, read-only at `/cache` (default: none; the option wins). `--models-dir=DIR` works too |
| `--no-llama` (or `NO_LLAMA=1`) | start without llama.cpp: `make_json.py` is not run, so `opencode.json` is a copy of `default_opencode.json` without the models of llama.cpp, and there is no warning when the `llama` container is not running |
| `NAME` | name of the llama container to look for (default `llama`) |
| `PORT` | port of llama.cpp, used by `make_json.py` for the model list and for the address in `opencode.json` (default 9931) |
| `OPENCODE_PODMAN_ARGS` | extra options for `podman run`, separated by spaces (default: none) |
| `--` | end of the options: everything after it is the command (nothing after it: a bash shell) |
| `command...` | run this instead of a bash shell, e.g. `opencode` |

Put the options before the command. `--` ends the options: everything after
it is the command, even words that look like options (such as `--rebuild`).
Without `--`, the first word that is not one of the options above (also an
unknown one, such as `--foo`) starts the command, and everything after it
goes to that command. `launch_ai.sh` always puts `--` before the command it
passes on.

## Update the images

    bash llama_cpp/launch_llama.sh --rebuild          # newest llama.cpp (GPU)
    bash llama_cpp/launch_llama.sh --rebuild --cpu    # newest llama.cpp (CPU)
    bash opencode/launch_opencode.sh --rebuild        # newest OpenCode, Claude Code, agy, Python packages, Wolfram image
    bash opencode/launch_opencode.sh --rebuild-all    # newest of everything, built from scratch

Each one only downloads or builds the image and then exits. After the
download, `launch_llama.sh --rebuild` also runs `podman image prune -f`
(removes dangling images). The GPU image is
`ghcr.io/ggml-org/llama.cpp:server-cuda`, the CPU image is `...:server`.

The OpenCode image has two rebuild modes:

- `launch_opencode.sh --rebuild` (runs `bash opencode/build.sh`): gets the
  newest Python packages of `setup-envs.sh`, OpenCode, Claude Code, agy and
  the Wolfram image. The two apt steps (TeX, compilers, pandoc,
  the libraries Wolfram needs and the other apt packages) are taken from the
  build cache, so they are not downloaded and installed again. The Ubuntu
  base image is not downloaded again either. This is much faster than a full rebuild, but the apt packages keep the
  versions of the last full rebuild. The same mode is used when
  `launch_opencode.sh` builds the image at its first start.
- `launch_opencode.sh --rebuild-all` (runs `bash opencode/build.sh --all`):
  gets the newest version of everything: the Ubuntu base image, the apt
  packages, the Python packages, OpenCode, Claude Code, agy and the Wolfram
  image. It does every build step again from scratch, so it takes the full
  build time and downloads all packages and programs again (the Ubuntu base
  image and the Wolfram image only when a newer version exists). Run it now
  and then to get the security updates of the apt packages.

How the normal mode works: `build.sh` gives the build a new value of
`CACHE_BUST` (the current time). In the `Containerfile`, this value is used
first by the `setup-envs.sh` step, so that step and every step after it run
again, while the apt steps before it are reused when they did not change.
If you change the apt steps in the `Containerfile`, the next normal rebuild
does them again too.
TODO: owner to check, by running `bash opencode/build.sh` twice, that the
second run prints "Using cache" for the two apt steps and not for the
`setup-envs.sh`, OpenCode, Claude Code and agy steps.

In both modes, if the Wolfram download fails, the script prints a warning,
keeps the old Wolfram image (if any) and still builds the OpenCode image.

The Wolfram Engine is not part of the OpenCode image. The Wolfram image
(`docker.io/wolframresearch/wolframengine:latest`, about 9 GB) is kept on disk
and shown read-only to the OpenCode container at `/opt/wolfram` (an image
mount). The OpenCode build itself does not use it or copy it. Inside
the container, `wolfram` and `wolframscript` start the Wolfram Engine from
`/opt/wolfram`; without the Wolfram image they say so and stop.
At each start (not with `--rebuild`, `--rebuild-all` or `--remove-images`),
`launch_opencode.sh` checks whether the Wolfram image is on disk. If it is missing, the script says so and downloads
it (about 9 GB, only once). It then adds the image mount
`--mount type=image,source=docker.io/wolframresearch/wolframengine:latest,destination=/opt/wolfram`
to `podman run`. If the download fails, the script prints a warning and
starts the container without Wolfram (`wolfram` and `wolframscript` will not
work); start again later, or run the `podman pull` command below.

To update only Wolfram (without rebuilding the OpenCode image):

    podman pull docker.io/wolframresearch/wolframengine:latest

If a newer version was downloaded, the old copy loses its name (it becomes a
dangling image) and stays on disk (about 9 GB). Remove it with
`podman image prune -f` while no OpenCode container is running.
`opencode/build.sh` runs `podman image prune -f` at its end, so after
`--rebuild` the old copy is usually removed.
`--rebuild`, `--rebuild-all` and `opencode/build.sh` refuse to start while an
OpenCode container is running (one with the host name `opencode`, or one made
from `localhost/agent-safe`). They list those containers and remove,
download and build nothing; leave OpenCode (or run `podman stop ID`) and run
the command again. They also refuse if podman cannot do this check. So the
old Wolfram image is never pruned while a running OpenCode container uses
it. Stopped containers and the `llama` container do not stop a rebuild. Do
not start OpenCode while a rebuild runs.

Only `opencode/setup-envs.sh` is sent to the OpenCode build (see
`opencode/.containerignore`), so your history, licenses and keys do not go
into the image.

`opencode/build.sh` cleans up build data by itself, so a stopped or failed
build does not leave gigabytes behind:

- Before the build it removes build containers left by earlier stopped builds,
  and the dangling images they kept.
- After the build (finished, failed, or stopped with Ctrl+C) it removes
  leftover build containers and dangling images (`podman image prune -f`).
  That usually includes the old Wolfram image, if the build downloaded a
  newer one. This is safe because the build does not start while an
  OpenCode container is running (see "Update the images").
- It removes ALL build containers (status `Storage`), not only the ones from
  this build. That includes containers you made by hand with `buildah from`.
- It never removes normal containers (such as `llama` or `opencode`) or named
  images (such as `localhost/agent-safe`, the llama.cpp images or the Wolfram
  image).
- If another image build seems to be running (`podman build`,
  `podman image build`, `buildah build` or `buildah bud`, for example in
  another terminal), it leaves build containers alone and says so. It does the
  same if it cannot check that, because `pgrep` (package `procps`) is
  missing. Remove them later by hand: `podman ps -a --external` (status
  `Storage`), then `podman rm ID`. A build started with options before the
  word `build` (for example `podman --log-level=debug build`) is not
  detected, so do not run one while `build.sh` runs.
- Ctrl+C first stops the build and waits for it, then cleans up. Press Ctrl+C
  again while it stops to force the stop. The script prints the build's
  process number, so you can also force it from another terminal with
  `kill -KILL` and that number. The cleanup itself ignores Ctrl+C, so it is
  not stopped half-way; if `podman rm` or `podman image prune` hangs there,
  you can stop it only from another terminal.
- A failed or stopped build still ends with an error status.
- The build cache stays: the unnamed images that `localhost/agent-safe` is
  built on are not dangling (another image is built on them), so
  `podman image prune -f` keeps them, and the next normal rebuild reuses the
  apt steps. The cleanup removes only the unnamed images that nothing is built
  on, such as the parts of the old `localhost/agent-safe` that the new one no
  longer uses. After a failed or stopped build, the steps that had already
  finished may be removed too, so the next try may run them again.

## Remove the images

To free the disk space of the OpenCode part:

    bash opencode/launch_opencode.sh --remove-images

It works from any folder, starts no container, and exits. It removes:

- the OpenCode image `localhost/agent-safe`,
- the Wolfram image `docker.io/wolframresearch/wolframengine:latest`,
- the base image named in the `FROM` line of `opencode/Containerfile`
  (now `ubuntu:24.04`),
- the cached build steps, with `podman image prune -f`. This removes ALL
  unused unnamed images on this computer, not only this setup's.

An image that is not on disk, or that podman could not check, is skipped
(the message is "Not on disk (or podman could not check), skipped: IMAGE").
If it cannot read the base image from the `Containerfile`, it says so and
skips it. The base image is removed last, after `podman image prune -f`
(the cached build steps are built on it). It does not ask: after its checks
it lists the images and removes them at once. If none of the named images is
on disk, it says so and runs only `podman image prune -f`. It refuses, and removes nothing, if a
container (running or stopped) was made from one of the named images, or has
the host name `opencode`. It also refuses, and removes nothing, if podman
cannot do these checks. If one removal fails, it says so, goes on with the
others and ends with an error status.

It does not touch the folders `data`, `wolfram-license`, `wolfram-kernel`,
`claude-data` and `podman-home`, the network `aibox`, the named llama.cpp
images, or the llama.cpp containers. (`podman image prune -f` can remove
unused unnamed images of any setup, llama.cpp too.) The next start builds the
OpenCode image again (long) and downloads the Wolfram image again (about
9 GB).

## The settings file

One section per model, and `[*]` for what all models share. A model's own
section wins over `[*]`. A line starting with `;` does nothing: remove the
`;` to use that setting. Write explanations on their own `;` line, never
after a value. Main options:

    version = 1

    [*]
    ; keep it on
    flash-attn = on
    ; context size in tokens
    ctx-size = 32768
    ; processor threads
    ; threads = 12
    ; context memory in a smaller format
    ; cache-type-k = q8_0
    ; cache-type-v = q8_0

    [Some-Model-Q4_K_M]
    model = /cache/Some-Model-Q4_K_M.gguf
    ctx-size = 65536

The section name is the file name without `.gguf`; `model =` is the path of
the file inside the container (the models folder is `/cache` there).

If `n-gpu-layers` and `n-cpu-moe` are left out, llama.cpp measures the free
memory and decides by itself what goes on the cards and what stays in RAM.
The file made by `llama_cpp/make_settings.sh` explains these options in
comments.

Only llama.cpp reads this file. GPU layers, cache types and the like are not
copied to OpenCode, which needs only each model's name and context size.

## OpenCode settings and models

Your own OpenCode settings (the default agent, other providers...) go in
`opencode/default_opencode.json`. Do not edit `opencode.json`: it is made again
from that file on every start.

The models in OpenCode are the ones the llama.cpp server lists, under the
provider `llama` (address `http://llama:PORT/v1`). Models under `llama` in
`default_opencode.json` that the server does not list are left out of
`opencode.json`; for the ones it lists, your own entries (name, output limit
and the rest) are kept, except the context size: it comes from the server
when the server tells it. If the server does not
tell a model's size, `make_json.py` uses the size given for that model in
`default_opencode.json`, else 32768, and says so when you start. The most
tokens in one answer is 4096 (or half the context, if that is smaller; never
less than 256) unless your entry sets it. To see what the server answers
(writes nothing):

    python3 opencode/make_json.py --debug

Other options of `make_json.py`: `--port N` (default: `PORT`, else 9931),
`--context N` (the size used when nothing else is known, default 32768),
`--output-tokens N` (default 4096), `-h`/`--help`.

## Good to know

- `launch_opencode.sh` needs llama.cpp to be running (`launch_ai.sh` starts
  it first), unless you give `--no-llama`. Without it, it prints "Cannot read the
  model list" and starts anyway: `opencode.json` is then a plain copy of
  `default_opencode.json`, so the models the server would list are missing.
  The same happens if `default_opencode.json` is not valid JSON
  (`make_json.py` says so).
- Only one OpenCode container can run at a time: the Wolfram license is tied
  to the host name (`opencode`) and the MAC address (from
  `opencode/mac_address`) that every OpenCode container gets.
- Starting again replaces the llama container, so the settings file is always
  applied.
- The agent sees only the project folder, plus its own history. The scripts
  refuse a project folder that is, contains or is inside `opencode/` (it holds
  your Wolfram license and keys). So this setup folder itself is refused too.
- With `launch_ai.sh` the agent also sees the models
  folder, read-only, at `/cache` (and `LLAMA_CACHE=/cache` is set), so
  `make_settings.sh` can be run inside OpenCode. The agent can read the model
  files but cannot change them. `opencode/launch_opencode.sh` alone shows no
  models folder unless you give `--models-dir DIR` (or `MODELS_DIR=DIR`). A
  models folder that is, contains or is inside `opencode/` is refused.
- The OpenCode container has no sound: `launch_opencode.sh` never passes the
  sound socket in, and there is no option to turn it on.
- Jupyter is not installed in the OpenCode image. Agents read `.ipynb`
  notebook files directly (they are JSON text) and can convert them with
  pandoc, for example `pandoc nb.ipynb -o nb.md`. Notebooks cannot be run in
  the container. To check that pandoc can read notebooks, run
  `pandoc --list-input-formats | grep ipynb` in the container. An image built
  before Jupyter was removed (December 2026) still has it until the next
  `bash opencode/launch_opencode.sh --rebuild`.
- To see what each model really runs with: `bash llama_cpp/get_llama_flags.sh`
  (loads every model once; experimental). `--no-load` shows only the models
  already started, `--keep` leaves each model loaded. The llama container must
  be running. Settings written before the command: `PORT` (default 9931) and
  `NAME` (the llama container, default `llama`). It shows the GPU memory too
  when `nvidia-smi` works on this computer.

## Security: what is and is not done

- Done: the agent runs in a container with only the project folder, without
  extra Linux privileges (`--cap-drop=ALL`, `--security-opt=no-new-privileges`);
  the models folder is shown to the agent read-only (it can read the models,
  not change them), so do not use a folder that holds anything private;
  the Wolfram Engine files (from the Wolfram image) are shown to the
  container read-only at `/opt/wolfram`, so the agent cannot change them;
  the llama.cpp port can be reached from this computer only (published on
  127.0.0.1); the OpenCode container publishes no port, unless you add one
  with `OPENCODE_PODMAN_ARGS`; the sound socket of this computer is not
  passed into the OpenCode container (it leads to the sound server, a
  program that runs as you on this computer); Wolfram has no internet
  access after `wolfram_no_internet.sh`; secrets are kept out of git
  (`.gitignore`).
- Written, NOT tested yet: firewall rules that stop the containers on
  `aibox` from reaching your home network and this computer
  (`security/load-aibox-guard.sh`). Until you have tested them (see below),
  do not rely on this setup as a security barrier.

### The firewall (`security/load-aibox-guard.sh`)

`opencode/launch_opencode.sh` runs it at each start, before the OpenCode
container starts. If it fails, OpenCode is not started. It prints the rules,
then loads them with `nft` into Podman's rootless network namespace (where
the network `aibox` lives), not into this computer's own firewall. It needs
no `sudo`, but it needs the command `nft` (package `nftables`). The script
stops if `nft` is missing.

- Blocked: traffic from the containers to private and local addresses
  (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`,
  `100.64.0.0/10`, IPv6 `fc00::/7` and `fe80::/10`). That covers your home
  network, most VPNs, and this computer's addresses on them. Also blocked:
  traffic from the containers to the network namespace itself, except DNS.
- Allowed: traffic between the containers on `aibox` (OpenCode reaches
  `llama`), DNS (container names such as `llama`), answers to allowed
  traffic, the llama.cpp page at `http://127.0.0.1:9931` on this computer,
  and the internet.
- Also blocked: the addresses and domains you list in
  `security/blacklist.txt` (see "The blacklist" below).
- Not blocked: this computer, if it has a public (not private) address.
- The rules last only while a container runs on `aibox`. A small holder
  container (`aibox-guard-hold`) keeps them in place until
  `launch_opencode.sh` ends.
- Undo: `bash security/load-aibox-guard.sh --undo`, or stop every container
  on `aibox`. To start OpenCode without the rules, remove the firewall lines
  from `opencode/launch_opencode.sh`.

Check while OpenCode runs (TODO: owner to run these and record the results):

    podman unshare --rootless-netns nft list table inet aibox_guard
    # inside the container:
    curl -m 5 http://192.168.1.1          # your router's address: expect a time-out
    curl -m 5 http://llama:9931/v1/models # expect the model list
    curl -m 5 -I https://example.com      # expect an answer (internet)

### The blacklist (`security/blacklist.txt`)

A list of places the containers on `aibox` must not reach, one per line. A
line can be an IPv4 address (`203.0.113.5`), an IPv4 range
(`203.0.113.0/24`), an IPv6 address or range (`2001:db8::/32`), or a domain
name (`example.com`). `#` starts a comment. As delivered, the file holds
only comments, so nothing extra is blocked.

`load-aibox-guard.sh` reads it each time it loads the rules, so a change
applies at the next start of OpenCode, or at once if you run
`bash security/load-aibox-guard.sh` again while OpenCode runs (see "Change
the rules while OpenCode runs" below). Before it loads the rules, it prints
each entry, and for a domain the addresses it found.

- A domain is turned into its addresses on this computer, when the rules
  are loaded (with `getent`). Only those addresses are blocked. Other names
  (`www.example.com`, `mail.example.com`) are not: list each one. Big
  services such as `google.com` use many addresses and change them often,
  so some of their traffic can still get through. Blocking by address is
  reliable only for a server with fixed addresses.
- A domain that gives no address is skipped, with a warning.
- A line that is not an address, a range or a domain stops the script, and
  then OpenCode does not start. The message names the line.
- Traffic between the containers on `aibox` (OpenCode to `llama`) is
  allowed before the list is checked, so the list cannot block it.
- Another list: `BLACKLIST=/path/to/list bash security/load-aibox-guard.sh`.
  This also works for a start:
  `BLACKLIST=/path/to/list bash opencode/launch_opencode.sh`. If the file
  is missing, only the standard rules are loaded.
- Undo: remove the line from the file (or put `#` before it), then start
  again or run `bash security/load-aibox-guard.sh` again.
  `bash security/load-aibox-guard.sh --undo` removes all the rules.

### Change the rules while OpenCode runs

You do not need to stop OpenCode. Edit `security/blacklist.txt`, then on
this computer (not inside the container), in the `AI_containers` folder:

    bash security/load-aibox-guard.sh                                  # load the list again
    podman unshare --rootless-netns nft list table inet aibox_guard    # see what is loaded

- The script prints the new rules, then replaces the old ones in one step.
  The running containers get the new rules at once.
- Run it on this computer. Inside the container it cannot work: there is
  no `nft` there, and the container has no right to change rules.
- To unblock something, remove its line (or put `#` back) and run the
  script again. Do not use `--undo` for this: it removes all the rules,
  also the block on your home network and this computer. To get them
  back, run the script again without `--undo`.
- A wrong line in the list stops the script before it changes anything,
  so the old rules stay loaded.
- To test from inside the container (needs only bash, not curl), use an
  address the script printed for your entry:

      timeout 5 bash -c 'exec 3<>/dev/tcp/ADDRESS/443' && echo "reached" || echo "NOT reached"

  Expect `NOT reached` for a listed address. A test with a domain name can
  still say `reached`: the container may get an address that was not in
  the list when the rules were loaded.
- Checked by the owner (December 2026): with `google.com` and
  `www.google.com` in the list, one of their addresses was not reached;
  after the two lines were taken out and the script was run again, it was
  reached. The block of the home network and this computer was not part
  of this check.

Check (TODO: owner to run these and record the results), with
`203.0.113.5` replaced by an entry from your list:

    podman unshare --rootless-netns nft list set inet aibox_guard blocked4
    # inside the container:
    curl -m 5 http://203.0.113.5          # expect a time-out

## Problems

- **llama.cpp does not start or stops:** `podman logs llama`. Out of memory:
  lower `ctx-size`, or write a smaller `n-gpu-layers`.
- **OpenCode does not show a model:** start llama.cpp and look at what it lists:
  `curl http://127.0.0.1:9931/v1/models`. A model that is not there has no
  section in the settings file: `bash llama_cpp/make_settings.sh
  llama_cpp/settings.ini` (or the name of your own settings file) prints the sections it would add; add `--write` to
  add them.
- **A model has the wrong context in OpenCode:** the server did not tell it.
  Set `ctx-size` for that model in the settings file, use the model once, and
  start again. `python3 opencode/make_json.py --debug` shows what the server says.
- **Disk is filling up:** `podman system df`, then `podman image prune -f`.
  If that frees little, look for leftover build containers with
  `podman ps -a --external` (status `Storage`). Remove each one by hand with
  `podman rm ID`, then run `podman image prune -f` again.
  `bash opencode/launch_opencode.sh --rebuild` also removes them, but it
  rebuilds the image (the apt steps come from the build cache; the Python
  packages, OpenCode, Claude Code and agy are downloaded again) and downloads
  the newest Wolfram image. `--rebuild-all` removes them too, but it
  downloads everything again (long). The build cache (the saved apt steps)
  stays on disk on purpose, so that `--rebuild` is fast; it is part of the
  space that `localhost/agent-safe` uses. The Wolfram image (about 9 GB)
  stays on disk on purpose, because the OpenCode container uses it; `podman image prune -f`
  does not remove it while it has its name (only an old copy that lost its
  name after a newer download). To remove all the images of the OpenCode
  part (OpenCode, Wolfram, the base image and the build cache), run
  `bash opencode/launch_opencode.sh --remove-images` (see "Remove the
  images"); the next start then builds and downloads them again.
- **Wolfram asks to activate again:** the container's host name or MAC
  address changed; do not remove `--hostname` and `--mac-address` from
  `launch_opencode.sh`, and do not change or delete `opencode/mac_address`
  (if it is missing or empty, `setup.sh` makes a new random address).
  Keep a backup of `opencode/wolfram-license/`.
- **"Container name already in use":** only the llama.cpp container has a
  fixed container name (`llama`). The OpenCode container has the fixed host
  name `opencode`, but podman chooses its container name.
  `launch_llama.sh` removes an old `llama` container before it starts a new
  one, so this message usually means two starts ran at the same time, or
  podman could not remove the old container (the script hides that error).
  Stop any other start, run `bash launch_ai.sh --stop` (it removes the
  `llama` container), and start again.