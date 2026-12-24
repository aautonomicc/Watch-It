![W@tch — stream from the Autonomi network. Movies · TV · Music — peer-to-peer, no servers](branding/social-preview.png)

# W@tch

**[Visit the W@tch site →](https://aautonomicc.github.io/watch-site/)**

*Formerly **watch-it** — rebranded 2026-07-31. The repository keeps the name
`Watch-It` (GitHub disallows `@`), as do all technical identifiers.*

A beautiful, cross-platform media player for the **Autonomi network** — one codebase,
six platforms: **Android, Android TV, iPhone (iOS), Linux, Windows, and Mac.**
Movies and TV shows — and, since alpha.76, **music**: albums render as a
square cover-art wall (artwork and track data from MusicBrainz / Cover Art
Archive, no key needed) and play right on the album page with shuffle,
auto-advance, and a favourite heart. **Playlists** (alpha.97+) mix
anything — tracks, movies, whole seasons of episodes — into an ordered
play-through of your own, and an any-video playlist plays end to end as
a marathon.

Think the Plex / Emby experience —
poster-wall library, rich metadata, resume-watching — but **with no server to install**.
W@tch is client-only: your media library is one or more lists of files stored
privately on the decentralized [Autonomi](https://gitlab.com/autonomi/ant-client)
network, streamed on demand or downloaded for offline watching. And since
alpha.55 W@tch **uploads too**: the desktop app's Upload page takes whole
folders of files, matches them against MusicBrainz / TMDB automatically,
encodes video to universally playable quality tiers, and uploads everything
to the network itself, paid from a built-in ANT wallet — no command line
needed. And since
alpha.61 **your devices stay in sync**: link them with **My W@tch** (scan a
QR code) and watch lists, viewing positions, and your own edits and artwork
travel between them automatically — peer-to-peer and end-to-end encrypted,
with no account and no cloud.

![W@tch desktop home screen — pinned library panel with lists and playlists, Continue Watching with resume bars, Recently Added and Movies shelves of poster cards](docs/screenshots/home-linux.jpg)

*The W@tch home screen on desktop: Continue Watching, Recently Added and your
own lists — with your playlists a click away in the library panel — streamed
straight from Autonomi: no key, no account, no server.
(Sample library — the titles are invented and the poster and album artwork is
AI-generated for the screenshots.)*

<p>
  <img src="docs/screenshots/detail-linux.jpg" width="49%" alt="A film's detail page in W@tch — poster, rating, version picker, Resume, Start over and Download buttons, favourite heart" />
  <img src="docs/screenshots/season-linux.jpg" width="49%" alt="A season page in W@tch — season poster, rating, Download remaining button, and the episode list with stills, air dates and descriptions" />
</p>

*Left — a film's detail page: pick between uploads of the same film with the
version picker, resume where you left off or start over, save it for offline with
Download, or heart it into the Favourites row. Right — a season page: every
episode with stills, air dates and descriptions, plus one-tap downloads for the
rest of the season. (As above, the titles shown are invented for the screenshots.)*

<p>
  <img src="docs/screenshots/music-linux.jpg" width="49%" alt="A music list in W@tch — genre filter chips and a grid of square album covers with artist and track counts" />
  <img src="docs/screenshots/album-linux.jpg" width="49%" alt="An album playing in W@tch — cover art, seek bar, transport controls and the track list with the current track highlighted" />
</p>

*Left — a music list: square album covers with genre filters, artist cards and
per-album track counts. Right — an album playing: cover art, seek bar and
transport controls above the track list, with downloaded tracks marked and the
playing track highlighted. (As above, the titles shown are invented for the
screenshots.)*

<p>
  <img src="docs/screenshots/playlist-linux.jpg" width="49%" alt="A playlist in W@tch — collage cover, Play all, Shuffle and Add tracks buttons, a playing track's transport, and drag-to-reorder track rows" />
  <img src="docs/screenshots/needs-sorting-linux.jpg" width="49%" alt="The Needs sorting screen in W@tch — unidentified tracks selected with checkboxes and the Move to album dialog previewing the new file names" />
</p>

*Left — a playlist: your own ordered mix of tracks from any album, with
play-through, shuffle and drag-to-reorder — the order on the page is the play
order. Right — Needs sorting: tracks that arrived without album information
can be selected and moved into an album in one step; W@tch renames the files
for you. (As above, the titles shown are invented for the screenshots.)*

## How it works

1. **Upload from the app — or with the CLI.** On desktop and Android, the
   **Upload** page (Settings → Upload; named *Publish* before 2026-08-27 — renamed
   because uploads are private; nothing is published) puts media on the
   network straight from W@tch: pick files
   or whole folders — a full series, a whole album collection — and the
   app identifies each one against MusicBrainz (music, reviewed one whole
   album at a time) or TMDB (video), renames it to the canonical
   convention, and shows a review page where you confirm the matches,
   choose video quality tiers (High 1080p / Medium 720p / Low 480p,
   encoded to play-everywhere H.264/AAC MP4 by the bundled ffmpeg — or
   keep the original as-is), see a live cost estimate, and pay with the
   app's built-in ANT wallet (create or import it under
   Settings → Wallet; the key lives in the OS keychain — treat it as a
   hot wallet and fund it small). On Android there is no bundled
   ffmpeg and no folder picker — you multi-select files and they upload
   exactly as they are, with no quality-tier step. A
   content-hash ledger remembers every
   finished upload, so re-running a folder never pays for the same file
   twice. Finished uploads land in the library list of your choice ready
   to play, and their `.datamap` files can be saved for safe keeping —
   each one is the key that imports the same title anywhere you run W@tch. The same
   pipeline exists as a standalone command-line tool
   ([docs/UPLOAD-CLI.md](docs/UPLOAD-CLI.md)) sharing the same ledger. Prefer the
   command line? `ant file upload <file>` does the same job (private is the
   default — **don't** use `-p`) and prints the `<file name>.datamap`.
   Either way, uploads are **private** and the datamap *is* the key to the
   content: the encrypted chunks on the network are unreadable noise to
   everyone who doesn't hold it — unlike a *public* upload, whose datamap
   is itself stored on the network where any node operator can find it and
   watch the file. That's why W@tch takes datamaps only, and has no
   public-address entry type. One thing a private upload does **not**
   hide is *that a wallet paid*: every upload is paid with a public
   transaction on Arbitrum from your wallet. How much that transaction
   says about *what* was bought depends on the payment type (this comes
   from reading the network's payment code — evmlib 0.10.0, ant-core
   0.15.0, ant-node 0.24.0 — and has not been tested against the live
   chain). W@tch uploads use **merkle batch payments**: the transaction
   carries no chunk addresses and nothing computable from them (each
   address is mixed with a random salt before it enters the payment
   tree), so even someone holding a copy of the file cannot confirm from
   the chain that your wallet paid for it. The link exists only in the
   payment proof sent with each chunk, which the nodes storing that chunk
   see and pass to their replacements. **Per-chunk payments** — used by
   the `ant` CLI for small files or with `--no-merkle`, and by W@tch's
   small backup payments — are more exposed: each one pays a node close
   to the chunk's address, so someone who already has a public or shared
   file can look up those nodes and search the public payment events for
   one wallet paying them, a statistical match that firms up with every
   extra chunk. (A backup's contents are encrypted under keys only you
   hold, so outsiders have no chunk list to test.) Either way the chunks
   themselves carry no owner or payer, nobody can work backwards from the
   chain to unknown content, and wallet → person is ordinary chain
   analysis (an exchange withdrawal that funded the wallet, for
   instance). This is how the network's payments work, not something
   W@tch can change: fund the upload wallet from a source you are
   comfortable linking to your uploads, keep it for uploads only, and
   use a fresh wallet when you want uploads kept apart from each other.
2. **Lists of media.** Import `.datamap` files into one or more lists; export
   a library as a `.watch-list` bundle (datamaps + artwork) that imports
   anywhere W@tch runs. A datamap grants full access, so treat bundles as
   privately as the content deserves.
3. **Metadata from the name.** From the file name W@tch looks up the same public
   databases the media servers use (TMDB) and fetches artwork, description, and
   category to organize and display the collection as a poster-wall library. Name
   files with the Plex/Jellyfin convention —
   `Title (Year) {imdb-ttXXXXXXX} - [quality].ext` — **before uploading**; see
   [docs/NAMING.md](docs/NAMING.md) (the Upload flow keeps names in this
   convention automatically, re-tagging encoded tiers with their real output
   resolution). Audio files use the parallel music convention
   (`Artist - Album (Year) - NN Track {mbid-…}.flac`) and get their album
   covers and track data from MusicBrainz and the Cover Art Archive —
   both free and keyless, so music metadata needs no setup at all. For home movies and anything TMDB doesn't know, the detail
   page's **Edit details** editor takes your own title, year, description,
   and artwork — from an image file, a picked video frame, or the player's
   "use this frame" button — and those edits travel inside exported bundles.
4. **Stream or download.** Hit play to stream straight from the network, or download
   an item to the device for offline watching. Downloaded items play with the full
   library experience, no connectivity needed.
5. **Link your devices (optional).** The **My W@tch** page (Settings →
   Network) links your own devices into a private sync group: create a link
   on one device, scan the QR code (or paste the invite) on the others. From
   then on watch lists, viewing positions, and your Edit-details changes —
   including custom artwork at full quality — sync automatically in the
   background whenever the devices are online, device-to-device over a
   post-quantum encrypted channel. TMDB posters and descriptions travel
   too, so a device without its own TMDB key still gets the full
   experience. No account, no server, and nothing about the group is
   discoverable on the network; the invite code *is* the key, so share it
   only with your own devices.

No server, no accounts, no telemetry. Everything in W@tch is private:
uploads, lists, and sync are yours and your own devices' only (the one
public trace is the Arbitrum payment behind each upload — see step 1) — the app
has no public publishing surface (a public "Channels" feature existed
alpha.65–.107 and was removed 2026-09-27). There is deliberately **no Plex/Emby/Jellyfin
server compatibility** — Autonomi *is* the backend.

## Status

**Working alpha on Android (incl. Android TV), Linux, Windows, and
macOS** — [the latest release](https://github.com/aautonomicc/Watch-It/releases)
ships a signed APK, a Linux AppImage, a Windows portable zip (since
alpha.55; unzip and run `watchit.exe` — unsigned, so SmartScreen needs
"More info → Run anyway"), and a macOS universal dmg (since alpha.92;
Apple Silicon + Intel, unsigned — right-click → Open). All of them
connect to the live Autonomi network
with an embedded Rust client (no gateway, no sidecar) and stream with
byte-exact seeking and a chunk cache with keep-ahead prefetch. Since
alpha.40 the library is **datamap-first**: entries are created from
`.datamap` files or `.watch-list` bundles, addresses are derived offline,
and every title's data map is on-device from the moment it's imported — so
first plays start fast (no cold network resolve) and nothing about your
library is discoverable on the network. TMDB metadata gives entries artwork, descriptions,
ratings, and categories from their file names, with shows grouped into
big-artwork Show → Season → Episode pages. Releases are keyless by design:
no TMDB key ships in the binaries — add your own free key (create one at
[themoviedb.org](https://www.themoviedb.org/settings/api)) in
Settings → Metadata, or skip it entirely: imported `.watch-list` bundles
carry metadata and posters, so bundle-importing users never need a key. Media lists can be created and
managed in-app; `.datamap` files import via a multi-select picker and
bundles import from a local file. Playback position
is remembered per title: the home screen opens with Continue Watching and
Recently Added rows, detail pages offer Resume / Start over with a Watched
badge, and finishing an episode auto-plays the next one via an Up-next
overlay. Downloads for offline watching shipped in alpha.30/.31: a download
queue with pause/resume that survives restarts and auto-pauses when the
connection drops, download badges on every card (check = downloaded,
progress ring = downloading, count on show/season cards), and offline-aware
playback — browsing always works offline, downloaded titles play locally
with the full library experience, and stream-only titles are gated with a
hint until the network returns. Alpha.32 rounds downloads out with a season
download-all button, a Downloads row on the home wall, queue multi-delete,
and a top-bar download meter. Alpha.33 ships `.watch-list` bundles: lists
export as plain text or as a bundle carrying TMDB metadata, posters,
offline-verified instant-play root maps, and optional watch history, with a
single auto-detecting Import button — see
[docs/BUNDLE-FORMAT.md](docs/BUNDLE-FORMAT.md). The Linux AppImage also
gained a proper taskbar icon. Alpha.34 shipped the keyless releases
described above, a show-level Download All button, home-row customization
(reorder/hide the home wall rows in Settings), and a taller watch-progress
bar on every card. Alpha.35 adds home-page library search: a search icon in
the home app bar (`/` or Ctrl+F on desktop) opens a full-screen
live-as-you-type search over your library — titles, years, and episode
markers like s02e05 — grouped into Shows / Movies / Episodes with the usual
download and watched badges. Alpha.36 gives W@tch its own identity: a
new striped popcorn-bucket logo as the launcher
and taskbar icon on both platforms and as the icon + wordmark lockup in
the app bar; alpha.37 turns the logo stripe and the app accent blue
(#42a5f5). Alpha.38 makes the connection self-healing and downloads
phone-friendly: the app automatically reconnects after a network loss
(cable unplugged, phone sleep/wake) with no restart needed, Android
downloads keep running in the background with a progress notification,
Settings → Network adds Wi-Fi/mobile-data policies (downloads Wi-Fi-only
by default, ask-before-streaming on cellular), and the demo movie's data
map ships inside the app so it starts fast on a fresh install. Alpha.40
removes public XOR addresses entirely in favour of the datamap-first model
above: adding media means importing `.datamap` files or bundles (spec v2 —
raw datamap members named by original filename, so even a hand-made
`zip lib.watch-list *.datamap` imports), the plain-text address list format
is gone, old bundles convert on import, and existing libraries migrate
automatically in a one-time background pass on first launch.
Alpha.42/.43 add library arrangement: an "Auto by type" mode that groups
the wall into virtual Movies / TV Shows lists (removed again after
alpha.66 — it hid custom lists whose entries have no TMDB match), a
left library drawer, and per-list browse pages with genre filter chips. Alpha.44–.47
consolidate importing into a single multi-select "Add to library"
picker that works out what each file is, and fix importing real
`ant file upload` output (shrunk datamaps for files over ~12 MiB) and
the Android file picker's `.bin` rename. Alpha.48 turns the first run
into a full library: 48 verified-public-domain movies and episodes
(10 films, Petticoat Junction season 1, One Step Beyond) are seeded
with their data maps, artwork, and descriptions bundled in the app — a
fresh install shows a complete streamable poster wall, fully offline
metadata, no TMDB key needed — and every entry now shows its file size
and video format. Alpha.49 folds multiple uploads of the same title
into one card with a version picker on the detail page (e.g.
"480p H.264 · 570 MB" vs "1080p H.264 · 5.29 GB"), and alpha.50 puts
the search icon on the far left of the home app bar and the library
drawer button on the far right. Alpha.51 trims the built-in seed
catalog to Night of the Living Dead only (the full catalog moved to the
downloadable bundle above) and adds a Favourites home row via a heart
on detail pages. Alpha.53 makes the AppImage's audio libraries
system-first with a bundled fallback (fixes no-start and silent-audio
reports on several distros), and alpha.54 hides the mouse cursor with
the player controls and holds off the Linux screen lock while playing.
Alpha.55 is the **Publish** release: a built-in ANT wallet (BIP-39
create/import, key in the OS keychain, live balances) and in-app
private uploads with live cost estimates — verified end-to-end on
mainnet — plus the Windows portable zip joining every release from
here on. Alpha.56 grows Publish to multi-file batches for full series,
with quality tiers (High 1080p / Medium 720p / Low 480p H.264+AAC via
bundled ffmpeg, or Original as-is — never upscaled, tiers fold into
the version picker) and adds a desktop update check (at most once a
day, toggle in Settings → About — the app's only phone-home).
Alpha.57 adds **Edit details**: your own title, year, description, and
artwork — from an image file, a picked video frame, or the player's
camera button — for anything TMDB doesn't know, never overwritten by
TMDB and carried along in exported bundles. Alpha.58 extends Edit details
to TV: shows and seasons get their own edit pencil, and editing an
episode edits *that episode* (name, synopsis, artwork) instead of the
series. Alpha.59 fixes Publish for files over ~12 MiB (every
real-length movie — the upload succeeded but the final bookkeeping
step failed; re-publishing the same file on .59+ finishes it free) and
adds a crop/zoom step after picking a poster frame. Alpha.60 adds the
Terms of Use & Disclaimer (first-launch accept, readable later under
Settings → About) and a "Why multiple versions?" explainer on the
Publish quality section. Alpha.61 introduces **My W@tch** device sync
(see How it works step 5): link devices by QR code or invite, and
watch lists and viewing positions sync in the background — synced
entries arrive playable, because the entries' data maps travel too.
It also brings My W@tch to Android (verified desktop ↔ phone on real
hardware). Alpha.62 completes the picture: your Edit-details changes
(titles, years, descriptions, episode names) and custom artwork sync
between linked devices as well — artwork travels at **full quality**,
byte-identical, fetched directly from whichever linked device has it.
Alpha.63 completes keyless sync: full TMDB metadata and posters travel
to linked devices without their own key. Alpha.64 renames Publish to
**Upload** (uploads are private), and alpha.65 shipped public
**Channels** — the feature removed again on 2026-09-27, see the note at
the end of this section. Alpha.66–.68 round the
library out: a list editor that curates
entries in a show → season → episode tree with move/copy between lists,
same-title versions folded into one expandable row, and colour schemes
(dark / light / system). Alpha.69 fixes an Android file-picker crash and adds a
"Why did the app close?" diagnostic page. Alpha.71/.72 move connection status into the library
drawer, add independent on/off switches for the background sync
agents, and make upload batches survive navigating away —
with Try again / Skip / Stop on errors. Alpha.73 surfaces sync problems
honestly (pending data maps, real Sync-now buttons on both sync
screens); alpha.74 consolidates every cellular consumer under one
Settings → Mobile data screen; alpha.75 cuts idle network traffic by an
order of magnitude (x0x 0.40.4 leaf mode, presence beacons stopped).
Alpha.76 opens the **music** era: albums render as a square cover-art
wall with metadata from MusicBrainz and the Cover Art Archive (keyless),
named per the new music convention in [docs/NAMING.md](docs/NAMING.md).
Alpha.77 ships **batch upload with auto-matching** — the upload
pipeline (MusicBrainz/TMDB identification, canonical renames,
content-hash dedup ledger, `.watch-list` bundle output) as a desktop
screen, also available as a standalone CLI
([docs/UPLOAD-CLI.md](docs/UPLOAD-CLI.md)). Alpha.78 reviews music one
whole album at a time (never track by track) and adds the inline album
player — tracks play right on the album page with shuffle,
auto-advance, and a pulsing cover glow. Alpha.79 folds everything into
**one upload flow**: quality tiers live on the batch review page, match
confirmations run as a back/forward carousel, unfinished batches raise
a needs-attention pointer, and finished uploads add themselves to the
list you chose. Alpha.80–.84 polish music and uploading: artist
collage cards and artist pages, editable track numbers, album/year
edits that merge loose tracks into one album, per-track artwork with a
dedicated album editor, resumable interrupted batches (with a
crash-recovery prompt at launch), a Previous-uploads manager, and
`.datamap` imports routed through the same match/review flow.
Alpha.85–.92 put the app on a data diet and finish the audio
experience: adaptive streaming readahead, an Offline mode switch,
auto-pause when idle, a per-component data usage screen, downloads
landing in `W@tch/<List>` folders, Android background music with
lock-screen controls, quality tiers aggregating across every surface
(one card, best downloaded version auto-selected, watch position
following across tiers), branded QR codes on every share surface, a
real audio player screen (artwork + transport instead of a black video
surface), live network-stack versions under Settings → About, and — as
of alpha.92 — a single Settings → Network → **Data** page with 3-way
Off | Wi-Fi | Wi-Fi + mobile pills for the built-in clients.

Alpha.93 brings **profiles** for family devices: Netflix-style viewing
profiles sharing one library and network identity. A "Who's watching?"
picker (with avatars and optional per-profile PINs), Kid profiles
limited to the lists you tick — with downloads and most settings
hidden — an optional auto-selected profile for the kids' TV, and an
admin PIN with a one-time recovery code guarding the controls.
Existing installs are untouched: everything stays exactly as it was
until a second profile is created in Settings → Profiles. Alpha.93
also swaps the seeded demo title: fresh installs now come with
*Big Buck Bunny* (2008) in three quality tiers instead of Night of the
Living Dead (see Bundled catalog below).

Alpha.94 makes wide desktop windows keep the library drawer **pinned
open** as a side panel (the burger, now on the far left, hides and
shows it — remembered across launches) and restyles the profile picker
heading to "Who's w@tching?" in the wordmark's own lettering.
Alpha.95 puts W@tch on **Android TV**: the same APK now appears in the
TV launcher (leanback entry + banner) and the whole wall is drivable
by remote, with a visible focus ring on every card — 10-foot layouts
come later. It also lets profiles travel with the family: a library
export can include the device's profiles (avatars, PINs, kid list
access, per-profile watch history) behind an opt-in checkbox, and
importing merges them by name — the profiles already on the device
always win on a clash. And when the network is unreachable at play
time, the player now says so plainly ("Can't reach the Autonomi
network", with a VPN hint) instead of surfacing a cryptic decoder
error.

Alpha.96 merges the project's **first external contribution** — a full
Android TV UX wave: TV detection, an overscan safe area framing the
app (with the video itself rendering full-bleed behind it — only the
controls stay inside), a labelled TV app bar, a remote player
transport with preview-then-commit timeline seeking, audio and caption
track menus (local SRT/VTT caption files, or paste captions on TVs
with no file picker), and an optional Grove palette — see
[docs/ANDROID-TV.md](docs/ANDROID-TV.md). It also fixes My W@tch
publishing for large libraries (the sync doc always fits the server's
size cap). Alpha.97 cleans up music for real-world libraries:
**organize tools** rename any audio file into the album convention
from inside the app — move a track into an album from its editor, or
sweep every unidentified track at once on the new "Needs sorting"
screen — and **playlists** arrive, with their own section in the
library drawer, a playlist page with Play all / Shuffle and
drag-to-reorder play order, and renames syncing between linked
devices. It also ships contributed Android **voice search** (a mic
button in the search bar — the system recognizer, no app-side mic
permission). Alpha.98 opens playlists to everything: movies and
episodes join tracks, and a playlist holding video plays straight
through the full-screen player as a **marathon**, chaining item to
item. Albums gain an "Edit tracks" collection editor (drag to reorder
= renumber the whole album, bulk move/remove), the My W@tch sync doc
**shards and rotates** so even very large libraries sync whole, and
the release APK goes dual-ABI — Fire TV Sticks and other 32-bit-app
devices now install the normal APK. Alpha.99 rounds off the feedback
from testers: removing a track from an album keeps its artwork and
artist credit, standalone tracks get a first-class "Move to album"
action, adding to a playlist becomes a full-screen searchable picker
with grouped tri-state selection (a whole artist, album, show, or
season in one tap), season and show pages gain Add-to-playlist
buttons, and TV music plays with a single control bar.

Alpha.100 puts a full-screen **existing-album picker** behind every
"Move to album" flow — search the library, browse artist → album, and
the move derives its target from the chosen album's own tracks, so a
moved file always joins the existing album instead of forking a
near-duplicate — and upgrades the whole dependency stack (x0x 0.45.0
network stack, Flutter 3.47.4, and the deferred Rust majors).
Alpha.101 makes the update check a real **self-update** on all four
platforms: the Settings → About "Update available" row now downloads
and applies the update itself — Android hands the APK to the system
installer (same signing key, data kept), a Linux AppImage swaps
itself in place, Windows runs a small helper that swaps the install
folder and relaunches (and the updated exe doesn't re-trip
SmartScreen), and macOS swaps the running app bundle in place (no
Gatekeeper right-click dance) — always user-triggered, with size and
sha256 verified before anything is installed. The same release opens
**uploads on Android**: the Upload door, wallet and batch uploader
now work on phones and TV boxes (files upload exactly as picked — no
encode tiers on devices without ffmpeg). And artists get real
**artist pages**: a portrait,
formed year / country / genres and a Wikipedia bio — fully keyless
via MusicBrainz, Wikidata and Wikimedia Commons, fetched once per
artist into a local cache and shown offline from then on.

Alpha.102 makes joining My W@tch on a TV painless: the setup screen
is grouped by intent ("Setting up your first device?" vs "Already
have a My W@tch?"), and **reverse-QR pairing** lets a device with a
screen but no camera — a TV or desktop — join by *showing* a pairing
code that an already linked phone scans, so nothing is typed on a
remote; the typed invite path keeps a TV-friendly dialog with
case-insensitive codes. The same release
adds a **Software video decoding** toggle for devices where hardware
decode plays sound over a black picture. Alpha.103 rounds off the
loop: the startup "Update available" notification now starts the
in-app update itself where the app can apply it (it used to open the
release page), and TV audio seeking works from any focus — the
remote's fast-forward/rewind keys seek ±10 s wherever focus sits and
the music player opens with its seek bar focused.

**2026-09-27:** the public **Channels** feature (signed shareable media
lists, alpha.65–.107) was removed entirely after a publishing-liability
review — W@tch no longer has any public publishing surface. Private
Upload, My W@tch device sync, the wallet, playlists and profiles are
all unaffected; the Terms of Use were updated (v3) to match.

Alpha.109 **cuts idle background data on My W@tch-linked devices by
roughly 6×**. The release bumps the network stack to x0x 0.46.0 (plus
Autonomi ant-core 0.11.0) and turns on its Leaf egress budget in
`shed_normal` mode by default: once a device's outbound budget is
spent, it stops *relaying* other peers' gossip — while its own sync
documents, artwork transfers and direct messages are never shed by
construction, so My W@tch sync is unaffected. Measured on the same
idle, linked setup (30 × 60 s samples per leg): about **322 MB/min**
combined up+down on alpha.108's x0x 0.45.0, **142 MB/min** on x0x
0.46.0 out of the box, and **52 MB/min** with `shed_normal` — the
mode this release ships. Idle background traffic only exists while My
W@tch is linked and switched on; devices without a link (or with My
W@tch set to Off / paused) were and remain near-silent. It's still
more background data than we want long-term — the deeper enforced fix
is being built upstream (saorsa-labs x0x tracker #504) — but it's a
~6× cut against the previous release and ~11–15× against the x0x
0.41-era builds of mid-September (561–778 MB/min). Field escape
hatch: set `WATCHIT_X0X_BYTE_POLICY=observe` in the app's environment
to revert to the stock observe-only meter.

Alpha.110 ships the **seed-phrase backup**: back up your whole W@tch —
lists and playable entries, watch positions, profiles with their PINs,
custom details and artwork — to the Autonomi network, and restore it
on a fresh install from nothing but the upload wallet's 12-word
recovery phrase. Backups are encrypted end to end under keys derived
offline from the wallet key (nodes see only random bytes at an address
nobody else can derive), stored as a content-addressed object store so
an unchanged library re-backs-up nearly free, and chained so older
backups stay walkable. Restoring is free — no funded wallet, no linked
device — so it covers the all-devices-lost case My W@tch sync can't.
Linked devices get the second half: the backing-up device shares
derived *read-only* keys over My W@tch (never the 12 words or the
wallet key), so a device that was offline while the others synced
catches up straight from the backup, and an optional daily auto-backup
keeps the backup fresh (off by default; a no-change day uploads
nothing). Find it under Settings → WALLET → Backup. The release also
bumps x0x to 0.46.3 (whole-network-restart pub/sub stall fix on the My
W@tch sync path) and updates the Terms of Use to v5 to cover backups —
every user re-accepts on next launch.

Alpha.111 seals the My W@tch link store — **W@tch your wallet**:
everything linked devices share over sync (library and playable
entries, watch positions, profiles with their PIN hashes, custom
details, and since alpha.110 the shared backup read keys) used to
travel signed but readable at the gossip layer; now every store value
is encrypted with ChaCha20-Poly1305 under a key derived from the link
secret before it leaves the device, values that don't open under the
link secret are skipped (so nothing an outsider plants can reach the
merge), and the on-disk sync snapshots are encrypted too. It is a
breaking sync-format change: **update every linked device together** —
a mixed fleet silently stops syncing until all devices are on
alpha.111 (the link itself survives; no re-pairing), and invite/
pairing codes move to `wtch2-`/`wtchp2-` with a clear "update that
device first" message for old codes. The release also bumps x0x to
0.46.5, an upstream security release (authenticated identity-discovery
authority, plus dropping unsigned pub/sub payloads before they reach
the app).

Alpha.112 adds **Low-data mode**: a linked device can keep its My
W@tch in sync *from the shared backup* with the background mesh
switched off entirely — free, lightweight network reads on a slow
cadence instead of tens of megabytes per minute of idle gossip — and
"Sync now" runs one bounded live session behind a dialog that names
the real cost (~100–150 MB). A joining device also bootstraps
backup-first (one bulk fetch instead of trickling a big library
through sync cycles), a one-time nudge suggests auto-backup once
other devices follow yours, a found update on Android TV is now
reachable by D-pad, and the Autonomi client moves to ant-core 0.12.0
(fresher, corroborated pointer reads on the backup path).

Alpha.113 makes multi-file uploads **pay in one go**: every chunk of
a batch pools into a single payment transaction per ~1 GB of chunks
(instead of one or more transactions per file), the review page says
so up front, and payment proofs are kept for seven days so failed
stores — and app restarts — retry without paying again. Follower
devices' backup read keys move from a plaintext file into the OS
keychain, and x0x 0.46.6 makes switching the sync agent off complete
in seconds.

Alpha.114 brings **hardware-wallet support (Trezor)**: on desktop,
connect a Trezor over plain USB (no Bridge software) and the upload
wallet's keys never touch the computer — setup is a short on-device
ceremony, every payment waits for a physical tap on the device, and
backups work because the backup identity now derives from a
deterministic on-device signature (**sign-to-derive**). That
derivation change is breaking by design: every user's first backup
after updating starts a fresh backup line and re-uploads once —
older backups stay restorable from the same 12 words via an
automatic fallback. By default a linked fleet keeps working
Trezor-free day to day: the read-only backup keys (which can never
spend) are shared over the sealed My W@tch link, with honest copy
that link members can read backups — opting out gives a
single-device, maximally paranoid setup.

Alpha.115 hardens the wallet all round: software wallets stored in
the file fallback (no OS keychain) can be **protected with a
passphrase** — Argon2id-stretched, ChaCha20-Poly1305-encrypted, with
a locked screen asking for the passphrase after a restart; the
Trezor setup ceremony gains a third confirmation where the device
shows the wallet address on its *own* screen (so a compromised
computer can't swap accounts unnoticed); profile PINs are stretched
with Argon2id (old PINs upgrade silently on the next correct entry);
transient key material is wiped from memory after use; and Trezor
ease-of-use lands — a copyable one-line fix when Linux USB
permissions bite, live "Trezor detected" feedback, a note that the
first payment asks one extra confirmation, and a one-time heads-up
before the first backup on the new line.

Alpha.116–.119 close the **Trezor payment saga**: the first live
backups failed at the payment tap because the Trezor driver, when
handed a wrapped transaction, silently signed it as a *legacy*
transaction while the app and network checked the modern (EIP-1559)
hash — so the signature recovered to a stranger's address. Alpha.118
always hands the device the concrete transaction, and the releases
around it add the guards that pinned the bug down and stay as
backstops: a fresh device session per signature with local recovery
verification (.116), key↔address checks at setup and every derive,
signature self-repair with a drift-vs-fault diagnosis, a serialized
device lock and tap-to-copy error messages (.117), and plain-language
Trezor prompts with an audible chime whenever the device wants a
tap. Alpha.119 then makes it **one passphrase per job and one tap per
payment** — one device session covers a whole backup or batch, and a
verified signature is remembered so the network client's short
broadcast retry no longer re-prompts — and fixes the Android update
bar naming a version that could no longer be downloaded. A live
two-device test on alpha.119 passed end to end: funded Trezor backup,
low-data follower restore, and a watch point syncing back.

Alpha.120 is the **follower-resilience pass** from that test: a
first-time follow shows live progress (the Backup screen's follower
card and a thin home-screen info bar, "Recovering your library from
the backup — 3 of 12"), a follow that fails before any backup was
ever applied retries in minutes instead of waiting six hours (and
every low-data "Sync now" ends with a follower check), and the
drawer's My W@tch row narrates what is happening — pairing, a sync
burst, a recovery fetch — instead of a bare "syncing…".

Alpha.121 and alpha.122 are dependency passes with no feature
changes. Alpha.121: x0x 0.47.1 (sync-agent shutdown fixes so
relaunching on the same data directory no longer hits "database is
locked"), Flutter 3.47.7 and a wave of pub patch updates. Alpha.122:
x0x 0.48.0 (a transport fix for connections both ends could drop at
once, and dials that are no longer cut short — steadier My W@tch
pairing and sync bursts) and ant-core 0.13.0 (safer pointer reads on
the backup path, shared in-flight chunk fetches), plus a slimmer
Android APK (~14 MB of stale build leftovers no longer ship).

Alpha.123 to alpha.129 in brief. Alpha.123 and .124 are visual: a
larger W@tch lockup in the app bar and a "Powered by the Autonomi
network" credit in the drawer and Settings → About. Alpha.125 to .127
are dependency and fix releases (alpha.126 fixes an Android start-up
hang; alpha.127 adds a security audit to every release build).
Alpha.128 brings **faster streaming** (ant-core 0.15.0 asks likely
holders for a chunk in the same round trip as the lookup) and W@tch's
own Trezor signer with optional passphrase entry in the app.
Alpha.129 is the **Linux playback and Trezor uploads** release:
smooth video in large windows on X11 (GTK no longer redraws the whole
window under every frame), a playback stats card on `I` that copies a
full report, a Graphics compatibility switch on Linux, sharp window
and panel icons, and Trezor batch uploads that sign each payment once
and wait — with an unlock or reconnect prompt — when the device is
asleep, locked or unplugged. The upload review page now waits for the
storage quote before Upload unlocks, and an interrupted upload can be
cancelled from the launch prompt.

Alpha.130 is the **one-confirmation backups** release: a backup is
paid in a single transaction (one confirmation on a Trezor), artwork
is stored in packs so a backup needs far fewer chunks, and a restore
shows the library first and fills the artwork in afterwards. A failed
backup or restore stays on screen as a dialog until it is
acknowledged, and the upload review page checks the wallet's funds
and tells a Trezor user how many confirmations to expect. Alpha.131
updates the My W@tch network layer (x0x 0.50.1) and asks before
leaving offline mode when Play is pressed on a title that is not
downloaded.
Alpha.132 reports a failed automatic backup instead of staying
silent, asks the same offline-mode question before downloads and the
next episode, and moves My W@tch to x0x 0.57.0 with a 3 Mbps upload
cap.
Alpha.133 is the **smooth video on Linux and Windows** release: on
Linux (X11) and Windows the player draws the picture into a window of
its own inside W@tch, which removes a small constant stutter some
machines showed. Up next counts down 5 seconds, and a title opened
while the app is still connecting waits for the connection instead of
reading "Offline".
Alpha.134 moves My W@tch to x0x 0.65.0 (linked devices keep syncing
with alpha.133, no re-pairing), merges a newer backup made by another
device with the same 12 words before backing up, and adds a volume
slider to the music players on desktop.
Alpha.135 is a dependency update with no feature changes: x0x 0.67.2,
ant-core 0.17.0, Flutter 3.50.4 and current Rust and Dart packages
(linked devices keep syncing with alpha.134, no re-pairing).

Docs:

- [docs/VISION.md](docs/VISION.md) — goals, non-goals, target users
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — tech stack decision and app structure
- [docs/NAMING.md](docs/NAMING.md) — file naming convention (Plex/Jellyfin style)
- [docs/UI-DESIGN.md](docs/UI-DESIGN.md) — screens and look-and-feel
- [docs/BUNDLE-FORMAT.md](docs/BUNDLE-FORMAT.md) — `.watch-list` bundle spec v2 (datamap-first)
- [docs/SEED-CATALOG.md](docs/SEED-CATALOG.md) — the built-in public-domain seed catalog
- [docs/UPLOAD-CLI.md](docs/UPLOAD-CLI.md) — the standalone upload CLI (same pipeline as the in-app batch uploader)
- [docs/ROADMAP.md](docs/ROADMAP.md) — phased milestones

## License

W@tch's own source code is available under the **MIT License**
(see [LICENSE](LICENSE)).

The binaries we release (APK, AppImage) are a different matter: they
statically link the Autonomi network's
[self_encryption](https://crates.io/crates/self_encryption) crate, which is
**GPL-3.0**. That makes each released binary a combined work distributed
under the terms of the **GNU General Public License v3** — full text in
[COPYING.GPL-3.0](COPYING.GPL-3.0); the complete corresponding source is
this repository at the release tag. Every other bundled component is under
a permissive license (MIT / Apache-2.0 / BSD / CC0 / OFL) or a
GPLv3-compatible one (libmpv / FFmpeg). The full set of notices ships
inside the app: **Settings → About → Open-source licenses**.

In short: take the *source* under MIT; redistribute the *binaries* under
GPLv3.

One request if you fork: **please rebrand**. The **W@tch** name, wordmark
and bucket logo identify this project's own builds — a fork distributed
under the same name would be mistaken for ours, and we don't answer for
what forks ship.

### Bundled catalog

A fresh install seeds *Big Buck Bunny* (2008) — the Blender
Institute's open-movie short, © 2008 Blender Foundation |
www.bigbuckbunny.org, licensed CC-BY 3.0 — in three quality tiers
(1080p / 720p / 480p H.264) sharing one poster card with a version
picker (see [docs/SEED-CATALOG.md](docs/SEED-CATALOG.md)).
Alpha.48–.50 bundled a 48-title public-domain catalog; alpha.51
trimmed the bundle to *Night of the Living Dead* (1968), and
alpha.93 replaced NOTLD with Big Buck Bunny — installs that
already seeded earlier catalogs keep them. A downloadable
`Public Domain.watch-list`
bundle of that catalog was hosted in this repository until 2026-09-27,
when it was withdrawn as a precaution: the titles were verified public
domain **in the United States**, but copyright terms differ elsewhere —
in much of Europe protection runs for 70 years after the death of the
last author — and distributing the bundle worldwide from here couldn't
honour that distinction. Anyone who already imported it keeps their
library; the media itself lives on the Autonomi network, not in this
repository.
