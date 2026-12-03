# Debug installation staging investigation

Issue: https://github.com/TKY-27/MacEase/issues/24

Baseline commit: d7e84874a1264eabe47a7dcc12134b9879f82c68
Baseline install-dev.sh Git blob: 1dc0cf99acb26e9816057c557130b1b2016cfa5d
Local candidate Git blob hash (not verified remote): 5528f0ba177e97e76a224cfa0b96d7d841683002

## Reproduction and limits

The baseline was copied from the GitHub connector, then verified with
git hash-object. In an isolated Linux directory, a Python 3.13.5 harness
changed only the fixed Applications destination assignment to a disposable
directory. It ran the actual Bash script, with fake pre-existing signing files,
stubbed macOS commands, real directory creation and copying, and marker files.
The stubs logged stop, plugin-registration and launch events. No actual app,
keychain, signature, Finder extension, or system Applications directory was used.

Local commands executed:
- python /tmp/macease-20261203/test-install-dev.py /tmp/macease-20261203/baseline.sh
- python /tmp/macease-20261203/test-install-dev.py /tmp/macease-20261203/scripts/install-dev.sh
- bash -n /tmp/macease-20261203/scripts/install-dev.sh
- git hash-object /tmp/macease-20261203/scripts/install-dev.sh

These are local historical paths; no full source harness or candidate was
successfully published, so they are not a complete remote reproduction command.
Rebuild the fixture from the pinned baseline and the acceptance matrix in #24.
Use a temporary directory, fake signing fixtures, and command stubs only.
The candidate stages and verifies before stopping the app, then models the
release installer's Foundation replacement sequence. The commit stub is not
evidence that the native replacement operation succeeds or rolls back.

## Observed results

| Case | Baseline | Local candidate |
| --- | --- | --- |
| Existing: interrupted copy | exit 23; partial marker; stop | exit 23; old marker; no events |
| Existing: resource sign fails | exit 1; new marker; stop | exit 1; old marker; no events |
| Existing: extension sign fails | exit 1; new marker; stop | exit 1; old marker; no events |
| Existing: entitlement verification fails | exit 1; new marker; stop | exit 1; old marker; no events |
| Existing: deep verification fails | exit 1; new marker; stop | exit 1; old marker; no events |
| Existing: success | exit 0; new marker; stop, register, launch | exit 0; new marker; stop, commit, register, launch |
| Fresh: success | exit 0; new marker; stop, register, launch | exit 0; new marker; stop, register, launch |
| Fresh: interrupted copy | exit 23; partial marker; stop | exit 23; no installed marker; no events |
| Existing: simulated commit failure | not applicable | exit 1; old marker; stop, commit |

No leftover staging directories were observed. Baseline 2/8; candidate 9/9.
Bash syntax passed. No speed claims. First-time signing identity creation,
native replacement/rollback, signing, Finder registration, permissions, native
build/test and lint are unverified. No independent review was available.
The product candidate upload was blocked; #24 records the confirmed sequencing
problem and acceptance criteria, not a ready-to-merge solution.
