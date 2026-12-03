# MacEase quality continuation

Updated: 2026-12-03, Asia/Tokyo. This is a maintenance checkpoint; do not merge
this branch into the product. The current status below supersedes the
[2026-11-26 checkpoint](https://github.com/TKY-27/MacEase/blob/1073eacbd3be05cda7cbea0d330382821e0fe33a/quality/STATE.md).
Earlier evidence remains in this branch and its Git history.

## Latest follow-up — 2026-12-03, 18:48 JST onward

- Main remains `d7e84874a1264eabe47a7dcc12134b9879f82c68` (tree `28cd2576dd0b606f86972dfe4c932d1eee28ea3b`); zero open PRs, #24 still open with no comments, main combined statuses and push runs empty. Initial refs: main, quality/continuation at `dbabecd7fee624c01559f19a08cfd27c2cb6a2e1`, quality/dev-install-staging at `a487b45b6653964a80b7d01bd7bca3146c8e9a6b`. The Mac tunnel was unavailable (NOT_FOUND, client unseen for 300 seconds); no independent workers accessible through that connector. No repeat of the #24 simulation or disabled CI experiments.
- New [#25](https://github.com/TKY-27/MacEase/issues/25): native dependency cache returns success when the generated CFR JAR is missing or empty, although project.yml and SPEC §3.7 require it. Preserved candidate `quality/deps-cfr-cache` at `6d966fd787c4bec8bca4046d91870e2188a51832`, tree `8209bfc5a0a82a0dbcff9854aa31061de13939d7`, exactly one commit ahead of main with three modified files. Existing pins, licenses, tests and changelog entries retained. Uses existing rebuild path, not a targeted repair or full integrity check.
- Linux extracted cache-prelude regression: baseline two controls pass, two recovery subcases fail; candidate all four outcomes pass (three unittest methods). Bash syntax of the extracted candidate prelude passes. The nonempty test-class lines match the remote candidate; fixture dependency files are synthetic, native build tail stubbed as in the existing test. No full checkout, complete test-build suite, strict lint, native build or independent review performed. [Reproduction and limits](evidence/2026-12-03/deps-cfr-cache/README.md). No PR until two independent final reviews and applicable validation are available.
- Next: finish #24 native acceptance when Mac reconnects; #25 run the complete dependency suite, strict lint and actual native build/cache recovery, then review the exact final diff twice. Main and prior candidate untouched; no merge, CI change or release. Do not reopen superseded PRs.

## Latest follow-up — 2026-12-03, 17:46 JST onward

- Main remains `d7e84874a1264eabe47a7dcc12134b9879f82c68`; no open PRs, sole open Issue #24, no comments on #24, no combined statuses or check runs for main. Before this work the only refs were main and quality/continuation, whose head was `12762b34c291a290cf2aa23520344ebf1b7415b3`. The Mac execution tunnel returned NOT_FOUND. No independent agents or native validation available; no repeated tunnel probes.
- Reconstructed and preserved the #24 candidate on `quality/dev-install-staging` at `a487b45b6653964a80b7d01bd7bca3146c8e9a6b`, tree `aca8c4207b068b4b5c956911aed47bc08159d1f0`, script blob `341aa9429a846ed4ba30539d62db4ade40ca2143`. This is a new candidate, not the earlier unpublished blob. The candidate has no independent final review; do not open a PR yet. Main untouched.
- Expanded the portable regression matrix to cover fresh/existing installation, app signing failure, and first-time signing fixture cleanup. Baseline 3/16, candidate 17/17, bash syntax passed on Linux. No native signing or rollback claim; simulated commit failure stops the app and preserves the old marker. [Reproduction commands, harness and limits](evidence/2026-12-03/dev-install-staging/README.md). The prior evidence remains intact.
- Next: on Mac, check actual Foundation replacement and rollback, stable identity and privacy grants, Finder registration, failed first-time signing, concurrent-install behavior, affected tests and strict lint; obtain two independent final reviews. If native gates remain blocked, investigate unrelated portable work without duplicating these tests. No PR, merge, release or CI setting changes.

## Historical reconciliation — 2026-12-03, 16:46 JST onward

This supersedes the historical branch/PR/Issue statuses below.

- Main is `d7e84874a1264eabe47a7dcc12134b9879f82c68`, tree `28cd2576dd0b606f86972dfe4c932d1eee28ea3b`. It advanced three commits from `7388ae1b9f56c61e4d211ce0d0d4d5930353bc5d`: verified installer documentation, Debug installation script and Finder registration fixes. Only main existed at the initial inspection; zero open PRs or Issues. Previous PRs and held native candidates were superseded by maintainer commits, and all former feature refs were removed. Do not recreate those old product refs.
- #22 is closed. Its maintainer comment reports native M5/macOS 27.2.1 measurements of 67,207,168 bytes hashed versus 33,619,968 for one hash per inode, but collapsing aliases before name matching changes a duplicate group from one to zero. Do not repeat that disproven design.
- New actionable [#24](https://github.com/TKY-27/MacEase/issues/24): Debug installation replaces the existing bundle before copy/signing/verification succeeds. Linux fault injection against the exact current script blob `1dc0cf99acb26e9816057c557130b1b2016cfa5d` passed 2/8 controls/requirements. A local staged candidate (blob ID calculated locally: `5528f0ba177e97e76a224cfa0b96d7d841683002`, not a verified remote blob) passed 9/9 simulated cases, plus bash syntax. See [evidence](evidence/2026-12-03/dev-install-staging/README.md). Candidate publication was blocked by the tool; no remote product branch or PR was created. Do not treat the candidate as independently reviewed.
- Main combined statuses and check runs were empty at inspection. No native tests or new CI runs were performed. Mac execution and worker status requests both returned NOT_FOUND (tunnel client unseen for 300 seconds). Linux cannot resolve GitHub directly; Python 3.13.5 only. No full lint/build suite ran. No CI setting, product ref, merge or release was modified.
- The requested maintenance ref was absent. Restore it only from the previous checkpoint and preserve all historical evidence; no old product ref is restored. If the maintainer deletes it again, inspect the most recent issue evidence before choosing work.

Next: on a connected Mac, assess #24 using a disposable Debug installation, including first-time identity setup, replacement failure, stable grants, Finder registration and cleanup. Use the current main and compare any maintainer changes before implementation. Obtain two independent final reviews and native checks before PR. Keep the release installer unchanged; no evidence of a release-installer defect was established here. Continue portable investigation if native gates remain unavailable.

## Historical reconciliation — 2026-12-03, 14:44 JST

The status immediately below supersedes the historical portable-PR status and
merge instructions later in this file. All original measurements and evidence
remain historical and unchanged.

- Main advanced from `93ebbdca18e7bc1be2e66657c4214f6854578e39` to
  `ae1b079a87e8790d7fb27281cfa158e9259affa0` (five commits). The four
  portable PRs #7/#9/#11/#13 are **closed, not merged**, at 05:26:03 UTC;
  the four corresponding Issues #6/#8/#10/#12 are closed as completed.
  Main contains separate implementations of their intended changes:
  - #7: `b2f847f13382498a5ee4ee76520f3f94331b4e3e` (media downloads).
  - #9: `38399b80eeb0c54237b2fbbd1e0f7407012581ad` (audio assets).
  - #11: `c225f7023c70780d30ca035ec3aa858d8cd3e051` (tensor memoryview).
  - #13: `cb63032911fe5b2a9332b9543ea19f838ee4522b` (release digest).
  - `ae1b079a87e8790d7fb27281cfa158e9259affa0` adds Finder docking
    measurements to docs/spikes.md; preserve them.
- No open PRs were returned by the repository search. The four portable
  product refs and `quality/validation-portable-20261203` no longer exist.
  The old combined commit `7cba3575b95cd22d8d607976b80d233f6e94bc8a`
  remains readable through GitHub by SHA at this check; the branch-based
  fetch command in the old evidence README is now historical. Do not recreate
  deleted branches, reopen closed PRs or retarget #9/#13.
- Compared the ten portable-change files on the current main against the
  old combined snapshot: all ten blob IDs differ. Main uses unique staging
  directories/files and cleanup, not the old fixed .part names; media
  packaging compares its copied digest against the recorded digest. The
  tensor commit contains the memoryview change. Makefile still dispatches the
  audio fixtures with `"${MACEASE_AI_BUILD_PYTHON:-python3.11}"`; the other
  three suites use python3. Changelog wording and test organization differ.
  This is source inspection, not an equivalence proof or a new test pass.
- All thirteen held native branch heads were queried individually and exactly
  match the full SHAs in the tables below. The main comparison has no Swift
  source changes. Open Issues #14–#23 remain, including unimplemented #22.
- No new review comments on #7/#9/#11/#13 beyond the previous Copilot quota
  reports. Each old head still has a successful Devin Review status; the
  current main has no combined statuses and zero push workflow runs. These
  do not establish a native or portable test pass on the new main.
- The Mac execution tunnel reported NOT_FOUND (client unseen for 300 s).
  A separate Linux container cannot resolve github.com and has Python 3.13.5,
  not 3.11/3.12; no fresh complete checkout or current-main test execution
  was possible. No independent review was obtained in this run. No product
  change, branch recreation, PR, Issue, merge, or CI setting change was made.

Next: validate the *actual* integrated main before treating the old portable
measurements as applying to its revised implementation. On an available
checkout, use the pinned new main in a detached worktree and run
`MACEASE_AI_BUILD_PYTHON=/absolute/path/to/python3.11 make test-build`,
`make lint`, and separate `bash -n` invocations on the three changed shell
scripts. Inspect new test coverage for the earlier fault-injection cases;
repeat the pinned-model tensor verifier only if the final tensor or model
mapping differs or there is a concrete remaining risk. Use native Mac
validation and final independent reviews for the thirteen existing branches
before publishing any native PR. Do not duplicate the four completed
portable changes. For #22, the existing acceptance criteria still apply;
no refactor or measurement was performed in this run.

## Historical status at the earlier 2026-12-03 checkpoint

- Audited main: `93ebbdca18e7bc1be2e66657c4214f6854578e39`.
  Tree: `9d9bb63344d39ce313b8a9683ff3939489cae9e9`.
- Previous PRs #2–#5 are merged. This run created four open PRs, fourteen
  Issues, and seven additional reviewed Swift candidates awaiting native tests.
  Six older native candidates remain held. Main was not modified by this run.
- The four portable PRs pass together: 30 build-script test functions on actual
  Python 3.11.18 and 3.12.16, plus full Swift 6.2 strict lint. Exact commands and
  the retained Python 3.11/lint logs are under `evidence/2026-12-03/portable/`.
- The Mac connector was offline (>300 seconds since its tunnel client was
  seen). No native app/package/device tests, Darwin Go tests, packaging or
  signing ran. Repository Actions remains disabled as CONTRIBUTING requires.
- PRs #7/#9/#11/#13 have a successful Devin Review status and zero PR workflow
  runs. Copilot comments report insufficient review quota. These are not
  passing native CI or GitHub approval reviews.

The earlier audit used main `1bf5681919034a3a79b9badff01232399ce6e1f8`.
Its measurements remain historical; do not relabel them as current Mac results.

## Operating constraints

The maintainer authorizes continued investigation, implementation, meaningful
Issues and separate PRs. Never push to main, merge PRs, force-push, rewrite shared
history, weaken tests or publish releases. The user's PR-only instruction
supersedes the repository's older direct-push instruction.

Read current AGENTS.md and relevant SPEC/tests before editing. Preserve the
original-file commit model, dependency licensing/pins, strict lint and
warnings-as-errors. Avoid speculative abstractions and cosmetic churn. Potential
vulnerabilities follow SECURITY.md's private reporting procedure.

Each product change needs at least two independent reviewers other than its
implementer. Resolve findings and re-review the final diff. A missing required
reviewer or native environment blocks the affected PR, not unrelated work.
Check for concurrent edits; prefer isolated worktrees and guarded fast-forwards.
Do not repeat disabled-CI trigger experiments or repeatedly probe an offline Mac.

## Open portable PRs

| PR / Issue | Change | Base | Final independent reviewers |
| --- | --- | --- | --- |
| [#7](https://github.com/TKY-27/MacEase/pull/7) / [#6](https://github.com/TKY-27/MacEase/issues/6) | Verify media downloads before publishing cache entries; propagate substitution failures | main | audit_core, audit_app; audit_native reran tests |
| [#9](https://github.com/TKY-27/MacEase/pull/9) / [#8](https://github.com/TKY-27/MacEase/issues/8) | Preserve verified audio assets until replacements pass checksums; select production Python for tests | #7 | audit_core, audit_app; audit_native reviewed asset handling |
| [#11](https://github.com/TKY-27/MacEase/pull/11) / [#10](https://github.com/TKY-27/MacEase/issues/10) | Remove checkpoint tensor copies with a memoryview | main | audit_core, audit_app |
| [#13](https://github.com/TKY-27/MacEase/pull/13) / [#12](https://github.com/TKY-27/MacEase/issues/12) | Validate copied release sources against their build-time digest | #7 | audit_core, audit_app; additional audit_native review |

Root implemented #7/#9/#13; audit_native implemented #11. Reviewers independently
ran the relevant checks and found no remaining issues. These are separate agent
reviews, not self-approvals submitted through the maintainer's GitHub account.

| Branch | Remote commit | Tree |
| --- | --- | --- |
| `quality/media-download-integrity` | `eff761b74a920f7aac5da085cefa1154e334a559` | `fdbacd19562571027931c5690478c83a300fae6c` |
| `quality/ai-download-integrity` | `3915b64993556bcc6878d67bd7de2112c238a4dd` | `0795449621a471e23fd5de5057ab21f0921180ab` |
| `quality/ai-tensor-view` | `ef968e2661e9a74841d3fa22ab4904696c50703e` | `d2e4b06f84f76a7af1ac4b161c343971de79afd1` |
| `quality/media-source-integrity` | `72cf7a8d8325c176df59c72e759ab2953c2d88c8` | `a7b6b57e5a3c57e1c67abf9e63f966b85f0f3f02` |

### Validation and composition

The media download suite adds six test functions/eight cases using actual shell
functions, real local-file curl and fault injection. Six baseline outcomes fail.
The audio suite adds nine functions/ten cases using the actual Python prelude,
real urllib transfers and ZIP members. It reproduces cache poisoning and
premature replacement of a valid normalized license. Existing invalid caches
remain explicit errors; concurrency locking is not part of either change.

The source-integrity suite adds eight functions around actual cache startup and
build/packaging tails, with real hashes/copies. It covers same-size corruption,
truncation, copy-time corruption, missing/malformed records, copy/hash errors,
and preserving prior release sources. Only native compilation and the cached
JavaScript probe are substituted. Packaging verifies the copied bytes; ordinary
cache reuse checks that the digest record exists and is nonempty, avoiding full
archive hashing on each bootstrap. This detects accidental corruption, not an attacker rewriting both
archive and record.

Tensor validation compares all 140 mapped parameters against the pinned,
SHA-256-verified checkpoint and ONNX models; twelve semantic/error cases also
agree. For the largest 13,107,200-byte tensor, additional traced allocation
falls from 13,107,889 to 1,204 bytes. The implementer's median construction time
was 0.624 ms to 0.031 ms. These are Linux tensor-construction measurements,
not inference speed, total build time or process RSS. Models are unchanged.

A cumulative checkout combines #7/#9/#11/#13. Shared changelog conflicts were
resolved by retaining every entry. Both audit_core and audit_app reviewed the
composition and ran all 30 functions. They separately reviewed the final Python
selection correction: `${MACEASE_AI_BUILD_PYTHON:-python3.11}`, matching production.
Dispatch controls cover the default, a path containing spaces, empty override,
and fail-fast behavior. audit_core then ran the complete final checkout using
actual Python 3.11.18 and full strict lint; root also ran it on Python 3.12.16.
Both embedded audio Python programs parse, and each changed shell script passes
its own `bash -n` invocation. Root also reran the actual-model tensor verifier
against the cumulative script, including all 140 parameters and twelve cases.

The exact combined tree is preserved for reproduction, with no product PR:

- Branch: `quality/validation-portable-20261203`.
- Remote commit: `7cba3575b95cd22d8d607976b80d233f6e94bc8a`.
- Tree: `67df7cc5970576e52db8030010901a0eb94f2aec`.
- Local measured commit: `ea3f56ddb7fcd9990b762dec9e908eaeb8c1a6ab`.

Remote commits were created through Git Data; each published tree was compared
with the exact local reviewed tree. Different commit IDs do not imply changed
file contents. Do not use local-only commit IDs for restoration.

Merge #7 first if the maintainer chooses to merge. Then reconcile #9/#13 with
current main and retarget, preserving all changelog entries and the Python
selection fix. #11 is independent. Do not merge or force-push automatically.

## New native candidates, not yet PRs

All seven branch trees below use main `93ebbdc` as their base and include focused
regressions. Both independent reviewers inspected final code and reran the
Linux evidence. Native app/package tests and applicable integration gates still
must pass before publishing the affected PRs.

| Issue | Branch | Evidence / scope | Implementer / reviewers |
| --- | --- | --- | --- |
| [#14](https://github.com/TKY-27/MacEase/issues/14) | `quality/preview-text-detection` | 224 encoding comparisons and snapshot control; 4 MiB ASCII detection stage 0.610 s to 0.288 s | audit_app / audit_core, audit_native |
| [#15](https://github.com/TKY-27/MacEase/issues/15) | `quality/preview-line-scan` | 19,531 strings agree; removes 8 MiB UTF-16 element array for 4 MiB ASCII; about 2.6x isolated scan | audit_app / audit_core, audit_native |
| [#16](https://github.com/TKY-27/MacEase/issues/16) | `quality/preview-csv-probe` | 37,449 strings agree for layouts and three bounded parsers; escaped-field probe 55.640 to 8.656 ms | audit_app / audit_core, audit_native |
| [#17](https://github.com/TKY-27/MacEase/issues/17) | `quality/duplicate-metadata-reads` | 16,000-file grouping avoids unused date reads; original stage 0.6720 to 0.002992 s; enabled setting unchanged | audit_core / audit_app, audit_native |
| [#18](https://github.com/TKY-27/MacEase/issues/18) | `quality/base64-padding` | Rejects misplaced/excess padding across read boundaries; valid data, whitespace and pad-bit behavior preserved | audit_core / audit_app, audit_native |
| [#19](https://github.com/TKY-27/MacEase/issues/19) | `quality/exact-container-reads` | Four cases around the 1 MiB boundary; baseline accepts the larger truncated read; candidate rejects it | audit_native / audit_core, audit_app |
| [#23](https://github.com/TKY-27/MacEase/issues/23) | `quality/flac-metadata-retention` | Four functions/five cases; actual audio and full tag/artwork equivalence; 128 MiB padding tag RSS 148,104 to 21,096 KiB | audit_native / audit_core, audit_app |

These are Linux source/algorithm measurements, not overall macOS improvements.
Text-result reuse can retain automatic text while manual/rich output is chosen;
it is a CPU/retention trade-off. UTF-16 array storage is calculated, not measured
RSS. Base64's baseline malformed acceptance is reproduced on Linux Foundation,
not yet Darwin. Exact reads address ordinary concurrent truncation. FLAC keeps
full reads and STREAMINFO validation even for discarded bodies, preserves the
default full-body API, and uses the existing autorelease-scoped read operation.
The FLAC RSS figures come from fresh Linux processes with large legal padding;
ordinary-file and native memory measurements remain separate acceptance work.

| Branch | Remote commit | Tree |
| --- | --- | --- |
| `quality/preview-text-detection` | `d15a8033a5d56ab1a8df3d6db54325df766bd193` | `b4c64a9240b1175078d8e52cca990a1ff8d5834b` |
| `quality/preview-line-scan` | `6a9e9b380970b9796a6f3be99e5083ce764339b2` | `6af9c2fd712065303f86430a466c3f26b7f887e5` |
| `quality/preview-csv-probe` | `ff1dd44a149767bb6a5648b6de193e54d35bdb08` | `8bb741650d109e95c53c38e2bc11279a3f865ab3` |
| `quality/duplicate-metadata-reads` | `fbc4ef357658128d50d187f720d9ddbaa0a20ccd` | `b3be7a307cb6ee9a516981a1e5138a767e3a14be` |
| `quality/base64-padding` | `fd0ece1151b42c3921fee1d2317982c17164b90a` | `f956383a41619148ac6ecf833ce8245cb096d389` |
| `quality/exact-container-reads` | `5d52adfd1a693439d09e9074b114ff366d72d6f5` | `7c1bf929b00fb7ef3613f30624ca1561db7fb6cf` |
| `quality/flac-metadata-retention` | `3dcb16e18bf4271695e16c9b5076405e09f0b783` | `6d73b14f8da5f1cf01e1b7fa37f8896a1c511ce0` |

Reproduction scripts, source adapters, environment requirements and raw logs are
in `evidence/2026-12-03/`. Model archives, generated large fixtures, binaries and
venvs are omitted; pinned asset names/digests are documented. Verifiers pin the
full baseline commit and accept candidate checkouts/tool paths. Some historical
harnesses write generated files beside themselves; run a disposable evidence
copy where the README says so. Text logs excluded by the repository's `*.log`
rule are deliberately retained for this maintenance evidence only.

## Prior native candidates and remaining investigation

The following previously reviewed branches remain unchanged and still require
native validation. Their full evidence/reviewer records are in the previous
checkpoint and the earlier evidence directories.

| Branch | Remote commit | Remaining work |
| --- | --- | --- |
| `quality/duplicate-group-partition` | `9a8c9dba2997ceee23952fba8cba2d028d859c18` | [#20](https://github.com/TKY-27/MacEase/issues/20); reconcile with date-read change, run native duplicate tests |
| `quality/linear-vtt-header` | `16133c0cdce7e9d3bc07b3b251366e23489c6402` | [#21](https://github.com/TKY-27/MacEase/issues/21); native subtitle/download tests |
| `quality/age-regular-input` | `e1b55ddadf883a917375224a778e8678dd59daac` | Native Darwin Go tests and helper integration |
| `quality/archive-source-validation` | `446426548ca15a8e07b3f672eeb6cbfc7ec0e934` | Native archive package/integration checks |
| `quality/ogg-page-granules` | `00faf613791076528d432e0f6b45508a8e795ca5` | Native Formats tests and resource behavior |
| `quality/opus-empty-packets` | `8d2e50dc4183bdda3a25a93394423d6b3b294de3` | Native Formats tests and interaction with Ogg |

The duplicate partition and WebVTT affected sources are unchanged on audited
main. Their roughly 28x and 30x stage speedups are the recorded 2026-11-25 Linux
measurements, not new benchmarks. Preserve the distinction when reporting them.

[#22](https://github.com/TKY-27/MacEase/issues/22) is an unimplemented
investigation into repeated folder enumeration and hardlink hashing. Measure
walk/metadata/hash counts first. Shared work must preserve hidden-file settings,
hidden ancestors/metadata, hardlink aliases with basename matching, overlapping
roots, cancellation, ordering and changed files. A naively deduplicated shared
URL list loses existing behavior. No end-to-end speedup is claimed.

## Scheduled continuation and restart

The existing task **MacEase品質改善** was resumed on 2026-12-03. Its confirmed
configuration is enabled/active with a flexible hourly schedule, starting
2026-12-03 14:45 Asia/Tokyo. It was updated, not duplicated. Its prompt now points
to this checkpoint and the current PR dependencies/native gates. Scheduling does
not establish that any future run completed; inspect actual run records before
reporting results. Suppress unchanged reports and avoid status-only commits.

1. Restore this file from the current `quality/continuation` head. Inspect main,
   feature refs, PRs, comments/statuses and concurrent work before writing.
2. Prefer finishing a newly available native gate or an actionable PR review.
   Otherwise select a demonstrated, valuable portable improvement.
3. Implement, verify and obtain two independent final reviews. Do not manufacture
   changes or repeat known evidence just to increase counts.
4. Publish qualified PRs and useful Issues; preserve blocked candidates with
   concrete acceptance criteria. Keep full app/native claims separate.
5. Record substantive new results and exact remote refs here, using a checked,
   non-forced fast-forward. The overall improvement mission remains ongoing.
