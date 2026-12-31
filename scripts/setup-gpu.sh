#!/usr/bin/env bash
# Copyright (c) 2026 Ebot Tabi. All rights reserved.
# Author: Ebot Tabi <ebot.tabi@gmail.com>

# Prepare a GPU machine: system packages, NVIDIA driver and the latest CUDA toolkit,
# a download environment with the Hugging Face CLI, and a separate vLLM environment.
set -euo pipefail

. "$(dirname -- "${BASH_SOURCE[0]}")/lib/log.sh"

CUDA_TOOLKIT=cuda-toolkit-13-5
LATEST_DRIVER=620   # newest driver branch, needed for every CUDA 13.5 feature
MIN_DRIVER=580      # oldest driver that runs CUDA 13 programs
VLLM=vllm==0.33.0
HF_HUB=huggingface-hub==2.5.0
PYTHON_VERSION=3.12
KEYRING_DEB=cuda-keyring_1.1-1_all.deb
KEYRING_SHA_2204=d93190d50b98ad4699ff40f4f7af50f16a76dac3bb8da1eaaf366d47898ff8df
KEYRING_SHA_2404=d2a6b11c096396d868758b86dab1823b25e14d70333f1dfa74da5ddaf6a06dba

usage() {
    cat <<'TEXT'
Usage: bash scripts/setup-gpu.sh [--check] [--keep-driver]
  (no option)    install everything. Run as root or with sudo rights.
  --check        only report what the machine has. Changes nothing.
  --keep-driver  do not touch the NVIDIA driver or system CUDA (Python packages still install).
Exit codes: 0 ready, 2 machine not usable, 20 reboot and run the same command again.
TEXT
}

fail() { log ERROR "$*"; exit 2; }

# driver_action <driver version or empty> <container: yes|no> <keep driver: yes|no>
# Prints: ok (leave it), upgrade (install the newest), or blocked (cannot be fixed here).
driver_action() {
    local major=${1%%.*} container=$2 keep=$3
    [[ $major =~ ^[0-9]+$ ]] || major=0
    if [[ $container == yes || $keep == yes ]]; then
        # A container uses the host's driver, so it cannot be changed from inside.
        if (( major >= MIN_DRIVER )); then echo ok; else echo blocked; fi
    elif (( major >= LATEST_DRIVER )); then echo ok
    else echo upgrade
    fi
}

in_container() {
    [[ -f /.dockerenv ]] || systemd-detect-virt --container --quiet 2>/dev/null
}

driver_version() {
    nvidia-smi --query-gpu=driver_version --format=csv,noheader 2>/dev/null | head -n 1 || true
}

install_cuda() {
    local release=$1 want tmp
    case $release in
        22.04) want=$KEYRING_SHA_2204 ;;
        24.04) want=$KEYRING_SHA_2404 ;;
    esac
    tmp=$(mktemp -d)
    run 'download NVIDIA keyring' curl -fsSL -o "$tmp/$KEYRING_DEB" \
        "https://developer.download.nvidia.com/compute/cuda/repos/ubuntu${release//./}/x86_64/$KEYRING_DEB"
    run 'verify NVIDIA keyring checksum' sha256sum -c - <<< "$want  $tmp/$KEYRING_DEB" \
        || fail 'NVIDIA keyring checksum does not match'
    run 'install NVIDIA keyring' $SUDO dpkg -i "$tmp/$KEYRING_DEB"
    rm -rf "$tmp"
    run 'refresh package lists with NVIDIA repository' $SUDO apt-get update
    run 'install NVIDIA driver and CUDA toolkit' \
        $SUDO apt-get install -y "linux-headers-$(uname -r)" cuda-drivers "$CUDA_TOOLKIT"
}

save_packages() {
    "$1" pip freeze --python "$2" | tee "$3"
}

install_python() {
    local root=$1 uv=$1/.venv-bootstrap/bin/uv
    local download_py=$1/.venv/bin/python serve_py=$1/.venv-serve/bin/python
    [[ -x $uv ]] || {
        run 'create bootstrap environment' python3 -m venv "$root/.venv-bootstrap"
        run 'install uv' "$root/.venv-bootstrap/bin/pip" install uv
    }
    run "install Python $PYTHON_VERSION" "$uv" python install "$PYTHON_VERSION"

    # One environment for downloads, one for the server: vLLM pins its own torch.
    [[ -x $download_py ]] || run 'create .venv for downloads' \
        "$uv" venv --python "$PYTHON_VERSION" "$root/.venv"
    run 'install Hugging Face download tools' \
        "$uv" pip install --python "$download_py" "$HF_HUB" hf_xet
    run 'check Hugging Face download tools' \
        "$download_py" -c 'import huggingface_hub, hf_xet'

    [[ -x $serve_py ]] || run 'create .venv-serve for vLLM' \
        "$uv" venv --python "$PYTHON_VERSION" "$root/.venv-serve"
    run "install $VLLM" "$uv" pip install --python "$serve_py" "$VLLM" --torch-backend auto
    run 'check package versions agree' "$uv" pip check --python "$serve_py"

    mkdir -p "$root/logs"
    run 'record download packages' save_packages "$uv" "$download_py" "$root/logs/packages-download.txt"
    run 'record serve packages' save_packages "$uv" "$serve_py" "$root/logs/packages-serve.txt"
}

# A real calculation on every GPU finds a driver and torch that do not work together.
gpu_test() {
    "$1" - <<'PY'
import torch

assert torch.cuda.is_available(), "torch cannot see a GPU"
for index in range(torch.cuda.device_count()):
    device = f"cuda:{index}"
    x = torch.randn(512, 512, device=device, dtype=torch.bfloat16, requires_grad=True)
    y = (x @ x).float().square().mean()
    y.backward()
    torch.cuda.synchronize(device)
    assert torch.isfinite(y) and torch.isfinite(x.grad).all(), f"bad result on {device}"
    gpu = torch.cuda.get_device_properties(index)
    print(f"{device} {gpu.name} {gpu.total_memory / 2**30:.0f} GiB: ok")
print(f"torch {torch.__version__}, CUDA {torch.version.cuda}")
PY
}

main() {
    local check=no keep=no
    while (( $# )); do
        case $1 in
            --check) check=yes ;;
            --keep-driver) keep=yes ;;
            -h|--help) usage; return 0 ;;
            *) usage >&2; return 2 ;;
        esac
        shift
    done

    local root release container=no driver action
    root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
    log_start setup-gpu "$root"
    LOG_STEP='check the machine'
    log INFO "$LOG_STEP"
    [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]] || fail 'needs Linux on x86_64'
    release=$(sed -n 's/^VERSION_ID=//p' /etc/os-release | tr -d '"')
    grep -qx 'ID=ubuntu' /etc/os-release && [[ $release == 22.04 || $release == 24.04 ]] \
        || fail 'needs Ubuntu 22.04 or 24.04'
    ! in_container || container=yes
    if command -v nvidia-smi >/dev/null; then
        SOFT=1 run 'NVIDIA check' nvidia-smi || true
        LOG_STEP='check the machine'
    fi
    driver=$(driver_version)
    action=$(driver_action "$driver" "$container" "$keep")
    log INFO "Ubuntu $release, container: $container, NVIDIA driver: ${driver:-none}, driver action: $action"
    # 0x10de is NVIDIA. This works on a new machine with no driver and no extra tools.
    [[ -n $driver ]] || grep -qs 0x10de /sys/bus/pci/devices/*/vendor || fail 'no NVIDIA GPU found'
    [[ $action != blocked ]] \
        || fail "driver must be $MIN_DRIVER or newer and cannot be changed here. Pick another machine."
    if [[ $check == yes ]]; then
        log OK 'Check only: nothing was changed.'
        return 0
    fi

    SUDO=''
    (( EUID == 0 )) || SUDO='sudo'
    export DEBIAN_FRONTEND=noninteractive
    run 'refresh package lists' $SUDO apt-get update
    run 'install system packages' $SUDO apt-get install -y ca-certificates curl git rsync tmux \
        pciutils build-essential python3-venv python3-pip

    if [[ $container == no && $keep == no ]]; then
        if [[ $action == upgrade ]]; then
            install_cuda "$release"
            log WARN 'REBOOT NEEDED: run "sudo reboot", then run this script again.'
            return 20
        fi
        if ! SOFT=1 run 'look for the CUDA toolkit' dpkg -s "$CUDA_TOOLKIT"; then
            install_cuda "$release"
        fi
        # A changed driver stops answering until the machine restarts.
        if ! SOFT=1 run 'check the NVIDIA driver answers' nvidia-smi; then
            log WARN 'REBOOT NEEDED: run "sudo reboot", then run this script again.'
            return 20
        fi
    fi

    install_python "$root"
    run 'test every GPU' gpu_test "$root/.venv-serve/bin/python"
    log OK 'Setup done. Next: bash scripts/prepare-dirs.sh'
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
