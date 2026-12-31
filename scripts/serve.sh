#!/usr/bin/env bash
# Copyright (c) 2026 Ebot Tabi. All rights reserved.
# Author: Ebot Tabi <ebot.tabi@gmail.com>

# Serve one model with vLLM's OpenAI-compatible server. Runs in the foreground.
# vLLM gets its own environment (.venv-serve): it pins another torch than the download tools.
set -euo pipefail

. "$(dirname -- "${BASH_SOURCE[0]}")/lib/log.sh"

# ---- Defaults. Change them here. A SERVE_* variable or .env overrides them. ----
VLLM=vllm==0.33.0

DEFAULT_HOST=127.0.0.1
DEFAULT_PORT=8000
DEFAULT_PROFILE=balanced
DEFAULT_MAX_LEN=60000          # prompt plus answer, in tokens
DEFAULT_MAX_OUTPUT=10000       # one answer, thinking included
DEFAULT_GPU_MEMORY=0.90
DEFAULT_TENSOR_PARALLEL=1
DEFAULT_THINKING=true          # Qwen only

# Load profiles: requests at once, and tokens per engine step. Starting points, not measurements.
LATENCY_MAX_SEQS=16       LATENCY_BATCH_TOKENS=2048
BALANCED_MAX_SEQS=128     BALANCED_BATCH_TOKENS=8192
THROUGHPUT_MAX_SEQS=256   THROUGHPUT_BATCH_TOKENS=16384

# Sampling, from the model cards. Empty means the model's own value.
# For precise coding the Qwen cards say temperature 0.6 and presence penalty 0.
SAMPLING_KEYS='temperature top_p top_k min_p repetition_penalty presence_penalty frequency_penalty'

QWEN_THINKING_TEMPERATURE=1.0
QWEN_THINKING_TOP_P=0.95
QWEN_THINKING_TOP_K=20
QWEN_THINKING_MIN_P=0
QWEN_THINKING_REPETITION_PENALTY=1.0
QWEN_THINKING_PRESENCE_PENALTY=1.5
QWEN_THINKING_FREQUENCY_PENALTY=

# The 4B and 9B values. The 2B card suggests 1.0, 1.0 and presence penalty 2.0 here.
QWEN_PLAIN_TEMPERATURE=0.7
QWEN_PLAIN_TOP_P=0.8
QWEN_PLAIN_TOP_K=20
QWEN_PLAIN_MIN_P=0
QWEN_PLAIN_REPETITION_PENALTY=1.0
QWEN_PLAIN_PRESENCE_PENALTY=1.5
QWEN_PLAIN_FREQUENCY_PENALTY=

GEMMA_TEMPERATURE=1.0
GEMMA_TOP_P=0.95
GEMMA_TOP_K=64
GEMMA_MIN_P=
GEMMA_REPETITION_PENALTY=
GEMMA_PRESENCE_PENALTY=
GEMMA_FREQUENCY_PENALTY=

# Unknown model types keep the model's own sampling values.
GENERIC_TEMPERATURE=
GENERIC_TOP_P=
GENERIC_TOP_K=
GENERIC_MIN_P=
GENERIC_REPETITION_PENALTY=
GENERIC_PRESENCE_PENALTY=
GENERIC_FREQUENCY_PENALTY=
# --------------------------------------------------------------------------------

usage() {
    cat <<TEXT
Usage: bash scripts/serve.sh --install
       bash scripts/serve.sh <name or model folder> [--dry-run]
A name means outputs/weights/<name>. Settings come from the environment or .env:
  VLLM_API_KEY          required unless SERVE_HOST is 127.0.0.1
  SERVE_HOST            $DEFAULT_HOST
  SERVE_PORT            $DEFAULT_PORT
  SERVE_NAME            model name clients send (default: the folder name)
  SERVE_PROFILE         balanced | latency | throughput ($DEFAULT_PROFILE)
  SERVE_MAX_LEN         longest prompt plus answer, in tokens ($DEFAULT_MAX_LEN)
  SERVE_MAX_OUTPUT      most tokens one answer may have, thinking included ($DEFAULT_MAX_OUTPUT)
  SERVE_MAX_SEQS        requests run at once, per GPU group (from the profile)
  SERVE_BATCH_TOKENS    tokens per engine step (from the profile)
  SERVE_TENSOR_PARALLEL GPUs that share one copy of the model ($DEFAULT_TENSOR_PARALLEL)
  SERVE_DATA_PARALLEL   copies of the model (all GPUs / SERVE_TENSOR_PARALLEL)
  SERVE_GPU_MEMORY      share of GPU memory vLLM may use ($DEFAULT_GPU_MEMORY)
  SERVE_THINKING        true | false, Qwen3.5 only ($DEFAULT_THINKING)
  SERVE_CHAT_TEMPLATE   chat template file (default: the model's own)
  SERVE_TOOL_CALL_PARSER   override the tool parser chosen from the model type
  SERVE_REASONING_PARSER   override the reasoning parser chosen from the model type
Sampling defaults. A request can override them. Unset uses the values at the top of this script.
  SERVE_TEMPERATURE  SERVE_TOP_P  SERVE_TOP_K  SERVE_MIN_P
  SERVE_REPETITION_PENALTY  SERVE_PRESENCE_PENALTY  SERVE_FREQUENCY_PENALTY
A thinking budget is per request: send thinking_token_budget.
TEXT
}

fail() { log ERROR "$*"; exit 2; }

install() {
    local root=$1 uv=$1/.venv-bootstrap/bin/uv py=$1/.venv-serve/bin/python
    [[ -x $uv ]] || fail 'run bash scripts/setup-gpu.sh first'
    [[ -x $py ]] || run 'create .venv-serve' "$uv" venv --python 3.12 "$root/.venv-serve"
    run "install $VLLM" "$uv" pip install --python "$py" "$VLLM" --torch-backend auto
    run 'check package versions agree' "$uv" pip check --python "$py"
}

main() {
    local model='' dry=no setup=no
    while (( $# )); do
        case $1 in
            --install) setup=yes ;;
            --dry-run) dry=yes ;;
            -h|--help) usage; return 0 ;;
            -*) usage >&2; return 2 ;;
            *) [[ -z $model ]] || { usage >&2; return 2; }; model=$1 ;;
        esac
        shift
    done
    [[ $setup == yes || -n $model ]] || { usage >&2; return 2; }

    local root
    root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
    log_start serve "$root"
    if [[ $setup == yes ]]; then install "$root"; return; fi

    LOG_STEP='check the settings'
    [[ -d $model ]] || model=$root/outputs/weights/$model
    [[ -f $model/config.json ]] || fail "no config.json in $model (download it with bash scripts/pull-weights.sh)"
    model=$(cd -- "$model" && pwd -P)

    local host=${SERVE_HOST:-$DEFAULT_HOST} port=${SERVE_PORT:-$DEFAULT_PORT}
    local name=${SERVE_NAME:-${model##*/}} profile=${SERVE_PROFILE:-$DEFAULT_PROFILE}
    local max_len=${SERVE_MAX_LEN:-$DEFAULT_MAX_LEN} memory=${SERVE_GPU_MEMORY:-$DEFAULT_GPU_MEMORY}
    local max_output=${SERVE_MAX_OUTPUT:-$DEFAULT_MAX_OUTPUT}
    local tp=${SERVE_TENSOR_PARALLEL:-$DEFAULT_TENSOR_PARALLEL} seqs batch
    # Fewer requests and smaller steps give steadier latency.
    case $profile in
        latency)    seqs=$LATENCY_MAX_SEQS batch=$LATENCY_BATCH_TOKENS ;;
        balanced)   seqs=$BALANCED_MAX_SEQS batch=$BALANCED_BATCH_TOKENS ;;
        throughput) seqs=$THROUGHPUT_MAX_SEQS batch=$THROUGHPUT_BATCH_TOKENS ;;
        *) fail 'SERVE_PROFILE must be latency, balanced or throughput' ;;
    esac
    seqs=${SERVE_MAX_SEQS:-$seqs}
    batch=${SERVE_BATCH_TOKENS:-$batch}

    local value
    for value in "$port" "$max_len" "$max_output" "$seqs" "$batch" "$tp"; do
        [[ $value =~ ^[1-9][0-9]*$ ]] || fail "not a positive whole number: $value"
    done
    (( max_output < max_len )) || fail 'SERVE_MAX_OUTPUT must be smaller than SERVE_MAX_LEN'
    [[ $host == 127.0.0.1 || -n ${VLLM_API_KEY:-} ]] || fail "VLLM_API_KEY is required to listen on $host"

    local gpus dp
    gpus=$({ nvidia-smi -L 2>/dev/null || true; } | grep -c '^GPU ' || true)
    (( gpus > 0 )) || gpus=1
    dp=${SERVE_DATA_PARALLEL:-$(( gpus / tp ))}
    [[ $dp =~ ^[1-9][0-9]*$ ]] && (( dp * tp <= gpus )) || fail "$gpus GPU(s) cannot hold $dp copies of $tp"

    local type preset thinking=${SERVE_THINKING:-$DEFAULT_THINKING}
    local family=() tool_parser='' reasoning_parser=''
    type=$(sed -n 's/.*"model_type"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$model/config.json" | head -n 1)
    case $type in
        qwen3_5*)
            [[ $thinking == true || $thinking == false ]] || fail 'SERVE_THINKING must be true or false'
            preset=QWEN_THINKING
            [[ $thinking == true ]] || preset=QWEN_PLAIN
            tool_parser=qwen3_coder reasoning_parser=qwen3
            family=(--default-chat-template-kwargs "{\"enable_thinking\": $thinking}") ;;
        gemma4*)
            preset=GEMMA
            tool_parser=gemma4 reasoning_parser=gemma4 ;;
        *)
            preset=GENERIC
            log WARN "unknown model type: ${type:-none}; using plain vLLM settings. Set SERVE_TOOL_CALL_PARSER and SERVE_REASONING_PARSER if the model needs them." ;;
    esac
    tool_parser=${SERVE_TOOL_CALL_PARSER:-$tool_parser}
    reasoning_parser=${SERVE_REASONING_PARSER:-$reasoning_parser}
    [[ -z $tool_parser ]] || family+=(--tool-call-parser "$tool_parser")
    [[ -z $reasoning_parser ]] || family+=(--reasoning-parser "$reasoning_parser")

    local generation="\"max_new_tokens\": $max_output" key upper setting default
    for key in $SAMPLING_KEYS; do
        upper=$(tr '[:lower:]' '[:upper:]' <<< "$key")
        setting=SERVE_$upper default=${preset}_$upper
        value=${!setting:-${!default}}
        [[ -n $value ]] || continue
        # A JSON number, so a bad value cannot add other keys.
        [[ $value =~ ^-?(0|[1-9][0-9]*)(\.[0-9]+)?$ ]] || fail "$setting is not a number: $value"
        generation+=", \"$key\": $value"
    done

    local args=(serve "$model"
        --served-model-name "$name" --host "$host" --port "$port"
        --dtype bfloat16 --max-model-len "$max_len"
        --tensor-parallel-size "$tp" --data-parallel-size "$dp"
        --gpu-memory-utilization "$memory"
        --max-num-seqs "$seqs" --max-num-batched-tokens "$batch"
        --enable-prefix-caching --async-scheduling
        --language-model-only
        --shutdown-timeout 30
        --enable-request-id-headers --max-log-len 0)
    [[ -z $tool_parser ]] || args+=(--enable-auto-tool-choice)

    # max_new_tokens is also a cap a request cannot pass; the rest are only defaults.
    args+=(--override-generation-config "{$generation}" "${family[@]}")
    [[ -z ${SERVE_CHAT_TEMPLATE:-} ]] || args+=(--chat-template "$SERVE_CHAT_TEMPLATE")

    log INFO "model: $model ($type), profile: $profile, GPUs: $gpus, copies: $dp, API key: ${VLLM_API_KEY:+set}"
    local vllm=$root/.venv-serve/bin/vllm
    if [[ $dry == yes ]]; then
        printf '%q ' "$vllm" "${args[@]}"
        printf '\n'
        return 0
    fi
    [[ -x $vllm ]] || fail 'vLLM is not installed: bash scripts/serve.sh --install'

    # The key stays in the environment so it never shows in the process list.
    [[ -z ${VLLM_API_KEY:-} ]] || export VLLM_API_KEY
    export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 VLLM_NO_USAGE_STATS=1 DO_NOT_TRACK=1
    LOG_STEP='serve'
    log INFO "listening on http://$host:$port once the model has loaded"
    # exec makes vLLM this process, so a stop signal reaches it. tee -i outlives Ctrl-C.
    exec "$vllm" "${args[@]}" > >(tee -i -a "$LOG_FILE") 2>&1
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
