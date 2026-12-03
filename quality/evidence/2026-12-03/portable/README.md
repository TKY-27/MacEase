# Combined portable validation — 2026-12-03

This snapshot combines PRs #7, #9, #11 and #13 with all changelog entries and the
final Python-selection fix. It is evidence, not a product PR or merge into main.

- Remote commit: `7cba3575b95cd22d8d607976b80d233f6e94bc8a`.
- Branch: `quality/validation-portable-20261203`.
- Exact tree: `67df7cc5970576e52db8030010901a0eb94f2aec`.
- Local measured commit: `ea3f56ddb7fcd9990b762dec9e908eaeb8c1a6ab`.

The remote and local trees were checked for exact equality. Use the remote
commit when restoring; the local commit only identifies the original log run.
From a complete repository clone:

```sh
git fetch origin quality/validation-portable-20261203
git worktree add --detach ../MacEase-portable-check 7cba3575b95cd22d8d607976b80d233f6e94bc8a
cd ../MacEase-portable-check
MACEASE_AI_BUILD_PYTHON=/absolute/path/to/python3.11 make test-build
PATH=/absolute/path/to/swift-6.2/bin:$PATH make lint
bash -n scripts/build-media-tools.sh
bash -n scripts/build-ai-audio.sh
bash -n scripts/make-dmg.sh
```

Use a Python 3.11+ executable; quote its assignment value if the path contains
spaces. The default is `python3.11`, matching the production audio builder.
The portable tests need Bash, curl, tar, patch, unzip, shasum and standard Unix
utilities on PATH. They create temporary fixtures and do not download models
or run native dependency compilation.

`test-build-python311.log` records actual Python 3.11.18 (not a wrapper), the
checkout ID, the command, all four suite counts and exit 0: 9 AI asset + 7
existing dependency + 8 source archive + 6 media download = 30 test functions.
`make-lint.log` records Swift 6.2 and full `swift format lint --strict --recursive
App AppTests FinderSync Packages`, exit 0. Go 1.26.5 was on PATH, but this lint
command does not execute Go tests. Root also ran the same final build suites
on Python 3.12.16; the retained raw test log here is the independent 3.11 run.

Both independent reviewers checked the cumulative changes and all 30 tests.
The final interpreter dispatch change was separately reviewed, including the
default, an override containing spaces, an empty override and fail-fast behavior.
The original dispatch review log is `ai-test-dispatch-core-review.log`.
The adjacent tensor-view verifier also passed against the combined build script,
using the pinned real models. See that directory for model digests and the
separate allocation measurement; NumPy/ONNX are not generic test dependencies.

These checks validate changed portable shell/Python behavior and source format.
They do not establish native app/package tests, Darwin Go behavior, complete
DMG packaging, signing or native inference. No repository Actions run occurred.
