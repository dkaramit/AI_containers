# nvidia-toolkit

## What this is
The NVIDIA Container Toolkit lets Podman containers use the NVIDIA
graphics card. Without it, llama.cpp in a container runs on the CPU only,
which is much slower.

## When to use this
- First setup of a new Linux install.
- After an NVIDIA driver update (the card description file must be rewritten).

## How to run
    ./install.sh

or, if the file is not executable: `bash install.sh`. It uses `sudo`, so it
asks for your password. It stops at the first error.

## What the script does
1. Checks the NVIDIA driver works (nvidia-smi).
2. Installs a few small prerequisite packages (ca-certificates, curl,
   gnupg2).
3. Adds NVIDIA's package source to apt, with its signing key
   (/etc/apt/sources.list.d/nvidia-container-toolkit.list and
   /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg).
4. Installs the nvidia-container-toolkit package (latest version).
5. Writes /etc/cdi/nvidia.yaml, the card description file.
- 5b. Checks the Podman version. If it is older than 5, lowers the file's
   version number from 0.7.0 to 0.6.0 and removes the additionalGids
   entries, because old Podman cannot read the newest file format.
   Then, with any Podman version, lists the GPU devices in the file
   (nvidia-ctk cdi list).
6. Runs a test container that prints the GPU details (image
   docker.io/nvidia/cuda:12.3.0-base-ubuntu22.04; the container is removed
   afterwards, the image stays on disk).

## How to know it worked
The last step prints a table that names your graphics card.

## If something goes wrong
- nvidia-smi fails: the driver is not installed or not loaded. Fix that first.
- "CDI device nvidia.com/gpu=all not found": run the script again to
  rewrite the card description file.
- Permission denied on /dev/nvidia*: run
  sudo usermod -aG video $USER, log out and back in, and add
  --group-add keep-groups to the podman run command.

## How to undo
    sudo apt-get remove nvidia-container-toolkit
    sudo rm /etc/cdi/nvidia.yaml

The script also left NVIDIA's package source and signing key (step 3) and
the test image (step 6). TODO: owner to decide whether to add their removal
here.

## Source
https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html