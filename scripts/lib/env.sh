#!/usr/bin/env bash
# Copyright (c) 2026 Ebot Tabi. All rights reserved.
# Author: Ebot Tabi <ebot.tabi@gmail.com>

# Read KEY=value lines from .env into this shell. Source it, then call load_env <project root>.
# The file is read, never executed. A variable that already has a value keeps it.
# Nothing is exported: a script exports only what a program it starts needs.
# shellcheck shell=bash

load_env() {
    local line key value
    [[ -f $1/.env ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%$'\r'}
        [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
        key=${BASH_REMATCH[2]}
        value=${BASH_REMATCH[3]}
        if [[ $value == \"*\" && ${#value} -ge 2 ]] || [[ $value == \'*\' && ${#value} -ge 2 ]]; then
            value=${value:1:${#value}-2}
        fi
        [[ -n $value && -z ${!key:-} ]] || continue
        printf -v "$key" '%s' "$value"
    done < "$1/.env"
}
