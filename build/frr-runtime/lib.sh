#!/bin/bash
# Shared helpers for the edgeos-frr-runtime product build.
#
# Sourced by the host orchestrator and by the in-container build script.
# The input and manifest parsers are deliberately data-only: no `source`,
# `eval` or shell expansion of file contents.

set -euo pipefail

FRR_RUNTIME_BUILD_DIR=${FRR_RUNTIME_BUILD_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}

frr_die()
{
    printf 'edgeos-frr-runtime: %s\n' "$*" >&2
    exit 1
}

frr_note()
{
    printf 'edgeos-frr-runtime: %s\n' "$*" >&2
}

# Strict key=value reader.  Rejects duplicate, malformed, or unsafe entries.
frr_inputs_validate()
{
    local file=$1 line key value n=0
    [ -r "$file" ] || frr_die "input manifest is not readable: $file"
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            ''|'#'*) continue ;;
        esac
        case "$line" in
            *=*) ;;
            *) frr_die "malformed input line without '=': $line" ;;
        esac
        key=${line%%=*}
        value=${line#*=}
        case "$key" in
            ''|*[!a-z0-9-]*) frr_die "invalid input key: $key" ;;
        esac
        case "$value" in
            ''|*[!A-Za-z0-9._+~@:/=,-]*) frr_die "invalid value for $key: $value" ;;
        esac
        n=$((n + 1))
    done <"$file"
    [ "$n" -gt 0 ] || frr_die "input manifest is empty: $file"
}

# frr_input_get KEY [FILE]
frr_input_get()
{
    local key=$1 file=${2:-"$FRR_RUNTIME_BUILD_DIR/inputs.conf"} value
    value=$(awk -v k="$key" '
        /^[ \t]*#/ { next }
        /^[ \t]*$/ { next }
        {
            eq = index($0, "=")
            if (eq == 0) exit 2
            this = substr($0, 1, eq - 1)
            if (this == k) {
                v = substr($0, eq + 1)
                sub(/[ \t]+$/, "", v)
                print v
                found = 1
                exit
            }
        }
        END { if (!found) exit 1 }
    ' "$file") || frr_die "missing input key '$key' in $file"
    printf '%s\n' "$value"
}

frr_sha256_file()
{
    sha256sum -- "$1" | awk '{print $1}'
}

frr_verify_sha256()
{
    local file=$1 expected=$2 actual
    [ -f "$file" ] || frr_die "missing input: $file"
    actual=$(frr_sha256_file "$file")
    [ "$actual" = "$expected" ] ||
        frr_die "SHA-256 mismatch for $file: $actual != $expected"
}

# Verify every line of a sources.sha256-style manifest against a directory.
frr_verify_sources()
{
    local manifest=$1 dir=$2 name expected actual count=0
    [ -r "$manifest" ] || frr_die "missing source digest manifest: $manifest"
    [ -d "$dir" ] || frr_die "missing source cache: $dir"
    while read -r expected name; do
        case "$expected" in
            ''|'#'*) continue ;;
        esac
        case "$expected" in
            *[!0-9a-f]*|'') frr_die "invalid digest in $manifest: $expected" ;;
        esac
        [ "${#expected}" -eq 64 ] || frr_die "invalid digest length in $manifest: $expected"
        case "$name" in
            ''|*/*|*' '*) frr_die "invalid archive name in $manifest: $name" ;;
        esac
        actual=$(frr_sha256_file "$dir/$name")
        [ "$actual" = "$expected" ] ||
            frr_die "SHA-256 mismatch for $name: $actual != $expected"
        count=$((count + 1))
    done <"$manifest"
    [ "$count" -gt 0 ] || frr_die "no source digests in $manifest"
}

# Safe removal for build directories only.
frr_safe_rm()
{
    local d=$1
    case "$d" in
        ''|'/'|'.'|'..'|'/.'|'/..'|*'/../'*) frr_die "refusing to remove unsafe path: '$d'" ;;
    esac
    case "$d" in
        /*) ;;
        *) frr_die "refusing to remove non-absolute path: '$d'" ;;
    esac
    rm -rf -- "$d"
}

# Read a single key from a runtime manifest (same strict syntax).
frr_manifest_get()
{
    local file=$1 key=$2 value
    [ -r "$file" ] || return 1
    value=$(awk -v k="$key" '
        /^[ \t]*#/ { next }
        /^[ \t]*$/ { next }
        {
            eq = index($0, "=")
            if (eq == 0) exit 2
            this = substr($0, 1, eq - 1)
            if (this == k) {
                v = substr($0, eq + 1)
                sub(/[ \t]+$/, "", v)
                print v
                found = 1
                exit
            }
        }
        END { if (!found) exit 1 }
    ' "$file") || return 1
    printf '%s\n' "$value"
}

frr_require_commands()
{
    local cmd
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || frr_die "required command not found: $cmd"
    done
}
