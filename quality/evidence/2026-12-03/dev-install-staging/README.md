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

## 2026-12-03 follow-up: remotely reproducible candidate

The earlier local-only candidate was reconstructed, not recovered. New exact
remote product commit: `a487b45b6653964a80b7d01bd7bca3146c8e9a6b` (tree `aca8c4207b068b4b5c956911aed47bc08159d1f0`,
script blob `341aa9429a846ed4ba30539d62db4ade40ca2143`), branch
`quality/dev-install-staging`. It stages on the destination filesystem, preserves
expanded entitlements, uses the release installer's existing Foundation pattern,
cleans temporary identity work before installing the stage EXIT trap, and refuses
non-directory/symlink replacements. No PR. No native or independent review pass.

The new harness is committed verbatim (blob `fab767e7171aa1558b159ddc09546fc9cd473d5e`).
In a disposable Linux checkout containing the three refs, use:

```sh
scratch=$(mktemp -d)
git show d7e84874a1264eabe47a7dcc12134b9879f82c68:scripts/install-dev.sh > "$scratch/baseline.sh"
git show a487b45b6653964a80b7d01bd7bca3146c8e9a6b:scripts/install-dev.sh > "$scratch/candidate.sh"
git show quality/continuation:quality/evidence/2026-12-03/dev-install-staging/test-install-dev.py > "$scratch/test.py"
python3 "$scratch/test.py" "$scratch/baseline.sh"  # expected exit 1
python3 "$scratch/test.py" "$scratch/candidate.sh" # expected exit 0
bash -n "$scratch/candidate.sh"
```

Actual environment: Linux x86_64, GNU Bash 5.2.37, Python 3.13.5. Baseline
3/16 and candidate 17/17, plus bash syntax. The expanded matrix checks both
existing and fresh installation for success, interrupted copy (23), resource,
extension, app signing, entitlement and deep verification errors (1); also
first-time identity creation success and deep verification failure, and a
candidate-only simulated commit failure. For the 12 copy/sign/verify failures,
old installs retain the marker, fresh installs leave no bundle, and there are
no stop/register/launch events. First-time success leaves no work/stage files;
first-time deep failure preserves the old marker. The simulated commit failure
keeps the old marker but stops the app; native rollback and running state are
not established. All cases use fake signing inputs and commands; the script's
fixed destination is redirected to a temporary directory. No system bundle or
actual keychain touched. One initial harness pattern failed to match the
extension argument; corrected to inspect the last argument before recording
these results. No real signature, Launch Services, Finder or native permission
behavior was tested. Concurrent installs and failed partial identity setup are
not resolved by this candidate. Strict repository lint/builds remain unrun.
