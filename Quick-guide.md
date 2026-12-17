# Quick guide

How to build, start and stop this setup. Run every command from the
`AI_containers` folder. Images are built or downloaded; containers are
started from them and stopped.

**1. Build or download the images** (once, and again to update them):

    bash llama_cpp/launch_llama.sh --rebuild          # download llama.cpp (graphics cards)
    bash llama_cpp/launch_llama.sh --rebuild --cpu    # download llama.cpp (processor only)
    bash opencode/launch_opencode.sh --rebuild        # build OpenCode, get the newest Wolfram image
    bash opencode/launch_opencode.sh --rebuild-all    # the same, built again from scratch (long)

Each command only builds or downloads, then exits. Run the llama.cpp command
before the first start (the second line for CPU mode): a normal start never
downloads the llama.cpp image (it stops and shows the command, with the full
path of `launch_llama.sh`). Each OpenCode build gets the newest Wolfram
image (about 9 GB the first time; afterwards only a newer version is
downloaded). The first OpenCode build takes long and uses a lot of disk.
If you skip it, the first start of OpenCode builds the image and downloads
the Wolfram image. All four commands also run
`podman image prune -f`, which removes unused unnamed images (images without
a name, usually left over from builds). The two OpenCode commands refuse,
and do nothing, while an OpenCode container is running.

**2. Make a settings file** (once; your `.gguf` models must be in the models
folder: `$LLAMA_CACHE`, else `~/.cache/llama.cpp`; or add `--models-dir DIR`):

    bash llama_cpp/make_settings.sh llama_cpp/my_setup.ini --write

**3. Start**

    bash launch_ai.sh llama_cpp/my_setup.ini --project ~/my-project -- opencode
    bash launch_ai.sh llama_cpp/my_setup.ini --project ~/my-project
    bash llama_cpp/launch_llama.sh llama_cpp/my_setup.ini
    bash opencode/launch_opencode.sh --project ~/my-project opencode
    bash launch_ai.sh --no-llama --project ~/my-project -- opencode

In order: OpenCode in this terminal; a bash shell in the OpenCode container;
only llama.cpp (its page opens in the browser); only the OpenCode container
(llama.cpp must already run, or OpenCode has no llama.cpp models); only
OpenCode, without llama.cpp (no settings file, no llama.cpp models). The
first two start llama.cpp, wait for it, then start OpenCode. `~/my-project`
is the only folder the agent can work in. For CPU mode (no graphics cards)
add `--cpu` to any of the first three commands (before `--` where there is
one), for example:

    bash launch_ai.sh llama_cpp/my_setup.ini --cpu --project ~/my-project -- opencode

If your models are in another folder, add `--models-dir DIR` to any of the
first three or to the fifth (before `--` where there is one). In the fourth
command `--models-dir DIR` is optional: it only shows the models to the
agent, read-only at `/cache`; put it before `opencode`. The fifth command
still shows the models folder at `/cache`, so that folder must exist.

**4. Stop**

- `launch_ai.sh`: leave OpenCode, or type `exit` in the bash shell. The
  OpenCode container is removed and the llama container this run started
  is stopped and removed too (also on Ctrl+C). A start that stops before
  the old llama container is replaced (for example: image, settings file
  or models folder missing) does not touch a llama container that is
  already running (also one you started with `llama_cpp/launch_llama.sh`).
  If starting the new container fails, the old one is already removed,
  and a new container, if one was made, is removed too. With `--no-llama`,
  llama.cpp is not stopped.
- `launch_opencode.sh` alone: leaving it removes the OpenCode container;
  llama.cpp keeps running.
- `launch_llama.sh` alone returns at once; llama.cpp keeps running.

Stop llama.cpp by hand (also after `launch_ai.sh` said "The llama container
stopped" or "llama.cpp did not answer in time": then it leaves the llama
container in place so you can read `podman logs llama`):

    bash launch_ai.sh --stop                  # stops and removes the llama container
    bash llama_cpp/launch_llama.sh --stop     # the same

**5. Remove the images**

    bash opencode/launch_opencode.sh --remove-images

It does not ask: it removes at once the OpenCode image, the Wolfram image,
the base image (the image the OpenCode image is built on, named in the
`FROM` line of `opencode/Containerfile`, now `ubuntu:24.04`) and the build
cache (saved build steps), with `podman image prune -f`, which also removes
ALL other unused unnamed images on this computer. It refuses, and removes
nothing, if any container (running or stopped) was made from one of these
images or has the host name `opencode`. It also refuses if podman cannot do
these checks. It keeps the named llama.cpp images. The next OpenCode start
builds the OpenCode image again (long) and downloads the Wolfram image again
(about 9 GB). To see the disk used:

    podman image ls       # images and their sizes
    podman system df      # disk used by images, containers and volumes

**6. Block or unblock a site while OpenCode runs**
  
  Edit `security/blacklist.txt` (one address or domain per line; `#` turns a
  line off), then on this computer, not inside the container:
 
      bash security/load-aibox-guard.sh                                  # load the list again
      podman unshare --rootless-netns nft list table inet aibox_guard    # see what is loaded
  
  The running containers get the new rules at once. To unblock, remove the
  line (or put `#` back) and run the script again. Do not use `--undo` for
  this: it removes all the rules, also the block on your home network.
  Test inside the container with an address the script printed:

      timeout 5 bash -c 'exec 3<>/dev/tcp/ADDRESS/443' && echo "reached" || echo "NOT reached"

**7. Help**

    bash launch_ai.sh --help
    bash llama_cpp/launch_llama.sh --help
    bash opencode/launch_opencode.sh --help
    bash llama_cpp/make_settings.sh --help

More details: `README.md` in the `AI_containers` folder, sections "First
time", "Every day", "Update the images" and "Remove the images".