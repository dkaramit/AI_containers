#!/usr/bin/env bash
# Installs the NVIDIA Container Toolkit so Podman containers can use the GPU.
# Safe to run more than once. Stops at the first error.
set -euo pipefail

echo "== 1. Checking the NVIDIA driver =="
if ! nvidia-smi > /dev/null 2>&1; then
  echo "nvidia-smi failed. Install or fix your NVIDIA driver first."
  exit 1
fi

echo "== 2. Installing prerequisites =="
sudo apt-get update
sudo apt-get install -y --no-install-recommends ca-certificates curl gnupg2

echo "== 3. Adding NVIDIA's package source =="
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | sudo gpg --batch --yes --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
  | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
  | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list > /dev/null

echo "== 4. Installing the toolkit (latest version) =="
sudo apt-get update
sudo apt-get install -y nvidia-container-toolkit


echo "== 5. Writing the card description file =="
sudo mkdir -p /etc/cdi
sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml

echo "== 5b. Making the file readable by older Podman =="
# Podman older than version 5 cannot read the newest file format.
PODMAN_MAJOR=$(podman --version | sed -E 's/[^0-9]*([0-9]+).*/\1/')
if [ "$PODMAN_MAJOR" -lt 5 ]; then
  echo "Podman $PODMAN_MAJOR detected, applying the compatibility fix."
  sudo sed -i 's/^cdiVersion: 0.7.0/cdiVersion: 0.6.0/' /etc/cdi/nvidia.yaml
  sudo sed -i '/additionalGids:/,+2d' /etc/cdi/nvidia.yaml
else
  echo "Podman $PODMAN_MAJOR detected, no fix needed."
fi
nvidia-ctk cdi list


echo "== 6. Testing a container can see the GPU =="
podman run --rm \
  --device nvidia.com/gpu=all \
  --security-opt=label=disable \
  docker.io/nvidia/cuda:12.3.0-base-ubuntu22.04 \
  nvidia-smi

echo "Done. If a table with your graphics card is shown above, it worked."