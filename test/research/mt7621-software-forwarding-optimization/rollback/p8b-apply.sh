#!/bin/bash
# Apply a Phase VIII-B candidate runtime profile and verify every value.
#
# Usage: P8B_GENERATION=<gen> sudo ./p8b-apply.sh <spec-file> <label>
#
# Spec format (same as the snapshot, mutable types only):
#   rps<TAB>itf0<TAB>a
#   rps<TAB>switch0<TAB>a
#   sysctl<TAB>net.core.netdev_budget<TAB>600
#
# This is the only mutation entry point. It requires a live, generation-bound
# authorization (p8b-auth.sh), re-checks it before every write, and takes the
# same rollback lock as p8b-rollback.sh. Missing, expired, stale, revoked or
# generation-mismatched authorization fails closed before any write. On any
# write, verification or authorization failure the original snapshot is
# restored and the generation is revoked.

set -u
umask 077

DIR=${P8B_ROLLBACK_DIR:-/root.dev/p8b-rollback}
SNAP=$DIR/original-values.txt
LOG=$DIR/apply.log
LOCK=$DIR/rollback.lock
SPEC=${1:-}
LABEL=${2:-candidate}
GEN=${P8B_GENERATION:-}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

[ -r "$SPEC" ] || die "spec file is required and must be readable"
case "$LABEL" in
    ''|*[!A-Za-z0-9_.-]*) die "label must match [A-Za-z0-9_.-]+" ;;
esac
[ -r "$DIR/p8b-lib.sh" ] || die "missing $DIR/p8b-lib.sh"
[ -r "$DIR/p8b-auth.sh" ] || die "missing $DIR/p8b-auth.sh"
[ -r "$SNAP" ] || die "missing snapshot $SNAP"
# shellcheck disable=SC1091
# shellcheck source=p8b-lib.sh
. "$DIR/p8b-lib.sh"
# shellcheck disable=SC1091
# shellcheck source=p8b-auth.sh
. "$DIR/p8b-auth.sh"

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$LOG"; }

[ -n "$GEN" ] || {
    log "apply rejected: P8B_GENERATION missing label=$LABEL"
    die "P8B_GENERATION is required"
}
p8b_auth_token_ok "$GEN" || {
    log "apply rejected: invalid generation token label=$LABEL"
    die "invalid generation token"
}
if ! p8b_auth_require "$GEN"; then
    log "apply rejected: authorization invalid generation=$GEN label=$LABEL"
    exit 3
fi

in_snapshot() {
    local type=$1 key=$2
    awk -F'\t' -v t="$type" -v k="$key" \
        '$1==t && $2==k {found=1} END {exit !found}' "$SNAP"
}

exec 9>"$LOCK"
if ! flock -n 9; then
    log "apply rejected: rollback lock busy generation=$GEN label=$LABEL"
    printf 'BUSY\n' >"$DIR/apply-result"
    exit 4
fi
if ! p8b_auth_require "$GEN"; then
    log "apply rejected after lock: authorization invalid generation=$GEN label=$LABEL"
    exec 9>&-
    exit 3
fi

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
    if ! p8b_auth_require "$GEN"; then
        log "apply rejected mid-spec: authorization lost generation=$GEN label=$LABEL"
        fail=1
        failed="$failed authorization"
        break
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
    exec 9>&-
    log "apply $LABEL failed:$failed; restoring original snapshot and revoking generation=$GEN"
    rrc=1
    attempt=1
    while [ "$attempt" -le 3 ]; do
        P8B_GENERATION="$GEN" "$DIR/p8b-rollback.sh" --restore
        rrc=$?
        [ "$rrc" -eq 0 ] && break
        sleep 1
        attempt=$((attempt + 1))
    done
    if [ "$rrc" -ne 0 ]; then
        log "apply $LABEL restore failed rc=$rrc"
    fi
    exit 1
fi
exec 9>&-
log "apply $LABEL ok generation=$GEN"
printf 'APPLIED %s generation=%s\n' "$LABEL" "$GEN"
