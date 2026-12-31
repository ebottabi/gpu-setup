#!/usr/bin/env bash
# Copyright (c) 2026 Ebot Tabi. All rights reserved.
# Author: Ebot Tabi <ebot.tabi@gmail.com>

# Create the working folders under outputs/. Safe to run again.
set -euo pipefail

usage() { echo 'Usage: bash scripts/prepare-dirs.sh [--disk /path/on/a/big/disk]'; }

disk=''
while (( $# )); do
    case $1 in
        --disk) [[ $# -ge 2 && -n $2 ]] || { usage >&2; exit 2; }; disk=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
out=$root/outputs
. "$root/scripts/lib/log.sh"
log_start prepare-dirs "$root"

if [[ -n $disk ]]; then
    run "create $disk/gpu-setup-outputs" mkdir -p -- "$disk/gpu-setup-outputs"
    target=$(cd -- "$disk/gpu-setup-outputs" && pwd -P)
    if [[ -L $out ]]; then
        [[ $(cd -- "$out" && pwd -P) == "$target" ]] \
            || { log ERROR "outputs/ already points somewhere else"; exit 2; }
    else
        # rmdir only removes an empty folder, so existing results are never lost.
        [[ ! -e $out ]] || rmdir -- "$out" 2>/dev/null \
            || { log ERROR "outputs/ has files in it. Move them first."; exit 2; }
        run "link outputs/ to $target" ln -s -- "$target" "$out"
    fi
fi

run 'create working folders' mkdir -p -- "$out"/{weights,logs}
run 'check free disk space' df -h -- "$out/"
log OK "Folders ready under $out"
