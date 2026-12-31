#!/usr/bin/env bash
# Copyright (c) 2026 Ebot Tabi. All rights reserved.
# Author: Ebot Tabi <ebot.tabi@gmail.com>

# Download model weights from Hugging Face and verify every file. Resumes a stopped download.
set -euo pipefail

usage() {
    cat <<'TEXT'
Usage: bash scripts/pull-weights.sh <owner/repo> [--revision REV] [--name NAME]
  <owner/repo>    Hugging Face model, for example Qwen/Qwen3.5-9B
  --revision REV  branch, tag or commit. Default: main. Pin a commit for repeatable runs.
  --name NAME     folder under outputs/weights/. Default: the repo name after the slash.
Examples:
  bash scripts/pull-weights.sh Qwen/Qwen3.5-9B
  bash scripts/pull-weights.sh Qwen/Qwen3.5-9B --revision c202236235762e1c871ad0ccb60c8ee5ba337b9a
  bash scripts/pull-weights.sh Qwen/Qwen3.5-4B --name 4b
TEXT
}

repo='' revision=main name=''
while (( $# )); do
    case $1 in
        --revision) [[ $# -ge 2 && -n $2 ]] || { usage >&2; exit 2; }; revision=$2; shift 2 ;;
        --name) [[ $# -ge 2 && -n $2 ]] || { usage >&2; exit 2; }; name=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        -*) usage >&2; exit 2 ;;
        *) [[ -z $repo ]] || { usage >&2; exit 2; }; repo=$1; shift ;;
    esac
done
[[ -n $repo ]] || { usage >&2; exit 2; }

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$root/scripts/lib/log.sh"
log_start pull-weights "$root"
fail() { log ERROR "$*"; exit 2; }

[[ $repo =~ ^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$ ]] \
    || fail "not a Hugging Face model id like owner/repo: $repo"
[[ $revision =~ ^[^[:space:]]+$ ]] || fail "not a revision: $revision"
name=${name:-${repo##*/}}
[[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fail "unsafe folder name: $name"

[[ -z ${HF_TOKEN:-} ]] || export HF_TOKEN
hf=$root/.venv/bin/hf
[[ -x $hf ]] || fail 'run bash scripts/setup-gpu.sh first'
dir=$root/outputs/weights/$name
run "create $dir" mkdir -p -- "$dir"

workers=${HF_MAX_WORKERS:-8}
[[ $workers =~ ^[1-9][0-9]*$ ]] || fail 'HF_MAX_WORKERS must be a positive number'
fast=${HF_XET_HIGH_PERFORMANCE:-1}
[[ $fast == 0 || $fast == 1 ]] || fail 'HF_XET_HIGH_PERFORMANCE must be 0 or 1'
export HF_XET_HIGH_PERFORMANCE=$fast
"$root/.venv/bin/python" -c 'import hf_xet' 2> /dev/null \
    || log WARN 'hf_xet is not installed, so the download will be slow. Run bash scripts/setup-gpu.sh'
log INFO "model: $repo at $revision, fast mode $fast, $workers files at once"

kib() { du -sk "$dir" | cut -f1; }
before=$(kib) started=$SECONDS
run "download $repo at $revision" \
    "$hf" download "$repo" --revision "$revision" --local-dir "$dir" --max-workers "$workers"
after=$(kib) seconds=$(( SECONDS - started ))
added=$(( (after - before) / 1024 ))
log INFO "got $added MiB in ${seconds}s, average $(( added / (seconds > 0 ? seconds : 1) )) MiB/s. Total $(( after / 1024 )) MiB"
run "verify checksums of $repo" \
    "$hf" cache verify "$repo" --revision "$revision" --local-dir "$dir" --fail-on-missing-files
LOG_STEP='write SOURCE'
printf '%s %s\n' "$repo" "$revision" > "$dir/SOURCE"
log OK "Weights verified in $dir"
log INFO "Serve it with: bash scripts/serve.sh $name"
