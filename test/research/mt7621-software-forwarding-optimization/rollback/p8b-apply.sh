#!/bin/bash
# Apply a Phase VIII-B candidate runtime profile and verify every value.
#
# Usage: sudo ./p8b-apply.sh <spec-file> <label>
#
# Spec format (same as the snapshot, mutable types only):
#   rps<TAB>itf0<TAB>a
#   rps<TAB>switch0<TAB>a
#   sysctl<TAB>net.core.netdev_budget<TAB>600
#
# Every key must exist in original-values.txt, so the rollback can restore it.
# On any write or verification failure the original snapshot is restored and
# the script exits non-zero.

set -u
umask 077

DIR=${P8B_ROLLBACK_DIR:-/root.dev/p8b-rollback}
SNAP=$DIR/original-values.txt
LOG=$DIR/apply.log
SPEC=${1:-}
LABEL=${2:-candidate}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

[ -r "$SPEC" ] || die "spec file is required and must be readable"
case "$LABEL" in
    ''|*[!A-Za-z0-9_.-]*) die "label must match [A-Za-z0-9_.-]+" ;;
esac
[ -r "$DIR/p8b-lib.sh" ] || die "missing $DIR/p8b-lib.sh"
[ -r "$SNAP" ] || die "missing snapshot $SNAP"
# shellcheck disable=SC1091
# shellcheck source=p8b-lib.sh
. "$DIR/p8b-lib.sh"

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$LOG"; }

in_snapshot() {
    local type=$1 key=$2
    awk -F'\t' -v t="$type" -v k="$key" \
        '$1==t && $2==k {found=1} END {exit !found}' "$SNAP"
}

fail=0
failed=""
while IFS=$'\t' read -r type key value; do
    [ -n "${type:-}" ] || continue
    case "$type" in \#*) continue ;; esac
    if ! p8b_mutable "$type"; then
        log "apply rejected: type=$type key=$key is not mutable"
        fail=1
        failed="$failed $type:$key"
        continue
    fi
    if ! in_snapshot "$type" "$key"; then
        log "apply rejected: type=$type key=$key is absent from the snapshot"
        fail=1
        failed="$failed $type:$key"
        continue
    fi
    if ! p8b_write "$type" "$key" "$value" 2>/dev/null; then
        log "apply write failed: type=$type key=$key value=$value"
        fail=1
        failed="$failed $type:$key"
        continue
    fi
    current=$(p8b_current "$type" "$key")
    if [ "$current" != "$value" ]; then
        log "apply verify failed: type=$type key=$key expected=$value actual=$current"
        fail=1
        failed="$failed $type:$key"
    fi
done <"$SPEC"

cp "$SPEC" "$DIR/applied-$LABEL.spec" 2>/dev/null || true
chmod 600 "$DIR/applied-$LABEL.spec" 2>/dev/null || true

if [ "$fail" -ne 0 ]; then
    log "apply $LABEL failed:$failed; restoring original snapshot"
    "$DIR/p8b-rollback.sh" --restore
    exit 1
fi
log "apply $LABEL ok"
printf 'APPLIED %s\n' "$LABEL"
