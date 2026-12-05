# Roadmap

**Channels removed (2026-09-27):** the whole public-channels feature
(alpha.65–.107) was taken out after a publishing-liability review —
private Upload and My W@tch stay. Channel mentions in the release
history below are historical; the Channels section itself is collapsed
to a dated note.

**Status (2026-12-05):** latest release is **v0.1.0-alpha.133**
([GitHub Releases](https://github.com/aautonomicc/Watch-It/releases);
alpha.123–.133 are summarised in the README's Status section, and the
paragraph below covers the releases up to alpha.122) —
a release ships **four artifacts**: a signed APK (dual-ABI
armeabi-v7a + arm64-v8a since alpha.98, so Fire TV Sticks and other
32-bit-app devices install the normal APK), a Linux AppImage, a
Windows portable zip (since alpha.55), and a macOS universal dmg
(since alpha.92 — unsigned, right-click → Open). The newest releases
close the **Trezor payment saga and the two-device round trip**
(alpha.116–.121): alpha.116 signs every payment in a fresh device
session with local recovery verification and adds plain-language
Trezor attention prompts with an audible chime; alpha.117 fixes the
stuck setup dialog (the prompt moved to a non-modal overlay), adds
key↔address recovery guards at the ceremony and every derive,
payment-signature self-repair with a passphrase-drift-vs-device-fault
diagnosis, a device-conversation lock and tap-to-copy error messages;
alpha.118 root-causes the whole mismatch — alloy-signer-trezor
silently signs a LEGACY transaction when handed alloy's
`TypedTransaction` enum — and always hands the device the concrete
EIP-1559 transaction; alpha.119 makes it **one passphrase per job and
one tap per payment** (one device session per backup/batch, verified
signatures memoized by sighash so evmlib's 5 s broadcast retry joins
the finished conversation; upstream asks filed as WithAutonomi/evmlib
#21/#22) and fixes the Android stale-update-bar (a pending offer
refreshes past the 24 h throttle, a dead download re-checks). The
user's live two-device test then PASSED end to end on alpha.119
(funded Trezor backup → low-data follower restore → a watch point
synced back to the master). Alpha.120 is the **follower-resilience
pass** from that test: live recovery progress (follower card stage +
x-of-N, a home info bar "Recovering your library from the backup —
3 of 12"), a retry ladder (1 min doubling to 10 min while no backup
was ever applied, plus a follower check after every low-data burst)
and drawer live activity (pairing / burst / fetch / sync-cycle
narration). Alpha.121 and alpha.122 are dependency passes:
alpha.121 brings x0x 0.47.1 (embedded shutdown fixes — a
same-directory relaunch no longer hits "database is locked"; opt-in
history-retention rules), Flutter 3.47.7 and a pub patch wave;
alpha.122 brings x0x 0.48.0 (ant-quic's superseded-connection
arbiter fix, dials no longer cut short at the direct stage — steadier
pairing and sync bursts) and ant-core 0.13.0 (pointer ownership
handover + majority fork reads on the backup's pointer path, shared
in-flight chunk fetches, self_encryption 0.36.2), and slims the APK
by ~14 MB: the Android build no longer ships stale cargo-ndk side
dylibs (the APK verifier now refuses them). Before that came
**wallet security & hardware wallets** (alpha.112–.115): alpha.112
ships **Low-data mode** — a linked device syncs from the shared
backup with the x0x mesh OFF (free pointer reads instead of tens of
MB per minute of idle mesh traffic; "Sync now" runs a bounded live
burst behind an honest ~100–150 MB cost dialog), plus backup-first
bootstrap for joining devices, an auto-backup nudge, the
TV found-update-reachable-by-D-pad fix and ant-core 0.12.0 (pointer
read-freshness). Alpha.113 ships **upload-all batch payments**: every
chunk of a multi-file batch pools into ONE payment transaction per
≤256-chunk sub-batch (instead of one+ per file), with payment proofs
checkpointed for 7 days so failed stores and app restarts retry free;
follower backup read keys move into the OS keychain, and x0x 0.46.6
makes the agent off-toggle complete in seconds. Alpha.114 ships
**Trezor hardware-wallet support** (desktop, direct USB, no Bridge:
the keys never leave the device, every payment is a physical tap,
and the backup identity derives from an on-device signature via the
new **sign-to-derive** scheme — ⚠️ breaking: a new backup line, so
every user's first post-update backup re-uploads once; old backups
stay restorable via an automatic legacy fallback). Alpha.115 is the
**wallet security hardening wave**: wallet-file passphrase protection
(Argon2id + ChaCha20-Poly1305 with a locked/unlock screen), a third
Trezor setup tap confirming the address on the device's own screen,
Argon2id stretching for profile PINs (legacy hashes upgrade silently),
zeroize of transient key material, and Trezor ease-of-use (udev
fix-it helper, live device detection, first-payment allowance copy,
fresh-backup-line notice). Before that wave came
**link-store encryption** (alpha.111 — "W@tch your wallet"): every
My W@tch store value (sync doc parts, entry maps, device records)
travels sealed with ChaCha20-Poly1305 under a key derived from the
link secret, closing the 2026-10-07 leak-vector finding that the sync
store was plaintext on the gossip layer; a breaking sync-format
change, so **every linked device must update together** (the link
survives, no re-pairing; invite/pairing codes move to
`wtch2-`/`wtchp2-`), with x0x bumped to 0.46.5 (upstream security
release) riding along. Before it came
the **seed-phrase backup** (alpha.110): the full W@tch state — lists
and playable entries, watch positions, profiles with PINs, custom
details and artwork — backs up to the Autonomi network encrypted
under keys derived offline from the upload wallet's 12 words, and
restores on a fresh install from the words alone (reads are free —
no funded wallet, no linked device needed); linked devices receive
derived read-only keys over My W@tch, so a device that was offline
while the others synced catches up straight from the backup, with an
opt-in daily auto-backup (a no-change day uploads nothing); x0x
0.46.3 and Terms v5 (backup coverage) ride along. Before it,
alpha.109 cut idle background data on My W@tch-linked devices ~6×
(x0x 0.46.0 + ant-core 0.11.0, Leaf `shed_normal` egress policy on
by default — 322 → 52 MB/min measured) with Terms v4's upload/share
rewording, and alpha.104–.108 were the TV-fix and profiles wave:
Impeller off by default on Tegra plus a Graphics compatibility
toggle (.104), the tester-driven TV/update polish round (.105), the
desktop polish trio, Data-page daily graph with Wi-Fi/mobile split
and honest My W@tch sync reporting (.106), the Android updater
free-storage pre-check (.107), and **profiles sync over My W@tch**
plus the Channels removal (.108). Before that, **pairing & TV
fixes**: alpha.102 ships
**reverse-QR pairing** — a TV or desktop joins My W@tch by *showing*
a pairing code a linked phone scans, so nothing is typed on a
remote — with the unlinked screen regrouped by intent (first device
vs adding to an existing My W@tch), a TV-friendly invite dialog with
case-insensitive codes, a Settings "Software video decoding" toggle
for devices that play sound over a black picture, an ant-core 0.9.0
bump, and **mobile channel creation** (since removed with the whole
Channels feature — see the note above) — the My Channel segment
opened on Android, with files publishing as-is there,
mirroring Android uploads. Alpha.102 is also the first release
installable from inside the app — alpha.101's self-updaters download
and digest-verify its exact assets. Alpha.103 makes the startup
"Update available" snackbar's action start that in-app update
(instead of opening the release page) and fixes TV audio seeking:
the remote's FF/RW keys seek ±10 s in the music player from any
focus, and the seek bar takes focus when the full-screen audio
player opens (issue #11). Before that, **self-update, Android
uploads & artist pages**: alpha.101 turns the Settings → About
update row into a real self-update on all four platforms — Android
downloads the release APK and hands it to the system installer, a
Linux AppImage swaps itself in place, Windows runs a helper swap
(the updated exe doesn't re-trip SmartScreen), and macOS swaps the
running app bundle in place (no Gatekeeper re-dance) — always
user-triggered, size- and sha256-verified. The same release opens
the batch uploader on **Android** (files upload exactly as picked —
phones bundle no ffmpeg, so no encode tiers) and gives artists real
**pages**: portrait, formed year / area / genres and a Wikipedia bio,
fully keyless via MusicBrainz → Wikidata → Wikipedia/Commons, pulled
once per artist into a local cache and rendered offline. Alpha.100
before it shipped the full-screen existing-album picker behind every
move-to-album flow (search, artist→album grouping, targets derived
from the chosen album's own tracks so moves join the existing fold)
and a full dependency upgrade (x0x 0.45.0, Flutter 3.47.4, keyring 4,
alloy 2.4.2, ed25519-dalek 3, drift 2.35). Before that, **playlists,
collection editing & real TV UX** (alpha.96–.99): alpha.96 merges the
first external PR — the Android TV UX wave (TV detection, overscan
safe area + focus ring, TV app bar, remote transport with
preview-then-commit seeking, track/caption menus, optional Grove
palette; see [ANDROID-TV.md](ANDROID-TV.md)) plus full-bleed video
and the My W@tch large-library byte-cap fix; alpha.97 is the music
cleanup (organize tools, **playlists** with their own drawer section
and page, rename sync) plus contributed Android **voice search**;
alpha.98 opens playlists to movies and episodes with **marathon**
playback, adds the album "Edit tracks" collection editor, and shards
the My W@tch sync doc so big libraries sync whole; alpha.99 closes
the tester-feedback round (un-albumed tracks keep artwork/credit, a
first-class "Move to album" path, the full-screen searchable playlist
picker, season/show Add-to-playlist buttons, single-control-bar TV
music, x0x 0.42.3). Before that, **family & TV**:
alpha.93 ships **profiles** (its own
section below — Netflix-style viewing profiles with a "Who's watching?"
picker, Kid/Adult types, per-profile PINs and an admin PIN with a
one-time recovery code) and swaps the built-in seed catalog from Night
of the Living Dead to **Big Buck Bunny (2008)** in three quality tiers
(CC-BY 3.0 Blender Foundation, attribution in the seeded description;
fresh installs and factory resets only — existing installs keep what
they seeded; see [SEED-CATALOG.md](SEED-CATALOG.md)); alpha.94 pins
the library drawer open as a side panel on wide desktop home windows
(the burger, now far left, toggles it) and restyles the picker heading
to "Who's w@tching?" in the wordmark treatment; alpha.95 is the first
**Android TV** release — leanback launcher entry + TV banner and a
D-pad/keyboard focus ring on every wall card (the normal UI; 10-foot
layouts are still Phase 4) — plus **family export/import** (profiles
optionally ride a library bundle, merging by name with the device
winning) and honest playback errors when the network is unreachable
("Can't reach the Autonomi network" with a VPN hint instead of a raw
player error). Before that, **network & data control**
(its own section below): alpha.85 "Data
Saver" cuts the streaming readahead to an adaptive window and adds
Offline mode plus auto-pause-when-idle, alpha.86 ships the
per-component data usage screen (also `W@tch/<List>` download folders
and Android background music with lock-screen controls), alpha.90
reorganizes Settings → Network and surfaces live network-stack
versions, alpha.91 makes pausing never wedge the app, and alpha.92
merges everything data-related into one Settings → Network → **Data**
page with 3-way Off | Wi-Fi | Wi-Fi + mobile pills for the built-in
clients. Interleaved: alpha.87 makes quality tiers aggregate on every
surface (one card/tick/watch-bar across versions, best downloaded
version auto-selected, watch position follows across tiers, episodes
fold like movies) and brands the QR codes; alpha.88 gives music a
real player screen (artwork + transport instead of a black video
surface); alpha.89 keeps short audio out of Continue Watching.
Before that, the upload/music polish wave (alpha.80–.84, sections
below): artist collage cards + artist pages, editable track
numbers/discs, album & year edits that merge loose tracks into one
album, per-track artwork/artist rows + a dedicated album editor,
resumable interrupted batches with a crash-recovery launch prompt,
per-batch isolation + a Previous-uploads manager (with an optional
forget-uploads), a live fingerprint/lookup step line, and datamap
imports routed through the same match/review carousel with
type-driven default lists (Music / TV Shows / Movies). Earlier
headlines were **music** and **batch upload** themselves (see their
sections below):
alpha.76 renders albums as a square cover-art wall with keyless
MusicBrainz / Cover Art Archive metadata, alpha.77 ships the upload
pipeline (auto-matching, canonical renames, content-hash dedup ledger)
as a desktop screen — also available as a standalone CLI — alpha.78
reviews music one whole album at a time and adds the inline album
player, and alpha.79 merges everything into one upload flow (quality
tiers on the review page, match carousel, needs-attention resume,
auto-add to the chosen list). Before that, **Channels** (since removed
entirely — see its section below): alpha.64 renamed Publish → Upload to reserve the word
*publish* for the public act, alpha.65 shipped public signed media
lists (Ed25519 identity from a 12-word phrase, `wchn1-…` codes, amber
badging + rights attestation), alpha.66–.68 rounded them out
(file-first publishing with Check TMDB, own channel on the home wall,
subscriptions syncing over My W@tch, delta-aware updates) alongside
library curation (list-editor tree with move/copy, version nesting,
colour schemes), and alpha.70 added channel profiles (avatar + author).
Interleaved: alpha.63 completed keyless My W@tch sync (TMDB metadata +
posters travel to keyless linked devices), alpha.69 fixed an Android
file-picker crash and added the exit-reason diagnostic page,
alpha.71/.72 moved status into the drawer, added x0x agent on/off
switches, and made upload batches survive navigation with per-file
retry, alpha.73 surfaced sync problems honestly, alpha.74 put every
cellular consumer under one Mobile data screen, and alpha.75 cut idle
network traffic by an order of magnitude (x0x leaf mode, presence
beacons stopped). Earlier: alpha.61/.62 shipped **My W@tch device
sync**, alpha.55–.60 shipped **Publish/Upload** (built-in ANT wallet,
quality tiers, Edit details, Terms of Use gate) — details in their
sections. Before that: alpha.51 trimmed the built-in seed catalog to the two
Night of the Living Dead versions (fresh installs and factory resets
only; existing installs keep what they seeded, and the dropped uploads
stay playable on the network — see [SEED-CATALOG.md](SEED-CATALOG.md))
and added the Favourites home row; alpha.52 bumped ant-core to 0.5.1
and moved the favourite heart beside Download; alpha.53 made the
AppImage's audio libraries system-first with a bundled fallback
(fixing no-start and silent-audio reports on several distros);
alpha.54 hides the mouse cursor with the player controls and holds a
Linux screen-lock inhibit while playing.
Alpha.50 relays out the home app bar: the search icon moves to the far
left, the library-drawer hamburger to the far right, and the top-right
settings icon is gone (the drawer's Settings tile covers it); the home
screen now also reloads after *any* pushed page pops, so changes made
via drawer-opened pages apply on return.
Alpha.49 ships the same-title version picker: uploads of the same title
share one wall card (info line "2 versions") and the detail page grows a
version dropdown ("480p H.264 · 570 MB" / "1080p H.264 · 5.29 GB") that
switches play/resume/download and the FILE section to the picked
version; both Night of the Living Dead uploads (480p archive.org + the
genuine-1080p re-encode) are bundled to demonstrate it.
Alpha.48 is the seed-catalog release — the fresh-install experience is
now a full library (see the section below and
[SEED-CATALOG.md](SEED-CATALOG.md)): first run seeds all 48
verified-public-domain uploads as three lists with bundled root maps
(instant play) and bundled TMDB metadata + posters (full poster wall
offline, no key needed), every entry shows file size + video format,
and import/export gets UX fixes (Android bundle export via the system
save dialog, offline-import warning, real error messages, File X of Y
progress).
Alpha.47 fixes `.datamap` import on Android: the system file picker
copies picked files into cache and renames unknown extensions to the
MIME-derived `.bin`, so every `X.datamap` reached the app as `X.bin`
and was rejected by name. `.bin` is now accepted as an alias of
`.datamap` (media maps and `*.watch-list.bin` bundle maps both route
correctly, recovering the exact original name); content verification
still gates every import, so the name was never a safety check.
Alpha.46 fixes importing real `ant` uploads — the `.datamap` a private
`ant file upload` writes for any file over ~12 MiB is a shrunk (child)
map, which the app now expands over the network to the full root map
at import — and drops v1 address-keyed `history.json` rows (spec-v2
member-keyed rows are now the only accepted format).
Alpha.45 ships the single import entry point (the list editor's
"Add .datamap files" button and the Media page's "New list" button are
gone — all importing goes through Add to library, which routes each
file correctly and creates lists) and address hygiene (bundle
`history.json` is spec v2, keyed by `.datamap` member names instead of
derived addresses, with a missing-map entry's history kept out of the
bundle entirely; the ADDRESS section on detail pages and the
list-editor address subtitle are deleted).
Alpha.44 made "Add to library" a single multi-select picker that works
out what each file is — media `.datamap` files, `.watch-list` bundles,
or a bundle's own `.watch-list.datamap` fetched straight from the
network (progress + cancel, 200MB cap) — added plain-English
import/share guidance on the Media page and export dialog, and fixed
licensing for FOSS distribution (source MIT, binaries GPLv3 via the
statically linked self_encryption crate; new Settings → About →
Open-source licenses page). Alpha.42 added library arrangement: a "My lists | Auto by type" toggle on
the Media page that swaps the home wall and the new left library drawer to
virtual Movies / TV Shows lists (derived from cached TMDB media types,
never stored; REMOVED after alpha.66 — the auto split hid custom lists
whose entries have no TMDB match, so browsing is always the user's own
lists now), per-list browse pages with multi-select genre filter chips,
and a checkbox list-picker on `.datamap` import (multi-select into
existing lists or create-new, silent merge). Alpha.43 refined auto mode:
the Settings section is now just "Media", the checkbox rows follow the
arrangement mode so the virtual lists can be hidden (wall + drawer;
hidden lists also filter Continue Watching / Recently Added, while the
Downloads row always shows on-device files), and an all-hidden home shows
a small prompt to re-enable a list. Before that, the
**datamap-first privacy model** was completed —
all three releases of the schedule below have shipped (v0.1.0-alpha.40 =
the feature, v0.1.0-alpha.41 = deprecation window closed + cleanup):
public XOR addresses are gone as an entry type — every entry is created from
a `.datamap` file (private `ant file upload` output) or a `.watch-list`
bundle, its address derived offline, its map required locally; nothing in
the app fetches a data map from the network anymore (`data_map_fetch` is
deleted from the crate), killing the 20–30 s cold resolve for good. Bundle
spec v2 ([BUNDLE-FORMAT.md](BUNDLE-FORMAT.md)); v1 bundles and the upgrade
migration pass retired in alpha.41 after all testers rolled over. Previously: rebranded **watch-it → W@tch** (display-only: Anton
wordmark, launcher labels, window titles, user-facing strings; repo and all
technical identifiers keep their names — see BRAND.md), shipped in
v0.1.0-alpha.39 ([GitHub Releases](https://github.com/aautonomicc/Watch-It/releases))
— signed Android APK + Linux AppImage on every release. Phases 0, 1, and 2 are
done: both platforms stream from the live Autonomi network via the embedded
Rust client (`native/watchit_core`) with byte-exact seek, a chunk LRU cache with
keep-ahead prefetch, and root data maps persisted in SQLite (imported once,
looked up in ~7ms across restarts — never fetched from the network). The library is a full poster-wall experience: TMDB metadata from
file names (bring your own free key — releases are keyless by design since
alpha.34, and bundles carry metadata + posters so casual users need no key),
show-level grouping on the home wall, big-artwork Show → Season → Detail pages with
ratings, air dates, and episode screenshots, list import from file or Autonomi
address with prefetch-on-import, and a Media Lists management page. Since
alpha.29 watch state is remembered per title: Continue Watching and Recently
Added rows on home, Resume / Start over + Watched badge on detail pages, and
end-of-episode Up-next auto-play. Alpha.30/.31 added downloads and offline:
a persistent download queue with pause/resume and auto-pause on connection
loss, download badges on all cards, offline gating (browse always, downloaded
titles play locally, stream-only Play disabled with a hint), and per-list
export. Alpha.32 added season download-all, a home Downloads row, queue
multi-select/delete-all, and a home top-bar download meter. Alpha.33 ships
`.watch-list` bundles (lists with metadata, posters, offline-verified
instant-play root maps, and optional watch history — see
[BUNDLE-FORMAT.md](BUNDLE-FORMAT.md)), TMDB attribution in Settings → About,
and a Linux taskbar icon. Alpha.34 shipped keyless releases (the shared
TMDB key is no longer bundled; a dismissible home banner points keyless
users to Settings → Metadata), a show-level Download All button (all
seasons at once), home-row customization (reorder/hide home wall rows),
and the 8px watch-progress bar on every card. Alpha.35 adds home-page
library search: a search icon on the home app bar (`/` / Ctrl+F on
desktop) opens a live full-screen search over parsed titles, years, and
episode markers, grouped Shows / Movies / Episodes. Alpha.36 adopts the
striped popcorn-bucket logo as the launcher/taskbar
icon and app-bar lockup on both platforms; alpha.37 turns the logo stripe
and the whole app accent blue (#42a5f5, replacing the family copper).
Alpha.38 ships the connectivity & background work (see the section below):
automatic reconnect after network loss on both platforms, Android
background downloads with a progress notification, Wi-Fi/mobile-data
policies in Settings → Network, and the demo movie's root data map bundled
into the app for a fast first play. The seeded
default movie is an H.264 8-bit 1080p encode named per the Plex/Jellyfin
convention — see [NAMING.md](NAMING.md).

## Phase 0 — Foundations (1–2 weeks)
- [x] Flutter project scaffold in `app/` targeting Linux + Android first (dev machines)
      → both fully working; Linux ships as AppImage with a vendored
      media_kit_video H/W-rendering patch (alpha.18/.20)
- [x] media_kit playing with basic controls → done on Android, streaming from the
      network; player controls lifted clear of the nav bar, thicker seek bar (alpha.11)
- [x] **Autonomi spike**: fetch a known public file by XOR address;
      test range/offset access → done: embedded Rust-FFI client (watchit_core),
      HTTP Range seek verified byte-exact against the live network
- [x] CI: `flutter analyze` + `flutter test` on push → GitHub Actions
      (.github/workflows/ci.yml), pinned Flutter 3.47.9, runs on push to main + PRs
- [x] Decide accent color / app icon → blue #42a5f5 accent since 2026-07-30 (was copper #c9732b); icon: striped popcorn bucket (bone/blue #42a5f5/bone, branding/icon.svg) — bucket replaced the original `[>]` chevron 2026-07-29 (too close to Plex), stripe went red→blue with the accent change; name/wordmark: **W@tch** in Anton since 2026-07-31 (was lowercase mono `watch-it`)
      icon on ink, app-bar wordmark lockup matches (alpha.12); see BRAND.md

**Exit criteria:** play a video file on Linux and Android, and prove seekable playback
of an Autonomi-hosted file by address. → **Met on both platforms.**

## Phase 1 — Lists + metadata MVP
- [x] List model in SQLite; add-entry flow (paste XOR address + file name)
      → add/edit/remove entries via the Media Lists page (create, show/hide,
      rename/delete lists); lists persist in SQLite (drift) with a one-time
      import of the shared_preferences blob earlier alphas wrote
- [x] Filename → title/year/episode parser; TMDB artwork/description/category fetch,
      cached locally → done: parser handles Plex/Jellyfin + release-style names and
      S01E02/1x02 episode markers; TMDB matching (exact /find by IMDb id, else
      title/year search) cached in SQLite with poster files on disk; official
      builds bundle a key since alpha.24, a user key in Settings → Metadata
      overrides it
- [x] Home (Continue Watching / Recently Added), Library grid, Detail page
      → home poster wall with show-level grouping (all seasons of a show under
      one tile) + network status bar; big-artwork ShowScreen → SeasonScreen
      (episode tiles with TMDB screenshots, air dates, synopses) → DetailScreen
      with ratings (alpha.26–.28); Continue Watching row (progress bar,
      remaining time, next-up episode after a finished one) + Recently Added
      row (episodes folded into show cards) shipped in alpha.29
- [x] Stream playback from Autonomi via the Phase-0 mechanism → done, plus a
      chunk LRU cache with keep-ahead prefetch (~64 MiB warm during playback)
      and root data maps persisted in SQLite — network resolve at most once per
      title per device, `/resolve` endpoint + prefetch-on-import with a
      hideable/resumable progress dialog, tile-open map warm-up (alpha.28)
- [x] Resume points + watched state → shipped in alpha.29: position saved
      every few seconds during playback and on player exit (≥95% = watched);
      DetailScreen gets Resume / Start over + a Watched badge + Next episode;
      PlayerScreen resumes from the saved point and ends episodes with an
      Up-next auto-play overlay that chains across episodes
- [x] Packaging: AppImage (Linux) + APK (Android)
      → signed APK + AppImage on every GitHub Release; built by
      scripts/release_build.sh as a systemd user unit

**Exit criteria:** paste addresses → poster wall with real artwork → press play →
streams from the network → resume works after app restart. v0.1 release.
→ **All met** as of alpha.29; Phase 1 is feature-complete.

## Phase 2 — Downloads & offline
- [x] Download manager: queue, progress, pause/resume, storage settings
      → shipped in alpha.30: pure Dart over the existing Range-capable `/xor`
      endpoint (no Rust changes); sequential queue persisted in SQLite,
      resume from bytes on disk, Download button with progress on detail
      pages, Settings → Downloads (queue, desktop folder picker,
      pause-downloads-while-streaming behaviour with remembered choice);
      auto-pauses on connection loss instead of erroring (alpha.31), with a
      2-minute stall-timeout backstop — resume is manual for now
- [x] Offline library: downloaded items fully browsable/playable with no
      connectivity → alpha.30/.31: finished downloads play locally (including
      chained Up-next episodes); browsing always works offline; when offline
      (embedded client connecting or 0 peers) Play is disabled with a hint on
      non-downloaded titles only, and the Up-next chain stops at a
      non-downloaded next episode — online it falls back to streaming
- [x] Card badges for stream/downloading/downloaded state → alpha.31: accent
      check = downloaded, progress ring = downloading, no badge = stream;
      show/season cards badge once ANY episode is downloaded, with a count
- [x] List **import** as files — pulled forward, shipped in alpha.25: local file
      picker or download from Autonomi by XOR address; multi-list files via
      `ListName="..."` sections; merge / create-new / skip on name clash; 10MB cap
- [x] List **export** as files → alpha.31: per-list from the Media Lists menu,
      same plain-text format import reads; save dialog on desktop, share
      sheet on Android
- [x] Storage controls — pulled forward, shipped in alpha.28: Size on disk +
      double-confirmed Clear all data (factory reset) in Settings → About
- v0.2 release (Linux + Android)

**Exit criteria: all met** as of alpha.31; Phase 2 is feature-complete.
Auto-resume of connection-loss pauses shipped in alpha.38 (system pauses
auto-resume on reconnect/Wi-Fi/app-resume/next-launch; user pauses stay
manual). Since alpha.86 desktop downloads land in `W@tch/<List name>/`
folders under the system Downloads folder, and a startup/on-resume sweep
notices hand-deleted files so they can be re-downloaded. Still
deferred: per-direction bandwidth/concurrency settings.
The old total-network-loss blind spot (ant-core reporting ready with stale
peers) is handled since alpha.38: the reconnect supervisor evicts the
client when peers stay at 0 and re-dials automatically.

## `.watch-list` bundles (spec locked 2026-07-25, released in v0.1.0-alpha.33)

Portable list bundles: a zip carrying the plain-text list plus TMDB
metadata, posters, optional root data maps (instant play on import, verified
offline), and optional watch history (device migration). Full spec in
[BUNDLE-FORMAT.md](BUNDLE-FORMAT.md):

- [x] TMDB attribution (owed today, independent of bundles): standard notice +
      logo in Settings → About/Metadata
- [x] Base bundle: zip read/write (`archive` dep), single Import
      button with zip-magic sniff (plain `.txt` vs bundle, extension
      irrelevant), single Export button with two-step dialog (List only /
      Full bundle → checkboxes), cancellable pre-resolve pass on export
      (Cancel keeps the partial bundle), caps 10MB txt / 200MB bundle with
      per-member decompressed sanity limits, mobile SAF save for bundles,
      round-trip verified into a clean keyless profile
- [x] Library + history: whole-library export as one bundle,
      `library.json` home-state restore (applies only to lists the import
      creates), `history.json` merge with newer-updatedAt-wins, history
      checkbox default OFF
- [x] Root maps: `GET`/`PUT /rootmap/{addr}` endpoints in the
      embedded Rust server, offline shrink/serialize/hash verification on
      import (garbage → 400, wrong address → 422), root-maps checkbox
      default ON

## Connectivity & background (planned 2026-07-30, released in v0.1.0-alpha.38)

From the alpha.37 field reports — full plan in
[PLAN-connectivity-and-background.md](PLAN-connectivity-and-background.md):

- [x] Auto-reconnect after network loss (both platforms): the embedded
      client is supervised — when peers drop to 0 it is evicted and
      re-dialled with backoff, kicked immediately on OS
      connectivity/lifecycle events (cable replug, phone wake); no app
      restart needed
- [x] Android background downloads: dataSync foreground service with
      wake/Wi-Fi locks and a silent progress notification; the 6-hour
      Android timeout system-pauses the queue with a "reopen to continue"
      notice; Samsung battery-settings tip card in Settings → Downloads
- [x] Wi-Fi / mobile-data policies (Settings → Network): downloads
      Wi-Fi-only by default (queue shows "Waiting for Wi-Fi"), streaming
      asks once per session on cellular (or always-allow / Wi-Fi-only)
- [x] Bundled demo-movie root data map: the NOTLD map ships as an app
      asset and is seeded into the map store at startup — first play on a
      fresh install skips the 20–30s network resolve
- [x] System-pause auto-resume: pauses caused by the system (connection
      loss, waiting-for-Wi-Fi, Android timeout) resume automatically on
      reconnect/Wi-Fi/app-resume/next-launch; user pauses stay manual
- [x] Honest connectivity errors at play time (alpha.95): when the
      client can't fetch chunks (network paused / not connected yet /
      a VPN blocking Autonomi), the stream route refuses with a clear
      503 instead of starting an empty stream, and the player shows
      "Can't reach the Autonomi network" with a state-matched hint
      (incl. "Using a VPN? Some VPNs block Autonomi") instead of the
      raw decoder error the empty stream used to provoke

## Datamap-first privacy (planned 2026-08-01, three releases)

Public Autonomi uploads store their root data map as a plaintext chunk on
the network, so public content is discoverable and readable by any node
operator — and an app keyed on public XOR addresses structurally nudges
users into uploading their media libraries insecurely. The fix: the
`.datamap` file (private-upload output) is the **only** way content enters
the library; the entry's identity is the address *derived offline* from the
map. Full plan in [PLAN-datamap-privacy.md](PLAN-datamap-privacy.md), spec
in [BUNDLE-FORMAT.md](BUNDLE-FORMAT.md).

**Release 1 — v0.1.0-alpha.40 (implemented 2026-08-01): the whole feature.**
- [x] Rust: offline address derivation (`verify.rs::derive_address`),
      `POST /datamap` (import + derive, msgpack/legacy-JSON) and
      `GET /datamap/{addr}` (ant-cli-compatible export); `/xor` stream path
      serves locally stored maps only and fast-fails with "re-import"
      instead of a doomed network resolve
- [x] Entry model: one kind — `{derived address, name}`, map required in
      the local store; XOR add-entry dialog, plain-text list import/export,
      and the `<64-hex>` line grammar deleted
- [x] Import: multi-select "Add .datamap files" (library page and list
      editor), `.watch-list` bundle (local file; by network address until
      alpha.41 dropped it)
- [x] Bundle spec v2: `datamaps/` members named by original filename (zip
      root accepted — a hand-made `zip lib.watch-list *.datamap` is valid),
      optional filename-line `list.txt`, unclaimed members → default list;
      v1 bundles convert at the import border (`rootmaps/` member offline,
      else one import-time network fetch; unresolvable entries skipped)
- [x] Export: bundle only, members from the local store, no pre-resolve
      pass (maps arrive at import by construction); history checkbox stays
- [x] Migration: one-time background pass on first launch fills the map
      store for pre-alpha.40 entries (public XOR addr == derived addr, so
      rows/downloads/history/metadata are untouched); cancellable, retries
      next launch; unresolved entries fast-fail at play with a re-import
      hint
- [x] DataMapPrefetcher, prefetch dialogs, and the tile-open map warm
      deleted — nothing left to prefetch

**Releases 2+3 — v0.1.0-alpha.41 (implemented 2026-08-01): deprecation
window closed + cleanup, shipped together.** The window's condition was
met early — every testing device upgraded and every library/bundle
migrated — so the cleanup landed in one release:

- [x] `data_map_fetch` deleted from the crate (`Engine::root_map` and the
      child-map resolution went with it); `GET /resolve/{addr}` is now a
      local-store lookup (size/chunks, 404 for a never-imported address) —
      kept only for the download manager's size pre-fill
- [x] v1 bundles no longer import: hex `list.txt` lines are skipped (an
      all-v1 file gets a "re-export from 0.1.0-alpha.40+" error),
      `rootmaps/` members are ignored, border conversion deleted
- [x] The one-time upgrade migration pass deleted
      (`services/library_migration.dart`) — all testers migrated
- [x] Read-side acceptance of v1 address-keyed `history.json` rows
      dropped (implemented 2026-08-04, ships in the release after
      alpha.45) — spec-v2 (member-keyed) rows are now the only format
      read or written; the test group is small enough to just re-export.
      See [PLAN-drop-v1-history-rows.md](PLAN-drop-v1-history-rows.md).
- [x] Bundle-download by network address dropped; bundles are shared as
      files only. This settled the open question the consistent way: a
      bundle's network address *is* a public XOR address — the thing this
      plan removed — and a publicly addressed bundle re-leaks every
      datamap inside it anyway. Curated/PD libraries travel as
      `.watch-list` files.

Honest scope (also in the docs/UI): a datamap **is** full access — the gain
is non-discoverability by third parties, not confidentiality against list
recipients; privacy is transitive (publishing a bundle at a public address
re-leaks every title); already-public uploads are immutable and stay
public. Curators of genuinely public material (the NOTLD demo, PD
pipelines) fetch the public file's datamap once and ship it in a bundle —
consumers never see an address.

## Seed catalog & same-title versions (shipped 2026-08-08, v0.1.0-alpha.48/.49/.50)

The fresh-install experience became a full library. Catalog contents,
upgrade-flag rules, and the regeneration procedure live in
[SEED-CATALOG.md](SEED-CATALOG.md).

- [x] Full PD seed catalog (alpha.48): first run seeds all 48
      verified-public-domain uploads as three lists (10 Movies +
      Petticoat Junction S1's 21 episodes + One Step Beyond's 17
      episodes) from generated `seed_catalog.dart`, with every root map
      bundled as an app asset so seeded titles play instantly; upgrade
      paths merge without duplicating entries or resurrecting user
      deletions (`defaults_seeded_v4`, additions via
      `ensureSeedAdditions`/`seed_additions_v1`)
- [x] Bundled TMDB metadata (alpha.48): 48 metadata rows + 53 images
      (~1.5MB) harvested with the app's own matcher — fresh keyless
      installs show posters, descriptions, ratings, and episode
      names/stills fully offline; an asset-coverage test fails CI if
      the catalog changes without a re-harvest
- [x] Per-entry file size + video format (alpha.48): `sizeBytes` +
      `videoInfo` ("480p H.264") on wall cards, list-editor subtitles,
      and detail pages; size comes free from the datamap at import,
      legacy entries backfill from the local `/resolve`, and the player
      persists mpv-reported resolution on first play
- [x] Import/export UX fixes (alpha.48): Android bundle export via the
      system SAF save dialog (was broken — file_selector never
      implemented getSavePath on Android), offline-import pre-flight
      warning, import errors surfaced verbatim instead of a generic
      "unreadable" count, File/Bundle X of Y progress dialogs with
      Cancel
- [x] Same-title version picker (alpha.49): uploads sharing a parsed
      title fold into one card everywhere (wall, browse grids, Recently
      Added, Downloads, search) with an "N versions" line; the detail
      page's file-info line becomes a dropdown that re-keys
      play/resume/download/FILE to the picked version
- [x] Home app bar relayout (alpha.50): search far left, library-drawer
      hamburger far right, top-right settings icon removed; home
      reloads after any pushed page pops (route-observer fix)
- [x] Quality tiers aggregate everywhere (alpha.87): the watched tick,
      watch bar, and download badge on every card reflect ANY version;
      the detail page auto-selects the best downloaded version; the
      watch position follows across tiers at read time; episodes fold
      same-episode uploads exactly like movies; streaming defaults to
      the last-streamed tier

## Upload — in-app uploads (shipped 2026-08-25 as "Publish", v0.1.0-alpha.55/.56/.57; renamed Upload 2026-08-27)

W@tch now uploads to Autonomi itself — no CLI needed. Desktop-only for
now (the pipeline needs bundled ffmpeg and a windowed flow); plan and
decisions in [PLAN-alpha55.md](PLAN-alpha55.md), implementation notes in
[ARCHITECTURE.md](ARCHITECTURE.md) → Publishing.

- [x] Internal ANT wallet (alpha.55): private key in the OS keychain
      (mode-0600 file fallback when none), BIP-39 12-word create
      ceremony with retype-confirm / import key-or-phrase
      (MetaMask-compatible derivation), live ANT/ETH balances on
      Arbitrum One; deliberately a hot wallet — fund it small
- [x] Private upload (alpha.55): pick file → live cost estimate →
      rights/permanence confirm gate → pay + progress; the root map is
      stored locally under its derived address, so the upload is
      instantly playable, addable to the library, and exportable as a
      `.datamap`; money-spending routes gated behind a per-start
      shared-secret header
- [x] Multi-file batches + quality tiers (alpha.56): full-series
      multi-pick with per-file probe verdicts; High 1080p / Medium
      720p / Low 480p tiers (H.264 High 8-bit + AAC faststart MP4 via
      bundled ffmpeg — static in the AppImage, shared in the Windows
      zip; never upscales; graceful as-is-only degrade when ffmpeg is
      missing) or Original as-is; summed live cost estimate; sequential
      encode→upload queue with per-item retry/skip and a batch done
      page (add-all-to-library, save-all `.datamap` files); outputs
      named per [NAMING.md](NAMING.md) with the real output height so
      tiers fold into the alpha.49 version picker
- [x] Update check (alpha.56): desktop-only, at most once per 24h
      against GitHub releases, snackbar + Settings → About badge;
      toggle in About (the app's only phone-home), default on;
      since the self-updaters shipped, the snackbar's action starts
      the in-app update where the app can apply it itself (alpha.103;
      it used to open the release page even on Android, the tester
      report that prompted the fix). Since alpha.105:
      the check also runs on app resume (phones can go weeks without
      a cold start, so a startup-only check never ran there) and a
      found update persists, so the About row and snackbar survive
      the 24h throttle instead of vanishing for a day per launch.
      Since alpha.119 (2026-10-12): while an update is pending the check
      refreshes on nearly every launch/resume (15-minute floor)
      instead of once a day — the per-release asset sweep deletes a
      superseded release's binaries, so a frozen announcement could
      name a version that no longer downloads (the Android stale-bar
      report); a confirming refresh stays quiet (no duplicate
      snackbar), and a download that 404s / comes up short / fails
      its checksum re-runs the check so the offer swaps to the real
      latest release
- [x] Edit details (alpha.57): user metadata (title/year/description)
      plus artwork from an image file, a picked video frame (bundled
      ffmpeg, desktop), or the player's "use this frame" button (all
      platforms); user rows are never overwritten by TMDB and travel
      in bundles
- [x] Edit details for TV (alpha.58): shows and seasons get their own
      edit pencil (title/year/description/artwork at show level,
      description/artwork at season level, overlaid onto every
      episode), and editing an episode edits that episode's name,
      synopsis, and artwork instead of the series — with episode
      artwork never leaking onto season surfaces
- [x] Large-file finalize fix (alpha.59): uploads over ~12 MiB no
      longer fail at the post-payment bookkeeping step (the shrunk
      child map is now expanded to the root, like import does);
      victims of the old bug re-publish the same file for free. Plus
      a crop/zoom step after picking a poster frame
- [x] Terms of Use & Disclaimer (alpha.60): first-launch accept gate +
      read-only page under Settings → About; the Publish quality
      section explains *why* multiple versions are encoded
      (device/bandwidth fit + Autonomi permanence)
- [x] Version-picker labels: universal Original-tier uploads gain
      their real resolution tag in the file name (alpha.60), and
      published entries are stamped with their "1080p H.264"
      resolution/codec label so the picker shows the full quality
      line, matching imported entries (alpha.63)
- [x] Resilient batches (alpha.72): the running upload batch survives
      navigating away (session singleton), and errors pause it with
      Try again / Skip this file / Stop
- [x] Batch upload with auto-matching (alpha.77–.79) — grew into its
      own section below
- [x] Upload on Android (alpha.101):
      the Settings → Upload door, the WALLET section and the batch
      uploader all open on Android. Files upload exactly as picked —
      phones bundle no ffmpeg, so the flow's no-ffmpeg path applies
      (no probing, no QUALITY tier section) — the dedup ledger and
      matcher cache live in `<appSupport>/upload_config` (shared with
      the import matcher), and picking is multi-select files (folder
      picking stays desktop-only; SAF tree URIs aren't enumerable).
      The wallet key uses the 0600 file fallback (no desktop keyring),
      which the wallet screen already surfaces. iOS is deferred until
      the app ships there at all.
- ~~External signer / WalletConnect~~ — struck by decision
      (2026-09-18): the app's own hot wallet stays the only signing
      path. MetaMask has no desktop integration a Flutter app can
      reach, WalletConnect/Reown needs a hosted Project ID and relay,
      and — the deciding point — we don't want to encourage people to
      connect their main wallets to W@tch. The intended model is the
      opposite: deposit only the funds you wish to upload with into
      the built-in hot wallet.
- [x] True self-update — Android + Linux AppImage (alpha.101):
      the Settings → About update row now downloads and
      applies the update where the app can — Android fetches the
      release APK to the app cache and hands it to the system
      installer (FileProvider + REQUEST_INSTALL_PACKAGES; same signing
      cert keeps data), AppImage runs download the new image beside
      `$APPIMAGE`, mark it executable and atomically rename it over
      the running file (previous version kept as `.old` until the
      next launch). Downloads are user-triggered only and verify the
      declared size + sha256 digest. AppImageUpdate/zsync rejected by
      decision (build-time embedding + external tooling for modest
      delta savings on a mostly-binary image); everywhere else
      (non-AppImage Linux; macOS until its entry below) the row keeps
      opening the release page
- [x] Self-update on Windows (alpha.101): helper swap —
      the running exe can't overwrite itself, so tapping the update
      row downloads and sha256-verifies the release zip into the
      system temp dir, writes a small PowerShell helper (generated by
      the app at update time so it always matches the running build),
      launches it detached and exits; the helper waits for the
      process to end, extracts the zip over the install folder
      (retrying while file locks clear), relaunches W@tch and cleans
      up after itself. Bonus: app-written files carry no
      Mark-of-the-Web, so the updated exe doesn't re-trip SmartScreen
      the way a fresh browser download does
- [x] Self-update on macOS (alpha.101): in-place bundle
      swap — tapping the update row downloads and sha256-verifies the
      release dmg, mounts it read-only, copies the new W@tch.app out
      with `ditto` into a staging dir beside the installed bundle and
      swaps it in with atomic renames (macOS allows renaming a running
      bundle — its mapped binaries stay valid), keeping the previous
      version as `.old` until the next launch; "restart W@tch to
      finish", like the AppImage path, and no helper process needed.
      Running from the read-only disk image is detected up front
      ("drag it to Applications first"). Bonus: app-written files
      carry no quarantine attribute, so the updated app doesn't
      re-trip Gatekeeper the way a fresh browser download does.
      Completes self-update across all four release platforms

## My W@tch — device sync (shipped 2026-08-26/27, v0.1.0-alpha.61/.62)

A user's own devices link into a private sync group — no account, no
server, and deliberately not via Autonomi: sync runs device-to-device
over an embedded x0x agent (post-quantum QUIC) with the devices meeting
in a CRDT store on a topic derived from the shared invite secret.
Implementation notes in [ARCHITECTURE.md](ARCHITECTURE.md) → My W@tch.

- [x] Device linking (alpha.61): create a link on one device, join on
      the others via QR code (camera scan on Android/iOS) or pasted
      `wtch1-…` invite; My W@tch drawer page shows Last sync, Linked
      since, and per-device presence; Unlink wipes the link
- [x] Watch-list + viewing-position sync (alpha.61): lists merge by
      title with last-writer-wins add/remove (deletes propagate),
      positions merge newest-wins; each entry's shrunk data map
      travels in the store, so synced entries arrive playable; 30 s
      background cycle app-wide plus a "Sync now" button
- [x] My W@tch on Android (alpha.61): the x0x agent builds into the
      Android core — verified end-to-end on a real phone against the
      desktop AppImage (2026-08-27)
- [x] Edit-details + artwork sync (alpha.62): userEdited titles/years/
      descriptions/episode names travel inline (last-writer-wins by
      edit time); artwork syncs at **full quality** — the sync doc
      carries a sha256 manifest and the bytes are pulled directly from
      any online linked device that has them, hash-verified, never
      downscaled; a device that synced a poster re-serves it
- [x] TMDB metadata + posters for keyless devices (alpha.63):
      full TMDB matches (descriptions, ratings, stills, show/season
      texts) and their poster files sync to linked devices without a
      TMDB key, need-driven via a compact per-doc `have` list so the
      traffic drains to nothing once every device has everything
- [x] Large libraries sync whole (alpha.96/.98): the sync doc always
      fits the store's byte cap (alpha.96 — trimming continues down to
      list entries instead of publishing an over-budget doc the server
      refuses), and since alpha.98 it **shards** across up to three
      store keys and **rotates** whatever still doesn't fit, so every
      entry and edit reaches the other devices over the following
      cycles — nothing starves (the fix for the "N entries did not
      fit" reports from large-library devices)
- [x] Renames, playlists and play order sync (alpha.97/.98): file
      renames travel newest-stamp-wins, remote playlists arrive as
      playlists, and a playlist's drag-reordered play order follows
      (alpha.98)
- [x] Reverse-QR pairing (alpha.102): a device
      with a screen but no camera (TV, desktop) joins by SHOWING a
      `wtchp1-` pairing code — a linked phone picks "Link a new
      device", scans it, and sends the existing link secret over a
      short-lived rendezvous gossip topic, sealed to the code's
      ephemeral x25519 key; the new device joins the SAME My W@tch (no
      new group, no re-joining). Fixes the Nvidia Shield report "the
      70-char invite is painful on a remote" properly — nothing to
      type at all. Supersedes the "short numeric pairing codes" idea
      (which would only cover the rare no-camera-anywhere case)
- [x] TV-friendly joining (alpha.102): the
      unlinked screen is grouped by the user's situation instead of
      mechanism — "Setting up your first device?" → **Start a new
      My W@tch**, and "Already have a My W@tch?" over both join paths
      (**Show a pairing code** / **Enter an invite code**), with the
      pairing code first and primary on TV/desktop and the linked
      view's add-a-device actions worded to match. The invite dialog
      is TV-ified (Join takes initial D-pad focus, no surprise
      on-screen keyboard, monospace field, Enter submits) and invite
      codes are case-insensitive end-to-end; the QR-scan button is
      hidden on cameraless TVs
- [x] Honest sync reporting + faster convergence (alpha.106; from the Google TV Streamer hotspot report
      "phone says in sync while the TV says fetching data maps"):
      **Sync now** waits out an in-flight cycle and runs a fresh full
      pass instead of answering "Nothing to sync." mid-cycle, and it
      clears the artwork retry backoff too (previously only the map
      backoff — art in a long backoff looked stuck for minutes);
      artwork still on its way is now **counted** (amber "N artwork
      file(s) still arriving" line beside the pending-maps one, and
      the quiet headline reads "Up to date — except N item(s) still
      arriving." instead of claiming everything is in sync); the
      "Fetching data maps…" stage reports **i of N** and only shows
      when there is work; each device tile shows how fresh that
      device's **sync data** is (its doc stamp — the green dot only
      proves a heartbeat, not that its library reached us); and a
      sync cycle fires immediately on app resume, on the Autonomi
      connection returning (backoffs cleared), and when the My W@tch
      page sees a linked device flip online — instead of waiting out
      the 30 s period. Still open: publishing each device's own
      pending counts into the doc so every device can also show the
      OTHER side's remaining work
- [x] Seed-phrase backup — PHASE 1 IMPLEMENTED 2026-10-06 (shipped in alpha.110; planned 2026-10-05/06, plan ADOPTED
- [x] Backup artwork packs + library-first restore (alpha.130): artwork is stored in pack objects (about 100 posters in 3–4 chunks instead of 300) that are never rewritten; a restore or a joining device merges the library as soon as the state document and data maps arrive and fills artwork in afterwards, fetching several packs at once. Old backups stay restorable; the first backup after the update stores all artwork once more; linked devices on older builds get the library but not the artwork from a pack backup.
- [x] Failed automatic backup is reported (alpha.132): the daily automatic backup used to fail without a word. A failure now shows a snackbar, and the reason stays on the Backup screen — across restarts — until a backup succeeds or it is dismissed.
- [x] Smooth video on Linux X11 and Windows (alpha.133): mpv draws the picture into a window of its own inside W@tch (a child X window on Linux, a child window on Windows) instead of handing every frame to Flutter as a texture. Confirmed smooth by eye on an Intel laptop under Cinnamon and on a Windows PC. `WATCHIT_MPV_WINDOW=0` goes back to the texture path. The frame-pacing code from the investigation is still in the tree for that path and is due for removal after this release. Not covered: Wayland, Android, macOS.
- [x] Offline-mode question covers downloads and Up next (alpha.132): starting or resuming a download while offline mode is on asks Go online / Queue for later / Cancel, and when the next episode is not downloaded the player asks before going online instead of stopping silently.
      2026-10-06). Shipped shape: Settings → Backup (admin, beside
      Wallet) with **Back up now** and **Restore from backup**; the
      native side (`backup.rs`) derives the identity from the wallet
      key (`watchit.backup.pointer.v1` → ML-DSA owner seed,
      `watchit.backup.enc.v1` → ChaCha20-Poly1305 content key), runs
      the content-addressed object store with deterministic per-object
      encryption, the encrypted manifest + head chunk (predecessor
      link) and the pointer update; the app side assembles the
      unbudgeted sync-doc-shaped state document and applies a restore
      through the exact My W@tch merge rules (LWW everywhere — a
      restore never regresses newer local state). Root maps ride as
      FULL root maps, so a restore imports them offline and every
      entry plays. LIVE-TESTED 2026-10-07 on alpha.110 with a funded
      wallet: real paid backup (pointer create), state changes + a
      second backup (pointer flip), factory reset + wallet removal,
      wallet re-imported from the 12 words, restore recovered the
      library and watch point exactly — the paid pointer-write leg and
      the fleet's pointer support are proven on mainnet. Still open:
      an optional debounced auto-backup beyond the daily opt-in.
      Plan background: back up the
      FULL W@tch state — lists + entries, shrunk datamaps, user-edited
      metadata, posters/art, watch states, profiles (PIN + recovery
      travel as a pair) — to Autonomi under keys derived OFFLINE from
      the wallet's 12 words (blake3-derived ML-DSA pointer owner key +
      ChaCha20-Poly1305 content key); restore on a fresh install from
      the words alone — reading is free, needs no funded wallet and no
      linked device, so it covers the all-devices-lost case. Storage
      shape: content-addressed encrypted object store with per-object
      DETERMINISTIC encryption (key/nonce = blake3(backup key ‖ object
      content hash)) so unchanged objects are byte-identical
      ciphertext → network chunk dedup makes re-backups nearly free
      (art uploads once ever; small records batch into section blobs;
      manifest → encrypted head chunk with a predecessor link = free
      walkable history → pointer update; a steady-state backup after a
      viewing session ≈ a few chunks). No plaintext datamap ever
      touches the network — scrape-proof to anyone without the seed.
      DECIDED 2026-10-06: the backup COMPLEMENTS, never replaces, the
      x0x My W@tch link — gossip sync stays the free, live, two-way
      channel (wallet-less TVs/phones can't pay for pointer writes,
      and putting the 12 words on every device would spread the money
      key); the backup is the paid, slow-cadence, one-writer recovery
      layer on the wallet-holding device. Needs: pointer routes
      surfaced in watchit_core + a live mainnet pointer smoke
      (fleet-rollout probe) before relying on it.
      PHASE 2 — SHARED READ KEYS: IMPLEMENTED 2026-10-06 (shipped in alpha.110; pulled into the plan the same day, user
      decision; was the parked mailbox's "consolidation path"): the
      wallet-holding device publishes its DERIVED backup read keys
      (pointer address + content enc key — never the 12 words or the
      wallet key, so spend stays with the master) as a tiny `backup`
      section in its My W@tch sync doc, inside the link store
      (sealed since the 2026-10-07 link-store encryption below — every
      store value travels ChaCha20-Poly1305-encrypted under the link
      secret); linked devices adopt the
      newest shared keys (`backup_follow.dart`, own backup line never
      followed) and poll the pointer directly from the network —
      pointer reads are free, no wallet needed — folding a fetched
      backup through the exact restore merge (LWW/tombstones, never
      regressing newer local state; root maps import offline so
      entries play). Peek-first: a quiet backup line costs one free
      pointer read per poll (`POST /backup/peek`), a full fetch
      (`POST /backup/follow`, job kind `follow`) only when the head
      moved. Settled design items: poll cadence = launch + every 6 h
      + immediately when a linked device advertises a newer backup;
      freshness = opt-in **Back up automatically** switch on
      Settings → Backup (default OFF — backups spend ANT; once a
      day, skipped when a payload fingerprint shows nothing
      changed); key rotation on unlink = deliberately NOT in v1
      (rotation would re-encrypt every object — a full re-upload —
      while the removed device keeps the old keys anyway; replacing
      the wallet starts a new backup line and is the honest lever).
      Gossip stays for the reverse direction (follower watch states/
      profile edits still travel to the master over the link) and
      for low-latency live sync. STILL OPEN: the live
      master-backs-up → follower-catches-up round trip needs the
      funded wallet (user test at release; phase 1's paid pointer
      write was live-proven 2026-10-07, this leg still needs a second
      linked device)
- [x] **Low-data mode, backup-first bootstrap, auto-backup nudge**
      (implemented 2026-10-08, shipped in alpha.112; the
      2026-10-08 backup-first design discussion's recommendations,
      built because x0x's idle mesh cost — ~52 MB/min with shedding,
      an unsheddable Critical-class floor upstream (#504, P2, months
      out) — makes live sync impractical for always-on devices):
      **(1) Low-data mode** — a per-device switch on the linked My
      W@tch screen (`low_data_mode_v1`, `low_data_mode.dart`): the
      x0x agent stays off and the phase-2 backup follower IS the
      sync (free pointer reads on its slow cadence); "Sync now"
      instead runs a bounded live BURST (agent on → join → one full
      sync cycle both ways → short linger so the published deltas
      gossip out → agent off, whatever happened) behind an honest
      cost dialog (~100–150 MB per session). Enabling clears any
      mobile-data-gate pause (so Wi-Fi's return can't re-enable the
      agent behind the mode's back); touching the Data page pill or
      unlinking clears the mode; enabling with no shared backup in
      sight warns first (nothing would sync). Surfaces say so: the
      My W@tch card, the Data page state line and the drawer row all
      read "low-data mode" instead of "switched off".
      **(2) Backup-first bootstrap** (ride-along): a device that
      holds — or is right now receiving — shared backup read keys
      and has never folded that backup in defers the gossip merge
      (`MyWatchSync.bootstrapGate` →
      `BackupFollowService.deferGossipMergeFor`) so the backup
      populates it in one bulk fetch instead of trickling a large
      library through the sync-doc byte budget; the own publish
      still runs (reverse direction unaffected), the gate never
      activates without keys (wallet-less fleets keep gossip), and
      it resolves forever when the first follow completes or fails,
      or at a 5-minute deadline.
      **(3) Auto-backup nudge** — once another linked device exists
      and this device has backed up at least once with auto-backups
      off, the Backup screen shows a one-time card ("followers only
      see what you back up") with Turn on / Not now
      (`backup_auto_nudge_dismissed_v1`); the default stays OFF
      (backups spend ANT).
- [x] **Follower resilience + live sync activity** (implemented
      2026-10-12, shipped in alpha.120; the 2026-10-12
      round-trip test's triage items (1)+(2) built together, which
      also makes (3) — auto-start after pairing, already built —
      visible; plus the drawer live-activity ask from the same
      report): **(1) progress visibility** — a running follow fetch
      publishes its live stage and x-of-N into
      `BackupFollowStatus` (fetching/stage/done/total/firstTime);
      the Backup screen's follower card shows the stage line, the
      home screen gains a bottom info bar ("Recovering your library
      from the backup — 3 of 12", `widgets/backup_follow_bar.dart`)
      while a fetch runs, and the drawer's My W@tch row narrates it
      too. **(2) retry ladder** — while `applied_head` is null (the
      backup never folded in), a failed or soft-failed follow
      retries on a progressive backoff (1 min doubling to a 10-min
      cap, the art-retry idiom) instead of waiting out the 6-hour
      poll; once a backup HAS been applied, failures go back to the
      slow cadence. Every low-data burst also ends with a follower
      check when keys are held and nothing was applied yet
      (`checkAfterBurst`, the fetch rides the always-on Autonomi
      core). **(3) drawer live activity** — the drawer's My W@tch
      row shows what is happening right now: a running pairing
      (either dialog, via the `MyWatchPairActivity` beacon), a
      low-data burst's stage, a follow fetch's x-of-N, and the sync
      cycle's own stage line ("fetching data maps… (1 of 3)")
      instead of a bare "syncing…".
- [x] **Link-store encryption** (implemented 2026-10-07, shipped in
      alpha.111;
      [PLAN-mywatch-store-encryption.md](PLAN-mywatch-store-encryption.md)):
      every My W@tch store value (sync doc parts, entry maps, device
      records) is sealed with ChaCha20-Poly1305 under a blake3 key
      derived from the link secret, AAD = the store key string (slot
      binding) — the 2026-10-07 leak-vector review found the store
      was plaintext on the gossip layer (whole library, playable
      shrunk maps, watch positions, profiles incl. PIN hashes, and
      since phase 2 the backup read keys, exposed to
      payload-capturing relays or anyone holding the topic string).
      Breaking link-format change: topic domain bumped to v2 (clean
      split from old builds, harvested v1 topics go dark), invite/
      pairing prefixes bumped to `wtch2-`/`wtchp2-` so cross-version
      joins fail loudly with a specific "update that device first"
      message; existing links migrate automatically once every device
      updates (same secret, no re-pairing — release notes must say
      UPDATE EVERY LINKED DEVICE TOGETHER). Also closes the
      write-injection vector (unsealable values are skipped, so
      nothing a topic-holder plants reaches the merge) and the
      plaintext on-disk store snapshots. Forward-only: anything
      captured from the v1 plaintext era stays captured (new wallet =
      new backup line remains the lever)

## Channels (alpha.65–.107): REMOVED 2026-09-27

The whole public-channels feature — Ed25519 channel identities with
`wchn1-…` codes, publicly uploaded signed manifests, gossiped heads,
subscribe-by-code amber channel lists, channel profiles, mobile channel
creation, the QR-shared codes — was taken out (publishing-liability
review; user decision). Private Upload and My W@tch stay; QR sharing
survives on the My W@tch invite. The Terms of Use dropped their
public-channels section (v3). Feature history in
[PLAN-personal-vs-channels.md](PLAN-personal-vs-channels.md)
(historical) and this file's git history.

## Music (shipped from 2026-09-01, v0.1.0-alpha.76 onward)

W@tch plays music, not just video. Albums are the music mirror of TV
shows: album ≈ season, track ≈ episode, so the whole show/season UI
plumbing carries over. Metadata comes from MusicBrainz + the Cover Art
Archive — both free and **keyless**, so music needs no API key at all.
File naming convention (the audio parallel of the Plex/Jellyfin one) in
[NAMING.md](NAMING.md).

- [x] Album wall (alpha.76): audio files named
      `Artist - Album (Year) - NN Track {mbid-…}` fold into one album
      per release, rendered as square cover-art cards (CAA front
      covers) on the home wall and list grids; album page = big cover +
      tracklist; search finds tracks by artist, album, and title
- [x] Inline album player (alpha.78): tracks play right on the album
      page — transport row (shuffle · previous · play/pause · next ·
      favourite heart), seek bar, auto-advance (shuffle does a
      no-repeat pass), and a subtle accent glow pulsing on the cover
      while playing; per-track ⓘ keeps the detail page (download, file
      info) reachable; streaming honours the same cellular and
      pause-downloads gates as video
- [x] Full music editing (alpha.79): Edit details for tracks covers
      artist, album, year, per-track title, description, and artwork
      (album-level fields shared across the album's tracks)
- [x] Artist grouping (alpha.80): an artist with 2+ albums in a list
      folds into one wall card (a cover collage, adaptive to the album
      count since alpha.82) opening an artist page of albums sorted
      by year; compilations become "Various Artists" and always stand
      alone; album folding ignores the per-track artist (alpha.81) so
      hand-renamed compilations share one card
- [x] Music editing, all the way down (alpha.81–.85): track numbers
      and discs are editable (Save renames the file-name identity and
      re-sorts the album), album + year edits merge loose singles into
      one album card, a track's artwork/artist edits live in their own
      per-track row (one track's edit never touches the album cover or
      its siblings), and the album page gets its own editor (artist,
      name, year, description, cover — with an Album-artist credit
      that can replace "Various Artists")
- [x] A real audio player screen (alpha.88): music from Continue
      Watching or a detail page shows artwork + track title/credit +
      seek + skips instead of a black video surface; the album player
      records watch states so tracks reach Continue Watching (with a
      music-note badge), and short tracks (< 15 min, known duration)
      stay out of the row (alpha.89)
- [x] Background music on Android (alpha.86): playback keeps running
      with the screen off — media notification with prev/play/next,
      lock-screen controls, audio focus + unplugged-headphones pause
- [x] Music organize tools (alpha.97): rename any audio file into the
      album convention from inside the app — a "Move into an album"
      section on the track editor, a single-track move dialog with a
      before→after rename preview, and a bulk **Needs sorting** screen
      (unidentified tracks → pick the album once → preview → Apply);
      since alpha.99 removing a track from an album keeps its artwork
      and artist credit, and a standalone track has a first-class
      "Move to album" action right on its detail page
- [x] Playlists (alpha.97–.99): ordered mixes with their own drawer
      section and page — collage cover, Play all / Shuffle,
      drag-to-reorder = play order (order syncs since alpha.98).
      Playlists hold ANYTHING since alpha.98 — movies and episodes
      too, with icons derived from the content — and an any-video
      playlist plays through the full-screen player as a **marathon**
      via Up-next chaining. Adding is a full-screen searchable picker
      since alpha.99, grouped like the wall with tri-state checkboxes
      (a whole artist/album/show/season in one tap), plus
      Add-to-playlist buttons on album, season and show pages
- [x] Album collection editor (alpha.98): "Edit tracks" mode on the
      album page — checkbox rows with drag handles, drag-reorder
      renumbers the whole album 1..N, "Renumber 1..N" closes gaps,
      bulk move-to-album / remove-from-album
- [x] Artist pages with portrait, facts and bio (alpha.101) —
      fully KEYLESS: the release `{mbid-...}` tags
      on the artist's tracks identify the MusicBrainz artist (an
      exact-name search is the collision-safe fallback), the artist
      lookup supplies formed year / area / genres, the artist's
      Wikidata item bridges to the Wikipedia bio extract (CC BY-SA,
      attributed and linked on the page) and the Commons portrait
      (P18). Everything is pulled ONCE per artist into a local cache
      (artist_meta table + portrait file) and rendered offline; the
      page's Refresh action is the only refetch. The originally scoped
      TheAudioDB fanart banner was dropped by decision (2026-09-17):
      it was the only piece needing an API key
- ~~Top-level Video / Music home split~~ — struck by decision
      (2026-09-22): lists already separate video and music in
      practice (Movies / TV Shows / Music land there by default and
      each renders as its own shelf), the drawer's PLAYLISTS section,
      the album wall and artist pages give music its own surfaces,
      and a mode switch would fragment the shared rows (Continue
      Watching, Recently Added, Downloads, Favourites) and mixed
      playlists/marathons that deliberately span both. One wall the
      user curates through list visibility and ordering stays the
      design.

## Batch upload with auto-matching (shipped 2026-09-01/02, v0.1.0-alpha.77/.78/.79)

Getting a large library onto Autonomi correctly named used to mean doing
the naming by hand. Now the app (desktop) and a standalone CLI share one
pipeline that identifies files against the databases and produces
canonical names automatically. CLI docs in [UPLOAD-CLI.md](UPLOAD-CLI.md).

- [x] Upload CLI (in-repo since alpha.76, `cli/`): `prepare` (scan →
      sha256 → dedup ledger → ffprobe classify → Picard-tag / AcoustID /
      MusicBrainz / TMDB match → canonical rename → art fetch →
      manifest + cost estimate), `upload` (zero-prompt, crash-resumable,
      `.watch-list` bundle emit), `ledger` (offline bundle rebuild);
      shared pure-Dart name parser/generator in `packages/watchit_naming`
- [x] In-app batch upload (alpha.77): the same pipeline as a desktop
      screen — Upload → pick files or folders, auto-matching with
      on-screen confirm cards (accept / search / paste id / manual
      details / music↔video toggle / skip), paid from the in-app wallet;
      the content-hash ledger at `~/.watchit-upload/ledger.jsonl` is
      **shared with the CLI**, so either tool's uploads dedup the other's
- [x] Album-at-a-time review (alpha.78): audio files group into albums
      during the scan, one release is discovered per album, and the
      whole album confirms on a single card (per-track placement shown)
      — matching can never split one album across releases
- [x] One upload flow (alpha.79): the separate quality-tier flow merged
      in — QUALITY checkboxes live on the batch review page and tiers
      fold into the version picker; match confirmations run as a
      back/forward carousel with re-decision; unfinished batches raise a
      needs-attention pointer and can be resumed; manual details seed
      the local metadata cache; finished uploads auto-add to the list
      chosen at setup (defaults to Music for mostly-audio batches)
- [x] Upload polish wave (alpha.80–.83): auto-accepted matches show
      their cards (never silent), the Upload doorway is state-aware
      (returns straight to a running batch), every batch gets its own
      work dir so a new batch can never inherit an old one's files, a
      Previous-uploads manager lists earlier batches with
      Review / Dismiss / Delete (Delete optionally *forgets* the
      uploads from the dedup ledger — re-uploading then pays again),
      interrupted batches resume — including a "Finish an interrupted
      upload?" prompt at launch after a crash — fully successful
      batches sweep themselves away, deduped files can re-join the
      library for free, and the preparing page shows a live
      fingerprint-progress / media-info / database-lookup step line
- [x] Datamap imports go through the same match/review flow
      (alpha.84): imported `.datamap` files are name-matched against
      MusicBrainz/TMDB with auto-accept for clean/id matches, the
      review carousel for the rest, and manual details for no-matches;
      target lists default by media type (Music / TV Shows / Movies)
      in both upload and import
- [x] Batch upload on Android (alpha.101 — original-file
      uploads without encode tiers; see "Upload on Android" in the
      Publish section above; iOS deferred)

## Hardware-wallet plan (adopted 2026-10-10; ALL PHASES 0–4 implemented — 0 + 4-now shipped in alpha.113, 1–3 + key policy in alpha.114; hardening/UX wave + zeroize shipped in alpha.115; the real-Trezor e2e PASSED live 2026-10-12 on alpha.119 after the .116–.119 fix releases; open: Ledger)

The 5-phase plan from the 2026-10-10 discussion series (CLAUDE.md has
the full record): make the upload wallet — which is also the backup
identity since the seed-phrase backup — holdable on a Trezor/Ledger.
The separate-backup-phrase alternative was explicitly rejected by
decision (2026-10-10).

- [x] Own Trezor signer + opt-in host-side passphrase entry (alpha.128): `trezor.rs` drops alloy-signer-trezor for W@tch's own thin signer over trezor-client, owning the session + interaction loop. Buys a resumable session (one passphrase per job), the legacy-enum bug gone by construction, and the user ask — a Settings → Wallet switch (OFF by default) to type the Trezor passphrase in the app instead of on the device (firmware `always_on_device` still wins; passphrase memory-only + Zeroizing, never persisted). New protected routes `/trezor/passphrase-mode` + `/trezor/passphrase`; `enter-passphrase` attention action + prompt-card field. Device entry stays default. NOT device-verified (Ella headless) — the user's next real-Trezor run is the proof; the recovery-verify guards + 7 new Rust tests + Dart widget tests back it meanwhile.
- [x] Phase 0 — upload-all batch payments (implemented 2026-10-10,
      shipped in alpha.113; benefits software wallets too): the batch
      uploader restructured encode-everything → ONE pooled
      `/upload/batch` → every chunk of the batch paid in one
      `payForMerkleTree` transaction per ≤256-chunk merkle sub-batch
      via ant-core's public multi-record driver (`upload_records` +
      a Watch-It `UploadAdapter` — the single money seam phase 2
      swaps for an external signer). Payment proofs checkpoint to
      disk (7-day validity): failed stores retry FREE, across app
      restarts too. The review page says "Paid together in N payment
      transaction(s)" up front (the sub-batch honesty item). NO
      carried ant-core patch was needed — at the pinned 0.12.0 the
      driver is public and the external merkle path already splits at
      256 leaves, so the two planned upstream filings are moot.
- [x] Phase 4 (recommended-now piece) — follower backup read keys
      moved from plaintext `backup_follow.json` into the OS keychain
      via the core's new `/backup/followkeys` store (0600-file
      fallback; automatic migration strips the legacy file only after
      the keychain took the keys). The rest of phase 4 is the settled
      key policy below — it rides phase 3.
- [x] Phase 1 — sign-to-derive backup identity (implemented
      2026-10-10, shipped in alpha.114): backup keys now derive from the
      wallet's deterministic (RFC-6979) EIP-191 signature of the
      frozen, versioned `IDENTITY_MESSAGE_V1` (version + epoch lines
      baked into the message), signed twice and compared on every
      derivation (determinism guard — load-bearing once hardware
      signers arrive); `derive_keys_from_signature` is the seam a
      Trezor plugs into (same personal-sign message → same identity,
      whether the 12 words live in the app or in the device).
      BREAKING by design = new backup line: the local
      `backup_state.json` is identity-stamped (a changed identity
      starts a clean line — the first post-upgrade backup re-uploads
      everything once, since the enc key changed), `GET /backup`
      hides a pre-upgrade `last` so followers are never advertised
      keys to an empty line, and restore falls back to the legacy
      raw-key derivation when the new pointer is empty (old backups
      stay restorable from the same 12 words; the restore dialog
      says so). Legacy + v2 derivations pinned by test vectors.
- [x] Phase 2 — the signer seam (implemented 2026-10-10, shipped in
      alpha.114):
      new `signer.rs` `Signer` type (today one variant, the stored
      software key; phase 3 adds Trezor) through which EVERYTHING that
      signs now flows — `payment_wallet()` builds the evmlib wallet
      via `Wallet::new` over a signer-constructed `EthereumWallet`
      (never `new_from_private_key`, which is gone from the tree), and
      that one seam covers every paid call: the client's attached
      wallet (single-file uploads, backup chunk/pointer writes) and
      the phase-0 batch adapter's `pay`/`pay_merkle`. The backup
      identity rides the same type (`identity_signature`/
      `backup_keys`/`backup_keys_legacy` — legacy is `None` for
      signers with no raw key, so a hardware wallet correctly has no
      legacy restore line). DEVIATION from the plan sketch, for the
      better: ant-core's external prepare/finalize machinery is NOT
      needed — evmlib's `Wallet` is just an alloy `EthereumWallet`
      (any `TxSigner`) + network, so wrapping the signer there keeps
      every existing payment path working with no raw key handed to
      ant-core and no reshaped flows. CORRECTION recorded: the
      payment-signer tree is evmlib's alloy 1.x, so phase 3 uses
      alloy-signer-trezor 1.8.x (exists), NOT the 2.4.x noted earlier.
- [x] Phase 3 — Trezor transport + setup ceremony + confirm UI
      (implemented 2026-10-10, shipped in alpha.114; carries the
      settled phase-4 key policy below): new `trezor.rs` over
      alloy-signer-trezor 1.8.3 (evmlib's alloy tree — the TxSigner
      unifies) → trezor-client → rusb, DIRECT USB, no Bridge; every
      device conversation runs on a blocking thread (a signature
      takes as long as the user takes at the button). Setup =
      Settings → Wallet → "Connect a hardware wallet (Trezor)":
      the device signs `IDENTITY_MESSAGE_V1` TWICE (the determinism
      guard, now exercised for real) and the wallet store keeps only
      a public `trezor:v1:<address>:<pointer>:<fingerprint>` marker —
      no key material ever touches the computer. Payments
      (`Signer::payment_wallet`, now async) open a USB session bound
      to the configured address and every transaction waits for a
      physical confirmation; backups re-derive the write keys
      on-device per use (job phase `trezor` → "Confirm on your
      Trezor…"), and the derived pointer must match the configured
      one (wrong device / changed passphrase fails loudly). Routes:
      `GET /wallet/trezor` (probe), `POST /wallet/trezor`
      (ceremony, `share_keys` default true); `GET /wallet` gains
      `kind` + `keys_held`, balances for a hardware wallet query by
      address (evmlib free functions). Linux needs the standard
      Trezor udev rules — the permission error says so. UX note
      held: evmlib approves a U256::MAX token allowance when short,
      so a FIRST payment can be two device confirmations (approve,
      then pay), one thereafter. STILL OPEN: the real-device e2e
      pass (user's desktop — Ella is headless; every device-free leg
      is test-pinned), Ledger (BLE opens Android) later.
- [x] Phase 4 (remainder) — key policy, SETTLED 2026-10-10,
      IMPLEMENTED with phase 3 and shipped in alpha.114
      (zeroize-on-drop followed in alpha.115; the
      whole 2026-10-10 discussion series distilled):
      (1) **paranoid payments are the DEFAULT with a hardware
      wallet** — the master caches no derived backup keys; they
      re-derive per use via one device tap (`IDENTITY_MESSAGE_V1`
      sign). Nothing is lost by this: on a HW wallet unattended
      auto-backup is impossible anyway, since every backup pays and
      every payment needs a physical tap. The pointer ADDRESS is a
      non-secret and stays persisted, so the Backup screen still
      shows last-backup/counter with the device unplugged.
      (2) **"Share backup read keys with linked devices" is a
      separate toggle, DEFAULT ON whenever a My W@tch link exists**:
      the read keys (pointer address + content key — can read the
      backup line, can never spend) live in the sealed My W@tch
      store and in follower keychains (the alpha.113 path), so
      pairing a new device, follower bootstrap and Low-data mode all
      work Trezor-free. Honest copy required: anyone on the My W@tch
      link can read the backups. (3) The opt-out of (2) =
      single-device maximal-paranoid: keys exist only as the
      Trezor-derivable signature, no followers are possible at all,
      and every backup needs the device. (4) Limits, unchanged and
      documented: the write key is never shared or stored anywhere;
      read-keys-at-rest on follower devices is the unavoidable price
      of unattended followers; even paranoid mode has the keys in
      RAM during each backup. Zeroize-on-drop rides along. Daily HW
      UX this lands on: one tap at setup, one per upload batch, one
      per backup — funds are 100% hardware-protected in EVERY mode.
      Build order: phase 3 next, this policy ships with it.
- [x] Hardening + ease-of-use wave (implemented 2026-10-11, shipped
      in alpha.115 — the 2026-10-11 recommendations a–i in full):
      (a) **zeroize** — transient key material (derivation
      intermediates in backup.rs, mnemonic-derived key bytes,
      passphrase-derived file keys, the removed wallet's in-memory
      copy) wipes on drop; long-lived keys the app needs to operate
      stay, by design. (b) **ceremony address confirmation** — the
      Trezor setup is now THREE device confirmations: sign twice,
      then the device SHOWS the wallet address on its own screen
      (raw trezor-client `EthereumGetAddress{show_display}`; the
      alloy wrapper doesn't expose it) — the compromised-host
      wrong-account defense; a mismatch with the USB-reported
      address refuses setup, and the configured view tells the user
      to compare. (c) **Argon2id PIN stretching** — profile PIN +
      recovery-code hashes mint as `a2:1:<m>:<t>:<p>:<salt>:<hash>`
      (8 MiB / t=3, ~100 ms per check), parameters embedded with
      hostile-input ceilings (a synced hash can't demand gigabytes);
      legacy single-SHA-256 hashes still verify and silently upgrade
      on the next successful entry WITHOUT touching the LWW stamp.
      Mixed-fleet note: an old build can't verify a new hash — the
      standing update-together guidance covers it. (d) **passphrase-
      encrypted wallet.key fallback** — when no OS keychain exists,
      Settings → Wallet offers "Protect the wallet file with a
      passphrase" (Argon2id → ChaCha20-Poly1305, file format
      `wenck1:<address>:<salt>:<nonce>:<ct>` — the public address
      rides in the clear so the locked screen shows WHICH wallet
      waits); after a restart the wallet is LOCKED until
      `POST /wallet/unlock` (new routes + `locked`/`protected` on
      `GET /wallet`, `locked` on `GET /backup`; signer errors say
      "unlock it" instead of "no wallet"). Replacing the wallet
      drops the old file's protection with it. (e+g) **allowance
      honesty** — the wallet screen's hardware copy and the batch
      paying phase both say the FIRST payment asks one extra
      confirmation (the one-time U256::MAX allowance approve).
      (f) **udev fix-it helper** — a device error carrying the udev
      hint grows "Show me the fix (USB permissions)" → a dialog with
      the one copyable command installing Trezor's official rules
      (`kTrezorUdevCommand`). (h) **fresh-line notice** — `GET
      /backup` gains `last_is_legacy` (a state file recorded under a
      DIFFERENT identity with ≥1 backup) and the Backup screen shows
      a one-time card: the next backup re-uploads everything once,
      old backups still restore from the same words; clears itself
      after that backup. (i) **live Trezor presence** — the wallet
      setup screen polls the probe every 4 s on desktop and flips
      the hardware door to "Trezor detected — ready to set up."

- [x] Verified payment signing + Trezor attention prompts
      (2026-10-11, shipped in alpha.116; response to the
      first real-device Trezor backup failing at the payment tap
      with evmlib's "journaled transaction does not match this
      wallet, chain, or payment intent" — with an in-memory request
      identical at prepare and validate time, the only journal check
      that can fail is signer RECOVERY, i.e. the device signature
      did not recover to the configured wallet). Payments now sign
      through `VerifiedTrezor` (trezor.rs): a FRESH device session
      per signature (the old signer held one session across the
      whole upload — quoting takes minutes and a stale/re-initialized
      session on a passphrase-capable device can bind a different
      wallet state), a silent address re-check right before every
      tap, and local recovery verification of each signature BEFORE
      evmlib journals it — one automatic fresh-session retry, then a
      precise error naming the address the device actually signed as
      (nothing broadcast, nothing spent). Every step that waits for
      a human at the device (identity signatures, the address
      screen, each payment tap) now publishes on the attention
      beacon (`trezor::attention`, `GET /trezor/activity`), and the
      app pops a plain-language explanation WITH AN AUDIBLE CHIME
      the moment the Trezor lights up (TrezorAttentionService +
      TrezorPromptHost; armed during setup, backups/restores and
      batch uploads). The real-device re-test on alpha.116 failed
      the same way — root-caused and fixed in alpha.118 (next item).

- [x] Trezor mismatch triage + the legacy-signing root cause
      (2026-10-11, shipped in alpha.117 and alpha.118): alpha.117
      moves the attention prompt to a non-modal bottom overlay (a
      dialog's `pop` could land on the prompt and strand the setup
      dialog on "Connecting…"), verifies at the ceremony and every
      backup derive that the identity signature RECOVERS to the
      address the device reports, self-repairs parity/low-s signature
      variants with recovery as the arbiter and, on double failure,
      names what the device signed as versus what it reports now
      (passphrase drift vs device fault), serializes every device
      conversation on one lock (the presence probe used to interleave
      with a ceremony) and makes error messages tap-to-copy.
      Alpha.118 then fixes the actual bug: alloy-signer-trezor 1.8.3
      picks the device request by downcasting to the concrete
      `TxEip1559`, but alloy's wallet filler hands it the
      `TypedTransaction` ENUM, so the downcast misses and it silently
      falls back to a LEGACY EIP-155 signing request — the device
      signed the legacy hash while W@tch and evmlib verified the
      EIP-1559 typed hash, and ecrecover of the mismatched pair gave
      the pseudo-random "signed as" addresses. `concrete_eip1559`
      (trezor.rs) now always extracts the concrete transaction before
      the device signs (unsignable shapes refused before a tap).
      Already fixed upstream in alloy ≥2.0.5; evmlib pins alloy 1.x,
      hence WithAutonomi/evmlib#22. Live-validated 2026-10-12: no
      more "signed as" mismatch — payments reach the chain.

- [x] One passphrase per job + signature memoization (2026-10-12,
      shipped in alpha.119; the no-fork fix for the
      alpha.118 live-test findings: evmlib 0.10.0's hardcoded 5 s
      broadcast timeout wraps `send_transaction`, which with alloy's
      wallet filler INCLUDES signing — a human passphrase + tap can
      never fit, every retry re-prompted, ~15 passphrase entries per
      backup run). (1) Every job (backup, batch upload, single
      upload) opens ONE device session up front
      (`trezor::begin_job_session`, attention action
      `unlock-wallet`): the Trezor caches its passphrase per
      session, so one entry covers the identity derive and every
      payment signature; fresh-session-per-signature survives only
      as the signing retry's fallback (its original motivation — the
      journal mismatch — was really the legacy-enum bug fixed in
      alpha.118). The LIVE pre-tap address re-check stays the guard
      against a degraded/swapped session. (2) The payment
      conversation runs DETACHED and the verified signature is
      memoized by sighash (`trezor::sigcache`): evmlib's timeout
      dropping the future no longer cancels the tap wait, and the
      retry's identical sign request returns the finished signature
      in milliseconds — one tap per payment transaction, inside the
      5 s window by construction (fee drift between attempts changes
      the sighash and just costs one more tap). Filed upstream as
      WithAutonomi/evmlib#21 (make the broadcast timeout
      configurable). LIVE-PROVEN 2026-10-12 on alpha.119: the funded
      Trezor backup completed inside the user's two-device round trip
      (payments landed after a few attempts — the upstream 5 s
      broadcast-timeout class; evmlib#21/#22 remain open).
- [x] Upload path tidy-ups for hardware wallets (alpha.130):
  the batch grants the one-time spending allowance right after the
  Trezor session opens instead of after encryption and quoting; the
  review page blocks an upload the wallet cannot pay for (no ETH for the
  fee; fewer ANT than the estimate, with "Upload anyway") and says how
  many Trezor confirmations are coming; the passphrase is asked once per
  app run (Settings → Wallet switch, on by default) instead of once per
  upload or backup.
- [x] Sign-once batch payments (alpha.129): the
      first live Trezor BATCH payment looped — confirm on the device,
      then asked to confirm again, without end. evmlib's legacy
      `pay_for_merkle_tree` re-estimates gas on every retry of its 5 s
      send, so on Arbitrum each retry is a different transaction and a
      fresh device confirmation (the sighash memoization above only
      joins IDENTICAL transactions). The batch now pays through
      `payjournal.rs` on evmlib's sign-then-broadcast journal: one
      signature with no deadline, the signed bytes saved in the
      checkpoint before the first broadcast, an unconfirmed payment
      reconciled by the next run instead of paid twice. The one-time
      token allowance is granted the same way (also up front for
      Trezor single uploads and backups). Proven on a local chain
      (Anvil) with a signer that takes 7 s per signature, and CONFIRMED
      on a real Trezor 2026-11-09 (test9 build: a batch upload paid and
      stored with no repeated confirmation — which also proves the
      mid-calldata confirmation fix and the own signer on a device).
- [x] A locked, sleeping or unplugged Trezor no longer fails the job
      (alpha.129; from the user's further testing).
      Reproduced on Trezor's firmware emulator: when the device
      auto-locks while a confirmation is on its screen, the firmware
      closes the screen and answers "cancelled" — the upload failed on
      the spot. Now a job tells that apart from the user's own Cancel
      (the device is locked afterwards) and asks again: the device shows
      its PIN pad, the app shows "Unlock your Trezor", and the same
      confirmation comes back. A Trezor that is unplugged — or plugged
      in but not yet unlocked, which keeps it off USB entirely — is
      waited for with a "Reconnect your Trezor" card (Stop waiting ends
      it; ten minutes at most), and a link that fails is retried on a
      fresh handle before a replug is asked for. A replugged device's
      new session is adopted (one more passphrase entry, not one per
      message). The network client no longer talks to the Trezor at
      every connect (that put a PIN or passphrase prompt on the device
      at app start and held the connect up behind it). A batch left on
      its review page until the idle auto-pause no longer fails with
      "network is paused", and a failure decided at the device is not
      re-run automatically. Confirmed on a real Trezor 2026-11-09
      (test10): a sleeping device brought up the "Unlock your Trezor"
      prompt instead of a failed upload; the reconnect card is
      emulator-tested only.
- [x] Device tests on Trezor's firmware emulator (2026-11-09):
      `scripts/trezor-emulator/run.sh` runs seven tests of our signer
      against the real firmware (Safe 5, 2.10.0) — session open on a
      locked device, auto-lock mid-confirmation, idle lock, restart,
      Cancel, a 7 KB batch-sized payment, the setup ceremony. First
      device-level coverage that needs no hardware.

## Network & data control (shipped 2026-09-03→06, v0.1.0-alpha.85–.92)

A measured idle-traffic campaign turned into a full set of data
controls. Background: the x0x gossip agent (My W@tch) has
a substantial idle baseline that is upstream behaviour — W@tch's own
levers (below) are all shipped, and the remaining idle cost is tracked
against the x0x project.

- [x] Adaptive streaming readahead (alpha.85): the fixed ~64 MiB
      prefetch window (which was pulled whole on every start/seek —
      ~98% of measured app data usage) became adaptive: ~4 MiB per
      play/seek, growing with committed viewing to a ~32 MiB cap
- [x] Offline mode (alpha.85): one switch pauses ALL network activity
      — core disconnect + both x0x agents — and persists across
      restart; buffered video keeps playing
- [x] Auto-pause when idle (alpha.85): after N minutes (default 30,
      Off/10/20/30/60) with nothing playing, downloading, or
      uploading, the full pause engages; pressing Play lifts it —
      a manual pause is never auto-resumed
- [x] Data usage screen (alpha.86): per-component up/down counters
      (Autonomi client with an "of which media" line, My W@tch),
      live rate, Since-date period + Reset — persisted
      across restarts
- [x] Live network-stack versions (alpha.90): ant-core / x0x /
      saorsa-core / saorsa-gossip / ant-quic versions baked out of
      Cargo.lock at build time, served by an open `GET /versions`
      route; shown under Settings → About's Version expansion with a
      Copy-versions button for bug reports (moved there in alpha.92)
- [x] Pausing never wedges (alpha.91): x0x agent shutdown is bounded
      at 10 s and no longer blocks the status routes — switching
      My W@tch off (including via auto-pause) stays
      responsive even when the agent hangs disconnecting
- [x] One **Data** page (alpha.92): Settings → Network is just
      Offline mode · Data · Buffer size; the Data page merges the
      usage counters, Auto-pause when idle, the built-in clients —
      Autonomi connection row plus My W@tch on a
      3-way **Off | Wi-Fi | Wi-Fi + mobile** pill — and the mobile
      data policies (Streaming / Downloads pickers)
- [x] Daily buckets/graph, Wi-Fi vs cellular tagging, daily alert
      (2026-09-23, alpha.106; the trio deferred
      from the data-usage plan, all on the existing Data page): the
      native counters also bucket every add into per-local-day history
      (~35 days, survives period Reset) split Wi-Fi vs mobile — the
      app reports the OS transport over `POST /stats/transport` — and
      `/stats` gains a `days` array; the Data page shows a 7-day
      two-tone stacked bar graph under the total card (tap a day to
      re-scope the card + component rows to that day), a
      "Mobile data: ↑ · ↓" line on the total card when any mobile
      bytes exist, and a **Daily data alert** tile (Off default /
      1/2/5/10 GB per day) — alert-only: one quiet snackbar per day
      plus an amber line on the page, nothing is ever paused

## Profiles — family viewing (shipped 2026-09-09, v0.1.0-alpha.93)

Netflix-style profiles for shared/family devices. Profiles are NOT
accounts: the network identity, wallet, lists and downloaded
files stay install-global — a profile scopes only viewing state.

- [x] Silent migration: every existing install becomes a lone "Admin"
      profile; the whole feature stays invisible until a second
      profile is created (Settings → Profiles)
- [x] Profile types at creation: **Kid** (list allow-list is the sole
      content control, downloads hidden entirely, restricted settings)
      or **Adult** (full library + downloads, restricted settings)
- [x] Per-profile viewing state: watch positions/Continue Watching,
      favourites, colour scheme (schema v13: watch states keyed per
      profile; My W@tch sync stays pinned to the Admin profile's)
- [x] "Who's watching?" picker at launch (multi-profile), avatars from
      12 built-in presets or a cropped image, optional auto-login
      profile (the kids'-TV case)
- [x] PINs: optional per profile, salted-hashed, rate-limited; admin
      resets child PINs; admin PIN has a one-time recovery code
      (shown once at set/change, itself stored hashed)
- [x] Guards: admin PIN required to switch away from a kid profile;
      prompt to set an admin PIN when the first profile is created
      (skippable with an explicit warning)
- [x] Non-admin settings scope: Switch profile + Appearance + Buffer
      size + About (minus Clear all data)
- [x] "Who's w@tching?" picker heading in the wordmark's own
      treatment — Anton, bone, blue @ (alpha.94)
- [x] Family export/import (alpha.95): the library-export dialog gains
      an opt-in **Include profiles** checkbox (default off — "Never
      share this bundle") that carries every profile into the bundle:
      kind, avatar, PIN, kid allow-lists (by list title), per-profile
      watch history, and the admin PIN + recovery code as a pair.
      Import offers a "Profiles (N)" checkbox and merges BY NAME with
      the device winning on every conflict (PINs only fill gaps, kid
      allow-lists union, unmatched profiles are created fresh); old
      app versions simply ignore the extra bundle members
- [x] Android TV first cut for the family-TV case (alpha.95) — see
      Phase 4
- [x] Profiles sync over My W@tch (2026-09-27, alpha.108; closes the TV import gap: a TV can't file-import, now
      it never needs to for profiles): every profile rides the sync
      doc's `profiles` section automatically — name/kind, avatar
      (manifest + the existing x0x art transfer, full quality), PIN
      hashes (the admin PIN only ever together with its recovery-code
      hash, as a pair), kid allow-lists as list titles, and EVERY
      profile's own watch points (a kid's Continue Watching follows
      them phone → TV; the admin's keep riding the doc's top-level
      watch section for old builds). Merging is last-writer-wins per
      profile on an edit stamp (schema v18: `updated_ms` + a stable
      cross-device `sync_id`, so renames never duplicate); deleting a
      profile on ANY device deletes it — with its viewing state — on
      every linked device via tombstones, while a strictly newer edit
      still beats a stale deletion. Old builds ignore the section
      entirely. Per-device complement: an admin-gated **"Show on this
      device"** toggle on each profile (Settings → Profiles → profile)
      hides it from "Who's w@tching?" locally without unsyncing it —
      the hide-vs-delete pair; auto-select-at-launch and visibility
      deliberately never sync (per-device choices)
- [ ] TV 10-foot layouts + real-TV-box testing (phase 4)

## Phase 3 — All desktop platforms
- [x] Windows build + packaging → CI-built portable zip, shipped with
      every release since alpha.55 (unsigned: SmartScreen "More info →
      Run anyway"; installer + code signing deferred to beta —
      decision in [PLAN-alpha55.md](PLAN-alpha55.md) §6)
- [x] macOS build and packaging (.dmg) → CI-built **universal dmg**
      (Apple Silicon + Intel, ffmpeg bundled so upload quality tiers
      work), shipped with every release since alpha.92; unsigned —
      right-click → Open, or `xattr -dr com.apple.quarantine` —
      notarization deferred to beta, and still untested on real Mac
      hardware
- [x] Pinned library drawer on wide desktop windows (alpha.94): home
      windows ≥1000 logical px keep the drawer open as a 290px side
      panel beside the wall — the burger (far left) hides/shows it,
      remembered across launches; narrow windows and mobile keep the
      modal drawer
- [x] Linux playback smoothness + stats overlay (alpha.129):
      the vendored media_kit_video no longer lets mpv block Flutter's
      raster thread until each frame's display time
      (BLOCK_FOR_TARGET_TIME=0 + `video-timing-offset` 25 ms), and `I` /
      the top-bar stats button shows mpv's decoder/output drop counters,
      codec, hwdec, fps, cache and bitrate so a jerky desktop can be
      diagnosed in-app. Follow-up the same day after the alpha.129-test1
      field test (still jerky, bucket mark aliased): tapping the card
      copies a full report (rows + app version, Flutter renderer,
      media_kit H/W-vs-S/W path, display refresh, pacing knobs, raw mpv
      properties, Flutter frame timings); `WATCHIT_MPV_*` env knobs A/B
      the pacing without a rebuild; Settings → Graphics compatibility
      mode on Linux swaps Impeller for Skia (runner marker file, or
      `WATCHIT_IMPELLER=0`); the bucket mark feathers its own edges.
      Root cause found and fixed 2026-11-09 (alpha.129): on X11 GTK
      composited its own window surface under every Flutter frame because
      the embedder uploads the frame with an alpha channel — ~80 ms of
      GTK-thread time per painted frame in a maximized 4K HiDPI window
      (9 of 30 video frames/s shown). The vendored plugin now uploads the
      frame opaque (`GL_RGB`), which skips that composite with an
      identical picture: 30 of 30 on the test box.
      `WATCHIT_PRESENT_OPAQUE=0` restores the old path. Confirmed by the
      tester on the default build (test7, nothing set): home screen and
      playback smooth, 23.8 of 23.98 frames/s shown on a film, one
      output drop.
      Open: true display-sync / interpolation needs a dedicated render
      thread reporting swaps at vsync; a zero-copy X11 present (the frame
      still crosses the CPU once each way, ~13 ms at 8 MP) for 60 fps
      video on 4K HiDPI.
- [x] Keyboard map, window polish, hover thumbnails on seek bar
      (2026-09-23, alpha.106): app-owned mpv-style
      desktop keyboard map (space/K, ←→ & J/L ±10s, 0–9 percent-seek,
      ↑↓ volume, M mute, F/Esc fullscreen, S frame-as-artwork, `?` help
      sheet); desktop windows enforce an 800×600 minimum and remember
      size/position/maximized across launches (macOS default aligned to
      1280×720); hovering the desktop seek bar shows a frame thumbnail +
      timestamp — thumbnails for DOWNLOADED files only (a streamed
      source would pay a network prefetch window per hover point, so
      streams get the timestamp bubble alone)
- [x] Shared-list format v1 documented → plain text shipped (alpha.25/.31),
      bundle spec locked ([BUNDLE-FORMAT.md](BUNDLE-FORMAT.md)); import from an
      Autonomi address already works
- v0.3 release + demo video (poster-wall streaming from Autonomi is the headline)

## Phase 4 — Android TV & polish

(The "iOS build + TestFlight" and "My W@tch on iOS (stubbed out
today)" items were removed 2026-09-22 — re-add them when we go for an
iOS version. The v1.0 six-platform goal below still includes iOS.)
- [x] Android TV first cut (alpha.95): `LEANBACK_LAUNCHER` entry + TV
      banner (recomposed after the release into a centred
      bucket-and-wordmark lockup), leanback/touchscreen features marked
      not-required so phone installs are unaffected, and a visible
      accent focus ring + select-activation on every wall card — the
      same APK appears in the TV launcher and the library browses by
      D-pad/remote with the normal UI
- [x] Android TV UX wave (alpha.96 — the first external PR, by
      loviswaternakamoto): TV detection, an overscan safe area (0–10%
      margins, admin-set) framing the app with the focus ring, a
      labelled Library/Search/Settings TV app bar, a remote player
      transport with preview-then-commit timeline seeking, audio and
      caption track menus — local SRT/VTT caption files (≤2 MiB) or
      pasted captions for TVs without a file picker — and an optional
      Grove palette (off by default); plus the two agreed follow-ups:
      video renders **full-bleed** behind the safe area (only the
      controls inset) and the TV-display settings tile is admin-only.
      Details in [ANDROID-TV.md](ANDROID-TV.md)
- [x] Voice search on Android (alpha.97; contributed by
      loviswaternakamoto): a mic button in the Search app bar starts the
      system speech recognizer — no app-side mic permission, the single
      best transcription fills the query and searches immediately,
      cancel keeps the typed text, no-recognizer devices get a
      keyboard-fallback snackbar; Android-only (incl. TV), see
      [ANDROID-TV.md](ANDROID-TV.md)
- [x] 32-bit TV devices install the normal APK (alpha.98): release
      APKs ship dual-ABI (armeabi-v7a + arm64-v8a), covering Fire TV
      Sticks and the Google TV Streamer without a side asset — and
      real-device TV testing now runs on both via the tester group
- [x] TV fixes from real-device testing: the audio seek bar no longer
      traps the D-pad (up/down leave the bar — alpha.98), music
      plays with a single control bar instead of the TV transport
      stacking over the audio player's own (alpha.99), and audio
      seeking works from any focus (alpha.103, issue #11): the
      remote's FF/RW media keys seek ±10 s wherever focus sits —
      including the track list on album and playlist pages — and the
      full-screen audio player opens with the seek bar focused so
      D-pad left/right seek immediately. From the Streamer first-run
      report (alpha.105): the focus outline
      draws outside the focused control and card labels clear the
      cards' own focus ring (highlight no longer clips title text),
      the Continue shelf and browse grid get the TV cell-height bump
      (label bottoms cropped under the 1.15 text scale), and the
      pairing/invite QR dialogs fit small TV viewports whole
      (wider dialog + the QR shrinks to the height it really has,
      floor ~120px — the bottom third of the QR used to crop away).
      From the alpha.104 interface report (alpha.105): Settings, My W@tch, detail pages and the
      pairing dialog open with a VISIBLE starting focus (nothing was
      focused on entry, so screens opened "dark" and the first D-pad
      press hunted in from a screen edge), and dialog text fields no
      longer trap the D-pad (a focused TextField consumed all four
      arrows as caret movement — once focus dropped below the invite
      dialog's Join button it could never get back; vertical arrows
      now leave a field as focus traversal, TV only). From the
      Streamer follow-up (alpha.106): the
      Settings list is fully laid out on TV so the D-pad scrolls past
      WALLET into ABOUT (the run of non-focusable attribution content
      was taller than the lazy list's cache, so the next focusable
      row was never built and scrolling stopped dead — "there is no
      About section"), and Settings → About gains a **Check for
      updates now** row that bypasses the daily throttle and answers
      out loud: up to date / update found / GitHub unreachable. From
      the Google TV Streamer My W@tch report (alpha.106): the My W@tch page scrolls back up on a D-pad — the
      status/activity/device rows above the bottom buttons were not
      focusable, so Up from "Sync now" jumped straight to the app
      bar and the page stuck at the bottom; they are now tappable
      stepping stones (tap = copy for a bug report / refresh) and the
      list is fully laid out on TV like Settings. From the Android TV
      update-check report (alpha.112): when the
      manual check finds a release, the focus ring moves straight onto
      the Update available row (one OK press installs — the row
      appears above the Check-now tile while the result snackbar sits
      at the unreachable bottom of the screen, exactly where "down"
      was hunted), the Check-now tile stays focusable while checking
      (a tap-less tile dropped the TV focus the instant the check
      started), and the startup update snackbar drops its
      D-pad-unreachable Update/View action on TV for text pointing at
      Settings → About
- [x] Software video decoding toggle (alpha.102): a Settings switch
      directly below Buffer size forces
      CPU decoding (mpv `hwdec=no`) for devices where hardware decode
      composites a black picture with working sound — the Nvidia
      Shield (Tegra X1) report; default off. A/B test builds on the
      alpha.101 release page isolate hardware decode vs the Impeller
      renderer while the tester narrows it down
- [x] Impeller opt-out for Tegra devices (alpha.104): the Shield A/B confirmed Impeller as the black-video
      culprit, so MainActivity passes `--enable-impeller=false` to the
      engine at launch — on by default on known Tegra devices (Nvidia
      Shield family), overridable via the new Android-only **Graphics
      compatibility mode** Settings switch beside Software video
      decoding; takes effect on the next app start
- [ ] Android TV rest: 10-foot layout mode, focus polish on the
      remaining screens
- [ ] Chapter markers, playback speed, subtitle handling for streamed items
- [ ] Light theme, poster size options, keyboard-map settings
- [ ] Flatpak + notarized .dmg
- v1.0: all six platforms

## Later / ideas parking lot
- ~~Publish/subscribe community lists on Autonomi (curated
  "channels")~~ — shipped as the public Channels feature (alpha.65),
  then **removed entirely 2026-09-27** with the whole feature
  (publishing-liability review); not planned again in this form. The
  formerly parked channel-directory / multi-owner / comments ideas
  went with it (moot)
- ~~Watch-state + list sync between devices~~ — **shipped** as My W@tch
  (alpha.61/.62, via x0x rather than Autonomi — see the section above)
- Sync while apart / My W@tch mailbox — parked 2026-09-22, un-parked
  2026-10-01 when ant-core 0.11.0 reintroduced Pointers, **re-parked
  2026-10-06** (user decision, with the seed-phrase backup adopted
  instead): the backup covers the all-devices-lost case the mailbox
  never could (mailbox keys derive from the LINK secret, which dies
  with the devices), devices that are ever online together already
  sync free over gossip, and per-device mailbox pointers need a
  funded wallet PER DEVICE — which TVs/phones won't have.
  Consolidation path — share the DERIVED backup read keys (pointer
  address + enc key, never the wallet key) over the already-encrypted
  My W@tch link so linked devices poll the backup head and fold it
  through the existing LWW/tombstone merge — **pulled into the active
  seed-phrase backup plan as phase 2 on 2026-10-06** (user decision,
  motivated by slow moderate-library sync + the online-together
  requirement; see the backup item above). What stays parked here is
  only true per-device mailboxes (every device a writer with its own
  funded wallet). Revisit trigger: a real never-online-together
  catch-up need across multiple funded wallets
- Idle x0x gossip baseline (moved here 2026-09-22; the revisit
  trigger fired 2026-10-03: x0x 0.46.0 shipped the Leaf egress
  byte-shed policy, the idle A/B measured 52 MB/min with shed_normal
  vs 142 stock / 322 on 0.45.0, and **alpha.109 ships shed_normal ON
  by default** (`WATCHIT_X0X_BYTE_POLICY=observe` reverts). Still
  parked: idle traffic remains higher than home-friendly — the deeper
  enforced fix (S1 unicast caps → S3 consume-only Leaves → S4
  enforced shed) is upstream work under x0x tracker #504; re-measure
  at each x0x bump)
- tvOS (Apple TV) layout — Android TV is now in Phase 4
- Trakt scrobbling
- ~~Music lists~~ — **shipped** (alpha.76–.79, see the Music section
  above); photos lists still an idea
- Chromecast / AirPlay output
- Skip-intro detection
