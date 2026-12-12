# llama_cpp

## What this is
Runs the llama.cpp model server in a Podman container on the private network
"aibox". Other containers on that network, such as opencode, reach it at
http://llama:9931/v1. From your own computer the web page is at
http://localhost:9931. Other devices on your home network cannot reach it.

## Files
- `launch_llama.sh`: starts or stops the server, or downloads the newest
  image.
- `settings.ini`: the model settings. Make it with `make_settings.sh`. Any
  file in this format works, so you can keep several (fast.ini,
  big-context.ini...).
  TODO: owner to confirm whether `settings.ini` is kept in git.
  `.gitignore` does not exclude it (its copy `settings.ini.bak` is excluded
  by `*.bak`).
- `get_llama_flags.sh`: shows the options each model was really started with.
- `make_settings.sh`: makes a settings file from the models in the models
  folder, or adds the new models to one (see "Adding new models").
- `tune_settings.sh`: finds, for one context size, GPU settings that load
  each model on this computer, and writes them to a new settings file (see
  "Tuning the load settings").

## How to run
    bash launch_llama.sh --rebuild    only the first time: downloads the image
    bash make_settings.sh --write     only the first time: makes settings.ini
    bash launch_llama.sh settings.ini

In CPU mode add `--cpu` to both `launch_llama.sh` commands. A normal start
never downloads the llama.cpp image. If the image is not on this computer
(or podman cannot check), the script stops before it changes anything
(no network is made, the old container is not removed) and shows the
`--rebuild` command that downloads it. `setup.sh` downloads it for you
(its step 3).

The settings file is required. Safe to run again: it replaces the old
container and reuses the network (it makes the network "aibox" if missing).
The script returns at once. By default it opens the web page in the browser
(needs `curl` and `xdg-open`; without them the page is not opened) as soon as
the server answers (it gives up after about 2 minutes, or when the container
stops).

Other commands:

    bash launch_llama.sh --stop     stop and remove the container
    bash launch_llama.sh --rebuild  download the newest image, then exit
    bash make_settings.sh           print what it would write, without writing

Add `--models-dir DIR` to `launch_llama.sh` or `make_settings.sh` to use
another models folder.

Options of `launch_llama.sh`:

    --models-dir DIR  folder that holds the models (mounted read-only)
    --cpu             run on the processor only, no GPU (image ...:server
                      instead of ...:server-cuda); with --rebuild: download
                      the CPU image
    --rebuild         download the newest image, remove unused unnamed
                      images (podman image prune -f), then exit. This is
                      the only way this script downloads the image
    --stop            stop and remove the container, then exit
    --no-browser      do not open the web page
    -h, --help        show the help

Settings written before the command: `PORT` (see below), `LLAMA_CACHE`
(same as `--models-dir`; the option wins), `NO_BROWSER=1` (same as
`--no-browser`), `LLAMA_CPU=1` (same as `--cpu`).

## Settings
Everything about the models is in the settings file: one `[section]` per
model, and a `[*]` section for what every model shares. Put
`flash-attn = on` in `[*]`. Each model section needs
`model = /cache/the-file.gguf` (the path inside the container).
`make_settings.sh` writes all of this for you (see "Adding new models").

The models folder (`--models-dir DIR`, or the `LLAMA_CACHE` variable; the
option wins; default ~/.cache/llama.cpp) is mounted read-only at /cache, so
nothing in it can be changed. The settings file is mounted read-only at
/presets/settings.ini. The variable `PORT` [default: 9931] sets the port; if
you change it, opencode must use the same port (`launch_ai.sh --port N` takes
care of that).

## Adding new models
    bash make_settings.sh                 print what it would write
    bash make_settings.sh --write         write it
    bash make_settings.sh my_setup.ini --models-dir /data/models --write

It looks for `.gguf` files in the models folder and its subfolders (the same
folder `launch_llama.sh` uses; it must exist). It does not need the server
and uses no network. Without a file name it uses `settings.ini` in this
folder. Without `--write` it only prints the result.

- If the settings file does not exist, it makes a new one: `version = 1`, a
  short explanation, a `[*]` section (`flash-attn = on`, `ctx-size = 32768`,
  and other options commented out with a note), and one section per model.
  If the folder has no model, it writes nothing and stops with an error. The
  folder the new file goes in must exist.
- If the file exists, it adds a section at the end only for the models that
  are not in it yet: files already named in a `model =` line (active or
  commented out), or whose section name is already used, are skipped. It
  never changes the lines already in the file. With `--write` it first saves
  a copy next to the file with `.bak` added (for example
  `settings.ini.bak`); an older copy is replaced. If there is nothing new, it
  writes nothing, not even the copy. If the file holds only empty lines or
  spaces, the new text is the same as for a new file (still with the `.bak`
  copy first).

Each model section has `model = /cache/...`, its own active `ctx-size` (the
value from `[*]`, else 32768), which replaces the `[*]` value, and
`n-gpu-layers` and `n-cpu-moe` commented out. Change them for that model;
remove the `;` from `n-gpu-layers` or `n-cpu-moe` to use them. Because each
model section has its own `ctx-size`, changing `ctx-size` in `[*]` later does
not change the model sections.

The section name is the file name without `.gguf` (and without
`-00001-of-0000N` for a split model, of which only the first part is used).
If two files give the same name, the folder name is put in front
(`folder/name`), then `-2`, `-3` if needed. For a Hugging Face download (in
`models--A--B/snapshots/<hash>/`) the folder name is `A/B`, never the hash.
If one such download has `.gguf` files in more than one snapshot folder, the
script prints a warning naming it, and still lists all of them.
If you rename a section, opencode sees it as a new model; also change
`opencode/default_opencode.json` if it names that model.

Links to folders are not followed. Links to files are used. Links must be
relative and stay inside the models folder (as Hugging Face makes them);
other links are skipped, because they would not work in the container.
Broken links are skipped too. A folder that cannot be read is skipped with a
note.

Files whose name starts with `mmproj` get no section. If a folder has one,
each model in that folder gets an `mmproj =` line; if it has more, they are
written commented out, so you can pick one.

TODO: confirm that "mmproj" is the right preset key (the presets use the llama-server option names without `--`).

TODO: if llama-server also lists models it downloaded itself under their own name (owner/repo:QUANT), they may appear twice: once under that name and once under the section name made here; check with: podman logs llama

## Seeing the real model options
    bash get_llama_flags.sh             load each model once, show its options, unload it
    bash get_llama_flags.sh --no-load   only the models already started
    bash get_llama_flags.sh --keep      do not unload each model after checking it

It also shows the GPU memory used (when `nvidia-smi` works on this
computer), and ends with a summary table. The llama container must be
running. Settings written before the command: `PORT` [9931] and `NAME` (the
container name) [llama]. Loading every model can take several minutes.

## Tuning the load settings
    bash launch_llama.sh --stop
    bash tune_settings.sh settings.ini --ctx-size 65536
    bash launch_llama.sh settings.tuned.ini

For the context size you give, it looks for each model's `n-gpu-layers`
(and `n-cpu-moe` for a mixture-of-experts model) that loads on this
computer. The rule: load the model and wait for the answer; if it fails,
lower the GPU memory used by about 10% and try again.

- Each try starts a fresh container `llama-tune` with only that model (the
  same GPU image, network `aibox` and flags as `launch_llama.sh`; the port,
  `TUNE_PORT` [9932], is published on 127.0.0.1 only). It loads the model
  with a short chat request. A try is OK when the server answers with HTTP
  200 and at least one choice within `--timeout` seconds [600]. The
  container is removed after each try, so the GPU memory is free again.
- Normal model: `n-gpu-layers` starts at all layers (the layer count + 1)
  and goes down by `--step` percent [10] of the layers each time, down to 0.
- Mixture-of-experts model: `n-gpu-layers` stays at all layers, and
  `n-cpu-moe` starts at 0 and goes up by `--step` percent of the layers, up
  to all layers. If that still fails, `n-gpu-layers` goes down as for a
  normal model.
- The layer count, and whether a model is mixture-of-experts, are read from
  the `.gguf` file. If they cannot be read, the model is skipped ("layer
  count unknown, not tuned"). If no try works, the model "did not load". A
  model whose file is not a normal file inside the models folder is skipped
  too ("model file not inside the models folder or not a normal file, not
  tuned").
- It prints one line per try and a summary table at the end.

The result goes to a NEW file: by default the settings file name with
`.tuned.ini` in place of `.ini` (`settings.ini` -> `settings.tuned.ini`), or
`--out FILE`. The settings file you give is never changed. If the new file
exists, it is first copied to `FILE.bak` (an older `.bak` is replaced).
`--out FILE` (and `FILE.bak`) cannot be the settings file you give; the
script refuses. It also refuses if `FILE.bak` is a link (symbolic link). In
each section that loaded, it sets `ctx-size`, `n-gpu-layers` (and
`n-cpu-moe`), below the comment `; tune_settings.sh DATE: loaded at ctx-size
N`; these replace the old active `ctx-size` line and the active or
commented-out `n-gpu-layers` (and `n-cpu-moe`) lines of that section. A
model that did not load, or was skipped, keeps its lines and gets one
comment line that says so. All other lines and sections stay as they are.
The file is written only at the end; after Ctrl+C nothing is written (the
`llama-tune` container and the temporary folder are still removed).

Options: `--ctx-size N` (required), `--models-dir DIR` (as for
`launch_llama.sh`), `--out FILE` (refused if `FILE.bak` is a link),
`--only SECTION` (tune only this model; give it more than once for more),
`--step PERCENT` [10], `--timeout SECONDS` [600], `-h`/`--help`.

Good to know:

- It takes a while: each try loads the model again.
- The `llama` container must not run (the GPU memory must be free). The
  script refuses and tells you to run `bash launch_llama.sh --stop`; it does
  not stop it for you.
- It refuses while another `llama-tune` container runs (another run of the
  script). If no other run is going on, remove the leftover container with
  `podman rm -f llama-tune`.
- It makes the network `aibox` if it is missing (as `launch_llama.sh` does).
- GPU only: `--cpu` and `LLAMA_CPU=1` are refused.
- It never downloads the llama.cpp image (if it is missing, it shows the
  `--rebuild` command) and downloads no model. It uses no internet itself.
- The values found are for this computer, with this much free GPU memory.
- If `n-gpu-layers` and `n-cpu-moe` are left out, llama.cpp chooses by
  itself ("fit").
  TODO: confirm whether setting n-gpu-layers turns off llama.cpp's automatic
  fit.

## Needs
- The nvidia-toolkit folder set up first (GPU access). Not needed with
  `--cpu`.
- The llama.cpp image on this computer: `bash launch_llama.sh --rebuild`
  (with `--cpu` for the CPU image).
- `python3` for `make_settings.sh`, `get_llama_flags.sh` and
  `tune_settings.sh`.
- For `tune_settings.sh`: the GPU image and the nvidia-toolkit folder set up
  (it has no CPU mode).

## How to know it worked
    podman logs llama
It should list your models under "Available models" and say it is listening.
A model loads only when something asks for it.

## How to stop and remove
    bash launch_llama.sh --stop

## If something goes wrong
- "unresolvable CDI devices": redo the nvidia-toolkit folder.
- Out of memory when a model loads: in the settings file lower `ctx-size`
  or `n-gpu-layers`, or raise `n-cpu-moe`.
- A model is missing from the list: it needs a section in the settings file.
  `bash make_settings.sh` prints the sections it would add; add `--write` to
  add them (see "Adding new models").
