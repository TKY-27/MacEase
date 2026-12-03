# CFR build-cache recovery

Issue: https://github.com/TKY-27/MacEase/issues/25

- Baseline: `d7e84874a1264eabe47a7dcc12134b9879f82c68`, script blob `a03978a921f335a84b553264e449cc6ef85416ff`, tests blob `271dabb85ad1bca6a77e190d13cd9776b25a9db4`.
- Candidate: `6d966fd787c4bec8bca4046d91870e2188a51832`, tree `8209bfc5a0a82a0dbcff9854aa31061de13939d7`; script blob `a016a94bf0fdad46d437961a500d017bfc67eb1b`, tests blob `06f5566855cff20cbce4d5aabd8ae32d24acb6f7`, changelog blob `007484ed53031b447f7cbce9962abf696e4b478b`. Comparison confirms exactly three modified files and one commit ahead of baseline.

The cache predicate omits the required CFR JAR. The patch adds regular-file
and nonempty checks, preserving the existing rebuild path. It neither hashes
every cached artifact nor changes pins or licenses.

## Executed checks

Linux x86_64, Python 3.13.5, GNU Bash 5.2.37, shasum. In a disposable
directory /tmp/macease-cfr.EDbYGZ, copied both remote scripts' prelude through
the line preceding jobs=, and the candidate DependencyBuildStampTests class
with the same standard-library imports and unittest entry point. A nonempty
line comparison (FNV-1a 32-bit: f0f6308a, 3891 characters) matches the candidate
class; one blank line differs. Prelude FNV-1a matches the remote source:
baseline 204aafae (1570 characters), candidate fa58fc2f (1618 characters).
These checks detect transcription mistakes, not cryptographic provenance.

The class's input fixtures were synthesized as short text files at the expected
paths; it substitutes the native build tail and tool probes by design. The
actual cache condition, stamp calculation, file deletion, file sizes and
shell exit statuses ran without substitution.

Commands in the disposable fixture:
```sh
python3 scripts/test-build-deps.py -v   # baseline prelude, expected exit 1
# Replace only prelude with candidate.
python3 scripts/test-build-deps.py -v   # candidate, exit 0
bash -n scripts/build-deps.sh          # extracted candidate prelude, exit 0
```

| Case | Baseline | Candidate |
| --- | --- | --- |
| Valid cache skips rebuild | pass | pass |
| Forced failure followed by retry | pass | pass |
| Missing CFR JAR | FAIL: attempts stayed at 1 | pass |
| Empty CFR JAR | FAIL: attempts stayed at 1 | pass |

Baseline 3 methods, 2 subtest failures, 0.380 s; candidate 3 methods, all
subtests pass, 0.268 s. These timings are fixture execution times, not native
build performance. No actual JAR downloaded or Java executed.

## Full-checkout reproduction (not yet executed)

From a repository containing both exact commits, in a disposable directory:
```sh
scratch=$(mktemp -d)
git worktree add --detach "$scratch/base" d7e84874a1264eabe47a7dcc12134b9879f82c68
git worktree add --detach "$scratch/candidate" 6d966fd787c4bec8bca4046d91870e2188a51832
git show 6d966fd787c4bec8bca4046d91870e2188a51832:scripts/test-build-deps.py > "$scratch/base/scripts/test-build-deps.py"
python3 "$scratch/base/scripts/test-build-deps.py" DependencyBuildStampTests # expected failure
python3 "$scratch/candidate/scripts/test-build-deps.py" DependencyBuildStampTests
python3 "$scratch/candidate/scripts/test-build-deps.py"
bash -n "$scratch/candidate/scripts/build-deps.sh"
```

Run make lint, applicable native build and missing/empty generated JAR recovery
on a Mac with pinned dependencies. Confirm restored artifact and valid-cache
skip. Actual native build/rebuild, other dependency tests, lint, and independent
reviews remain unverified. Nonempty corrupt JARs are outside the patch scope.
No PR until validation and two independent final reviews.
