# Architecture

## Framework decision

**Recommendation: Flutter + media_kit (libmpv).**

| Option | All 6 platforms? | Player engine | Notes |
|---|---|---|---|
| **Flutter** | ✅ yes, first-class | `media_kit` wraps libmpv on all platforms | Single UI codebase, 120fps UI, proven media apps. **Recommended.** |
| Kotlin Multiplatform | UI (Compose MP) still maturing on iOS/desktop | wrap ExoPlayer/AVPlayer/libmpv per platform | More per-platform work |
| React Native | desktop via forks (Windows/macOS ok, Linux weak) | react-native-video | Linux support is the blocker |
| Tauri 2 | ✅ incl. mobile | web `<video>` or mpv sidecar | Web video stack = codec pain; mpv integration is hacky |
| Qt/QML | ✅ | libmpv | Great engine story, slower UI dev, licensing friction |

Why Flutter wins here: it is the only stack where *both* the UI and the playback engine
(libmpv via `media_kit`) are first-class on all six targets, including Linux. libmpv
gives us every codec/container, subtitle rendering, and hardware decode without
per-platform player code.

**Android TV rides on the Android build.** Android TV is Android, so the same Flutter
APK covers it — no extra platform port. What it needs on top:

- Manifest: a `LEANBACK_LAUNCHER` intent filter so the app appears on the TV home
  screen, `android.software.leanback` + `android.hardware.touchscreen required=false`
  so TV devices aren't filtered out.
- **D-pad focus navigation** everywhere (Flutter's `FocusTraversalGroup` /
  `Shortcuts`): the same plumbing as the desktop keyboard map, so it's shared work,
  not TV-only work.
- A 10-foot layout mode (see UI-DESIGN.md): larger type, focus-scaled poster cards,
  no hover- or touch-only affordances.
- Hardware decode matters more here (TV boxes have weak CPUs) — libmpv uses
  MediaCodec on Android, same path as phones.

Status (alpha.122): the manifest work (leanback entry, TV banner,
leanback/touchscreen not-required) and card-level D-pad focus shipped
in alpha.95; alpha.96 merged the full TV UX wave (the first external
PR): UiModeManager TV detection over a method channel, an overscan
safe area (0–10% margins) framing the app while video renders
full-bleed behind it, a labelled TV app bar, a remote player
transport with preview-then-commit timeline seeking, audio/caption
track menus with local SRT/VTT or pasted caption files, and an
optional Grove palette — interaction spec in
[ANDROID-TV.md](ANDROID-TV.md). Since alpha.98 the release APK is
dual-ABI (armeabi-v7a + arm64-v8a), so 32-bit-app TV devices (Fire TV
Stick, Google TV Streamer) install the normal APK, and real-device
testing runs on both via the tester group — the alpha.98–.112 TV
fixes (seek-bar D-pad traversal, single control bar for music, audio
media keys from any focus, Tegra Impeller default-off + the Graphics
compatibility toggle, About reachable by D-pad with a focusable
found-update row) all came out of it. The 10-foot layout
mode is still open.

## High-level structure

Client-only. There is no server component anywhere in the design; the Autonomi network
is the only remote source, accessed via the
[ant-client](https://gitlab.com/autonomi/ant-client) stack.

```
┌──────────────────────────────────────────────┐
│                Flutter UI                     │
│  (library, detail pages, player, settings)    │
├──────────────────────────────────────────────┤
│               App core (Dart)                 │
│  lists · metadata matcher · watch state       │
│  downloads · upload · device sync (My W@tch)  │
│  playback controller                          │
├──────────────────────┬───────────────────────┤
│   Autonomi access    │   Metadata fetcher     │
│  (ant-client: fetch  │  (filename → TMDB →    │
│   by XOR address,    │   artwork/description/ │
│   stream + download) │   category, cached)    │
├──────────────────────┴───────────────────────┤
│         media_kit / libmpv playback           │
└──────────────────────────────────────────────┘
```

### Lists — the library model (datamap-first since alpha.40)

A **list** is the unit of library organization. Each entry:

```
{ address: <derived address>, name: "The Movie (2023).mkv" }
```

The **derived address** is `blake3(rmp_serde(shrink(root data map)))` —
computed fully offline from the entry's `.datamap` file at import, with the
root map stored in the embedded client's local map store. There is no other
entry kind: **public XOR addresses were removed as an entry type in
alpha.40**, because a public Autonomi upload stores its root data map as a
plaintext chunk on the network (any node operator can trawl chunks for valid
maps and read the whole file), and an app keyed on public addresses nudges
users into uploading their media libraries insecurely. A private upload
(`ant file upload`, no flags) stores the same encrypted chunks but keeps the
map in the local `.datamap` file — without it the chunks are unlinkable
noise. For a file that *was* uploaded publicly the derived address equals
its XOR address, so entries created by older versions kept their identity
unchanged.

- Content enters the library exactly three ways: importing `.datamap` files
  (multi-select picker; the file name minus `.datamap` is the media name,
  feeding the metadata matcher), importing a `.watch-list` **bundle** (a
  zip of datamap members plus TMDB metadata, posters, optional watch
  history) — spec v2 in [BUNDLE-FORMAT.md](BUNDLE-FORMAT.md) — or
  **publishing your own file from the app** (desktop alpha.55+, Android
  2026-09-18 — originals only there, no encode tiers): the
  upload's root map is stored locally under its derived address, so the
  new entry behaves exactly like an import. Export is the bundle, full
  stop (a name list without maps is unplayable).
- A datamap is full access to its content: sharing a bundle shares the
  ability to watch, and publishing one at a public address re-leaks every
  title (privacy is transitive). Future publish/subscribe features must
  default private.
- An entry whose map is missing locally cannot play — the stream path
  fast-fails with a "re-import" message rather than attempting a network
  resolve (no such resolve exists anymore).
- On add, the **metadata matcher** parses the file name (title/year, `SxxEyy`) and
  queries TMDB for artwork, overview, and genre/category — exactly the pipeline
  Plex/Emby/Jellyfin servers run, but on-device. Results cached in SQLite; entries
  that don't match still appear with name-only cards.

### Autonomi access

**Decided (Phase 0): embedded Rust client, in-process.** `native/watchit_core` links
ant-core (pinned crates.io version; source at gitlab.com/autonomi/ant-client) as a cdylib the app loads over
dart:ffi. It runs a tokio runtime plus a **localhost HTTP server** inside the app
process: `GET /xor/<address>` with full **HTTP range support** (via
`self_encryption::streaming_decrypt().get_range`), so libmpv plays the URL directly
and gets seeking for free — while staying a single self-contained app with no
sidecar process and nothing for users to set up. Bootstrap peers are compiled in
(overridable via FFI). `GET /health` reports connection state to the Settings UI.

Two layers of caching keep streaming fast:

- **Chunk LRU cache + keep-ahead prefetch** — all chunk traffic goes through a
  byte-bounded in-memory LRU (256 MiB desktop / 128 MiB Android); while serving,
  a prefetcher keeps ~64 MiB ahead of the playhead warm.
- **Root data-map store** — root maps are content-addressed and immutable,
  so they are stored in SQLite (`root_maps.sqlite`) forever. Since alpha.40
  maps arrive **at import time** (`POST /datamap` derives the address
  offline and stores the map; `GET /datamap/{addr}` exports ant-cli-
  compatible bytes), and the `/xor` stream path serves locally stored maps
  only — no cold first-play resolve exists anymore. Since alpha.41 the
  crate has no network map fetch at all (`data_map_fetch` deleted);
  `GET /resolve/{addr}` remains as a local-store `{size, chunks}` lookup
  for the download manager's size pre-fill.

### Downloads / offline

**Shipped (alpha.30/.31), pure Dart — no new native code.** The download
manager streams the existing Range-capable `GET /xor/<addr>` endpoint (which
serves deterministic decrypted bytes) to disk:

- **Queue** persisted in SQLite (drift `downloads` table): sequential, with
  pause/resume/remove; partial files resume from the bytes on disk via
  `Range: bytes=N-`; total size pre-filled from `/resolve`. Files live in
  app-private storage (Android, no permissions needed) or a user-chosen
  desktop folder.
- **Connection-loss handling**: a failed transfer probes `/health` and
  auto-pauses (bytes kept, no error) when the embedded client is offline
  (connecting, or ready with 0 peers), with a 2-minute no-data stall timeout
  as backstop; resume is manual. Streaming playback with active downloads
  can pause them (ask/always/never, remembered choice) and resumes them when
  the player closes.
- **Offline-aware UI**: a `ConnectivityMonitor` polls `/health` with the same
  offline rule; browsing always works offline, downloaded titles play
  locally with the full library experience (badges on every card: check =
  downloaded, ring = downloading, any-downloaded count on show/season
  cards), and Play is disabled with a hint on non-downloaded titles only.
  The Up-next chain stops at a non-downloaded next episode only when
  offline — online it falls back to streaming.
- A downloaded item is the same library entry with a local path — stream vs
  downloaded is a playback-source detail, not a different library.

### Upload — in-app uploads (shipped alpha.55/.56 as "Publish", renamed Upload 2026-08-27; desktop + Android)

W@tch uploads to Autonomi itself; the `ant` CLI is no longer required for
the write path. Desktop and, since 2026-09-18, Android (which bundles no
ffmpeg: files upload exactly as picked — no quality tiers, no QUALITY
section; the ledger/matcher cache live in `<appSupport>/upload_config`,
folder picking stays desktop-only, and the wallet key uses the 0600 file
fallback). iOS deferred. Two new Rust modules in `watchit_core`:

- **Wallet** (`wallet.rs`): the payment key lives in the **OS keychain**
  (Windows Credential Manager / macOS Keychain / Secret Service on Linux,
  with a mode-0600 `wallet.key` file fallback when no keychain is
  available — surfaced in the UI). Create is a BIP-39 12-word ceremony
  (retype-confirm before anything persists); import accepts a raw key or a
  phrase (MetaMask-compatible `m/44'/60'/0'/0/0`); the mnemonic itself is
  never stored. Settings → Wallet shows the address and live ANT/ETH
  balances (Arbitrum One). It is deliberately a **hot wallet** — the docs
  and UI say to fund it small. Since 2026-10-11 the file fallback can be
  **passphrase-protected**: Argon2id derives a ChaCha20-Poly1305 key and
  the file becomes `wenck1:<address>:<salt>:<nonce>:<ciphertext>` (the
  public address rides in the clear so the locked state still shows which
  wallet is waiting). After a restart the wallet reads as `locked` until
  `POST /wallet/unlock` decrypts it into memory for the session —
  balances, uploads and backups all refuse with "unlock it in Settings →
  Wallet" until then. Keychain-stored keys never need this (already
  protected at rest), and a hardware marker is public by construction so
  protection is refused for it. Transient key material (derivation
  intermediates, passphrase-derived keys, the removed wallet's in-memory
  copy) is zeroized on drop throughout wallet.rs/backup.rs.
- **Upload** (`batch.rs`, slot in `upload.rs`): every upload is a pooled
  batch job (see "Batch payments" below) that the UI polls for
  phase/progress; one paid job runs at a time. Each finished file's root
  map goes straight into the local map store under its derived address,
  so the result is immediately playable, addable to the library, and
  exportable as a `.datamap` file. The original one-file route
  (`POST /upload`, ant-core's `file_upload_with_progress`) was removed
  2026-11-11 — nothing called it since the batch flow took over, and an
  unexercised second way to spend money is a liability.
- **Routes**: `GET/POST/DELETE /wallet`, `POST /wallet/generate`,
  `GET /wallet/balances`, `POST /upload/estimate`, `POST /upload/batch`,
  `GET /upload/batch/{id}` — all behind an `x-watchit-auth` shared secret
  (random per app start, passed to Dart over FFI): the localhost port is
  visible to every local process and these routes spend money.

On the Dart side (`publish_screen.dart`, `publish_plan.dart`,
`ffmpeg.dart`): multi-file batches (full series in one go), per-file
ffprobe verdicts, **quality tiers** — High 1080p/5Mbps, Medium
720p/2.5Mbps, Low 480p/1Mbps, encoded to H.264 High 8-bit + AAC stereo
faststart MP4, plus "Original (as-is)" — with per-tier applicability (no
upscaling) and a summed live cost estimate scaled per-chunk from one
`/upload/estimate` call; then a sequential encode→upload queue with
per-item retry/skip. Encoded outputs are named per
[NAMING.md](NAMING.md) with the *real* output height tag, so tiers fold
into the alpha.49 same-title version picker, and each created library
entry is stamped with its "1080p H.264"-style resolution/codec label so
the picker shows the full quality line, not just a size. ffmpeg/ffprobe
are bundled (static builds in the AppImage, shared build in the Windows
zip); when missing, Upload degrades gracefully to as-is-only uploads
with a banner.

Finalize note (fixed alpha.59): for any file over ~12 MiB (more than 3
chunks) ant-core's upload returns the *shrunk child* data map, which the
finalize step now expands to the root map exactly like `.datamap` import
does. Because the error fired *after* payment and storage, a file caught
by the old bug is fully on the network — re-publishing it finishes the
bookkeeping at no extra cost (already-stored chunks are free).

**Upload-all batch payments** (2026-10-10, shipped in alpha.113 —
hardware-wallet plan phase 0): the batch uploader no longer pays per file. A new
`batch.rs` pools EVERY chunk of the whole batch into ant-core's public
multi-record driver (`Client::upload_records`, `PaymentMode::Merkle`):
each file stream-encrypts locally into a disk spill (the chunk set is
the file's identity — pinned against the single-file path), the root
map recovers with zero network rounds, and the pooled set pays **one
`payForMerkleTree` transaction per ≤256-chunk merkle sub-batch** — a
typical batch is one payment instead of one+ per file. The
`UploadAdapter` implementation is the batch's single money seam; since
phase 2 its wallet is signer-built (see "The signer seam" below), so a
hardware signer (Trezor/Ledger, phase 3) plugs in without touching it. Payment proofs
checkpoint to `<data>/batch-upload/` (keyed by the batch's chunk
fingerprint; merkle payments stay valid 7 days), so failed stores — and
app restarts — retry free. Payments go through the **sign-once
journal** (`payjournal.rs`, on evmlib's `prepare_payment` /
`broadcast_payment` / `observe_payment` — the path ant-core's own
uploads use, whose driver it keeps private): the transaction is signed
ONCE with no deadline, saved in the checkpoint before its first
broadcast, then broadcast and watched; an ambiguous outcome re-sends
those exact bytes and never signs or pays again, and a run that died or
timed out before the confirmation is reconciled by the next run. The
token allowance is granted the same way, ahead of the payment. (evmlib's
legacy `pay_for_merkle_tree` signs inside a 5 s broadcast timeout and
re-estimates gas on every retry, so each retry is a NEW transaction —
on a hardware wallet that was an endless confirm loop, the 2026-11-09
live failure.) Only a pre-journal checkpoint with a pending attempt is
still discarded.
Routes: `POST /upload/batch` + `GET /upload/batch/{id}` (protected,
same single active slot as `/upload`). The Dart session
(`batch_upload.dart`) encodes all tier outputs first (payment needs
every chunk address), posts one batch, maps per-file outcomes back in
input order, and the review page states the payment count up front
("Paid together in 1 payment transaction" / "~N … one per ~1 GB of
chunks").

**The signer seam** (2026-10-10, shipped in alpha.114 —
hardware-wallet plan phase 2): everything that signs goes through `signer.rs`'s `Signer`
type — a `Software` variant wrapping the stored key, and (phase 3) a
`Trezor` variant holding only public identity.
`Signer::payment_wallet()` (async since phase 3) builds the evmlib wallet with
`Wallet::new(ArbitrumOne, EthereumWallet::from(signer))` — evmlib's
`Wallet` is just an alloy `EthereumWallet` (any `TxSigner`) plus a
network, so this ONE seam signs every paid call: the client's attached
wallet (`engine.attach_wallet`, covering the
backup's `data_upload`/`chunk_put`/`pointer_update`), the batch
adapter's `pay`/`pay_merkle`, and the balances query.
`new_from_private_key` is gone from the tree — the raw key string
never crosses into ant-core. The backup identity rides the same type
(`identity_signature`/`backup_keys`; the pre-phase-1 legacy derivation
is `backup_keys_legacy() -> Ok(None)` for signers with no raw key, so
a hardware wallet correctly has no legacy restore line). Alloy-tree
note: the payment signer must implement **evmlib's** alloy (1.x
facade, already in the lockfile) — phase 3 therefore uses
alloy-signer-trezor 1.8.x, not the 2.4.x tree backup.rs's identity
signature uses (the r‖s bytes are identical across trees by RFC-6979).

**Hardware wallet — Trezor** (2026-10-10, shipped in alpha.114;
hardened in alpha.115 — hardware-wallet
plan phase 3 + the settled phase-4 key policy): `trezor.rs` talks to
the device over alloy-signer-trezor 1.8.3 → trezor-client → rusb
(DIRECT USB, no Trezor Bridge; Linux needs the standard Trezor udev
rules — the permission error says so; desktop-only, Android gets
stubs). Every device conversation runs on a blocking thread
(`spawn_blocking` + `Handle::block_on`) because the signer's async
methods do synchronous USB inside and a signature takes as long as the
user takes at the button. Setup (`POST /wallet/trezor`,
`{"share_keys": bool}` default true): the device at m/44'/60'/0'/0/0
(the software wallet's exact path — the same 12 words land on the same
address and backup line) signs `IDENTITY_MESSAGE_V1` TWICE
(determinism guard), then SHOWS the wallet address on its own screen
for a third confirmation (raw trezor-client
`EthereumGetAddress{show_display:true}` — the compromised-host
wrong-account defense: the address the user verifies is drawn by the
device, and a mismatch with the USB-reported address aborts setup);
the backup identity derives in RAM, and the
wallet store keeps only the public marker
`trezor:v1:<address>:<pointer_hex>:<fingerprint>` — address, backup
pointer address and public line fingerprint, so the Backup screen
shows the identity and its last-backup record with the device
unplugged. Key policy: the WRITE half (ML-DSA pointer seed) is NEVER
persisted — each backup sets job phase `trezor` ("Confirm on your
Trezor…"), re-derives on-device, and the derived pointer must equal
the configured one (wrong device / changed passphrase fails loudly
instead of minting a parallel line). The READ half (content key)
persists in the `backup-read-keys` keychain entry
(`Engine::trezor_keys`, 0600-file fallback) only while "share backup
read keys" is on (the setup default) — `GET /backup` serves `key`
only then, so an opted-out install can never publish the phase-2
key-share section by construction; opting out makes restore ask the
device once. Payments: `Signer::payment_wallet()` probes the device
(friendly plug-it-in errors before any encrypt/quote work) and hands
evmlib a `VerifiedTrezor` signer (2026-10-11, after the first live
backup failed at the payment tap with "journaled transaction does not
match…" — a signer-recovery failure): every job (backup, batch
upload) opens ONE device session up front via
`trezor::begin_job_session` — the Trezor caches its passphrase per
session, so one on-device passphrase entry covers the identity
derive and every payment signature of the whole run (the 2026-10-12
passphrase-storm fix; a fresh session per signature is kept only as
the signing retry's fallback and for conversations outside a job) —
each signature does a LIVE address re-check right before the tap
(device swap / passphrase drift / a silently-degraded session fails
loudly with no wasted tap), ALWAYS signs with the concrete
`TxEip1559` extracted from whatever dyn shape the wallet filler
hands over (`concrete_eip1559` unwraps alloy's `TypedTransaction`
enum — without this, alloy-signer-trezor's internal downcast misses
and it silently sends the device a LEGACY signing request whose
signature can never verify against the 1559 hash: the root cause of
the 2026-10-11 "signed as a different wallet each run" failures;
true legacy txs carry through `concrete_legacy`, other shapes are
refused before any tap), and the returned signature is
recovery-verified against the transaction's own signature hash
BEFORE evmlib journals it — one automatic fresh-session retry, then a precise error
naming the address the device actually signed as (first payment may
still be two taps: evmlib's allowance approve, then pay). The whole
device conversation runs DETACHED and the verified signature is
MEMOIZED by sighash (`trezor::sigcache`): evmlib 0.10.0 hardcodes a
5s broadcast timeout around `send_transaction`, which with alloy's
wallet filler INCLUDES signing — impossible for a human tap — so the
dropped future no longer cancels the conversation, and evmlib's
retry of the same transaction returns the finished signature in
milliseconds instead of prompting again (filed upstream as
WithAutonomi/evmlib#21). That memoization is only a backstop: on
Arbitrum the retry is usually NOT the same transaction (the gas
estimate moves with the L1 data price), so nothing a hardware wallet
signs goes through the deadline-bound send any more — batch payments
and every allowance grant sign through `payjournal.rs`, and single
uploads and backups sign through evmlib's journal inside ant-core
(with the allowance granted up front at job start). An unplugged device degrades to a
wallet-less client with a plug-it-in hint at the paid call. Every
step that waits for a human at the
device publishes on the attention beacon (`trezor::attention` —
actions `sign-identity` / `confirm-address` / `sign-payment` /
`unlock-wallet` for the job-session open / `enter-passphrase` for
host-side passphrase entry, served
by protected `GET /trezor/activity`); the app polls it only while a
hardware flow is in flight (TrezorAttentionService.during around
setup, backup/restore and batch uploads) and shows an explanation
card + plays a chime per tap (TrezorPromptHost, mounted above the
first route; the card is an OverlayEntry, never a dialog route — a
route would absorb other dialogs' `Navigator.pop`; chime = bundled
`assets/sounds/trezor-chime.wav` staged to a temp file and played
through media_kit, desktop-only, fail-soft). OWN SIGNER (2026-11-02): `trezor.rs` no longer uses alloy-signer-trezor — `OwnTrezorSigner` is W@tch's own thin signer over trezor-client (direct USB), owning the session and the button/PIN/passphrase interaction loop (`drive`). This buys three things: a RESUMABLE session (one passphrase entry covers a whole job — the id was private in the alloy wrapper), the legacy-enum signing bug GONE BY CONSTRUCTION (every device request is the concrete `TxEip1559`/legacy transaction, never a `dyn` downcast), and OPT-IN HOST-SIDE PASSPHRASE ENTRY: when the user turns on "Enter the passphrase in W@tch" (Settings → Wallet, OFF by default; process-global flag set via `POST /trezor/passphrase-mode`, applied at startup from the `trezor_host_passphrase_v1` pref) and the firmware permits it (`passphrase_always_on_device` wins), a passphrase request publishes the `enter-passphrase` attention action and the device conversation blocks on a channel until the app POSTs the passphrase (or "on device") via `POST /trezor/passphrase`; the passphrase is held only in memory for the run (Zeroizing), never persisted, and the device still confirms the hidden wallet with one tap. Device entry stays the default and the more secure path. CALLDATA STREAMING (2026-11-09): `stream_tx_data` feeds the device the rest of a transaction's calldata and runs EVERY reply through `drive`, not just the first — current firmware loads the first ~6 KB silently and only then starts its confirmation screens, so a `ButtonRequest` arrives as the reply to a data chunk (and between later chunks); trezor-client's own loop treats that as an error and walks away, and the device then shows "Communication with your connected device failed" two seconds after the user's tap (the live failure on the first pooled batch payment, whose calldata is several KB). Chunk sizes follow what the device asks for. Pinned by a scripted fake-transport test covering both the current (load-then-confirm) and the older (confirm-then-load) message order. RIDING OUT THE DEVICE (2026-11-09): every job conversation runs under `trezor.rs::supervise`, which keeps device errors typed (`DevError`: Missing / Link / Cancelled / Fatal) instead of flattening them to text. Three interruptions are nobody's decision and no longer fail a job: (1) the device LOCKED ITSELF while a screen was waiting — the firmware's auto-lock closes the open workflow and answers `Failure(ActionCancelled)`, indistinguishable on the wire from the user's Cancel, so the supervisor reads the device's features afterwards and, when it is locked, sends the request again (the firmware puts up its PIN pad first — a `ButtonRequest_PinEntry`, during which the beacon reads `unlock-device` — then the same screens); a cancel on an UNLOCKED device stays final; (2) NO DEVICE — including a PIN-protected Trezor that was just plugged in, which stays off USB until its PIN is entered at the boot screen (firmware `main.py` opens USB after `boot`): `await_device` polls USB ENUMERATION only (never messages — any message closes a locked device's PIN pad) under the `connect-device` beacon, up to ten minutes or until `POST /trezor/stop-waiting`; (3) the LINK FAILED (transport error, or a reply out of step): two retries on fresh handles, then a wait for a replug (a changed bus), twice at most. The signer's session id is adopted from each `Initialize` reply, so a device that forgot its sessions (replug) is asked for the passphrase once more, not once per message. The probe and the setup ceremony stay `Wait::Brief` (fail at once; their own UI offers the retry). `verified_payment_signer` no longer talks to the device at all — the network client attaches it at every connect, and a device poked there showed a PIN/passphrase prompt out of nowhere and held the connect up. The attention beacon is a STACK: a step that ends inside another hands the beacon back to the outer one under a fresh seq. An unanswered host passphrase request now sends the device `Cancel` instead of leaving it on "enter your passphrase". DEVICE TESTS: ONE PASSPHRASE PER APP RUN (2026-11-11): while `trezor::keep_session` is on (the default; Settings → Wallet "Ask for the passphrase once per app run", pref `trezor_keep_session_v1`, `POST /trezor/session-mode`), the session a job opened stays in `KEPT_SESSION` after the job ends and the next job's `begin_job_session` picks it up after a LIVE address read on it (PIN pad first if the device locked; a replugged device starts a new session and asks for the passphrase once more; the wrong hidden wallet is refused) — an upload followed by a backup asks for the passphrase once. Only the session id is held, in memory; the probe and the setup ceremony never use it, and a wallet change, a passphrase-entry-mode change or switching it off forgets it. BATCH UPLOADS ASK FOR THE ALLOWANCE UP FRONT (2026-11-11): `drive_batch` grants a hardware wallet's one-time token allowance right after the session opens (job phase `allowance`), before encryption and quoting, like backups; `GET /wallet/balances` gains `allowance_granted` so the review page can say exactly how many confirmations are coming. DEVICE TESTS: `scripts/trezor-emulator/run.sh` runs eight `#[ignore]`d tests (`emu_*`) against Trezor's own firmware emulator (Safe 5, 2.10.0, driven through its debug link by `operator.py`). Device conversations
serialize on a process-wide lock (`trezor.rs::DEVICE_LOCK`) and the
presence probe only try-locks (answers "busy"), so a probe can never
interleave USB messages with a ceremony or payment; the Dart
presence poll additionally skips while a flow is armed. The setup
ceremony and each backup derive verify that the device's identity
signature RECOVERS to the address the device reports, and every
payment signature is recovery-verified (with parity/low-s
self-repair) against the configured wallet before evmlib sees it —
on failure the error names what the device signed as and what the
device reports NOW (passphrase drift vs device fault). `GET /wallet` reports
`kind` (`software`/`trezor`) + `keys_held`; balances for a hardware
wallet query by address via evmlib's free functions. A software import
or wallet delete sweeps the kept read key with the marker.

### My W@tch — device linking & sync (shipped alpha.61/.62)

Keeps a user's **own devices** in sync — watch lists, viewing positions,
and Edit-details changes including artwork — with no account and no
server. It deliberately does *not* ride Autonomi: sync is device-to-device
over an in-process [x0x](https://crates.io/crates/x0x) agent
(saorsa-gossip over ant-quic — post-quantum QUIC; mDNS discovery on the
LAN plus public bootstrap for remote devices), implemented in
`native/watchit_core/src/mywatch.rs` with the Dart side in
`services/my_watch_sync.dart` and `screens/my_watch_screen.dart`.

- **Linking**: one device creates a link — a 32-byte secret shared as an
  invite code `wtch2-<hex64>` (the `wtch1-` form is the pre-encryption
  format; a v2 build rejects it with a specific "update that device
  first" message), shown as a QR code (scannable in-app on
  Android/iOS) or pasted as text. Devices holding the secret meet in a
  self-keyed **CRDT key-value store** on a gossip topic *derived* (blake3)
  from the secret — the secret itself never goes on the wire, and nothing
  about the group is discoverable without it. The invite is the key:
  share it only with your own devices. Unlink wipes the local agent state.
- **Store encryption (2026-10-07)**: the store's own layer is signed but
  NOT encrypted, so every value W@tch publishes (sync doc parts, entry
  maps, device records) is sealed app-side with ChaCha20-Poly1305 under
  `blake3::derive_key("watchit.mywatch.store.v1", link secret)`, format
  `wenc1 ‖ 12-byte random nonce ‖ AEAD` with **AAD = the store key
  string** (a sealed value is bound to its slot — no cross-slot
  replay). Values that do not open — plaintext from an injector,
  garbage, wrong key, tampered — are skipped, which also keeps
  anything a topic-holder without the secret writes out of the merge,
  and the on-disk store snapshots now hold sealed bytes by
  construction. The topic domain bumped to v2 with the same change, so
  sealed and plaintext eras never mix in one store and harvested v1
  topic strings lead nowhere.
- **Reverse-QR pairing (alpha.102)**: a device
  with a screen but no camera (TV, desktop) joins by *showing* a
  `wtchp2-` pairing code (`wtchp1-` was the pre-encryption label,
  rejected with the same update-first message) — an ephemeral x25519
  public key + 16-byte
  nonce rendered as a branded QR. A linked phone scans it and
  publishes the group's existing 32-byte link secret on a short-lived
  rendezvous gossip topic (blake3 of the nonce), sealed to the code's
  key with a fresh-per-seal x25519 exchange + ChaCha20-Poly1305; the
  joiner decrypts and runs the normal join, so it lands in the SAME
  My W@tch. The receiver runs a throwaway agent in its own directory
  (wiped per attempt) and acks with the ciphertext's blake3; codes
  expire after 10 minutes and every attempt uses a fresh key + nonce.
  Any linked device can onboard the next — there is no "original"
  device, since all linked devices hold the same secret.
- **What syncs** (background cycle every 30 s, app-wide — no screen needs
  to be open; plus a manual "Sync now"): each device publishes a sync doc
  under its own store keys. Watch lists merge by title with
  last-writer-wins add/remove semantics (removal tombstones, so a delete
  on one device deletes everywhere); viewing positions merge
  newest-wins and never regress; entries arrive **playable**, because
  each entry's *shrunk* data map (a few hundred bytes regardless of file
  size) travels in the store and is expanded locally on import.
  File renames travel too (alpha.97, newest-stamp-wins by rename time),
  playlists arrive as playlists, and a playlist's drag-reordered play
  order follows (alpha.98, newest-reorder-wins with a deterministic
  tie-break so devices converge). Since 2026-09-27 (alpha.108) the
  whole family of viewing profiles syncs too — every profile, its
  avatar (via the artwork transfer), PIN pair, kid allow-list and its
  OWN watch points, with delete-everywhere tombstones — see the
  Profiles bullet under "Data & state" and
  `app/lib/services/profile_sync.dart`.
- **Capacity — sharding + rotation (alpha.96/.98)**: store values are
  byte-capped, and a large library's doc doesn't fit in one. Since
  alpha.96 the doc builder trims until the doc ALWAYS fits (down to
  list entries, last); since alpha.98 the doc additionally **shards**
  across up to three store keys (`sync` + `sync/N` — part 0 alone
  carries the removal tombstones, so older builds see a
  safe partial view) and **rotates** whatever still doesn't fit, so
  the dropped tail leads the next cycle and everything reaches the
  other devices over the following cycles — nothing starves. Receivers
  fold the parts back together; the merge is union-based, so a partial
  doc can never delete anything.
- **User edits + artwork (alpha.62)**: `userEdited` metadata rows
  (titles, years, descriptions, episode names) travel inline in the sync
  doc, merged last-writer-wins by edit time. Artwork is too big for the
  store's value caps, so the doc carries only a **sha256 manifest**; a
  device missing the bytes pulls the file directly from any *online*
  linked device that has it (a pull-based chunk protocol over x0x direct
  messages, hash-verified) — full quality, byte-identical, never
  downscaled. Any device that completes the pull re-serves the file, so
  the original editor doesn't have to stay online forever.
- **TMDB metadata for keyless devices (post-alpha.62)**: full TMDB
  matches (titles, descriptions, ratings, categories, episode stills,
  show/season texts) and their poster files sync between linked devices
  too, so a device *without* a TMDB API key gets the complete
  experience from one that has a key. Each doc publishes a compact
  `have` list (8-hex hashes of the library keys whose metadata and
  artwork the device already holds); a device publishes its TMDB rows
  — with per-show/per-season texts deduplicated and a sha256 file
  manifest — only for keys some linked device still reports missing,
  so the section drains to nothing at steady state. Receivers fill
  only missing rows and cached misses (a user edit or an own TMDB
  match always wins) and pull the artwork bytes over the same x0x
  transfer, saved under the original TMDB file names — a synced
  device re-serves both rows and files to devices joining later.
- *(Historical: from alpha.65 to 2026-09-27 the sync doc also carried a
  `channels` section syncing public-channel subscriptions between
  linked devices — removed together with the whole Channels feature.)*
- **Presence & status**: 60 s heartbeats drive the My W@tch screen's
  per-device online dots, last-heard times, and the persisted "Last sync"
  stamp. Server routes (`GET/DELETE /mywatch`, `POST /mywatch/link|join|
  announce`, `GET /mywatch/invite`, `POST /mywatch/sync|art/index|art/
  fetch`, and for pairing `POST /mywatch/pair/start|send|cancel` +
  `GET /mywatch/pair`) sit behind the same `x-watchit-auth` shared
  secret as Upload.
- **Platforms**: desktop and Android (verified end-to-end on real
  hardware, desktop AppImage ↔ Android phone); iOS is stubbed out for
  now. Devices must be online *together* for changes to travel — there is
  no relay in the middle, by design.

### Seed-phrase backup (implemented 2026-10-06, shipped in alpha.110)

The all-devices-lost recovery layer (`native/watchit_core/src/backup.rs`
+ `app/lib/services/backup.dart`, Settings → Backup): the FULL state —
lists + entries, ROOT data maps, user edits, TMDB rows, posters/art,
watch states, profiles — published to Autonomi under keys derived
OFFLINE from the upload wallet, so the 12 words restore it anywhere.
Derivation (SIGN-TO-DERIVE since the hw-wallet plan's phase 1,
2026-10-10): the wallet signs the frozen versioned
`IDENTITY_MESSAGE_V1` (EIP-191 personal-sign, RFC-6979 deterministic —
signed twice and compared as a determinism guard, because a
non-repeating signer would mint an identity nothing could re-derive);
`blake3::derive_key("watchit.backup.identity.v1", r‖s)` is the root,
`watchit.backup.pointer.v2` seeds an ML-DSA-65 owner pair whose
`autonomi.pointer.address.v1` pointer address is the backup's location,
and `watchit.backup.enc.v2` yields the ChaCha20-Poly1305 content key. A
hardware wallet signing the same message lands on the SAME identity
without its key ever leaving the device (`derive_keys_from_signature`
is the phase-3 seam). The pre-phase-1 raw-key derivation
(`…pointer.v1`/`…enc.v1` straight over the key bytes) is kept as
`derive_keys_legacy` purely so restores fall back to the old line when
the new pointer is empty; `backup_state.json` is identity-stamped so a
changed identity starts a clean line (fresh head chain, no stale object
cache), and `GET /backup` hides a `last` recorded under a different
identity so the phase-2 key share never advertises an empty line. Storage is a content-addressed encrypted object store:
each object (the sync-doc-shaped state document, the root-map bundle,
each artwork pack) is encrypted DETERMINISTICALLY (key/nonce from the
backup key ‖ the object's blake3 content hash), so unchanged objects
are byte-identical ciphertext → identical chunks → re-backups are
nearly free via network dedup (a local `backup_state.json` skips the
upload rounds entirely for known hashes). An encrypted manifest lists
the objects with their private shrunk data maps; its map rides in an
encrypted HEAD chunk that also links the previous head (free walkable
history); the pointer targets the head. Since 2026-12-05 a backup first
reads the pointer: when it targets a head this device neither made nor
restored (another device holding the same 12 words backed up since),
the app merges that backup in, then backs up, and the new head links to
the network's head (`line` in `backup_state.json` records the head a
device last made or restored; the core refuses the backup otherwise,
`"force": true` overrides). Nothing is plaintext on the
network except the pointer record itself. Writes are paid (the wallet
client: per-object `data_upload`, `chunk_put` for the head,
`pointer_update`); READS ARE FREE — restore needs no wallet funds and
no linked device: `pointer_get` → head → manifest → objects, root maps
imported straight into the local map store (so restored entries play),
artwork staged for the app, and the state document applied through the
EXACT My W@tch sync merge rules (LWW everywhere — a restore never
regresses newer local state). The backup complements the x0x link, it
never replaces it (decided 2026-10-06): gossip stays the free live
two-way channel; the backup is the paid, slow-cadence, one-writer
recovery layer on the wallet-holding device. Routes (token-guarded):
`GET /backup`, `POST /backup/run`, `POST /backup/restore`,
`POST /backup/peek`, `POST /backup/follow`.

Artwork packs and library-first restore (2026-11-12, unreleased): a
self-encrypted object is at least three chunks however small, so
artwork is no longer one object per file. New artwork is concatenated
into pack objects of up to 16 MiB (`pack_art`, backup.rs) and the
manifest (`"v": 2`) records each file as `{file, hash, pack, off,
len}`. Packs are never rewritten: `backup_state.json` remembers which
pack holds which content hash, and a backup packs only the files no
stored pack holds. A manifest entry with no `pack` (a backup written
before packs) is still read as an object of its own. The restore walk
fetches the state document and data maps first and publishes them as
the job's result while its phase is `art`; the app merges the library
at that point (`BackupService._applyLibrary`, which also releases the
follower's bootstrap gate) and installs artwork when the job ends
(`_applyArtwork`). Artwork is fetched one pack (or one pre-pack file)
per task, six at a time. A build from before packs that reads a pack
backup restores the library and reports the artwork as not fetched.

Phase 2 — shared read keys (implemented 2026-10-06, shipped in alpha.110): the
wallet holder publishes its derived READ keys (pointer address +
content key — never the wallet key, so spend stays put) as a tiny
`backup` section in its My W@tch sync doc, which already travels
encrypted in the link store. Linked devices adopt the newest shared
keys (`app/lib/services/backup_follow.dart`; a device never follows
its own line) and poll the backup on a slow cadence — launch + every
6 h + immediately when a linked doc advertises a newer backup —
peek-first: `POST /backup/peek` is one free `pointer_get`, and the
full `POST /backup/follow` fetch (job kind `follow`, the same walk as
a restore with explicit keys) runs only when the head moved. The fold
reuses the restore merge wholesale, so an offline-while-the-others-
synced device catches up from the backup instead of needing to be
online together. The same service runs the opt-in daily automatic
backup on the master (Settings → Backup switch, default OFF; a
payload fingerprint skips unchanged state so no-change days spend
nothing). Keys deliberately do not rotate on unlink: rotation would
re-encrypt every object (full re-upload) while the removed device
keeps the old keys anyway — replacing the wallet starts a new backup
line.

At-rest hardening (2026-10-10, shipped in alpha.113 — hardware-wallet
plan phase 4's recommended-now piece): the follower's adopted read keys no
longer persist in plaintext `backup_follow.json` — they live in the
core's keychain store (`Engine::follow_keys`, the wallet.rs
`WalletStore::named` idiom: OS keychain with a 0600 `follow.keys`
fallback) behind `GET/POST/DELETE /backup/followkeys`; the Dart
service caches them in memory and migrates a pre-keychain state
file's plaintext pair into the keychain on first launch, stripping
the file only after the store confirmed. The state file keeps only
non-secret bookkeeping (stamps, applied head, fingerprints).

Low-data mode (2026-10-08, shipped in alpha.112): a per-device switch on the
linked My W@tch screen (`app/lib/services/low_data_mode.dart`, pref
`low_data_mode_v1`) that keeps the x0x agent off — the idle mesh
costs ~tens of MB per minute just by being connected — and lets the
backup follower above carry the sync (free pointer reads). "Sync
now" then runs a bounded live burst: agent on → join → one full sync
cycle both ways → a short linger so the published store deltas
gossip out → agent off regardless of outcome, behind a dialog that
names the real cost (~100–150 MB per session). Enabling clears any
mobile-data-gate pause; a manual Data-page pill change or an unlink
clears the mode. Ride-along: a backup-first bootstrap gate
(`MyWatchSync.bootstrapGate` →
`BackupFollowService.deferGossipMergeFor`) defers the gossip merge
on a device that holds (or is just receiving) shared read keys and
has never folded that backup in, so one bulk backup fetch populates
it instead of many doc-budget cycles — the own publish still runs,
the gate needs keys in sight to activate, and it resolves when the
first follow completes/fails or at a 5-minute deadline.

Follower resilience + live activity (2026-10-12, shipped in
alpha.120; the round-trip test's triage): a follow fetch publishes
its live stage/x-of-N into `BackupFollowStatus` — shown on the Backup
screen's follower card, a bottom-of-home info bar
(`widgets/backup_follow_bar.dart`, "Recovering your library from the
backup — 3 of 12") and the drawer's My W@tch row; while `applied_head`
is null a failed/soft-failed check retries on a progressive backoff
(1 min doubling to a 10-min cap) instead of the bare 6-hour poll, and
every low-data burst ends with `checkAfterBurst` (keys held + nothing
applied → immediate check over the always-on Autonomi core). The
drawer row also narrates a running pairing (the `MyWatchPairActivity`
beacon set by both pair dialogs), a burst's stage, and the sync
cycle's own activity line.

### Channels — public signed media lists (REMOVED 2026-09-27)

The public content space (Ed25519 channel identities with `wchn1-…`
codes, publicly uploaded signed manifests, heads gossiped on an x0x
topic, subscribe-by-code amber channel lists, channel publishing)
shipped in alpha.65 and was **removed entirely on 2026-09-27** after a
publishing-liability review — W@tch has no public publishing surface
anymore. My W@tch + Upload (both private) are unaffected; the Terms of
Use dropped their public-channels section (now v3), and drift schema
v17 dropped the channel columns and lists. History in
[PLAN-personal-vs-channels.md](PLAN-personal-vs-channels.md)
(historical) and the git history of this file.

### Playback

- `media_kit` (libmpv) everywhere; plays local files (downloads) and the embedded
  localhost streaming URL.
- Subtitles: embedded + sidecar; external subtitle files can be their own list entries
  attached to a media entry (open question 3).
- Watch state: position saved to SQLite every few seconds during playback and on
  player exit; ≥95% watched marks the title as watched (shipped in alpha.29).
- Linux frame pacing (2026-11-08, vendored `media_kit_video`): the mpv
  render call runs inside Flutter's raster-thread texture populate, and
  stock libmpv BLOCKS that call until the frame's display time (up to
  `video-timing-offset`, 50 ms). W@tch passes
  `MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME=0` (H/W and S/W paths) so a frame
  is composited at Flutter's next vsync instead, and sets
  `video-timing-offset=0.025` so the one-vsync-pickup + one-vsync-scanout
  pipeline lands frames centred on their target (±8 ms on 60 Hz). Display
  sync / interpolation (`video-sync=display-resample`) would need a
  dedicated render thread reporting swaps at vsync — not built. **Display
  lock** (unreleased, off by default, `WATCHIT_DISPLAY_LOCK=1` turns it
  on for the texture path; not confirmed on real hardware — its first
  version played 30 fps video at 20 on an Intel laptop): mpv's new-frame signal is handed to Flutter by the GTK frame
  clock's tick instead of straight from mpv's thread, UI-only Flutter
  frames leave the video texture alone, and the raster thread renders a
  released frame and then sleeps so that Flutter's frame ends half a
  refresh before a tick — each frame is painted a fixed number of ticks
  after its release and stays up a whole number of refreshes. mpv still
  follows the audio clock, so a small rate difference between video and
  display costs one longer or shorter hold now and then. With the lock
  `video-timing-offset` defaults to `0.05`. Field A/B
  knobs (environment variables read by the plugin at output creation, no
  rebuild needed): `WATCHIT_MPV_VIDEO_SYNC` (default `audio`),
  `WATCHIT_MPV_TIMING_OFFSET` (seconds, default `0.025`),
  `WATCHIT_MPV_BLOCK_FOR_TARGET_TIME` (`1` = stock blocking render),
  `WATCHIT_MPV_UPDATE_VIA_MAIN` (`1` = hand mpv's new-frame signal to the
  engine from the GTK main thread, coalesced, instead of mpv's thread — the
  embedder API documents MarkExternalTextureFrameAvailable as a
  platform-thread call; stock media_kit ignores that) and
  `WATCHIT_MPV_SW_RENDER` (`1` = skip the EGL-texture path, mpv renders a
  pixel buffer on the GTK thread — the S/W fallback — to isolate the
  texture handoff in an A/B). Runner-side knob (my_application.cc, X11
  only): `WATCHIT_GDK_FRAME_SYNC=0` calls
  `gdk_x11_window_set_frame_sync_enabled(FALSE)` on the toplevel so GDK
  stops freezing the window's frame clock until the compositor's
  `_NET_WM_FRAME_DRAWN` reply — the Mint/Cinnamon/NVIDIA reports showed that
  reply arriving at roughly half the 60 Hz refresh (32–36 GTK ticks/s,
  15–19 paints/s), which capped video presentation at the paint rate
  regardless of renderer or mpv pacing; with frame sync off the clock
  free-runs on GDK's refresh timer (compositor still composites, no
  tearing risk).
- Playback-stats pipeline counters (2026-11-08, vendored plugin
  `GetRenderInfo`): the Linux plugin keeps monotonic counters per video
  output — mpv update callbacks, FlTextureGL populate calls with the time
  inside `mpv_render_context_render` and the whole populate, GdkFrameClock
  ticks on the FlView (`gtk_widget_add_tick_callback`), FlView `draw`
  signals (GTK paints) and — since the test5 build — the duration of every
  paint phase in which the view drew (the clock emits both signals on every
  cycle, drawn or not; builds before test7 counted the empty cycles too, so
  their averages read low by the ticks ÷ paints ratio — about half on a
  30 fps video) (`before-paint` → `after-paint` on the view's frame clock,
  which brackets the FlView blit AND GDK's end-of-frame GL swap in
  `gdk_x11_gl_context_end_frame`, i.e. how long the GTK thread is blocked
  per painted frame; the Mint run with `WATCHIT_MPV_UPDATE_VIA_MAIN=1`
  ticked at a full 59/s yet still waited 57 ms per UI frame, so the
  compositor freeze is not the only pacer — a swap blocking on
  vblank/compositor is the next suspect), plus the frame clock's refresh
  interval, compositor
  state, GDK backend/scale and the GL/EGL vendor strings read in the
  isolated EGL context (same EGLDisplay as Flutter's, so they name the
  driver Flutter composites with). The Dart stats card differences two
  snapshots into the `Pipeline` (mpv frames/s → Flutter renders/s) and
  `GTK` (ticks/s · paints/s · paint avg/max ms) rows and folds the host
  facts into the
  copied report's environment. How the embedder presents on Linux (read
  from the engine sources at this Flutter's pin): the raster thread
  composites into ONE shared framebuffer under a mutex
  (`fl_compositor_opengl_present_layers`) and queues a GTK redraw; the GTK
  draw takes the same mutex and blits via `gdk_cairo_draw_from_gl`; under
  a compositor GDK sets swap interval 0 and freezes its frame clock until
  the compositor's `_NET_WM_FRAME_DRAWN` arrives; the engine has no
  platform vsync on Linux (fallback 60 Hz timer). GOTCHA: Flutter's
  `FrameTiming`s cover only frames Dart BUILT — a texture update
  re-rasters the last layer tree without a Dart build and reports nothing,
  so the stats card's `UI frames` row is the widget-rebuild rate, never the
  video rate (the test2 report's "Flutter 6 fps" was this artefact).
- **X11 present = a CPU round trip of every frame** (found 2026-11-09,
  corrects "shared framebuffer" above for X11): the engine renders with
  EGL, GDK presents with GLX, and the two cannot share a texture, so
  `fl_view_renderer.cc` creates the compositor with
  `shareable = GDK_IS_WAYLAND_DISPLAY(...)` and on X11 the raster thread
  `glReadPixels` the WHOLE window into CPU memory after compositing, and
  the GTK draw `glTexImage2D`s it into a brand-new texture on every paint
  before `gdk_cairo_draw_from_gl`. 4 bytes × window pixels each way per
  frame: 8 MB at 1080p, 31 MB at a maximized 4K HiDPI window (6–8 ms each
  on the Mint test box). The larger cost sits right behind the upload:
  the texture is `GL_RGBA`, so GDK takes its alpha branch and, before
  drawing Flutter's quad, textures its OWN window paint surface underneath
  (a fresh window-sized X pixmap per paint → `glXCreatePixmap` →
  `glXWaitX` → `glXBindTexImageEXT`) and blends. Measured on the Mint box
  at 3840×2016 (RTX 2070, Cinnamon): the GTK thread sat ~80 ms in each
  painted frame with the alpha branch and ~9 ms without it — that was the
  video judder (9 of 30 frames/s shown; 30 of 30 without).
  Flutter master still does all of this on X11 (it since dropped sharing
  on the GDK path altogether and gave Wayland a subsurface renderer), so no
  upstream fix is coming. `linux/present_hooks.cc` in the vendored plugin
  swaps libepoxy's public dispatch pointers `epoxy_glReadPixels` /
  `epoxy_glTexImage2D` (the embedder calls GL through them; Impeller/Skia
  do not) for wrappers that time both copies and
  **upload the frame as `GL_RGB`** (desktop GL only — GLES requires the
  internal format to match): GDK reads alpha size 0, takes its non-alpha
  texture branch and skips the window-surface composite. Flutter's frame is
  opaque, so the picture is identical. ON by default on X11 since
  2026-11-09; `WATCHIT_PRESENT_OPAQUE=0` restores the RGBA upload. One
  optional knob remains: `WATCHIT_PRESENT_DOWNSCALE=N` (blit the frame N×
  smaller on the GPU, read back and upload the small copy, stretch it back
  into the frame-size texture on the GPU — GDK addresses the texture in
  frame pixels, a small texture tiles). It cuts the two CPU copies N² but
  pixel-doubles the picture ("grainy" on the test box) and on its own does
  NOT cure the judder, so it stays off. `WATCHIT_PRESENT_HOOKS=0` leaves
  the embedder untouched. Gotcha: epoxy's
  lazy resolver thunk calls back through the dispatch pointer, so the
  first real call runs with epoxy's own pointer restored and the wrapper
  goes back in afterwards. The stats card's `Present` row shows frame size
  → copied size, GPU wait / readback / upload ms and the paint phase split
  around the FlView draw (pre / draw / swap). What remains per frame is
  the CPU round trip itself (~13 ms at 8 MP across two threads) — enough
  for 30 fps, tight for 60 fps video in a maximized 4K HiDPI window; a
  zero-copy X11 present (pixmap sharing, or an engine-side child-window
  renderer) is the real fix if that ever matters.
- Linux renderer choice (2026-11-08): Flutter's Impeller renderer is the
  engine's Linux default; its OpenGL backend fills paths without
  anti-aliasing on GPUs lacking MSAA (the "jagged bucket, smooth text"
  report) and is the newer desktop renderer. The runner
  (`linux/runner/my_application.cc`) falls back to Skia via
  `fl_dart_project_set_enable_impeller(FALSE)` when `WATCHIT_IMPELLER` is
  `0`/`false`/`off`/`skia`, or when Settings → Graphics compatibility mode
  wrote the marker file `impeller.off` into the app data dir
  (`$XDG_DATA_HOME/io.github.aautonomicc.watchit`, the exact directory
  path_provider resolves — `services/impeller.dart`). The decision is
  exported as `WATCHIT_RENDERER` for the stats report. Independently, the
  bucket mark (`widgets/brand_mark.dart`) feathers its slanted edges with a
  one-device-pixel gradient band so it reads smooth on either renderer.
- Playback statistics overlay (`I` on desktop, or the top-bar stats button):
  polls mpv's `video-codec`, `hwdec-current`, fps, `decoder-frame-drop-count`
  (decoder too slow), `frame-drop-count` (output/GPU too slow), `avsync`,
  demuxer cache and bitrate once a second, plus Flutter's own frame health
  from `SchedulerBinding` timings (fps, raster avg/max, frames over one
  refresh); tapping the card copies a full plain-text report (rows + app
  version, renderer, media_kit H/W-vs-S/W render path via the plugin's
  `VideoOutputManager.GetRenderInfo`, display refresh/DPR, pacing knobs,
  every raw mpv property) to the clipboard — diagnostic only
  (`widgets/playback_stats.dart`).

### Data & state

- **SQLite (drift)** — lists, metadata cache, watch history, resume points, download
  index, settings.
- **Playlists (alpha.97/.98)** — a playlist is a media list with
  `kind = 'playlist'` (schema v14): entries are address references
  into the library, row position is the play order (`ordered_at`,
  schema v15, stamps reorders for sync), and playlists are excluded
  from home rows, move/copy targets, and the personal sync doc's
  list-membership semantics they don't share. No new entity, so
  bundles/export/import needed no format change.
- **Riverpod** — app state management.
- **Profiles (alpha.93)** — Netflix-style family viewing profiles are
  a *viewing-state scope*, not accounts: watch positions, favourites
  and colour scheme are keyed per profile (drift schema v13 —
  `profiles` + `profile_list_access` tables, `watch_states.profile_id`),
  while the library, downloads, wallet and the network
  identity stay install-global. PINs are salted-hashed and rate-limited —
  stretched with Argon2id since 2026-10-11 (parameters embedded in the hash
  with hostile-input ceilings, since hashes travel to link members over the
  profiles sync; legacy single-SHA-256 hashes still verify and upgrade on
  the next successful entry) — and the
  admin PIN has a one-time recovery code, itself stored hashed. Since
  alpha.95 profiles can optionally ride a library bundle (export
  checkbox → `profiles.json` + avatar members; import merges by name,
  device wins — old importers ignore the members). Since 2026-09-27
  (alpha.108) profiles also sync automatically over My W@tch: the
  sync doc's `profiles` section carries every profile (name/kind,
  avatar manifest, PIN pair, kid allow-list titles) plus EACH
  profile's own watch points, merged last-writer-wins on a per-profile
  edit stamp with deletion tombstones (schema v18: `updated_ms` +
  stable cross-device `sync_id`); the admin profile's watch states
  keep riding the doc's top-level `watch` section for old builds. A
  per-device "Show on this device" toggle (never synced) hides a
  profile from the picker locally without unsyncing it.
- No accounts, no cloud. Lists, watch state, and user edits sync between a
  user's own linked devices via My W@tch (above) — device-to-device, no
  third party holds anything.

## Platform packaging

| Platform | Artifact | Notes |
|---|---|---|
| Android | APK / AAB | targetSdk 34; dual-ABI (armeabi-v7a + arm64-v8a) since alpha.98; Play Store optional, sideload-friendly |
| Android TV | same APK / AAB | leanback launcher entry + TV banner since alpha.95, full TV UX since alpha.96; the dual-ABI APK installs directly on 32-bit-app devices (Fire TV Stick, Google TV Streamer); Play Store TV listing optional |
| iOS | IPA | needs Apple dev account; TestFlight first |
| Linux | AppImage + Flatpak | AppImage matches existing workflow; window/taskbar icon = a 16…512 px set rendered from `branding/icon.svg` (`app/linux/runner/resources/icons/`, embedded as a GResource and set via `gtk_window_set_icon_list`), the 512 px render doubles as the AppImage/.desktop icon |
| Windows | portable zip | CI-built, ships with every release since alpha.55; unsigned (SmartScreen "More info → Run anyway"), installer/signing deferred to beta |
| macOS | .dmg | CI-built universal (Apple Silicon + Intel) dmg with bundled ffmpeg, ships with every release since alpha.92; unsigned (right-click → Open), notarization deferred to beta |

## Repo layout

```
Watch-It/
├── app/                       # Flutter project
│   ├── lib/
│   │   ├── db/                # drift database (lists, metadata cache)
│   │   ├── services/          # embedded client FFI, library store, metadata
│   │   │                      #   matcher, TMDB client, datamap/bundle
│   │   │                      #   import/export, downloads, connectivity,
│   │   │                      #   publish plan/API, ffmpeg, update check,
│   │   │                      #   My W@tch sync
│   │   ├── screens/           # home wall, show/season/detail, player,
│   │   │                      #   media lists, My W@tch, publish, settings
│   │   ├── widgets/           # shared UI (detail header, …)
│   │   └── main.dart
│   ├── third_party/           # vendored media_kit_video (Linux H/W patch)
│   └── ...platform dirs
├── native/watchit_core/       # embedded Rust client (ant-core, axum, caches)
├── scripts/                   # release_build.sh, build_appimage.sh
├── docs/
└── README.md
```

## Open questions

1. ~~Gateway sidecar vs Rust FFI~~ — **resolved**: embedded Rust FFI client with an
   in-process localhost server (see Autonomi access).
2. ~~TMDB API key strategy~~ — **re-resolved (alpha.34): keyless by design.**
   Alpha.24–.33 bundled a shared key via `--dart-define=TMDB_API_KEY`; that key
   is strings-extractable from shipped binaries, so official builds no longer
   bundle one. Users enter their own free key in Settings → Metadata (v3 API
   key or v4 read access token); a one-time dismissible banner on home nudges
   keyless users there. Without a key, cards fall back to parsed file names —
   and `.watch-list` bundles carry metadata + posters, so bundle-importing
   users need no key at all. The repo-root `.env` remains for dev runs and
   live tests only.
3. Subtitles for streamed items: sidecar files as linked list entries, or embedded-only
   in v1?
4. ~~List format~~ — **re-resolved (alpha.40): the `.watch-list` bundle is the
   only interchange format.** The alpha.25 plain-text `<xor-address> <name>`
   list was removed together with public-XOR entries; bundle spec v2 carries
   raw `.datamap` members named by original filename plus an optional
   filename-line `list.txt` — see [BUNDLE-FORMAT.md](BUNDLE-FORMAT.md)
   (v1 bundles convert at the import border during the deprecation window).
5. ~~Streaming seek~~ — **resolved**: range/offset fetch verified byte-exact against
   the live network; with the chunk cache, keep-ahead prefetch, and the local
   map store, seek and warm starts are fast. The old cold-first-resolve UX
   cost (~20–30s per new title) is gone since alpha.40 — maps arrive at
   import time by construction.
