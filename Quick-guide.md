# Quick guide

How to build, start and stop this setup. Run every command from the
`AI_containers` folder. Images are built or downloaded; containers are
started from them and stopped.

**1. Build or download the images** (once, and again to update them):

    bash llama_cpp/launch_llama.sh --rebuild          # download llama.cpp (graphics cards)
    bash llama_cpp/launch_llama.sh --rebuild --cpu    # download llama.cpp (processor only)
    bash opencode/launch_opencode.sh --rebuild        # build OpenCode, get the newest Wolfram image
    bash opencode/launch_opencode.sh --rebuild-all    # the same, built again from scratch (long)

Each command only builds or downloads, then exits. Each OpenCode build gets
the newest Wolfram image (about 9 GB the first time; afterwards only a newer
version is downloaded). The first OpenCode build takes long and uses a lot
of disk. If you skip it, the first start of OpenCode builds the image and
downloads the Wolfram image; for the web version, run it before the first
start. All four commands also run
`podman image prune -f`, which removes unused unnamed images (images without
a name, usually left over from builds).

**2. Make a settings file** (once; your `.gguf` models must be in the models
folder: `$LLAMA_CACHE`, else `~/.cache/llama.cpp`; or add `--models-dir DIR`):

    bash llama_cpp/make_settings.sh llama_cpp/my_setup.ini --write

**3. Start**

    bash launch_ai.sh llama_cpp/my_setup.ini --project ~/my-project -- opencode
    bash launch_ai.sh llama_cpp/my_setup.ini --project ~/my-project
    bash llama_cpp/launch_llama.sh llama_cpp/my_setup.ini
    bash opencode/launch_opencode.sh --dir ~/my-project opencode

In order: OpenCode in this terminal; a bash shell in the OpenCode container;
OpenCode as a web page in the browser; only llama.cpp (its page opens in the
browser); only the OpenCode container (llama.cpp must already run). The first
three start llama.cpp, wait for it, then start OpenCode. `~/my-project` is the
only folder the agent can work in. For CPU mode (no graphics cards) add
`--cpu` to any of the first four commands, before `--` (for example
`bash launch_ai.sh llama_cpp/my_setup.ini --cpu --project ~/my-project -- opencode`).
If your models are in another folder, add `--models-dir DIR` to any of the
first four in the same way. In the fifth command `--models-dir DIR` is
optional: it only shows the models to the agent, read-only at `/cache`; put
it before `opencode`. The web page asks for a
password: it is printed at the start and saved in `opencode/web_password`
(unless you set `OPENCODE_PASSWORD`).

**4. Stop**

- Terminal version: leave OpenCode, or type `exit` in the bash shell.
- OpenCode container is removed and llama.cpp is stopped too.
- `launch_opencode.sh` alone: leaving it removes the OpenCode container;
  llama.cpp keeps running.
- `launch_llama.sh` alone returns at once; llama.cpp keeps running.

Stop llama.cpp by hand (also after llama.cpp failed to start, which leaves
the llama container in place so you can read `podman logs llama`):

    bash launch_ai.sh --stop                  # stops and removes the llama container
    bash llama_cpp/launch_llama.sh --stop     # the same

**5. Remove the images**

    bash opencode/launch_opencode.sh --remove-images

It asks first, then removes the OpenCode image, the Wolfram image, the base
image (the image the OpenCode image is built on, named in the `FROM` line of
`opencode/Containerfile`, now `ubuntu:24.04`) and the build cache (saved
build steps), with `podman image prune -f`, which also removes ALL other
unused unnamed images on this computer. It refuses, and removes nothing, if
any container (running or stopped) was made from one of these images or has
the host name `opencode`. It also refuses if podman cannot do these checks.
It keeps the named llama.cpp images. The next
start builds and downloads them again (long; Wolfram about 9 GB). To see the
disk used:

    podman image ls       # images and their sizes
    podman system df      # disk used by images, containers and volumes

**6. Help**

    bash launch_ai.sh --help
    bash llama_cpp/launch_llama.sh --help
    bash opencode/launch_opencode.sh --help
    bash llama_cpp/make_settings.sh --help

More details: `README.md` in the `AI_containers` folder, sections "First
time", "Every day", "Update the images" and "Remove the images".