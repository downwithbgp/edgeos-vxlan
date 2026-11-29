# Reusable MGMTd build-harness validation

The extended `test/research/frr-mips-build/build-frr.sh` was exercised with:

```bash
EVPN_FRR_SRC=<pinned frr-10.7.1 checkout> \
EVPN_MIPS_BUILD_MODE=mgmtd \
EVPN_MIPS_PATCH_DIR=<repo>/test/research/frr-mips-align/patches \
EVPN_MIPS_WORK_DIR=<work> \
EVPN_MIPS_LOG_DIR=<logs> \
EVPN_MIPS_DESTDIR=<destdir> \
./build-frr.sh
```

Observed:

```text
applying .../0001-lib-mgmt_msg-avoid-unaligned-send-side-header-store.patch
patching file lib/mgmt_msg.c
applying .../0002-tests-lib-add-mgmt_msg-send-path-serialization-test.patch
patching file tests/lib/subdir.am
patching file tests/lib/test_mgmt_msg.c
patching file tests/lib/test_mgmt_msg.py
FRR build complete: <destdir> (max GLIBC 2.19)
```

This validates that the retained harness reproduces the coherent MGMTd build
with the portability patches, on the pinned 10.7.1 source, without a manual
patch step.
