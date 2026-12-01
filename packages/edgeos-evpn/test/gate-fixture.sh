#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Test-only schema-2 bridge-qualification fixture.  This file is part of the
# test harness and is never installed by the edgeos-evpn package.

EVPN_TEST_FIRMWARE_IDENTITY=${EVPN_TEST_FIRMWARE_IDENTITY:-EdgeRouter.ER-e50.v3.0.1.5862409.250924.1407}
EVPN_TEST_KERNEL_IDENTITY=${EVPN_TEST_KERNEL_IDENTITY:-4.14.54-UBNT}
EVPN_TEST_KERNEL_BUILD=${EVPN_TEST_KERNEL_BUILD:-#1 SMP PREEMPT}
EVPN_TEST_BRIDGE_ENGINE_IDENTITY=${EVPN_TEST_BRIDGE_ENGINE_IDENTITY:-module-sha256=526f9ebe271fdc1ae43ec79903ca7fe900d10163529846674361b8174166c24d;templates-sha256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef}
EVPN_TEST_CONFIG_ENGINE_VERSION=${EVPN_TEST_CONFIG_ENGINE_VERSION:-vyatta-cfg=1:1.0.18+t5862406.er.3.0.1.ef8cbcb;libvyatta-cfg1=1:1.0.18+t5862406.er.3.0.1.ef8cbcb;vyatta-cfg-system=1:0.20.22+t5862406.er.3.0.1.ef8cbcb}
EVPN_TEST_FILE_UID=${EVPN_TEST_FILE_UID:-0}
export EVPN_TEST_FIRMWARE_IDENTITY EVPN_TEST_KERNEL_IDENTITY EVPN_TEST_KERNEL_BUILD
export EVPN_TEST_BRIDGE_ENGINE_IDENTITY EVPN_TEST_CONFIG_ENGINE_VERSION EVPN_TEST_FILE_UID

write_test_gate() {
    local file=$1 result=${2:-pass} evidence=${3:-H}
    local dir evidence_file hash
    dir=$(dirname "$file")
    mkdir -p "$dir/evidence" || return 1
    chmod 0755 "$dir/evidence" || return 1
    evidence_file="$dir/evidence/bridge-preservation.txt"
    printf 'bridge-preservation hardware evidence fixture\n' >"$evidence_file" || return 1
    chmod 0644 "$evidence_file" || return 1
    hash=$(sha256sum "$evidence_file" | awk '{print $1}') || return 1
    cat >"$file" <<EOF
schema=2
platform-profile=er-x-edgeos3.0.1-4.14.54-UBNT-mipsel
firmware-identity=$EVPN_TEST_FIRMWARE_IDENTITY
kernel-identity=$EVPN_TEST_KERNEL_IDENTITY
kernel-build=$EVPN_TEST_KERNEL_BUILD
bridge-engine-identity=$EVPN_TEST_BRIDGE_ENGINE_IDENTITY
config-engine-version=$EVPN_TEST_CONFIG_ENGINE_VERSION
procedure-version=ix-d1-bridge-preservation-v1
evidence-path=$evidence_file
evidence-sha256=$hash
evidence-class=$evidence
result=$result
qualified-at=2026-11-30
record=unit-$evidence-$result
EOF
    chmod 0644 "$file" || return 1
}
