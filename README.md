<!--
Copyright (c) 2026 Ebot Tabi. All rights reserved.
Author: Ebot Tabi <ebot.tabi@gmail.com>
-->

# GPU setup: download a model and serve it with vLLM

Scripts for one Ubuntu GPU machine: install the NVIDIA driver and latest CUDA toolkit, Python
packages, the folders, download a model from Hugging Face and run a vLLM OpenAI-compatible server.
They follow the Temper script style: one job per script, full logs, atomic writes and checks.

Run all scripts from the project folder, in this order, as the same user.

## Quick start

```bash
cd gpu-setup

# 1. Install system packages, NVIDIA driver, CUDA 13.5, Python 3.12, download tools and vLLM.
bash scripts/setup-gpu.sh
# If it exits with code 20: run "sudo reboot", then run the same command again.

# 2. Create outputs/weights/ and outputs/logs/. Add --disk /mnt/data for a big disk.
bash scripts/prepare-dirs.sh --disk /mnt/data

# 3. Download a model at a fixed revision into outputs/weights/Qwen3.5-9B/.
bash scripts/pull-weights.sh Qwen/Qwen3.5-9B --revision c202236235762e1c871ad0ccb60c8ee5ba337b9a

# 4. Serve it with vLLM. Runs in the foreground; stop with Ctrl-C.
bash scripts/serve.sh Qwen3.5-9B
```

The server listens on `http://127.0.0.1:8000` with model name `Qwen3.5-9B`.

## Requirements

- Ubuntu 22.04 or 24.04, x86_64, with an NVIDIA GPU.
- Root, or sudo rights for `scripts/setup-gpu.sh`.
- Python 3 with `venv` and `pip` (installed by the setup script when missing).
- Internet for packages, the NVIDIA repository and model downloads.
- Copy this folder to the GPU machine by hand. Machine setup is never run on the Mac.

## Layout

```text
gpu-setup/
  .env.example              settings to copy to .env
  README.md
  scripts/
    lib/env.sh              read .env without executing it
    lib/log.sh              console and file logging, run helper
    setup-gpu.sh            packages, driver, CUDA, Python environments, GPU test
    prepare-dirs.sh         outputs/ and logs/ folders
    pull-weights.sh         download a Hugging Face model and verify checksums
    serve.sh                run vLLM with a downloaded model
  logs/                     one log file per script run
  outputs/
    weights/<name>/         model files
    logs/                   vLLM server logs
  .venv/                    Python 3.12 with huggingface-hub and hf_xet
  .venv-serve/              Python 3.12 with vllm==0.33.0
```

Every script writes its full log to `logs/<name>-<time>.log`. Keys in `.env` are never printed.

## scripts/setup-gpu.sh

Installs everything the machine needs:

- system packages: `curl`, `git`, `rsync`, `tmux`, `pciutils`, `build-essential`, `python3-venv`,
  `python3-pip`;
- the NVIDIA driver branch 620 and CUDA toolkit 13.5 from the official NVIDIA repository, with the
  keyring checksum verified first;
- `uv` in `.venv-bootstrap/`, then Python 3.12;
- `.venv/` with `huggingface-hub==2.5.0` and `hf_xet` (the `hf` command);
- `.venv-serve/` with `vllm==0.33.0` and its matching torch;
- a real matrix-multiply and backward test on every GPU;
- package lists in `logs/packages-download.txt` and `logs/packages-serve.txt`.

```bash
bash scripts/setup-gpu.sh              # install all
bash scripts/setup-gpu.sh --check      # report the machine, change nothing
bash scripts/setup-gpu.sh --keep-driver  # leave the NVIDIA driver and system CUDA alone
```

Exit codes:

| Code | Meaning |
|---|---|
| 0 | Ready. Next: `bash scripts/prepare-dirs.sh` |
| 2 | Machine is not usable, for example no NVIDIA GPU, wrong OS, driver too old in a container |
| 20 | Reboot needed. Run `sudo reboot`, then the same command again. |

In a container the driver belongs to the host, so the script never changes it.

## scripts/prepare-dirs.sh

Creates `outputs/weights/` and `outputs/logs/`. Safe to run again. With `--disk`, `outputs/` becomes
a symlink to a folder on the big disk. It refuses to replace an `outputs/` that already has files.

```bash
bash scripts/prepare-dirs.sh                       # keep outputs/ in the project folder
bash scripts/prepare-dirs.sh --disk /mnt/data      # outputs -> /mnt/data/gpu-setup-outputs
```

## scripts/pull-weights.sh

Downloads one Hugging Face model into `outputs/weights/<name>/`, resumes if stopped, verifies every
file's checksum and writes `SOURCE` with the repo and revision.

```bash
bash scripts/pull-weights.sh Qwen/Qwen3.5-9B
```

Pinned revision (recommended; the same commit every time):

```bash
bash scripts/pull-weights.sh Qwen/Qwen3.5-9B --revision c202236235762e1c871ad0ccb60c8ee5ba337b9a
```

Own folder name under `outputs/weights/`:

```bash
bash scripts/pull-weights.sh Qwen/Qwen3.5-4B --name 4b
bash scripts/serve.sh 4b
```

Other models:

```bash
bash scripts/pull-weights.sh Qwen/Qwen3.5-2B --revision 15852e8c16360a2fea060d615a32b45270f8a8fc
bash scripts/pull-weights.sh google/gemma-4-E4B-it --revision 4ecc2ba63bcac23ba4a767fc87025b1450f84c9c
```

Gated models need a Hugging Face token with access. Put it in `.env`; never pass it on the command
line where the process list shows it:

```bash
cp .env.example .env
# edit .env: HF_TOKEN=hf_...
bash scripts/pull-weights.sh meta-llama/Llama-3.3-70B-Instruct
```

Settings read from `.env` or the shell:

| Variable | Default | Meaning |
|---|---|---|
| `HF_TOKEN` | empty | Hugging Face token for gated models |
| `HF_MAX_WORKERS` | `8` | Files downloaded at once |
| `HF_XET_HIGH_PERFORMANCE` | `1` | `0` turns fast xet transfer mode off |

## scripts/serve.sh

Runs `vllm serve` in the foreground with the settings below. Logs go to `logs/serve-<time>.log` and
`outputs/logs/serve-<time>.log`.

```bash
bash scripts/serve.sh Qwen3.5-9B
```

A full path to a model folder also works:

```bash
bash scripts/serve.sh /mnt/data/models/Qwen3.5-9B
```

Print the vLLM command without running it:

```bash
bash scripts/serve.sh Qwen3.5-9B --dry-run
```

Reinstall only the vLLM environment:

```bash
bash scripts/serve.sh --install
```

### Serve on the private network with an API key

The default `127.0.0.1` answers only the machine itself. Set the private network address and a key
in `.env` or the shell. The key stays in the environment, never in the process list.

```bash
SERVE_HOST=10.0.0.12 VLLM_API_KEY=change-me bash scripts/serve.sh Qwen3.5-9B
```

### Profiles and limits

```bash
# Steadier latency: fewer requests and smaller steps.
SERVE_PROFILE=latency bash scripts/serve.sh Qwen3.5-9B

# More throughput on a busy server.
SERVE_PROFILE=throughput bash scripts/serve.sh Qwen3.5-9B

# Coding settings from the Qwen cards: temperature 0.6, no presence penalty, longer answers.
SERVE_TEMPERATURE=0.6 SERVE_PRESENCE_PENALTY=0 SERVE_MAX_OUTPUT=32000 bash scripts/serve.sh Qwen3.5-9B

# Quick code answers without thinking (Qwen3.5 only): fewer tokens, no thinking loops.
SERVE_THINKING=false bash scripts/serve.sh Qwen3.5-9B
```

One copy across four GPUs on one machine:

```bash
SERVE_TENSOR_PARALLEL=4 bash scripts/serve.sh Qwen3.5-9B
```

Eight GPUs as two copies:

```bash
SERVE_TENSOR_PARALLEL=4 SERVE_DATA_PARALLEL=2 bash scripts/serve.sh Qwen3.5-9B
```

### Settings

Environment variables or `.env` override the defaults. `--help` lists the same settings.

| Setting | Default | Meaning |
|---|---|---|
| `VLLM_API_KEY` | empty | Bearer token. Required when `SERVE_HOST` is not `127.0.0.1` |
| `SERVE_HOST` | `127.0.0.1` | Bind address |
| `SERVE_PORT` | `8000` | Bind port |
| `SERVE_NAME` | folder name | Model name clients send |
| `SERVE_PROFILE` | `balanced` | `latency`, `balanced` or `throughput` |
| `SERVE_MAX_LEN` | `60000` | Longest prompt plus answer, in tokens |
| `SERVE_MAX_OUTPUT` | `10000` | Most tokens one answer may have, thinking included |
| `SERVE_MAX_SEQS` | profile | Requests at once, per GPU group |
| `SERVE_BATCH_TOKENS` | profile | Tokens per engine step |
| `SERVE_TENSOR_PARALLEL` | `1` | GPUs that share one copy of the model |
| `SERVE_DATA_PARALLEL` | all GPUs / `SERVE_TENSOR_PARALLEL` | Copies of the model |
| `SERVE_GPU_MEMORY` | `0.90` | Share of GPU memory vLLM may use |
| `SERVE_THINKING` | `true` | Qwen3.5 thinking on or off |
| `SERVE_CHAT_TEMPLATE` | model's own | Chat template file |
| `SERVE_TOOL_CALL_PARSER` | by model type | Override the tool-call parser |
| `SERVE_REASONING_PARSER` | by model type | Override the reasoning parser |
| `SERVE_TEMPERATURE` | model card | Sampling override |
| `SERVE_TOP_P` | model card | Sampling override |
| `SERVE_TOP_K` | model card | Sampling override |
| `SERVE_MIN_P` | model card | Sampling override |
| `SERVE_REPETITION_PENALTY` | model card | Sampling override |
| `SERVE_PRESENCE_PENALTY` | model card | Sampling override |
| `SERVE_FREQUENCY_PENALTY` | model card | Sampling override |

### Sampling defaults

| Preset | Temperature | Top P | Top K | Min P | Presence penalty |
|---|---|---|---|---|---|
| Qwen3.5 thinking | `1.0` | `0.95` | `20` | `0` | `1.5` |
| Qwen3.5 plain | `0.7` | `0.8` | `20` | `0` | `1.5` |
| Gemma 4 | `1.0` | `0.95` | `64` | model | model |
| Other model types | model | model | model | model | model |

For `qwen3_5*` the server adds `--tool-call-parser qwen3_coder`,
`--reasoning-parser qwen3` and `--default-chat-template-kwargs '{"enable_thinking": ...}'`.
For `gemma4*` it adds `--tool-call-parser gemma4` and `--reasoning-parser gemma4`.
Other model types start with plain vLLM settings; set `SERVE_TOOL_CALL_PARSER` and
`SERVE_REASONING_PARSER` when the model needs them.

Keep `SERVE_MAX_OUTPUT` below `SERVE_MAX_LEN`.

## Call the server

Chat completions:

```bash
curl http://127.0.0.1:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "Qwen3.5-9B",
    "messages": [{"role": "user", "content": "Write a Python function that adds two numbers."}]
  }'
```

With an API key:

```bash
curl http://10.0.0.12:8000/v1/chat/completions \
  -H "Authorization: Bearer $VLLM_API_KEY" \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "Qwen3.5-9B",
    "messages": [{"role": "user", "content": "Hello"}],
    "temperature": 0.2
  }'
```

List the served models:

```bash
curl http://127.0.0.1:8000/v1/models
```

## Stop and restart

`serve.sh` runs in the foreground; Ctrl-C stops vLLM. Start it inside `tmux` or `screen` to keep it
running after you disconnect:

```bash
tmux new -s vllm
bash scripts/serve.sh Qwen3.5-9B
# detach with Ctrl-B then D; reattach with: tmux attach -t vllm
```

The script does not restart a crashed server. HTTPS and rate limits belong to the gateway in front.

## Troubleshooting

- **`setup-gpu.sh` exits 20.** The driver was installed or changed. Run `sudo reboot`, then run
  `bash scripts/setup-gpu.sh` again.
- **`attempt to write a readonly database` or permission errors in `logs/`.** Run every script as
  the same user. The logs and folders belong to the user that created them.
- **`driver must be 580 or newer`** in a container: the host driver is too old; pick another machine.
- **Download is slow.** Check that `hf_xet` is installed (the setup script installs it) and that
  `HF_XET_HIGH_PERFORMANCE=1`.
- **Gated model returns 401 or 403.** Set `HF_TOKEN` in `.env` and accept the model license on its
  Hugging Face page.
- **`no config.json in ...`** from `serve.sh`: download the model first with `pull-weights.sh`, or
  pass the full path to the model folder.
- **`vLLM is not installed`**: run `bash scripts/setup-gpu.sh` or `bash scripts/serve.sh --install`.

## Tested

Shell syntax of the scripts was checked on macOS. The GPU installation, model download and vLLM
server were not run here; run them on the GPU machine.
