#!/usr/bin/env bash
# Copyright (c) 2026 Ebot Tabi. All rights reserved.
# Author: Ebot Tabi <ebot.tabi@gmail.com>

# Logging for the scripts. Source it, then call log_start once the arguments are known to be good.
# Console lines go to stderr. The log file gets every line and all command output, without colors.
# shellcheck shell=bash

LOG_NAME=script
LOG_FILE=/dev/null
LOG_STEP='startup'

_log_rank() {
    case $1 in
        DEBUG) echo 0 ;;
        OK) echo 2 ;;
        WARN|WARNING) echo 3 ;;
        ERROR) echo 4 ;;
        *) echo 1 ;;
    esac
}

# log <DEBUG|INFO|OK|WARN|ERROR> <message...>
log() {
    local level=$1 now color pad
    shift
    now=$(date -u +%H:%M:%S)
    printf '%s %-5s [%s] %s\n' "$now" "$level" "$LOG_NAME" "$*" >> "$LOG_FILE"
    (( $(_log_rank "$level") >= $(_log_rank "${GPU_SETUP_LOG_LEVEL:-INFO}") )) || return 0
    if [[ -z ${NO_COLOR:-} ]] && { [[ -n ${FORCE_COLOR:-} ]] || [[ -t 2 ]]; }; then
        case $level in
            DEBUG) color=90 ;;
            INFO) color=36 ;;
            OK) color=32 ;;
            WARN) color=33 ;;
            *) color=31 ;;
        esac
        pad='     '
        printf '\033[2m%s\033[0m \033[%sm%s\033[0m%s [%s] %s\n' \
            "$now" "$color" "$level" "${pad:${#level}}" "$LOG_NAME" "$*" >&2
    else
        printf '%s %-5s [%s] %s\n' "$now" "$level" "$LOG_NAME" "$*" >&2
    fi
}

# log_start <name> <project root>
log_start() {
    # shellcheck source=env.sh
    . "$(dirname -- "${BASH_SOURCE[0]}")/env.sh"
    load_env "$2"
    [[ -z ${GPU_SETUP_LOG_LEVEL:-} ]] || export GPU_SETUP_LOG_LEVEL
    LOG_NAME=$1
    mkdir -p -- "$2/logs"
    LOG_FILE=$2/logs/$1-$(date -u +%Y%m%d-%H%M%S).log
    SECONDS=0
    trap '_log_exit $?' EXIT
    trap 'log WARN "interrupted (Ctrl-C) during: $LOG_STEP"; exit 130' INT
    log INFO "log file: $LOG_FILE"
}

_log_exit() {
    case $1 in
        0) log OK "finished (${SECONDS}s)" ;;
        20) log WARN "stopped for a reboot, exit 20. Full log: $LOG_FILE" ;;
        *) log ERROR "failed at step: $LOG_STEP (exit $1, ${SECONDS}s). Full log: $LOG_FILE" ;;
    esac
}

# run <step> <command...>  Shows the output live, copies it to the log file, keeps the exit code.
# With SOFT=1 a failure is an expected answer, so it is a warning and not an error.
run() {
    local step=$1 start=$SECONDS code
    shift
    LOG_STEP=$step
    log INFO "$step"
    log DEBUG "command: $*"
    # tee writes to fd 3, which cat makes a pipe: reopening a file or socket through /dev/fd
    # would truncate it or fail. INT is ignored so Ctrl-C does not lose the last output.
    if "$@" 2>&1 \
        | { trap '' INT; { tee /dev/fd/3 | sed -E $'s/\x1b\\[[0-9;?]*[a-zA-Z]//g' >> "$LOG_FILE"; } 3>&1; } \
        | { trap '' INT; cat; }; then
        code=0
    else
        code=${PIPESTATUS[0]}
    fi
    if (( code == 0 )); then
        log OK "$step ($(( SECONDS - start ))s)"
    else
        local level=ERROR
        [[ -z ${SOFT:-} ]] || level=WARN
        log "$level" "$step failed (exit $code, $(( SECONDS - start ))s): $*"
    fi
    return "$code"
}
