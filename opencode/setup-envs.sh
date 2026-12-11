#!/usr/bin/env bash
set -euo pipefail

python3 -m venv /opt/python

/opt/python/bin/python -m pip install --no-cache-dir \
    jupyterlab \
    numpy \
    scipy \
    ipympl \
    matplotlib \
    pytest \
    Pillow \
    vegas \
    tqdm