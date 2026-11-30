# Phase VIII-A rollback validation evidence

The device-local rollback is installed at `/root.dev/hnat-rollback` (mode 700)
on the ER-X. It restores only the `system offload hwnat enable` node with
`commit`; it never calls `save`, reboots or reloads a module.

## Validation result

`validate-rollback.sh` ran on 2026-11-30T06:52Z against EdgeOS 3.0.1 build
5862409 on the ER-X. Result: **19 passed, 0 failed**.

1. Install and `--check`: root, `/bin/vbash`, script-template and a scripted
   configuration session work; the offload subtree reads `hwnat enable`.
2. Idempotent restore: `hnat-rollback.sh --restore` commits `hwnat enable` (the
   value was already enabled), returns OK, leaves `/config/config.boot` at
   SHA-256 `92aaf640…c174cd`, and leaves `hw_nat=1`.
3. Held configuration session: a second scripted session was held open with a
   pending `system description` change. The rollback commit completed, did not
   apply the held session's change, and left `config.boot` unchanged. The held
   session's change was discarded when it exited.
4. Forced commit failure: the validation-only `HNAT_ROLLBACK_TEST_FAIL=1` path
   exercised the retry loop, produced `FAIL`, and a normal restore reset the
   result to `OK`.
5. Watchdog: armed with stale=8 s/max=60 s and no heartbeat; it fired on the
   stale heartbeat, invoked the rollback, verified `hw_nat=1`, and was disarmed.
6. Final state: `config.boot` hash unchanged end to end, `hw_nat=1`, no
   executable `save` call in the installed scripts, final `--check` passed.

## Exact maintenance-window procedure

The actual global change is authorized only after the maintainer approves the
concrete procedure and maintenance window. The scripts below are prepared and
validated; the disable path has **not** been executed.

Disable (arm the watchdog first):

```
ERX_HOST=ubnt@<router> rollback-ctl.sh arm 45 2700
ERX_HOST=ubnt@<router> rollback-ctl.sh heartbeat   # every 5 s while armed
ERX_HOST=ubnt@<router> rollback-ctl.sh disable 30 3 5
```

The disable script runs:

```
configure
set system offload hwnat disable
commit
exit
```

and requires both `cat /proc/mt7621/hw_nat` = `0` and `show ubnt offload` to
stop reporting `HWNAT offload module: loaded`. If either check fails, it
immediately invokes the rollback (`set system offload hwnat enable; commit`)
and reports `DISABLE_FAILED_RESTORED` or `DISABLE_FAILED_RESTORE_FAILED`.
It does not `save`.

Restore:

```
ERX_HOST=ubnt@<router> rollback-ctl.sh enable 30 3 5
ERX_HOST=ubnt@<router> rollback-ctl.sh heartbeat
ERX_HOST=ubnt@<router> rollback-ctl.sh disarm
```

If the controller SSH connection is lost and the heartbeat stays stale for
45 s, the device-local watchdog invokes the same restore. The watchdog has a
2700 s maximum lifetime.

## Boundaries and limitations

- The EdgeOS editing session does not itself hold the commit lock; a held
  editing session does not block a commit. The rollback serializes its own
  runs with `flock` and retries a failed commit up to three times. A real
  concurrent commit was not induced; the retry path was validated with the
  forced-failure mode.
- The target's real `commit` lock is short-lived. The validation did not
  attempt a concurrent `commit` from another session; that would require a
  second configuration change and is outside the A1 authorization.
- The rollback and disable scripts use `commit` only. `config.boot` remained at
  `92aaf640…c174cd` throughout the validation.
- The vendor EdgeOS login banner is omitted from this committed evidence; the
  raw runs are retained privately.
