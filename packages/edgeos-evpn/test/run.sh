#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Aggregate runner for the edgeos-evpn off-device suite.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
PASS=0
FAIL=0
STATUS=0
for suite in unit-core unit-templates unit-native-templates unit-auth unit-package unit-native-config unit-guard-resources unit-op-lifecycle unit-verify unit-guard-stop-ops unit-residue; do
    out=$(bash "$SELF/$suite.sh" 2>&1)
    rc=$?
    printf '%s\n' "$out"
    p=$(printf '%s\n' "$out" | awk -F'pass=' '/: pass=/{split($2, a, " "); print a[1]}' | tail -1)
    f=$(printf '%s\n' "$out" | awk -F'fail=' '/: pass=/{split($2, a, " "); print a[1]}' | tail -1)
    PASS=$((PASS + ${p:-0}))
    FAIL=$((FAIL + ${f:-0}))
    [ "$rc" -eq 0 ] || STATUS=1
done
printf 'evpn: pass=%s fail=%s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] && [ "$STATUS" -eq 0 ]
