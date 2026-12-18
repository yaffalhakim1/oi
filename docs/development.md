# Development

## Build

oi needs only Zig 0.17.1 (`mise install`). SQLite and quickjs-ng are vendored and compiled by Zig, so there is no C toolchain to set up.

```sh
zig build                       # debug build: zig-out/bin/oi
zig build -Doptimize=small      # release build
zig build lib                   # liboi and oi.h
zig build test                  # unit tests
zig build e2e                   # end-to-end tests (offline, no API key)
```

Cross-compile with `-Dtarget`, such as `x86_64-windows-gnu`, `aarch64-macos` or `aarch64-linux-musl`. `-Dversion=1.2.3` stamps a version.

## Web UI

`oi serve --web` serves the React client in `web-next/`, built into one gzipped HTML file that `zig build` embeds when `web-next/dist/index.html.gz` exists. Without it, the binary serves a page that says how to build it, so Zig alone still builds oi. The old Solid client stays in `web/` for reference and is no longer embedded.

```sh
bun install
bun run build:web-next          # web-next/dist/index.html.gz, then zig build
bun run dev:web-next            # Vite on :5174, proxying the API to oi serve on :4096
bun run build:web               # old Solid client, not embedded
bun run dev:web                 # old Solid client on :5173
```

For the dev server, run `oi serve --port 4096` (or set `OI_SERVE_URL`) and open `http://localhost:5174/#token=<token>`.

## Android

The Android client lives in `android/`. It needs JDK 17 and Android SDK platform 36. Set `sdk.dir` in `android/local.properties`, or set `ANDROID_HOME` to the SDK path.

```sh
cd android
./gradlew :app:testDebugUnitTest
./gradlew :app:assembleDebug
./gradlew :app:assembleRelease -PoiVersion=0.6.26
```

The debug APK is `android/app/build/outputs/apk/debug/app-debug.apk`. The release APK is `android/app/build/outputs/apk/release/app-release.apk`. Without `OI_ANDROID_KEYSTORE`, a local release build uses the debug key. The release workflow decodes the signing key from the `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD` secrets and passes the key path and passwords in the matching `OI_ANDROID_*` environment variables. See [`android/README.md`](../android/README.md) for the app layout and limits.

`.github/workflows/android.yml` runs for pull requests and main pushes that change `android/` or that workflow. Web, server and docs changes do not start it. On a tag, the release workflow compares the tag with the previous tag and builds the APK only when Android files changed.

## Testing

The end-to-end suite also needs `python3`, `curl`, `sqlite3` and a C compiler. It runs against a scripted mock provider (`OI_MOCK_SCRIPT`, with requests recorded to `OI_MOCK_RECORD`), a local stand-in for all four LLM APIs, fake MCP servers, and the terminal UI driven through a pty.

A mock script line with `"agent": "<profile>"` answers that sub-agent, and `"delay_ms"` delays the response, so parallel sub-agents finish in a known order. `{"error": "...", "status": 400}` makes the request fail with that error (for example a context overflow).

## Releases

Push a `v*` tag. `.github/workflows/release.yml` builds the web UI, runs the tests, cross-compiles every platform, smoke-tests each one natively, and drafts a release with the binaries, `checksums.txt` and `latest.json`. When the tag changes Android files since the previous tag, it also builds and attaches `oi-android.apk`. The install scripts live in `scripts/`; point people at the raw files in this repository. Tags with a `-` suffix are prereleases, which the updater ignores. [`RELEASING.md`](../RELEASING.md) holds the full loop and the checks before publishing.
