# AGENTS.md — guidance for opencode agents working on sloptoot

## Project
sloptoot: a minimal CLI Mastodon client written in pure Zig. See `Spec.md` for the full specification before doing anything.

## Toolchain
- Build: **Zig** (`zig build`, `zig build test`). Do not switch back to Meson/CMake/Make.
- Language: **Zig 0.17.1** (`minimum_zig_version = "0.17.1"`).
- No C source files in the repository. System C libraries are bound through a build-time `translate-c` module generated from a header written by `build.zig`.

## Dependencies
- **HTTP/TLS**: `std.http.Client` (pure Zig, including `std.crypto.tls`). No libcurl.
- **JSON**: `std.json` (pure Zig). No cJSON.
- **SHA-256 / base64 / randomness**: `std.crypto.sha2.Sha256`, `std.base64`, `io.randomSecure` (pure Zig). No CommonCrypto/libcrypto shims.
- **Images**: [`baskingspot/image`](https://github.com/baskingspot/image) v0.1.0 (pure Zig; PNG/JPEG/GIF/WebP decode including animated WebP, PNG encode). Declared in `build.zig.zon` and always imported by `build.zig`. No libpng/libjpeg/libnsgif/libwebp.
- **SQLite**: system `sqlite3` via a clean FFI binding generated at build time (`dependency`/`linkSystemLibrary` via pkg-config). The cache is disposable: if opening/schema creation fails, delete `cache.db` and let it rebuild on the next run.
- **POSIX/libc**: system libc via the same generated FFI module (sockets, `ioctl`, `termios`, `fork`/`exec`, file permissions).
- `build.zig` always imports/builds the declared packages and FFI module; do not add optional fallbacks.

## Config / credentials
- Config path resolution must honor `XDG_CONFIG_HOME`, falling back to `$HOME/.config`.
- Always write config with mode 0600. Never print secrets (`access_token`, `client_secret`) in normal output.

## OAuth / network
- `client_name` sent to Mastodon is **`slop TooT`** (exact casing/spelling — do not change it).
- Default flow: PKCE (`S256`) + loopback server on `127.0.0.1:0`. OOB is a fallback only.
- All API calls go over HTTPS; always send `Authorization: Bearer <token>` for non-public endpoints.
- `redirect_uris` must join multiple URIs with a **newline** (`\n`), not a space. GoToSocial splits on newline only; Mastodon accepts both. Newline works for both implementations.
- The loopback server must be bound **before** `register_app` so the registered `redirect_uri` exactly matches the bound port. Mastodon and GoToSocial both require exact-match at authorize time.
- The loopback server prints the raw callback request to stderr when `SLOPTOOT_DEBUG=1` is set — useful for diagnosing OAuth errors.

## Build & verify commands (run before declaring done)
```sh
zig build
zig build test
```
Must compile cleanly and all tests must pass.

To run a built binary: `./zig-out/bin/sloptoot <args>`.

## Git
- Do not commit unless the user explicitly asks.
- Do not update git config, force-push, or amend.
- Commit messages: concise, conventional-style (e.g. `feat: add login flow`, `fix: handle OOB fallback`).

## Versioning
- The project version lives in `build.zig.zon` (`version = "..."`) and `src/main.zig` (`VERSION`).
- Every bugfix commit must increment the patch level (e.g. `2.0.0` → `2.0.1`). New features increment minor (`2.0.1` → `2.1.0`); breaking changes increment major.
- Tag releases as `v<version>` (e.g. `v2.0.0`) and create a GitHub release.

## Things to NOT do
- Do not add streaming/notification features or media uploads — out of scope.
- Do not introduce a second TLS library or bring back libcurl.
- Do not vendor JSON, crypto, or image-codec libraries.
- Do not commit `.c`/`.h` source files.
- Do not leave commented-out code or noise in source files.
