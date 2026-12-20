# Releasing oi

This fork ships Windows builds from GitHub Actions. Each build is an asset
on a GitHub release. The workflow cross-compiles Linux and macOS binaries on
every run as a portability check, but it does not publish them. Nothing is
tested on those systems, and `scripts/install.ps1` is the only installer.

A release carries six Windows assets:

- `oi-windows-x64.exe`
- `oi-windows-arm64.exe`
- `oi-launcher-windows-x64.exe`
- `oi-launcher-windows-arm64.exe`
- `checksums.txt`
- `latest.json`

When the tag changes Android files, the release also carries `oi-android.apk`.
`oi update` reads `latest.json`. `scripts/install.ps1` reads the latest release,
checks a SHA-256 against `checksums.txt`, and installs the launcher and the
version that the launcher names into `%LOCALAPPDATA%\Programs\oi`.

The release path is [`.github/workflows/release.yml`](.github/workflows/release.yml):

| Job | Runner | Runs |
| --- | --- | --- |
| `build` | ubuntu-latest | web UI build and typecheck, kernel unit tests, the e2e suite, cross-builds, Windows assets |
| `windows` | windows-latest | `zig build test` natively, then builds and runs `oi --version` |
| `smoke` | windows-latest, windows-11-arm | `tests/smoke.sh` against each Windows asset, and a launcher run over a temp layout |
| `android` | ubuntu-latest | on a tag only, when Android files changed since the previous tag: builds and signs `oi-android.apk` |
| `release` | ubuntu-latest | on a tag only: checksums, `latest.json`, and a draft release |

## Android APK

`.github/workflows/android.yml` runs for pull requests and main pushes that
touch `android/`. Web, server and documentation changes do not start it.

On a tag, `release.yml` compares the tag with the previous tag. The `android`
job runs only when `android/`, `.github/workflows/android.yml` or
`.github/workflows/release.yml` changed. The release job skips the APK download
when that job is skipped, so a server or web release has no new Android asset.

The APK is `oi-android.apk`. Its `versionName` is the tag without the leading
`v`. The workflow signs the APK with the repository secrets
`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and
`ANDROID_KEY_PASSWORD`. Keep the keystore and its password backed up outside the
repository. If the secrets are absent, the build uses the debug signature. That
fallback is for local tests, not for published APKs.

## Install layout

The installed `oi.exe` is the launcher. The launcher is a small stable file
that reads `current.txt` and runs the build that `current.txt` names.

| Path | What it is |
| --- | --- |
| `%LOCALAPPDATA%\Programs\oi\oi.exe` | the launcher, never replaced by an update |
| `%LOCALAPPDATA%\Programs\oi\current.txt` | the version to run |
| `%LOCALAPPDATA%\Programs\oi\versions\oi-<version>.exe` | real builds |

`oi update` writes `versions\oi-<new>.exe`, then flips `current.txt` through a
rename, then removes version files that no process runs. An update never
replaces a running file, so Windows never reports the file busy.

The supervisor starts the launcher, so a restarted daemon picks the version that
`current.txt` names. The running daemon keeps its old build until
`oi service restart`.

## The loop

Every change, including a release, follows the same five steps.

```
1. Branch          feat/… or fix/… off a freshly-fetched main
2. PR              open it, then wait for every check to go green
3. Squash merge    gh pr merge <n> --squash --delete-branch
4. Tag             on main, one command: git tag -a v0.2.0 -m "oi v0.2.0"
5. Release         push the tag, watch the run, publish the draft by hand
```

A push to `main` runs everything, so a merged PR is checked twice. This is
deliberate. `main` is what people install, and the second run uses the merge
commit, not the branch head.

```powershell
git fetch origin main
git checkout main
git pull --ff-only origin main
git checkout -b fix/what-is-wrong

# … work, commit …

gh pr create --base main --title "fix(scope): what changed" --body-file body.md
gh pr checks --watch
gh pr merge <n> --squash --delete-branch
```

## Step 4: there is no bump commit

`oi` has no version file. The version is a build flag, `-Dversion`, and it comes
from the tag name. The workflow takes `${GITHUB_REF_NAME#v}` and stamps it into
the binary. A build without the flag prints `oi dev`.

Do not look for a file to edit. A bump commit writes a number that nothing
reads. A number that disagrees with the tag is a lie. The tag is the only place
where the version exists. The workflow refuses a tag that
is not `vMAJOR.MINOR.PATCH` or `vMAJOR.MINOR.PATCH-suffix`.

If a version file is ever wanted, `build.zig` must read it, the `Version` step
must compare it against the tag, and `oi --version` must print it. Until all
three exist, adding the file is worse than having none.

Tag rules:

- `v0.2.0` publishes. `latest.json` holds `0.2.0`, without the `v`.
- `v0.2.0-rc.1` is a prerelease. `install.ps1` reads `releases/latest`, which
  skips prereleases, so an rc does not reach anyone by installing.
- Never move a tag that has a published release. `oi update` compares
  `latest.json` against the running version, so a moved tag makes two different
  binaries claim the same version. Ship a patch instead.

### The first release is v0.2.0, not v0.1.0

The fork kept its upstream tags. `v0.1.0` through `v0.1.12` exist on the remote,
point at commits of egoist, and have no GitHub releases. Do not reuse or move
them: `v0.1.0` already means someone else's tree. This fork starts at `v0.2.0`
and counts up from there. The old tags are harmless while they stay put.
Deleting them is safe, because no release references them, but it saves nothing.

## Step 5: tag, watch, publish

```powershell
git checkout main
git pull --ff-only origin main
git tag -a v0.2.0 -m "oi v0.2.0"
git push origin v0.2.0
gh run watch --exit-status
```

The tag run repeats every check. It is not a shortcut around a red PR. It will
fail in the same place.

The `release` job creates the release as a draft with `--generate-notes`. A
draft is invisible to `releases/latest`, so nobody installs a half-built
release, and no `oi update` sees it. Publishing is the manual step, and it is
the only one:

```powershell
gh release view v0.2.0 --json isDraft,assets
gh release edit v0.2.0 --draft=false
```

## Before publishing

Check all of this against the draft, not from memory:

```powershell
gh release view v0.2.0 --json isDraft,assets -q '.isDraft, (.assets[].name)'
```

- The expected assets are there: four `.exe` files, `checksums.txt`,
  `latest.json`, and `oi-android.apk` when the tag changed Android files.
- `checksums.txt` has one line per published `oi-*` asset.
- `latest.json` matches the tag without the `v`.
- Every job is green, including `windows · kernel suite` and both smoke legs.
- The draft body names the commits that you expect. The body is generated, so a
  surprise there means a surprise on `main`.
- The binary itself answers. Install into a throwaway folder and ask it:

```powershell
$env:OI_INSTALL_DIR = "$env:TEMP\oi-check"
irm https://raw.githubusercontent.com/yaffalhakim1/oi/main/scripts/install.ps1 | iex
& "$env:TEMP\oi-check\oi.exe" --version   # prints the version you just tagged
Remove-Item -Recurse -Force "$env:TEMP\oi-check"
```

The install check needs the release to be published, so run it after
`--draft=false`. You can also install a draft by URL instead. The point of the
check is the checksum and the version string, not the network path.

## When a release run fails

- If `build` or `windows` failed, fix the code on a branch, merge it, delete
  the tag and the draft, and tag again. `gh release delete v0.2.0 --yes` and
  `git push --delete origin v0.2.0` remove a release that nobody can see. Never
  force-move a tag with a published release.
- If only the draft step failed, nothing is lost. The assets are attached to
  the failed run. Delete any half-made draft, then run `gh run rerun <id>` and
  publish from the new draft.
- If a published release is wrong, do not delete it. Installs that already
  happened will not come back. Fix the problem, tag the next patch, and let
  `oi update` move people forward. If the wrong asset is a security problem,
  delete the release and say so, then publish a patch immediately.

## What is not tested here

- Linux and macOS builds compile and are not run. A release does not vouch for
  them, and there is no installer for either.
- The Windows arm64 asset is built on the Linux runner and smoke tested on
  `windows-11-arm`. Nobody runs it on a Surface by hand.
- The terminal UI's full-screen drawing is covered by `tools/tui_smoke.py`,
  which needs a pty. It runs in WSL by hand rather than in CI.

## Docs and site changes skip the loop

Prose and the website cannot break the binary, so they do not need a branch, a
pull request, or a green pipeline. Commit them straight to `main`. The Pages
workflow publishes them. The release pipeline ignores pushes that only touch
`site/`, `docs/` or any `.md` file, so it spends no six-minute run on a font
change. A tag is never filtered, so a release always runs the full pipeline.

Everything that compiles, or that a release depends on, still takes the five
steps.

## Hosted checks, and why a PR runs one job

A pull request runs `check`: the web typecheck plus the kernel and CLI unit
tests, on one Linux runner. Nothing is cross-compiled, nothing is uploaded, and
no smoke leg runs. The full pipeline, including the e2e suite, the Windows suite
and the five release builds, runs on `main` and on tags.

GitHub disables workflows on forked repositories on purpose, to stop inherited
schedules and events from burning compute. When that happens, a PR reports no
checks at all. That is a fact about the fork, not about the change. The gate
then is the local suite, run before merging:

```powershell
zig build
zig build test
zig build e2e -Doptimize=fast   # Linux or WSL: bash, curl, python3
```

Record in the PR that it had no hosted checks and which local commands passed.
To re-enable the workflows, use `Settings → Actions → Enable` or
`gh api -X PUT repos/<owner>/<repo>/actions/permissions -F enabled=true`.
Expect GitHub to disable them again.
