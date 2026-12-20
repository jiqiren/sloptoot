# sloptoot

A minimal command-line Mastodon client for sending quick toots, written in pure Zig. Targets macOS and Linux.

## Install

```sh
brew install jiqiren/tap/sloptoot
```

Then run `sloptoot login <instance>` to get started.

## What it does

- `sloptoot login <instance> [--oob]` — run the Mastodon OAuth login dance and store a Bearer token. `--oob` skips the loopback server and uses the paste-a-code flow.
- `sloptoot toot "<text>"` — post a new public status.
- `sloptoot toot` — compose in `$EDITOR` (falls back to `$VISUAL`, then `vi`; leaving the buffer empty cancels the post).
- `sloptoot toot --reply` (or `-r`) — reply to your most recent post (thread chaining).
- `sloptoot toot --reply <id-or-url>` (or `-r <id-or-url>`, `--reply=<id-or-url>`) — reply to a specific status.
- `sloptoot ls [profile|timeline|home|#tag]` — list your posts, your home timeline (`timeline`/`home`), or hashtag posts. Default output truncates to your terminal width; `-l`/`--long` prints full (wrapped) text; `-m`/`--mobile` serves the cached listing. In a kitty-capable terminal it also renders each poster/reblogger's avatar beside the text and any image attachments below.
- `sloptoot ls --mobile` — serve the cached listing for the requested type (default: the most recently loaded timeline, falling back to `profile`) instead of hitting the network. In a kitty-capable terminal it still draws avatars and image thumbnails, read from the cached media files.
- `sloptoot delete <id-or-url>` — remove one of your posts (server and local cache).
- `sloptoot view <id-or-url>` — show a detailed view of a post: author display name/handle, text, posted date, id, canonical URL, visibility, posting client, boost/like/reply counts, and attachment captions (ALT text). Image attachments (PNG/JPEG/GIF/WebP) are rendered inline when your terminal supports the [kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol.html); elsewhere they fall back to a text-only listing. Animated GIFs/WebPs animate in place. `-m`/`--mobile` serves an already-cached post without network (handle, text, posted time, id only).
- `sloptoot boost <id-or-url>` — boost (reblog) a post.
- `sloptoot like <id-or-url>` — favourite a post.
- `sloptoot bookmark <id-or-url>` — bookmark a post.
- `sloptoot whoami` — show the logged-in account handle.
- `sloptoot version` — show version and the project URL (`--version` / `-V` also work).
- `sloptoot help` — print usage.

The app registers itself with Mastodon as `slop TooT` (exact spelling intentional).

## Quick start

```sh
brew install jiqiren/tap/sloptoot
sloptoot login dusty.ninja
# browser opens → authorize → "Logged in as @you@dusty.ninja"

sloptoot toot "hello from sloptoot"
# https://dusty.ninja/@you/...

sloptoot ls
# 20268888408374051  2h  hello from sloptoot
# 50  3m  🚀 @bob
#   ⎣  [10] 2h  original art post that got boosted
# (id, relative time, then body; HTML stripped; boosts shown specially)

sloptoot toot "a follow-up reply" --reply 20268888408374051
# posts a reply to that specific post
```

Works with both Mastodon and GoToSocial instances.

## Login flow

`login` uses PKCE (`S256`) with a loopback HTTP server by default:

1. Binds a local server on `127.0.0.1:<ephemeral port>/callback`.
2. Registers an app with the instance, listing the exact bound callback URI (plus `urn:ietf:wg:oauth:2.0:oob` as a fallback).
3. Generates a PKCE `code_verifier` (32 bytes from OS entropy, base64url-encoded) and `code_challenge = base64url(SHA-256(verifier))`.
4. Opens your browser to the instance's `/oauth/authorize` endpoint with the challenge and a random `state`.
5. Waits for the instance to redirect back with `?code=...&state=...`, validates `state`, exchanges the code for an access token, and verifies via `/api/v1/accounts/verify_credentials`.
6. Saves credentials to `$XDG_CONFIG_HOME/sloptoot/config` (or `~/.config/sloptoot/config`), mode 0600.

If the loopback server can't bind, it falls back to the OOB flow: the instance displays a code on a page and you paste it into the CLI.

Set `SLOPTOOT_DEBUG=1` to have the loopback server print the raw callback request to stderr — useful for diagnosing OAuth errors.

`login` refuses an `http://` instance because the access token would travel unencrypted. Pass `--unsafe` to override it (e.g. for a local dev instance):

```sh
sloptoot login http://localhost:3000 --unsafe
```

## Build from source

Requires **Zig 0.17.1** and SQLite (`sqlite3`, via pkg-config). HTTP/TLS, JSON, SHA-256, base64, and image codecs are pure Zig (`std.http.Client`, `std.json`, `std.crypto`, and the `baskingspot/image` package fetched by `zig build`).

### macOS (Homebrew)

```sh
brew install zig pkg-config sqlite
zig build
```

### Linux (Debian/Ubuntu)

```sh
sudo apt install zig pkg-config libsqlite3-dev
zig build
```

`zig build` installs the binary to `zig-out/bin/sloptoot`. `zig build test` runs the test suite.

### Minimum dependency versions

| Dependency | Minimum | Why |
| --- | --- | --- |
| Zig | 0.17.1 | required by `build.zig.zon` and `baskingspot/image` |
| sqlite3 | 3.54.0 | fixes the October 2026 batch (FTS3/FTS5/session/R-Tree) |

The cache is disposable: if `cache.db` cannot be opened or migrated, sloptoot deletes it and rebuilds it on the next run.

### Config

Credentials live at `$XDG_CONFIG_HOME/sloptoot/config` (or `~/.config/sloptoot/config` if `XDG_CONFIG_HOME` is unset), written with mode `0600`. The file is a flat `key=value` list of `instance`, `client_id`, `client_secret`, `access_token`, `account_id`, `username`.

### Cache

Fetched listings live in a SQLite database at `$XDG_CACHE_HOME/sloptoot/cache.db` (or `~/.cache/sloptoot/cache.db`). It holds post metadata only (never credentials) and remembers your last post so `toot --reply` can chain threads. A `cache.db` left over from a pre-1.4.3 installation in the config dir is moved here automatically the first time it's used.

Avatars, profile pictures, and image attachments are cached as files under `$XDG_CACHE_HOME/sloptoot/media/` (or `~/.cache/sloptoot/media/`), one file per URL named by the URL's hex SHA-256 — repeat `view`/`ls` runs reuse what was already downloaded instead of re-fetching. `view` caches the full-resolution image; `ls` uses the small thumbnail (`preview_url`) for stacked listings. `ls --mobile` draws avatars/thumbnails from these cached files (the SQLite cache stores each post's avatar and media URLs); a not-yet-cached image is fetched and stored for next time, so only fully-cached runs are offline.

The media directory is a pure performance cache: `rm -rf ~/.cache/sloptoot/media` is always safe. Deleting `cache.db` too is safe but loses the cached listings and the last-post anchor, so bare `toot --reply` will report no previous post until you post again.

## Exit codes

- `0` success
- `1` usage error
- `2` not logged in
- `3` network / HTTP error

## Project layout

```
sloptoot/
├── build.zig
├── build.zig.zon
├── src/
│   ├── main.zig          CLI dispatch
│   ├── root.zig          module re-exports for tests
│   ├── oauth.zig         app registration, PKCE, token exchange, login
│   ├── toot.zig          post a status, replies, delete, chain anchor
│   ├── timeline.zig      ls command (profile / home / hashtag)
│   ├── cache.zig         SQLite status cache + text/wrap/truncate helpers
│   ├── media_cache.zig   on-disk image cache (hex SHA-256 of the URL as the file name)
│   ├── edit.zig          $EDITOR compose flow
│   ├── view.zig          view command (detailed single-status view)
│   ├── image.zig         image decode (JPEG/PNG/GIF/WebP -> RGBA) + PNG encode
│   ├── kitty.zig         kitty graphics protocol (transmit/place/animate)
│   ├── http.zig          std.http.Client helpers (form/json/get/delete, urlencode)
│   ├── loopback.zig      127.0.0.1 callback server
│   ├── config.zig        XDG config load/save (0600)
│   ├── browser.zig       open / xdg-open
│   ├── base64.zig        base64url + PKCE verifier + SHA-256
│   ├── status.zig        Mastodon status/media JSON model
│   └── util.zig          C-string/env/file/JSON helpers
├── tests/
│   ├── crypto_test.zig
│   ├── config_test.zig
│   ├── loopback_test.zig
│   ├── cache_test.zig
│   ├── media_cache_test.zig  URL-hash keying + on-disk fetch/store
│   ├── image_test.zig     decodes real PNG/JPEG/GIF/WebP fixtures
│   └── fixtures/          sample PNG/JPEG/GIF/WebP (incl. animated)
├── Spec.md
├── AGENTS.md
├── Todo.md
├── README.md
└── LICENSE
```

## Running tests

```sh
zig build test
```

## Dependencies

- **Zig stdlib** — HTTP/TLS (`std.http.Client`), JSON (`std.json`), SHA-256/base64 (`std.crypto`, `std.base64`), OS entropy (`io.randomSecure`).
- [baskingspot/image](https://github.com/baskingspot/image) — pure-Zig PNG/JPEG/GIF/WebP decode (including animated WebP) and PNG encode, pinned in `build.zig.zon`.
- [SQLite](https://www.sqlite.org/) — status cache, linked via pkg-config (`sqlite3`).
- System libc — sockets, `ioctl`, `termios`, `fork`/`exec`, file permissions, bound through a build-time `translate-c` module.

## Viewing images

`sloptoot view` renders image attachments inline using the kitty graphics protocol (works in kitty, Ghostty, WezTerm, Konsole, iTerm2, and other terminals that implement it). Capability detection is two-stage: only terminals whose environment marks them as kitty-graphics-capable (`TERM`, `TERM_PROGRAM`, or vendor variables like `KITTY_WINDOW_ID`) are probed, with a query action (`a=q,i=31,t=d`) sent once per run; anything else (Apple Terminal, tmux without passthrough, piped output, `TERM=dumb`) falls back to the plain text attachment listing without emitting any escape sequences, so nothing is garbled. Over SSH, detection keeps working for terminals that set `TERM` accordingly (kitty, Ghostty, WezTerm, foot); in iTerm2 or Konsole over SSH, use `SLOPTOOT_FORCE_GFX=1` to enable rendering. `SLOPTOOT_FORCE_GFX=1` also skips the probe so the control sequences can be captured for debugging (e.g. under `script`).

The view uses a hybrid layout so the whole post fits one screen: in a wide (≥92 col) terminal with a single image, the text sits on the left and the image is pinned to the top-right (the split adapts to the image's aspect ratio so it fills the terminal height); otherwise the image is stacked under the text. Images always keep their aspect ratio, and the shell prompt lands below the whole view.

`sloptoot ls` uses the same graphics support: it draws each poster/reblogger's avatar (aspect-preserved, in a gutter beside the text) and stacks image attachments under the post (capped to ~40% of the screen so a wide image doesn't eat the whole feed). Non-supporting terminals get the plain text listing.
