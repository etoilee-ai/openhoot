# Continuous integration and caching

[Documentation](../README.md) · [Validation guide](validation.md)

`Checks` only validates and packages. The `Release` workflow calls it within the same run before
signing and publication. Release starts on a merge to main that changes the App (preview), on a manual
dispatch on main (either channel), or on the daily `Promote stable` dispatch on a preview's `openhoot-build-*`
tag (stable). `scripts/release/plan.sh` emits the shared architecture plan. See the [release guide](release.md) for channels, version allocation and recovery.

| Trigger | Validation | Signing/release |
| --- | --- | --- |
| Pull request | Release metadata, source and release contracts, and checks selected by changed files | none |
| Push to main | All fast Swift suites on arm64, real helper protocol, App build and relocation | none in Checks; App paths also start a preview Release |
| Push tag | no workflow triggered | none |
| Manual Checks (specified commit) | All fast suites, helper protocol, App build and relocation on arm64, website and lint | none |
| Release: preview (merge to main touching App paths, or manual) | All fast arm64 checks and website tests | arm64; a merge preview updates the dev feed without a GitHub Release |
| Release: stable (manual, or daily promotion of a preview tag) | All fast arm64 checks and website tests; x64 packaged-helper protocol and relocation | both architectures |
| Promote stable (daily 10:00 UTC, or manual) | none; read-only selection | dispatches Release on the chosen preview tag |

## Pull request checks

Every PR reports the three required checks. `Release metadata` plans the build and runs
[`check-scope.sh`](../../scripts/ci/check-scope.sh). `Source and release contracts` tests the CI and
release scripts. `macOS App (arm64)` verifies that every selected job passed and that only jobs
excluded by the plan were skipped. This includes website and lint results when selected.

| Changed files | Additional jobs |
| --- | --- |
| Guides, documentation images, root and package READMEs, issue and PR templates, [verification skill instructions](../../.agents/skills/verify-openhoot/SKILL.md) | None |
| Website or website tests only | Website and web lint |
| Native app, helper, connectors, Swift tests or [verification scripts](../../scripts/verify/) only | Mac tests, arm64 packaging and lint |
| Shared fixtures, workspace configuration, CI or unknown paths | Both platforms and lint |

The selector compares the PR merge commit with its first parent. It checks both ends of a move
and combines the jobs for all changed files. Source file extensions can also select the other
platform's checks, such as a shell script inside the website package. A missing base fails the plan.
Main pushes, manual Checks and Release always run Mac and website checks.

The Linux website job installs locked dependencies, runs web lint, checks types, builds the
public site and runs the website tests.
`bash scripts/check.sh contracts` tests the release workflows with Bash, Git and jq.
On macOS, `bash scripts/check.sh native` checks module boundaries, pinned assets, build metadata,
Swift suites, the real helper protocol and offline tests of the distribution scripts.

## Swift test selection

Every CI job, including Release, sets `OPENHOOT_TEST_SCOPE=ci`. It skips the tests listed in
[`tests/local-only-tests.txt`](../../tests/local-only-tests.txt), runs the rest serially and reports
any test over one second as a failure. If a test needs a real timer, list it and run it locally.
Keep production behavior independent of test timing.

For a PR from a branch in this repository, `OPENHOOT_TEST_BASE` limits Mac tests to suites selected by
[`affected-tests.sh`](../../scripts/checks/affected-tests.sh). Selection follows changed tests, module
dependencies, shared helpers and fixture references. Changes to package definitions or test selection
rules can require every suite. The other native checks still run when no Swift suite is affected.

For a fork that needs Mac checks, the `pull_request` workflow runs all fast Swift suites
and verifies the arm64 package. Before running the suites it checks that the PR head is
the second parent of [GitHub's merge commit](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#how-the-merge-branch-affects-your-workflow).
Checks requests read-only repository access, disables persisted checkout credentials and
uses no release secrets.

## Final verification

Let automatic Checks handle each push. Once the PR has approval, passing automatic Checks and
authorization to merge, choose the checkout for the command below.

- For a branch in this repository, check out the approved PR head.
- For a fork, use a clean checkout of the current `main`. The contributor's branch must
  include that commit. The script reads GitHub metadata without checking out the fork.

With GitHub CLI and jq installed, replace `42` with the PR number.

```sh
bash scripts/ci/pre-merge.sh 42
```

The script matches the successful automatic Checks workflow to the PR number, target branch
and current head commit. For a fork, it compares the two exact commits and checks both
paths of each rename against the [selector on main](../../scripts/ci/check-scope.sh). An
incomplete [comparison](https://docs.github.com/en/rest/commits/commits#compare-two-commits)
(including changes to more than 300 files) requires maintainer review. Ordinary source,
unit tests, documentation and website changes can use the fork's automatic results.

If the comparison is incomplete or the fork changes a workflow, build script, dependency
manifest, lockfile, test selector, package verification tool or another file outside that
list, a maintainer must review the changes and open a replacement PR from a trusted
branch in this repository.
If automatic Checks skip the Mac jobs on that PR, `pre-merge.sh` exits without requesting
full verification. [Run Checks manually](#manual-verification) on the replacement branch
using the approved commit's full SHA and wait for the run to pass before merging.

For eligible forks, the script compares the Checks workflow file at the approved commit
with the copy on trusted main before reading any job results. Selected website tests
must pass. Mac changes require a successful full-suite step naming the approved head
commit and successful arm64 build and relocation steps in that same run. The script
checks the PR revision, base and approval again before accepting the results. It never
dispatches a workflow on the fork.

For Mac changes from a branch in this repository, the script reuses or requests full
verification. It runs all fast Swift tests and builds and verifies the arm64 package.
Only stable Release also builds and verifies Intel packages.

Wait for the requested run to pass before merging. Once GitHub lists the run, the script can find it
again for that commit. If verification failed, re-run the failed jobs or fix the branch. If GitHub
cancelled the run or the branch moved before the run started, run the command again on the approved
head. The script ignores dispatches that requested a different commit.

### Manual verification

Select **Actions → Checks → Run workflow**. Choose the branch in this repository, enter
the full commit SHA and click **Run workflow**. [Checks](../../.github/workflows/checks.yml)
rejects the request if the branch head no longer matches that commit. Release supplies
its own version and build number.

## Packaging

`macOS package (<arch>)` runs `pnpm build:desktop` and
`check.sh package` for each planned architecture and uploads the archive; native runtime code remains Swift and the App embeds no Node runtime.
Both macOS jobs take their runners from the metadata plan, then run in parallel with each other and the source
contracts. Locally, `bash scripts/check.sh` still runs contracts and native in sequence.
The runtime uses one root Swift package. `scripts/checks/architecture.sh` audits declared dependencies and
actual imports on macOS; `bash scripts/lib/swift.sh test` runs core, App and renderer suites together. Offline harness targets
are excluded from the two production executable dependency graphs.

`scripts/checks/package.sh` and `transport.sh` build their harness first and then use `swift run --skip-build`.
On the macOS 15 runner image, a `swift run` that also builds was SIGKILLed on its first launch (exit 137) in
the clean signing job, while the same product built beforehand starts normally.

Intel packaging takes too long for routine pre-merge checks. To test an Intel-specific change before
release, [build from source](../../BUILD.md) on an Intel Mac. Stable Release compiles the App and core
on Intel, exercises the packaged helper over real sockets, and verifies relocated resources, architecture,
signature and lifecycle. The full unit suites run once on arm64.

Checks groups runs by caller workflow, event and ref. Manual verification also uses the commit SHA,
so retrying an older commit cannot cancel the current verification. A mismatched revision gets its own
group. The `Release metadata` job rejects it before checkout. The independent `Source and release contracts`
job can still check out the code and run.

Worktrees sharing a Git directory use an operating system lock (`lockf` on macOS or `flock` on Linux)
for the same commit. The lock expires when the process exits. Separate clones can submit duplicate
requests before GitHub lists the first run. GitHub keeps the latest request for that branch and commit.

Release groups runs by channel and lets a running release finish. Only the newest pending release waits.
Allocation is atomic across channels. Newer PR commits still cancel superseded automatic PR checks.

After building the app, the package job [prepares the distribution tools](../../scripts/release/prepare-tools.sh)
and runs `bash tests/release-delta.sh`. It uses temporary signing keys and
two ad hoc copies to test Sparkle's patch creation and installation offline. Release runs also keep matching
debug symbols in a separate Actions artifact for 30 days.

When the channel has an update host, the signing job signs the full ZIP and any smaller patch from the
previous build. The `update-feed` job verifies all public downloads before advancing that architecture's
feed in R2. A merge preview goes directly from signing to R2. Other releases publish to GitHub first.
Once all stable feeds are live, the `notify` job posts the downloads to the team's Lark group if
`OPENHOOT_LARK_WEBHOOK_URL` is set. See [release signing](release-signing.md).

## Cache ownership

Only `actions/cache/restore` runs for PRs, manual verification and manual releases. On a push to main, each macOS
job saves its own build cache after its checks succeed; the package job saves after its package checks and artifact
upload. Package jobs need only the metadata plan; source contracts run beside them. The signing job never saves
caches and performs its trusted-ref check before loading credentials.

Cached paths are explicit:

- `~/Library/Caches/org.swift.swiftpm/repositories` and `artifacts`: SwiftPM's macOS download cache.
  `~/.swiftpm/cache` is an alias of that directory on the verified macOS toolchain; it is not cached twice.
- Root `output/swift`: the App and core incremental build, kept separately for the tests job (debug) and the
  package job (release plus the debug package harness). Signing runs the checked-out Bash script without a build cache.

Nothing under the packaged App, signed assets, signing state/receipts, keychains, personal configuration
or general HOME is cached. Cache data is readable by PRs: it must never contain credentials. The native
build and all website checks complete before loading signing credentials.

Keys contain the actual OS/architecture, hash of actual Swift/SDK paths and versions + host OS version and checkout path, and
Package.swift / Package.resolved hashes. The root package has its own dependency hash. Build keys end in the
job role (`tests` or `package`) and source SHA. Restore tries the job's own role first, then any build cache with
the same toolchain and dependency prefix, allowing newer source to reuse compatible object files. No fallback
crosses toolchain, architecture or dependency keys.

Every restored build still runs Swift build/test. A cache hit never skips compilation, tests, smoke,
checksum validation, signing or notarization. Cache actions are best effort: a miss or service failure
leaves normal build/check commands in charge; compilation or validation failures still fail the workflow.
Only main writes, so Intel caches may remain cold while main is arm64-only.

The signing job invokes `bash scripts/release.sh` from the trusted source checkout.
[Signing verification](release.md#verify-signing-without-publishing) also packages Dev on Apple silicon. The App being signed
comes from the exact same workflow run and is checked by digest and architecture.

GitHub scopes cache access by branch/ref; default-branch caches can be read by PR/tag workflows, while a
PR merge-ref cache cannot be restored by main. See [GitHub's cache access restrictions](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching#restrictions-for-accessing-a-cache).

## Measuring cache performance

The first push to main seeds the cache. Local warm builds validate incrementality but are
not a substitute for hosted-runner hit/miss timings. No cached build establishes microphone, local inference,
Gatekeeper or real Apple-service acceptance.
