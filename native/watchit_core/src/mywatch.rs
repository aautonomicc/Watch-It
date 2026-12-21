//! My W@tch device linking (test implementation).
//!
//! Links a user's own devices through an in-process x0x agent
//! (saorsa-gossip over ant-quic, post-quantum, mDNS LAN discovery plus
//! the public bootstrap overlay). The link is a 32-byte secret shared
//! via QR/paste; devices meet in a self-keyed CRDT key-value store on a
//! topic *derived* from that secret (the raw secret never goes on the
//! wire), where each device owns exactly one record — its agent-id key —
//! holding name/platform/library counts/heartbeat time. Merging is the
//! CRDT's, so it is bidirectional and order-free by construction.
//! Every store value is SEALED (ChaCha20-Poly1305 under a key derived
//! from the link secret, slot-bound via AAD — see the store-sealing
//! section) because the store's own layer is signed but not encrypted;
//! values that do not open are skipped, which also keeps injected
//! records out of the merge.
//!
//! Besides the presence records, each device publishes a library sync
//! document and its entries' shrunk data maps under its bound
//! `<agent>/sync` and `<agent>/maps/N` keys (see `publish_sync`); a
//! library too big for one value-capped doc shards its overflow into
//! `<agent>/sync/N` parts (old builds read only the main doc — a safe
//! partial view). The app's `MyWatchSync` service merges the remote
//! documents. User-made
//! artwork syncs at full quality outside the store: the sync doc only
//! carries a manifest (sha256/size), and a device missing the bytes
//! pulls them from the owning device over x0x direct messages while it
//! is online (`fetch_art` / the art_req listener). Built for
//! desktop and Android (the NDK build links against API 24+ for
//! `getifaddrs`); other platforms get the stub at the bottom which
//! reports `supported: false`.

/// Invite string prefix; version-bumped if the format ever changes.
/// v2 marks the store-encryption era: the payload is unchanged (same
/// 32-byte secret), but v2 builds seal every store value and meet on a
/// different topic, so a cross-version join must fail loudly instead
/// of linking into a store that silently never syncs.
pub const INVITE_PREFIX: &str = "wtch2-";

/// The pre-store-encryption invite prefix, recognised only so an old
/// code can be rejected with a specific "update that device first"
/// message instead of the generic invalid-code error.
pub const OLD_INVITE_PREFIX: &str = "wtch1-";

/// Pairing-code prefix (reverse-QR pairing: the UNLINKED device shows
/// this code — an ephemeral x25519 public key + rendezvous nonce — and
/// a linked device with a camera scans it and sends the link secret
/// over, sealed to that key). Version-bumped alongside the invite
/// prefix for the same loud cross-version failure.
pub const PAIR_PREFIX: &str = "wtchp2-";

/// The pre-store-encryption pairing prefix — recognised only to reject.
pub const OLD_PAIR_PREFIX: &str = "wtchp1-";

/// What a cross-version invite or pairing code gets instead of the
/// generic damage error (the one actionable thing the user can do).
const OLD_CODE_ERROR: &str =
    "this code is from an older W@tch — update that device first, then show a fresh code";

/// Everything the routes call, real on desktop, stub elsewhere.
pub use imp::MyWatchStore;

#[cfg(any(
    target_os = "linux",
    target_os = "windows",
    target_os = "macos",
    target_os = "android"
))]
mod imp {
    use std::path::{Path, PathBuf};
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::sync::Arc;
    use std::time::{Duration, SystemTime, UNIX_EPOCH};

    use serde_json::{json, Value};
    use tokio::sync::Mutex;

    use super::{
        INVITE_PREFIX, OLD_CODE_ERROR, OLD_INVITE_PREFIX, OLD_PAIR_PREFIX, PAIR_PREFIX,
    };

    /// Seconds between own-record heartbeats while linked (also bounds
    /// how stale another device's "last heard" can look while online).
    const HEARTBEAT_SECS: u64 = 60;
    /// Seconds between store polls watching for remote-record changes
    /// (drives the persisted last-sync stamp).
    const WATCH_SECS: u64 = 5;
    /// Ceiling for one published KV value; the store's hard cap is
    /// 64 KiB (`MAX_INLINE_SIZE`), this leaves protocol headroom.
    /// Measured on the PLAINTEXT — [`seal_value`]'s fixed 33-byte
    /// overhead rides comfortably inside the same headroom.
    const MAX_VALUE_BYTES: usize = 60_000;
    /// How many `<agent>/sync` document parts a device may publish
    /// (the main `<agent>/sync` doc plus `<agent>/sync/N` overflow
    /// parts). Old builds read only the main doc — a safe partial view,
    /// because the receiving merge is union-based.
    const MAX_SYNC_PARTS: usize = 3;
    /// How many `<agent>/maps/N` part keys a device may publish at most.
    const MAX_MAP_PARTS: usize = 3;
    /// Combined ceiling on sync-doc parts + map parts, bounded by the
    /// store's 256 KiB per-agent byte quota: presence record + 4 value-
    /// capped parts stays under it with margin. Sync parts take
    /// priority; the maps get whatever slots remain (at least one).
    const MAX_CONTENT_PARTS: usize = 4;
    /// Raw bytes per artwork chunk DM. Base64 in a small JSON wrapper
    /// lands around 40 KB — inside the DM envelope cap (x0x's own file
    /// protocol uses 32 KiB chunks the same way).
    const ART_CHUNK_BYTES: usize = 30_000;
    /// Ceiling for one artwork file (matches the app's 10 MB image-pick
    /// cap) — refuses runaway transfers on both ends.
    const MAX_ART_BYTES: u64 = 10 * 1024 * 1024;
    /// Whole-transfer deadline for one artwork fetch. Chunks are pulled
    /// one round trip at a time, so a large poster on a slow link needs
    /// real time.
    const ART_FETCH_TIMEOUT: Duration = Duration::from_secs(120);
    /// How long to wait for one requested chunk before asking again.
    const ART_CHUNK_TIMEOUT: Duration = Duration::from_secs(10);
    /// Requests per chunk before the fetch gives up.
    const ART_CHUNK_RETRIES: u32 = 3;
    /// How long a displayed pairing code stays valid on the receiving
    /// (unlinked) device before it fails "expired". Generous: gossip
    /// convergence on a fresh topic runs ~a minute, and the user still
    /// has to walk over and scan.
    const PAIR_CODE_TTL: Duration = Duration::from_secs(10 * 60);
    /// How long the linked (sending) device keeps republishing the
    /// sealed secret while waiting for the receiver's ack. Live runs
    /// have seen fresh-topic convergence take 3+ minutes, and giving
    /// up early shows a false failure while the receiver still links.
    const PAIR_SEND_WINDOW: Duration = Duration::from_secs(300);
    /// Seconds between sealed-secret republishes (gossip on a fresh
    /// topic drops early messages until the mesh converges — repeating
    /// is what makes the rendezvous reliable).
    const PAIR_RESEND_SECS: u64 = 5;

    fn now_ms() -> u64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis() as u64)
            .unwrap_or(0)
    }

    /// Persisted link config (`<data_dir>/mywatch/link.json`).
    #[derive(Clone)]
    struct LinkConfig {
        device_name: String,
        secret_hex: String,
        created_at_ms: u64,
    }

    /// Persisted mutable state (`<data_dir>/mywatch/state.json`): the
    /// last-sync stamp and the last announced library counts, so a
    /// restarted device republishes real numbers before the app's first
    /// announce.
    #[derive(Clone, Copy, Default)]
    struct PersistedState {
        last_sync_ms: u64,
        lists: u64,
        entries: u64,
    }

    struct Running {
        agent: Arc<x0x::Agent>,
        store: x0x::KvStoreHandle,
        config: LinkConfig,
        cancel: tokio_util::sync::CancellationToken,
        /// A KV snapshot existed on disk before this join — the watcher's
        /// first scan then re-reads old records (history, not a sync) and
        /// must not stamp last-sync. On a fresh join every record arriving
        /// in the first scan IS a sync.
        restored_from_snapshot: bool,
    }

    enum Phase {
        Off,
        /// Link config exists; agent/network still coming up (retrying).
        Starting,
        Ready(Running),
    }

    /// Where a reverse-QR pairing attempt stands. `Failed` is terminal
    /// but kept in the session so the UI can read the reason; any new
    /// pair_* call (or an explicit cancel) sweeps it.
    #[derive(Clone)]
    enum PairState {
        /// Receiving side: code on screen, listening for the secret.
        Waiting,
        /// Receiving side: secret arrived, link is being set up.
        Linking,
        /// Sending side: republishing the sealed secret, awaiting ack.
        Sending,
        /// Sending side: the receiver acknowledged the secret.
        Delivered,
        Failed(String),
    }

    impl PairState {
        fn name(&self) -> &'static str {
            match self {
                PairState::Waiting => "waiting",
                PairState::Linking => "linking",
                PairState::Sending => "sending",
                PairState::Delivered => "delivered",
                PairState::Failed(_) => "failed",
            }
        }
    }

    /// One live (or just-finished) pairing attempt, either side.
    struct PairingSession {
        /// "receive" (unlinked device showing the code) or "send"
        /// (linked device that scanned it).
        role: &'static str,
        /// The `wtchp1-…` code involved (receive: the one on screen).
        code: String,
        state: Arc<std::sync::Mutex<PairState>>,
        cancel: tokio_util::sync::CancellationToken,
    }

    /// State the background task shares with the store (spawned futures
    /// must be 'static, so this rides in an `Arc` instead of `&self`).
    struct Shared {
        /// Wall-clock ms when a *remote* device's record last changed
        /// under us — i.e. the last time we demonstrably synced.
        last_sync_ms: AtomicU64,
        /// Library counts from the app's last announce, echoed by the
        /// heartbeat.
        lists: AtomicU64,
        entries: AtomicU64,
        state_path: Option<PathBuf>,
        /// sha256(hex) → local file path of user artwork this device can
        /// serve to its linked peers (set by the app each sync cycle).
        art_index: std::sync::Mutex<std::collections::HashMap<String, PathBuf>>,
        /// Rotation offset into the entry-map list for publishes whose
        /// maps overflow the store quota: advancing it each such publish
        /// lets every map take a turn instead of the same tail being
        /// dropped forever. In-memory only — a restart just restarts the
        /// rotation, which is harmless.
        map_rot: AtomicU64,
    }

    impl Shared {
        fn save(&self) {
            let Some(path) = &self.state_path else { return };
            if let Some(parent) = path.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            let body = json!({
                "last_sync_ms": self.last_sync_ms.load(Ordering::SeqCst),
                "lists": self.lists.load(Ordering::SeqCst),
                "entries": self.entries.load(Ordering::SeqCst),
            })
            .to_string();
            let _ = std::fs::write(path, body);
        }
    }

    pub struct MyWatchStore {
        dir: Option<PathBuf>,
        /// Marker file whose presence means "switched off in Settings".
        /// Lives BESIDE the mywatch dir (not inside it) so an unlink's
        /// directory wipe cannot flip the switch back on.
        off_path: Option<PathBuf>,
        phase: Mutex<Phase>,
        /// Last startup/sync problem, for the status UI.
        message: std::sync::Mutex<Option<String>>,
        shared: Arc<Shared>,
        /// One artwork fetch at a time — posters are small and the app
        /// requests them sequentially anyway.
        art_fetch: Mutex<()>,
        /// The reverse-QR pairing attempt in flight (either side).
        pairing: Mutex<Option<PairingSession>>,
        /// Throwaway identity dir for the receive-side pairing agent —
        /// deliberately OUTSIDE the mywatch dir so it can never collide
        /// with the main agent's keys, and wiped after every attempt.
        pair_dir: Option<PathBuf>,
    }

    impl MyWatchStore {
        pub fn new(data_dir: Option<&str>) -> Self {
            let data_dir = data_dir.filter(|d| !d.trim().is_empty());
            let dir = data_dir.map(|d| Path::new(d).join("mywatch"));
            let off_path = data_dir.map(|d| Path::new(d).join("mywatch.off"));
            let store = Self {
                shared: Arc::new(Shared {
                    last_sync_ms: AtomicU64::new(0),
                    lists: AtomicU64::new(0),
                    entries: AtomicU64::new(0),
                    state_path: dir.as_ref().map(|d| d.join("state.json")),
                    art_index: std::sync::Mutex::new(Default::default()),
                    map_rot: AtomicU64::new(0),
                }),
                pair_dir: data_dir.map(|d| Path::new(d).join("mywatch-pair")),
                dir,
                off_path,
                phase: Mutex::new(Phase::Off),
                message: std::sync::Mutex::new(None),
                art_fetch: Mutex::new(()),
                pairing: Mutex::new(None),
            };
            let persisted = store.load_state();
            store
                .shared
                .last_sync_ms
                .store(persisted.last_sync_ms, Ordering::SeqCst);
            store.shared.lists.store(persisted.lists, Ordering::SeqCst);
            store.shared.entries.store(persisted.entries, Ordering::SeqCst);
            store
        }

        // ---- persistence ------------------------------------------------

        fn link_path(&self) -> Option<PathBuf> {
            self.dir.as_ref().map(|d| d.join("link.json"))
        }

        fn load_config(&self) -> Option<LinkConfig> {
            let text = std::fs::read_to_string(self.link_path()?).ok()?;
            let v: Value = serde_json::from_str(&text).ok()?;
            let secret_hex = v["secret"].as_str()?.to_string();
            (secret_hex.len() == 64 && hex::decode(&secret_hex).is_ok()).then(
                || LinkConfig {
                    device_name: v["device_name"]
                        .as_str()
                        .unwrap_or("unnamed device")
                        .to_string(),
                    secret_hex,
                    created_at_ms: v["created_at_ms"].as_u64().unwrap_or(0),
                },
            )
        }

        fn save_config(&self, cfg: &LinkConfig) -> Result<(), String> {
            let path = self
                .link_path()
                .ok_or("no data dir available for My W@tch")?;
            if let Some(parent) = path.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            let body = json!({
                "device_name": cfg.device_name,
                "secret": cfg.secret_hex,
                "created_at_ms": cfg.created_at_ms,
            })
            .to_string();
            std::fs::write(&path, body).map_err(|e| format!("link save failed: {e}"))?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                let _ = std::fs::set_permissions(
                    &path,
                    std::fs::Permissions::from_mode(0o600),
                );
            }
            Ok(())
        }

        /// The Settings switch: on unless the marker file exists.
        pub fn enabled(&self) -> bool {
            self.off_path.as_ref().is_none_or(|p| !p.exists())
        }

        fn set_enabled_flag(&self, on: bool) -> Result<(), String> {
            let Some(path) = &self.off_path else {
                return Err("no data dir available for My W@tch".into());
            };
            if on {
                let _ = std::fs::remove_file(path);
                Ok(())
            } else {
                std::fs::write(path, b"")
                    .map_err(|e| format!("could not save the switch: {e}"))
            }
        }

        fn load_state(&self) -> PersistedState {
            let Some(path) = &self.shared.state_path else {
                return PersistedState::default();
            };
            let Ok(text) = std::fs::read_to_string(path) else {
                return PersistedState::default();
            };
            let v: Value = serde_json::from_str(&text).unwrap_or(Value::Null);
            PersistedState {
                last_sync_ms: v["last_sync_ms"].as_u64().unwrap_or(0),
                lists: v["lists"].as_u64().unwrap_or(0),
                entries: v["entries"].as_u64().unwrap_or(0),
            }
        }

        fn set_message(&self, msg: Option<String>) {
            *self.message.lock().unwrap() = msg;
        }

        // ---- link lifecycle ---------------------------------------------

        /// Resume an existing link after process start. Spawned once from
        /// `start()`; a device that was never linked returns immediately.
        pub async fn autostart(&'static self) {
            if !self.enabled() {
                return;
            }
            if let Some(cfg) = self.load_config() {
                self.start_with_config(cfg).await;
            }
        }

        /// The Settings switch. Off stops the x0x agent (all its network
        /// traffic with it) but keeps every link artefact, so on brings
        /// the same link straight back.
        pub async fn set_enabled(&'static self, on: bool) -> Result<Value, String> {
            self.set_enabled_flag(on)?;
            if on {
                tokio::spawn(self.autostart());
            } else {
                // Take a Ready agent out under the lock, but never await
                // its shutdown while holding it: status() (GET /mywatch)
                // blocks on this mutex, and a hung x0x shutdown would
                // wedge it forever. A Starting loop notices the flag on
                // its next pass.
                let taken = {
                    let mut phase = self.phase.lock().await;
                    if matches!(*phase, Phase::Ready(_)) {
                        match std::mem::replace(&mut *phase, Phase::Off) {
                            Phase::Ready(running) => Some(running),
                            _ => None,
                        }
                    } else {
                        None
                    }
                };
                if let Some(running) = taken {
                    running.cancel.cancel();
                    running.store.cancel_sync();
                    crate::x0x_tune::shutdown_agent(&running.agent, "mywatch").await;
                }
                self.set_message(None);
            }
            Ok(json!({ "enabled": on }))
        }

        /// Create a brand-new link on this device and return the invite
        /// other devices join with.
        pub async fn create_link(&'static self, device_name: &str) -> Result<Value, String> {
            self.ensure_unlinked().await?;
            self.cancel_pairing().await;
            let mut secret = [0u8; 32];
            use rand::RngCore;
            rand::thread_rng().fill_bytes(&mut secret);
            let cfg = LinkConfig {
                device_name: clean_name(device_name)?,
                secret_hex: hex::encode(secret),
                created_at_ms: now_ms(),
            };
            self.save_config(&cfg)?;
            // Creating a link is unambiguous intent — flip the Settings
            // switch back on if it was off.
            let _ = self.set_enabled_flag(true);
            let invite = format!("{INVITE_PREFIX}{}", cfg.secret_hex);
            tokio::spawn(self.start_with_config(cfg));
            Ok(json!({ "invite": invite }))
        }

        /// Join a link created elsewhere from its invite string.
        pub async fn join_link(
            &'static self,
            device_name: &str,
            invite: &str,
        ) -> Result<Value, String> {
            self.ensure_unlinked().await?;
            self.cancel_pairing().await;
            let secret_hex = parse_invite(invite)?;
            let cfg = LinkConfig {
                device_name: clean_name(device_name)?,
                secret_hex,
                created_at_ms: now_ms(),
            };
            self.save_config(&cfg)?;
            let _ = self.set_enabled_flag(true);
            tokio::spawn(self.start_with_config(cfg));
            Ok(json!({ "joined": true }))
        }

        /// The invite string for the existing link (QR display, adding a
        /// third device later).
        pub async fn invite(&self) -> Result<Value, String> {
            let cfg = self.load_config().ok_or("this device is not linked")?;
            Ok(json!({ "invite": format!("{INVITE_PREFIX}{}", cfg.secret_hex) }))
        }

        // ---- reverse-QR pairing -----------------------------------------
        //
        // The forward invite QR needs a camera on the JOINING device —
        // useless for TVs and desktops. Reverse pairing flips the roles:
        // the unlinked device (which has a screen) shows a `wtchp1-`
        // code carrying an ephemeral x25519 public key + a rendezvous
        // nonce, and an already-linked device with a camera scans it,
        // seals the existing 32-byte link secret to that key, and
        // publishes the box on a gossip topic derived from the nonce.
        // The unlinked device has been subscribed since it showed the
        // code; it decrypts, acks, and joins the EXISTING link — no new
        // group, no re-joining of other devices. Trust model matches
        // the forward QR: whoever can physically see the screen decides
        // who joins; nothing on the wire reveals the secret.

        /// Unlinked side: mint a pairing code, bring a throwaway agent
        /// up on the rendezvous topic, and wait for a linked device to
        /// send the secret over. Idempotent while an attempt is waiting
        /// (reopening the dialog keeps the same code).
        pub async fn pair_start(&'static self, device_name: &str) -> Result<Value, String> {
            self.ensure_unlinked().await?;
            let device_name = clean_name(device_name)?;
            {
                let pairing = self.pairing.lock().await;
                if let Some(s) = &*pairing {
                    let live = matches!(
                        *s.state.lock().unwrap(),
                        PairState::Waiting | PairState::Linking
                    );
                    if s.role == "receive" && live {
                        return Ok(json!({ "code": s.code.clone() }));
                    }
                }
            }
            self.cancel_pairing().await;
            let esk = x25519_dalek::StaticSecret::random_from_rng(rand::thread_rng());
            let pk = x25519_dalek::PublicKey::from(&esk);
            let mut nonce = [0u8; 16];
            use rand::RngCore;
            rand::thread_rng().fill_bytes(&mut nonce);
            let code = pair_code(pk.as_bytes(), &nonce);
            let state = Arc::new(std::sync::Mutex::new(PairState::Waiting));
            let cancel = tokio_util::sync::CancellationToken::new();
            *self.pairing.lock().await = Some(PairingSession {
                role: "receive",
                code: code.clone(),
                state: Arc::clone(&state),
                cancel: cancel.clone(),
            });
            tokio::spawn(self.pair_receive_task(
                device_name,
                esk,
                hex::encode(nonce),
                state,
                cancel,
            ));
            Ok(json!({ "code": code }))
        }

        /// Linked side: scanned a new device's pairing code — seal the
        /// link secret to its key and start republishing on the
        /// rendezvous topic until the receiver acks (or the window
        /// closes). Returns immediately; progress via [`Self::pair_status`].
        pub async fn pair_send(&'static self, code: &str) -> Result<Value, String> {
            let (rpk, nonce) = parse_pair_code(code)?;
            let cfg = self
                .load_config()
                .ok_or("this device is not linked — only a linked device can send the link over")?;
            let agent = {
                let phase = self.phase.lock().await;
                match &*phase {
                    Phase::Ready(r) => Arc::clone(&r.agent),
                    _ => {
                        return Err("this device's My W@tch connection is still \
                                    starting — try again in a moment"
                            .into())
                    }
                }
            };
            self.cancel_pairing().await;
            let (payload, ct_hash) = seal_secret(&cfg.secret_hex, &rpk)?;
            let state = Arc::new(std::sync::Mutex::new(PairState::Sending));
            let cancel = tokio_util::sync::CancellationToken::new();
            *self.pairing.lock().await = Some(PairingSession {
                role: "send",
                code: code.trim().to_lowercase(),
                state: Arc::clone(&state),
                cancel: cancel.clone(),
            });
            tokio::spawn(pair_send_task(
                agent,
                pair_topic(&hex::encode(nonce)),
                payload,
                ct_hash,
                state,
                cancel,
            ));
            Ok(json!({ "sending": true }))
        }

        /// The pairing attempt in flight (either side), for the UI's
        /// poll: role, code, and where it stands.
        pub async fn pair_status(&self) -> Value {
            let pairing = self.pairing.lock().await;
            match &*pairing {
                None => json!({ "active": false }),
                Some(s) => {
                    let state = s.state.lock().unwrap().clone();
                    json!({
                        "active": true,
                        "role": s.role,
                        "code": s.code,
                        "state": state.name(),
                        "message": match state {
                            PairState::Failed(m) => Value::String(m),
                            _ => Value::Null,
                        },
                    })
                }
            }
        }

        /// Abandon the pairing attempt (either side). Also how the UI
        /// sweeps a finished (delivered/failed) session.
        pub async fn pair_cancel(&self) -> Result<Value, String> {
            self.cancel_pairing().await;
            Ok(json!({ "cancelled": true }))
        }

        /// Take the session out and cancel its task. The receive task
        /// shuts its own throwaway agent down on cancellation.
        async fn cancel_pairing(&self) {
            let taken = self.pairing.lock().await.take();
            if let Some(s) = taken {
                s.cancel.cancel();
            }
        }

        /// The receive half: throwaway agent on the rendezvous topic →
        /// first message that opens under our ephemeral key wins → ack →
        /// join the link with the received secret.
        async fn pair_receive_task(
            &'static self,
            device_name: String,
            esk: x25519_dalek::StaticSecret,
            nonce_hex: String,
            state: Arc<std::sync::Mutex<PairState>>,
            cancel: tokio_util::sync::CancellationToken,
        ) {
            let fail = |msg: String| {
                tracing::warn!("mywatch pairing (receive) failed: {msg}");
                *state.lock().unwrap() = PairState::Failed(msg);
            };
            let Some(dir) = self.pair_dir.clone() else {
                fail("no data dir available for My W@tch".into());
                return;
            };
            let _ = std::fs::remove_dir_all(&dir);
            let agent = match build_pair_agent(&dir).await {
                Ok(a) => a,
                Err(e) => {
                    fail(e);
                    let _ = std::fs::remove_dir_all(&dir);
                    return;
                }
            };
            let secret_hex = {
                let mut sub = match agent.subscribe(&pair_topic(&nonce_hex)).await {
                    Ok(s) => s,
                    Err(e) => {
                        fail(format!("pairing subscribe failed: {e}"));
                        crate::x0x_tune::shutdown_agent(&agent, "mywatch-pair").await;
                        let _ = std::fs::remove_dir_all(&dir);
                        return;
                    }
                };
                let our_pk = x25519_dalek::PublicKey::from(&esk);
                let deadline = tokio::time::Instant::now() + PAIR_CODE_TTL;
                let received = loop {
                    let msg = tokio::select! {
                        _ = cancel.cancelled() => break None,
                        _ = tokio::time::sleep_until(deadline) => {
                            fail("the pairing code expired — show a fresh one".into());
                            break None;
                        }
                        m = sub.recv() => match m {
                            Some(m) => m,
                            None => {
                                fail("the pairing connection closed unexpectedly".into());
                                break None;
                            }
                        },
                    };
                    // Anything on this public-by-construction topic is
                    // stranger input; only a box sealed to OUR ephemeral
                    // key opens.
                    if let Some((secret, ct_hash)) =
                        open_secret(&esk, our_pk.as_bytes(), &msg.payload)
                    {
                        *state.lock().unwrap() = PairState::Linking;
                        // Ack a few times, best effort — repetition is
                        // the delivery strategy on a gossip topic.
                        let ack = json!({ "wtch": "pair_ack", "v": 1, "ct_hash": ct_hash })
                            .to_string()
                            .into_bytes();
                        for i in 0..5 {
                            if i > 0 {
                                tokio::time::sleep(Duration::from_secs(2)).await;
                            }
                            let _ = agent
                                .publish(&pair_topic(&nonce_hex), ack.clone())
                                .await;
                        }
                        break Some(secret);
                    }
                };
                crate::x0x_tune::shutdown_agent(&agent, "mywatch-pair").await;
                let _ = std::fs::remove_dir_all(&dir);
                match received {
                    Some(s) => s,
                    None => return,
                }
            };
            if self.load_config().is_some() {
                // Linked some other way while the code was up — the
                // arriving secret loses; drop the session quietly.
                *self.pairing.lock().await = None;
                return;
            }
            let cfg = LinkConfig {
                device_name,
                secret_hex,
                created_at_ms: now_ms(),
            };
            if let Err(e) = self.save_config(&cfg) {
                fail(e);
                return;
            }
            let _ = self.set_enabled_flag(true);
            *self.pairing.lock().await = None;
            tracing::info!("mywatch pairing: secret received, joining the link");
            tokio::spawn(self.start_with_config(cfg));
        }

        /// Update this device's library summary and republish its record.
        pub async fn announce(&self, lists: u64, entries: u64) -> Result<Value, String> {
            self.shared.lists.store(lists, Ordering::SeqCst);
            self.shared.entries.store(entries, Ordering::SeqCst);
            self.shared.save();
            let phase = self.phase.lock().await;
            if let Phase::Ready(running) = &*phase {
                put_own_record(running, lists, entries).await?;
            }
            Ok(json!({ "announced": true }))
        }

        /// Publish this device's library sync document (lists, entries,
        /// tombstones, watch states — built by the app; a large library
        /// arrives sharded into up to [`MAX_SYNC_PARTS`] value-capped
        /// parts) plus the shrunk data maps for the entries it holds
        /// (collected by the server route from the local map store),
        /// under this device's bound keys `<agent>/sync`,
        /// `<agent>/sync/N` and `<agent>/maps/N`. Old builds read only
        /// `<agent>/sync` — a safe partial view, the merge is union-
        /// based. Maps that do not fit the remaining per-agent byte
        /// quota rotate through later publishes ([`Shared::map_rot`]) —
        /// membership and progress still sync, a dropped map just makes
        /// the entry unplayable remotely until its turn comes.
        pub async fn publish_sync(
            &self,
            docs: Vec<Value>,
            maps: Vec<(String, String)>,
        ) -> Result<Value, String> {
            if docs.is_empty() || docs.len() > MAX_SYNC_PARTS {
                return Err(format!(
                    "expected 1..={MAX_SYNC_PARTS} sync document parts, got {}",
                    docs.len()
                ));
            }
            let mut doc_parts = Vec::with_capacity(docs.len());
            for (i, doc) in docs.iter().enumerate() {
                let bytes = doc.to_string();
                if bytes.len() > MAX_VALUE_BYTES {
                    return Err(format!(
                        "sync document part {i} too large ({} bytes > {MAX_VALUE_BYTES})",
                        bytes.len()
                    ));
                }
                doc_parts.push(bytes);
            }
            let phase = self.phase.lock().await;
            let Phase::Ready(running) = &*phase else {
                return Err(match &*phase {
                    Phase::Off => "this device is not linked".into(),
                    _ => "the link is still starting — try again shortly".to_string(),
                });
            };
            let own = hex::encode(running.agent.agent_id().as_bytes());
            let secret = &running.config.secret_hex;
            for (i, bytes) in doc_parts.iter().enumerate() {
                let key = if i == 0 {
                    format!("{own}/sync")
                } else {
                    format!("{own}/sync/{i}")
                };
                let sealed = seal_value(secret, &key, bytes.as_bytes())?;
                running
                    .store
                    .put(key, sealed, "application/octet-stream".into())
                    .await
                    .map_err(|e| format!("sync publish failed: {e}"))?;
            }
            // A shrinking doc frees stale overflow keys.
            for i in doc_parts.len().max(1)..MAX_SYNC_PARTS {
                let _ = running.store.remove(&format!("{own}/sync/{i}")).await;
            }
            // The maps get whatever value slots the sync parts left
            // over (at least one). When the maps overflow that, the
            // rotation offset lets a different window publish each
            // cycle so every map eventually reaches the other devices.
            let map_parts_cap = (MAX_CONTENT_PARTS - doc_parts.len()).clamp(1, MAX_MAP_PARTS);
            let rot = if maps.is_empty() {
                0
            } else {
                self.shared.map_rot.load(Ordering::SeqCst) as usize % maps.len()
            };
            // Greedy-pack the maps into value-capped parts, starting at
            // the rotation offset and wrapping around.
            let mut parts: Vec<serde_json::Map<String, Value>> = vec![Default::default()];
            let mut part_bytes = 2usize;
            let mut attached = 0usize;
            let mut dropped = 0usize;
            for (addr, b64) in maps[rot..].iter().chain(maps[..rot].iter()) {
                // `"addr":"b64",` — 8 bytes of JSON punctuation.
                let cost = addr.len() + b64.len() + 8;
                if part_bytes + cost > MAX_VALUE_BYTES {
                    if parts.len() >= map_parts_cap {
                        dropped += 1;
                        continue;
                    }
                    parts.push(Default::default());
                    part_bytes = 2;
                }
                part_bytes += cost;
                parts
                    .last_mut()
                    .unwrap()
                    .insert(addr.clone(), Value::String(b64.clone()));
                attached += 1;
            }
            if dropped > 0 {
                // Advance the rotation so the next publish starts where
                // this one left off and the dropped tail gets its turn.
                self.shared
                    .map_rot
                    .fetch_add(attached.max(1) as u64, Ordering::SeqCst);
                tracing::warn!(
                    "mywatch sync: {dropped} entry maps over the store quota wait \
                     for a later publish (rotating)"
                );
            }
            for (i, part) in parts.iter().enumerate() {
                let key = format!("{own}/maps/{i}");
                let sealed =
                    seal_value(secret, &key, Value::Object(part.clone()).to_string().as_bytes())?;
                running
                    .store
                    .put(key, sealed, "application/octet-stream".into())
                    .await
                    .map_err(|e| format!("map publish failed: {e}"))?;
            }
            // A shrinking library frees stale part keys (tombstones do
            // not count against the quota).
            for i in parts.len()..MAX_MAP_PARTS {
                let _ = running.store.remove(&format!("{own}/maps/{i}")).await;
            }
            Ok(json!({ "published": true, "parts": doc_parts.len(), "maps": attached, "dropped": dropped }))
        }

        /// Every *remote* device's sync document and entry maps, for the
        /// app's merge pass. Contains whatever the CRDT last converged
        /// on; an offline device's doc is simply its last published one.
        pub async fn sync_docs(&self) -> Result<Value, String> {
            let phase = self.phase.lock().await;
            let Phase::Ready(running) = &*phase else {
                return Err(match &*phase {
                    Phase::Off => "this device is not linked".into(),
                    _ => "the link is still starting — try again shortly".to_string(),
                });
            };
            let own = hex::encode(running.agent.agent_id().as_bytes());
            let entries = running
                .store
                .keys()
                .await
                .map_err(|e| format!("store read failed: {e}"))?;
            let devices = collect_sync_devices(
                &running.config.secret_hex,
                &own,
                entries.into_iter().map(|e| (e.key, e.value)),
            );
            Ok(json!({
                "agent_id": own,
                "last_sync_ms": self.shared.last_sync_ms.load(Ordering::SeqCst),
                "devices": devices,
            }))
        }

        /// Replace the set of user-artwork files this device serves to
        /// its linked peers (`sha256(hex) → path`). The app refreshes it
        /// whenever its artwork changes; requests for anything else are
        /// refused.
        pub fn set_art_index(&self, files: Vec<(String, PathBuf)>) -> Result<Value, String> {
            let mut idx = self.shared.art_index.lock().unwrap();
            idx.clear();
            for (sha, path) in files {
                let sha = sha.trim().to_lowercase();
                if sha.len() == 64 && hex::decode(&sha).is_ok() {
                    idx.insert(sha, path);
                }
            }
            Ok(json!({ "indexed": idx.len() }))
        }

        /// Pull one artwork file from linked device [`agent_hex`] over
        /// x0x direct messages, one chunk per request (proving link
        /// membership with a tag derived from the invite secret), verify
        /// the whole file's sha256, park it under `<dir>/art/<sha256>`
        /// and return `{path, size}`. The transfer is pull-based on
        /// purpose: firing the chunks as a back-to-back DM stream loses
        /// messages beyond a ~4-message burst (observed live between two
        /// devservers — the sends succeed but only the tail arrives), so
        /// the receiver requests each chunk and retries the ones that go
        /// missing. The owning device must be online; the app checks
        /// presence first.
        pub async fn fetch_art(&self, agent_hex: &str, sha256: &str) -> Result<Value, String> {
            let sha = sha256.trim().to_lowercase();
            if sha.len() != 64 || hex::decode(&sha).is_err() {
                return Err("sha256 must be 64 hex characters".into());
            }
            let mut id = [0u8; 32];
            if hex::decode_to_slice(agent_hex.trim(), &mut id).is_err() {
                return Err("agent id must be 64 hex characters".into());
            }
            let (agent, secret, dir) = {
                let phase = self.phase.lock().await;
                let Phase::Ready(running) = &*phase else {
                    return Err(match &*phase {
                        Phase::Off => "this device is not linked".into(),
                        _ => "the link is still starting — try again shortly".to_string(),
                    });
                };
                (
                    Arc::clone(&running.agent),
                    running.config.secret_hex.clone(),
                    self.dir.clone().ok_or("no data dir")?,
                )
            };
            let _one_at_a_time = self.art_fetch.lock().await;
            let to = x0x::identity::AgentId(id);
            // Subscribe before the first request so no reply can slip
            // past, then make sure a direct path exists.
            let mut rx = agent.subscribe_direct();
            let _ = agent.connect_to_agent(&to).await;
            let auth = art_auth(&secret, &sha);

            use base64::Engine as _;
            let deadline = tokio::time::Instant::now() + ART_FETCH_TIMEOUT;
            let mut out: Vec<u8> = Vec::new();
            let mut next_seq: usize = 0;
            let mut total: Option<usize> = None;
            while total.is_none_or(|t| next_seq < t) {
                let mut attempts = 0;
                'chunk: loop {
                    attempts += 1;
                    let req = json!({
                        "wtch": "art_req",
                        "v": 2,
                        "sha256": sha,
                        "auth": auth,
                        "seq": next_seq,
                    });
                    agent
                        .send_direct(&to, req.to_string().into_bytes())
                        .await
                        .map_err(|e| format!("artwork request failed: {e}"))?;
                    let retry_at = tokio::time::Instant::now() + ART_CHUNK_TIMEOUT;
                    loop {
                        let msg = tokio::select! {
                            _ = tokio::time::sleep_until(deadline) => {
                                return Err("artwork transfer timed out".into());
                            }
                            _ = tokio::time::sleep_until(retry_at) => {
                                if attempts >= ART_CHUNK_RETRIES {
                                    return Err(format!(
                                        "artwork chunk {next_seq} never arrived"
                                    ));
                                }
                                continue 'chunk;
                            }
                            m = rx.recv() => {
                                m.ok_or("the link shut down mid-transfer")?
                            }
                        };
                        if msg.sender != to {
                            continue;
                        }
                        let Ok(v) = serde_json::from_slice::<Value>(&msg.payload) else {
                            continue;
                        };
                        if v["sha256"].as_str() != Some(sha.as_str()) {
                            continue;
                        }
                        match v["wtch"].as_str() {
                            Some("art_err") => {
                                let e = v["error"].as_str().unwrap_or("remote error");
                                return Err(format!("the other device refused: {e}"));
                            }
                            Some("art_chunk") => {
                                // A retried request can produce a duplicate
                                // reply; anything but the chunk we are
                                // waiting for is stale — drop it.
                                if v["seq"].as_u64() != Some(next_seq as u64) {
                                    continue;
                                }
                                let Some(data) = v["data"].as_str() else { continue };
                                let raw = base64::engine::general_purpose::STANDARD
                                    .decode(data)
                                    .map_err(|_| "artwork chunk was not valid base64")?;
                                let t = v["total"].as_u64().unwrap_or(0) as usize;
                                if t == 0 || total.is_some_and(|known| known != t) {
                                    return Err(
                                        "artwork chunk carried a bad chunk count".into()
                                    );
                                }
                                total = Some(t);
                                out.extend_from_slice(&raw);
                                if out.len() as u64 > MAX_ART_BYTES {
                                    return Err("artwork exceeds the 10 MB limit".into());
                                }
                                next_seq += 1;
                                break 'chunk;
                            }
                            _ => continue,
                        }
                    }
                }
            }
            let bytes = out;
            if sha256_hex(&bytes) != sha {
                return Err("artwork failed its integrity check".into());
            }
            let art_dir = dir.join("art");
            std::fs::create_dir_all(&art_dir)
                .map_err(|e| format!("artwork dir create failed: {e}"))?;
            let path = art_dir.join(&sha);
            std::fs::write(&path, &bytes)
                .map_err(|e| format!("artwork save failed: {e}"))?;
            Ok(json!({
                "path": path.to_string_lossy(),
                "size": bytes.len(),
            }))
        }

        /// Tear the link down on this device: stop the agent and delete
        /// every mywatch artefact (secret, identity, KV snapshots). Other
        /// devices keep the link; this device's stale record ages out on
        /// their screens.
        pub async fn unlink(&self) -> Result<Value, String> {
            // A pairing attempt in flight (a send session, typically)
            // makes no sense once the link goes.
            self.cancel_pairing().await;
            // Same rule as set_enabled: take the agent out under the
            // lock, shut it down after — a hung shutdown must not wedge
            // the status routes on this mutex.
            let taken = {
                let mut phase = self.phase.lock().await;
                match std::mem::replace(&mut *phase, Phase::Off) {
                    Phase::Ready(running) => Some(running),
                    _ => None,
                }
            };
            if let Some(running) = taken {
                running.cancel.cancel();
                running.store.cancel_sync();
                crate::x0x_tune::shutdown_agent(&running.agent, "mywatch").await;
            }
            if let Some(dir) = &self.dir {
                let _ = std::fs::remove_dir_all(dir);
            }
            self.shared.last_sync_ms.store(0, Ordering::SeqCst);
            self.set_message(None);
            Ok(json!({ "unlinked": true }))
        }

        async fn ensure_unlinked(&self) -> Result<(), String> {
            if self.load_config().is_some() {
                return Err("this device is already linked — unlink first".into());
            }
            if self.dir.is_none() {
                return Err("no data dir available for My W@tch".into());
            }
            Ok(())
        }

        /// Bring the agent up for `cfg`, retrying with backoff until it
        /// sticks or the link is removed underneath us.
        async fn start_with_config(&'static self, cfg: LinkConfig) {
            {
                let mut phase = self.phase.lock().await;
                if matches!(*phase, Phase::Starting | Phase::Ready(_)) {
                    return;
                }
                *phase = Phase::Starting;
            }
            let mut backoff = Duration::from_secs(2);
            loop {
                if self.load_config().is_none() || !self.enabled() {
                    // Unlinked (or switched off) while we were starting.
                    let mut phase = self.phase.lock().await;
                    if matches!(*phase, Phase::Starting) {
                        *phase = Phase::Off;
                    }
                    return;
                }
                match self.bring_up(&cfg).await {
                    Ok(running) => {
                        if !self.enabled() {
                            // Switched off while the agent was coming up.
                            running.cancel.cancel();
                            running.store.cancel_sync();
                            crate::x0x_tune::shutdown_agent(&running.agent, "mywatch")
                                .await;
                            *self.phase.lock().await = Phase::Off;
                            return;
                        }
                        self.spawn_tasks(&running);
                        let lists = self.shared.lists.load(Ordering::SeqCst);
                        let entries = self.shared.entries.load(Ordering::SeqCst);
                        if let Err(e) = put_own_record(&running, lists, entries).await {
                            tracing::warn!("mywatch first record put failed: {e}");
                        }
                        self.set_message(None);
                        *self.phase.lock().await = Phase::Ready(running);
                        tracing::info!("mywatch link up");
                        return;
                    }
                    Err(e) => {
                        tracing::warn!("mywatch start failed (will retry): {e}");
                        self.set_message(Some(e));
                        tokio::time::sleep(backoff).await;
                        backoff = (backoff * 2).min(Duration::from_secs(60));
                    }
                }
            }
        }

        async fn bring_up(&self, cfg: &LinkConfig) -> Result<Running, String> {
            let dir = self.dir.clone().ok_or("no data dir")?;
            let _ = std::fs::create_dir_all(&dir);
            // Every path is pinned inside our own dir: two instances on
            // one host (or the devserver next to the app) must not share
            // ~/.x0x machine keys or peer caches.
            let agent = x0x::Agent::builder()
                .with_machine_key(dir.join("machine.key"))
                .with_agent_key_path(dir.join("agent.key"))
                .with_identity_dir(&dir)
                .with_peer_cache_dir(dir.join("peers"))
                // Keep the contact store (trust levels of linked devices)
                // inside the link's own directory. The x0x default is
                // ~/.x0x/contacts.json, shared by every agent of the user.
                .with_contact_store_path(dir.join("contacts.json"))
                .with_network_config(crate::x0x_tune::network_config())
                .with_gossip_config(crate::x0x_tune::gossip_config("mywatch"))
                .build()
                .await
                .map_err(|e| format!("agent build failed: {e}"))?;
            agent
                .join_network()
                .await
                .map_err(|e| format!("network join failed: {e}"))?;
            crate::x0x_tune::quiet_agent(&agent, "mywatch").await;
            let agent = Arc::new(agent);
            // Meter this agent's UDP wire bytes for the Data usage
            // screen; the sampler exits when the agent is dropped.
            crate::datausage::spawn_x0x_sampler(
                crate::datausage::Component::MyWatch,
                Arc::downgrade(&agent),
            );
            let restored_from_snapshot = std::fs::read_dir(&dir)
                .map(|entries| {
                    entries.flatten().any(|e| {
                        e.path().extension().is_some_and(|ext| ext == "bin")
                    })
                })
                .unwrap_or(false);
            let store = agent
                .join_self_keyed_kv_store_persistent(&topic_for(&cfg.secret_hex), &dir)
                .await
                .map_err(|e| format!("sync store join failed: {e}"))?;
            Ok(Running {
                agent,
                store,
                config: cfg.clone(),
                cancel: tokio_util::sync::CancellationToken::new(),
                restored_from_snapshot,
            })
        }

        /// Heartbeat + remote-change watcher, one task. Holds no lock on
        /// the phase mutex — it talks to a cloned store handle and dies
        /// via the cancellation token on unlink.
        fn spawn_tasks(&self, running: &Running) {
            let cancel = running.cancel.clone();
            let store = running.store.clone();
            let shared = Arc::clone(&self.shared);
            let own_key = hex::encode(running.agent.agent_id().as_bytes());
            let device_name = running.config.device_name.clone();
            let secret_hex = running.config.secret_hex.clone();
            let restored = running.restored_from_snapshot;
            let trust_agent = Arc::clone(&running.agent);
            tokio::spawn(async move {
                let mut trusted: std::collections::HashSet<String> =
                    std::collections::HashSet::new();
                let mut seen: std::collections::HashMap<String, String> =
                    std::collections::HashMap::new();
                let mut first_scan = restored;
                let mut ticks: u64 = 0;
                loop {
                    tokio::select! {
                        _ = cancel.cancelled() => return,
                        _ = tokio::time::sleep(Duration::from_secs(WATCH_SECS)) => {}
                    }
                    // Heartbeat: republish our record so other devices see
                    // a fresh "last heard" while we are running.
                    ticks += WATCH_SECS;
                    if ticks >= HEARTBEAT_SECS {
                        ticks = 0;
                        let record = record_json(
                            &device_name,
                            shared.lists.load(Ordering::SeqCst),
                            shared.entries.load(Ordering::SeqCst),
                        );
                        match seal_value(&secret_hex, &own_key, record.as_bytes()) {
                            Ok(sealed) => {
                                if let Err(e) = store
                                    .put(
                                        own_key.clone(),
                                        sealed,
                                        "application/octet-stream".into(),
                                    )
                                    .await
                                {
                                    tracing::debug!("mywatch heartbeat put failed: {e}");
                                }
                            }
                            Err(e) => tracing::debug!("mywatch heartbeat seal failed: {e}"),
                        }
                    }
                    // Watch: any remote record new/changed => we synced.
                    // Keys under our own prefix (`<own>/sync`, `<own>/maps/N`)
                    // are our publishes, not evidence of a sync.
                    let Ok(entries) = store.keys().await else { continue };
                    let mut changed = false;
                    for entry in entries {
                        if entry.key.starts_with(&own_key) {
                            continue;
                        }
                        if !entry.key.contains('/') && !trusted.contains(&entry.key) {
                            trust_linked_device(
                                &trust_agent,
                                &secret_hex,
                                &entry.key,
                                &entry.value,
                                &mut trusted,
                            )
                            .await;
                        }
                        if seen.get(&entry.key) != Some(&entry.content_hash) {
                            seen.insert(entry.key.clone(), entry.content_hash.clone());
                            changed = true;
                        }
                    }
                    // The very first scan after a restart re-reads records
                    // from the local snapshot — that is history, not a sync.
                    if changed && !first_scan {
                        shared.last_sync_ms.store(now_ms(), Ordering::SeqCst);
                        shared.save();
                    }
                    first_scan = false;
                }
            });
            // Artwork server: answer linked peers' art_req DMs, one
            // chunk per request (the receiver pulls and retries — see
            // fetch_art). Requests must carry the membership tag derived
            // from the invite secret — a stranger who somehow learns our
            // agent-id still gets nothing.
            let cancel = running.cancel.clone();
            let agent = Arc::clone(&running.agent);
            let shared = Arc::clone(&self.shared);
            let secret = running.config.secret_hex.clone();
            tokio::spawn(async move {
                let mut rx = agent.subscribe_direct();
                loop {
                    let msg = tokio::select! {
                        _ = cancel.cancelled() => return,
                        m = rx.recv() => match m {
                            Some(m) => m,
                            None => return,
                        },
                    };
                    let Ok(v) = serde_json::from_slice::<Value>(&msg.payload) else {
                        continue;
                    };
                    if v["wtch"].as_str() != Some("art_req") {
                        continue;
                    }
                    let (Some(sha), Some(auth)) = (v["sha256"].as_str(), v["auth"].as_str())
                    else {
                        continue;
                    };
                    if auth != art_auth(&secret, sha) {
                        tracing::debug!("mywatch art: request with a bad link tag ignored");
                        continue;
                    }
                    let seq = v["seq"].as_u64().unwrap_or(0) as usize;
                    let path = shared.art_index.lock().unwrap().get(sha).cloned();
                    if let Err(e) = serve_art(&agent, &msg.sender, sha, seq, path).await {
                        tracing::warn!("mywatch art: serve failed: {e}");
                    }
                }
            });
        }

        // ---- status -----------------------------------------------------

        pub async fn status(&self) -> Value {
            let cfg = self.load_config();
            let enabled = self.enabled();
            let phase = self.phase.lock().await;
            let (state, running) = match &*phase {
                // A linked-but-Off device is normally about to start —
                // unless the Settings switch is off, when Off is final.
                Phase::Off => (
                    if cfg.is_some() && enabled { "starting" } else { "off" },
                    None,
                ),
                Phase::Starting => ("starting", None),
                Phase::Ready(r) => ("ready", Some(r)),
            };
            let mut devices = Vec::new();
            let mut own_id = String::new();
            if let Some(running) = running {
                own_id = hex::encode(running.agent.agent_id().as_bytes());
                let online: std::collections::HashSet<String> = running
                    .agent
                    .presence()
                    .await
                    .unwrap_or_default()
                    .iter()
                    .map(|a| hex::encode(a.as_bytes()))
                    .collect();
                if let Ok(entries) = running.store.keys().await {
                    for entry in entries {
                        // Presence records are the bare agent-id keys;
                        // `<agent>/sync` and `<agent>/maps/N` are the
                        // sync payloads, not devices.
                        if entry.key.contains('/') {
                            continue;
                        }
                        // A record that does not open under the link
                        // key is not a device — an injector without
                        // the secret never gets a tile.
                        let Some(plain) = open_value(
                            &running.config.secret_hex,
                            &entry.key,
                            &entry.value,
                        ) else {
                            tracing::debug!(
                                "mywatch: unreadable device record {} skipped",
                                entry.key
                            );
                            continue;
                        };
                        let v: Value =
                            serde_json::from_slice(&plain).unwrap_or(Value::Null);
                        let is_self = entry.key == own_id;
                        let updated_at_ms = v["updated_at_ms"].as_u64().unwrap_or(0);
                        // A fresh store heartbeat (60s cadence) marks a
                        // device online — presence beacons alone would
                        // miss every peer since quiet_agent stopped our
                        // broadcasts (and they under-reported before).
                        let now_ms = SystemTime::now()
                            .duration_since(UNIX_EPOCH)
                            .map(|d| d.as_millis() as u64)
                            .unwrap_or(0);
                        let heartbeat_fresh =
                            now_ms.saturating_sub(updated_at_ms) < 3 * 60 * 1000;
                        devices.push(json!({
                            "agent_id": entry.key,
                            "self": is_self,
                            "name": v["name"].as_str().unwrap_or("unknown device"),
                            "platform": v["platform"].as_str().unwrap_or("?"),
                            "lists": v["lists"].as_u64().unwrap_or(0),
                            "entries": v["entries"].as_u64().unwrap_or(0),
                            "updated_at_ms": updated_at_ms,
                            "online": is_self
                                || heartbeat_fresh
                                || online.contains(&entry.key),
                        }));
                    }
                }
            }
            json!({
                "supported": true,
                "enabled": enabled,
                "linked": cfg.is_some(),
                "state": state,
                "message": *self.message.lock().unwrap(),
                "device_name": cfg.as_ref().map(|c| c.device_name.clone()),
                "linked_since_ms": cfg.as_ref().map(|c| c.created_at_ms),
                "agent_id": own_id,
                "last_sync_ms": self.shared.last_sync_ms.load(Ordering::SeqCst),
                "devices": devices,
                // "leaf" on every healthy client (x0x 0.40.4 default);
                // "full" would mean this agent relays overlay traffic.
                "gossip_mode": running.and_then(|r| crate::x0x_tune::gossip_mode(&r.agent)),
                // x0x 0.46.0 per-topic egress meters + Leaf byte-budget
                // diagnostics (the embedded equivalent of x0xd's
                // GET /diagnostics/gossip) — attribution for the idle
                // bandwidth work; null on a non-ready agent.
                "gossip_egress": running.and_then(|r| r.agent.gossip_egress_diagnostics()),
            })
        }
    }

    fn clean_name(name: &str) -> Result<String, String> {
        let name = name.trim();
        if name.is_empty() {
            return Err("device name is required".into());
        }
        Ok(name.chars().take(48).collect())
    }

    fn parse_invite(invite: &str) -> Result<String, String> {
        // Case never carries meaning in an invite (prefix + hex), and TV
        // remote keyboards capitalize freely — accept any casing.
        let lower = invite.trim().to_lowercase();
        if lower.starts_with(OLD_INVITE_PREFIX) {
            return Err(OLD_CODE_ERROR.into());
        }
        let hex_part = lower
            .strip_prefix(INVITE_PREFIX)
            .ok_or("not a My W@tch invite code")?;
        if hex_part.len() != 64 || hex::decode(hex_part).is_err() {
            return Err("invite code is damaged (wrong length or characters)".into());
        }
        Ok(hex_part.to_string())
    }

    /// Mark a linked device as a Trusted x0x contact.
    ///
    /// Since x0x 0.64 (the two-phase DM gate, #2470/#2496) a direct
    /// message from an agent that is not a Trusted contact and has no
    /// verified owner certificate is dropped inside x0x before any
    /// subscriber sees it. W@tch devices have no owner identity, so
    /// without this the artwork transfer between linked devices gets no
    /// answer. The evidence is the device's own record in the link
    /// store: it opens only under the link secret (the store key is the
    /// AEAD's associated data), so only a holder of the invite can have
    /// written it. Trust lives in the link's own contacts file and goes
    /// with it on unlink.
    async fn trust_linked_device(
        agent: &x0x::Agent,
        secret_hex: &str,
        key: &str,
        value: &[u8],
        trusted: &mut std::collections::HashSet<String>,
    ) {
        let mut id = [0u8; 32];
        if hex::decode_to_slice(key, &mut id).is_err() {
            return;
        }
        if open_value(secret_hex, key, value).is_none() {
            return;
        }
        let id = x0x::identity::AgentId(id);
        let mut contacts = agent.contacts().write().await;
        let already = contacts
            .get(&id)
            .is_some_and(|c| c.trust_level == x0x::contacts::TrustLevel::Trusted);
        if !already {
            contacts.set_trust(&id, x0x::contacts::TrustLevel::Trusted);
            tracing::info!("mywatch: linked device {} marked trusted", &key[..8]);
        }
        trusted.insert(key.to_string());
    }

    /// Membership tag for an artwork request: proves the requester holds
    /// the link's invite secret without putting the secret on the wire.
    /// Domain-separated from [`topic_for`], and bound to the requested
    /// hash so tags cannot be replayed for other files.
    fn art_auth(secret_hex: &str, sha256: &str) -> String {
        let mut hasher = blake3::Hasher::new();
        hasher.update(b"watchit mywatch v1 art");
        hasher.update(secret_hex.as_bytes());
        hasher.update(sha256.as_bytes());
        hasher.finalize().to_hex().to_string()
    }

    fn sha256_hex(bytes: &[u8]) -> String {
        use sha2::Digest;
        hex::encode(sha2::Sha256::digest(bytes))
    }

    /// Answer one pull request with exactly one chunk DM (the file is
    /// re-read and re-hashed per request so a file replaced on disk
    /// mid-transfer can never ship under the old name — the requester's
    /// final whole-file hash check backstops the cross-chunk case).
    /// Problems the requester should hear about (unknown file, changed
    /// file, out-of-range chunk) go back as `art_err`; transport
    /// failures just log — the requester's retry covers them.
    async fn serve_art(
        agent: &x0x::Agent,
        to: &x0x::identity::AgentId,
        sha: &str,
        seq: usize,
        path: Option<PathBuf>,
    ) -> Result<(), String> {
        use base64::Engine as _;
        let refuse = |why: &str| {
            json!({ "wtch": "art_err", "sha256": sha, "error": why })
                .to_string()
                .into_bytes()
        };
        let Some(path) = path else {
            let _ = agent.send_direct(to, refuse("artwork not available")).await;
            return Ok(());
        };
        let bytes = match std::fs::read(&path) {
            Ok(b) => b,
            Err(e) => {
                let _ = agent.send_direct(to, refuse("artwork not available")).await;
                return Err(format!("read {} failed: {e}", path.display()));
            }
        };
        if bytes.is_empty()
            || bytes.len() as u64 > MAX_ART_BYTES
            || sha256_hex(&bytes) != sha
        {
            let _ = agent.send_direct(to, refuse("artwork changed on disk")).await;
            return Ok(());
        }
        let total = bytes.len().div_ceil(ART_CHUNK_BYTES);
        if seq >= total {
            let _ = agent.send_direct(to, refuse("no such chunk")).await;
            return Ok(());
        }
        let start = seq * ART_CHUNK_BYTES;
        let chunk = &bytes[start..(start + ART_CHUNK_BYTES).min(bytes.len())];
        let payload = json!({
            "wtch": "art_chunk",
            "sha256": sha,
            "seq": seq,
            "total": total,
            "size": bytes.len(),
            "data": base64::engine::general_purpose::STANDARD.encode(chunk),
        });
        agent
            .send_direct(to, payload.to_string().into_bytes())
            .await
            .map_err(|e| format!("chunk {seq} send failed: {e}"))?;
        Ok(())
    }

    // ---- reverse-QR pairing plumbing ------------------------------------

    /// `wtchp1-<hex pk 32B><hex nonce 16B>` — what the unlinked device
    /// renders as a QR.
    fn pair_code(pk: &[u8; 32], nonce: &[u8; 16]) -> String {
        format!("{PAIR_PREFIX}{}{}", hex::encode(pk), hex::encode(nonce))
    }

    /// Parse a scanned/typed pairing code (case never carries meaning).
    fn parse_pair_code(code: &str) -> Result<([u8; 32], [u8; 16]), String> {
        let lower = code.trim().to_lowercase();
        if lower.starts_with(OLD_PAIR_PREFIX) {
            return Err(OLD_CODE_ERROR.into());
        }
        let hex_part = lower
            .strip_prefix(PAIR_PREFIX)
            .ok_or("not a My W@tch pairing code")?;
        let mut raw = [0u8; 48];
        if hex_part.len() != 96 || hex::decode_to_slice(hex_part, &mut raw).is_err() {
            return Err("pairing code is damaged (wrong length or characters)".into());
        }
        let mut pk = [0u8; 32];
        let mut nonce = [0u8; 16];
        pk.copy_from_slice(&raw[..32]);
        nonce.copy_from_slice(&raw[32..]);
        Ok((pk, nonce))
    }

    /// Rendezvous topic for one pairing attempt. Derived from the nonce
    /// alone (never the key), domain-separated from every other topic.
    fn pair_topic(nonce_hex: &str) -> String {
        let mut hasher = blake3::Hasher::new();
        hasher.update(b"watchit mywatch v1 pair topic");
        hasher.update(nonce_hex.as_bytes());
        format!("wtch-mywatch-pair-{}", hasher.finalize().to_hex())
    }

    /// Symmetric key for one sealed secret: DH shared point + both
    /// public keys under a domain tag. Fresh sender key per seal, so a
    /// fixed zero AEAD nonce is safe by construction.
    fn pair_key(dh: &[u8; 32], receiver_pk: &[u8; 32], sender_pk: &[u8; 32]) -> [u8; 32] {
        let mut hasher = blake3::Hasher::new();
        hasher.update(b"watchit mywatch v1 pair key");
        hasher.update(dh);
        hasher.update(receiver_pk);
        hasher.update(sender_pk);
        *hasher.finalize().as_bytes()
    }

    /// Seal the 32-byte link secret to the receiver's ephemeral public
    /// key. Returns the topic payload and the ciphertext hash the
    /// receiver echoes back as its ack.
    fn seal_secret(
        secret_hex: &str,
        receiver_pk: &[u8; 32],
    ) -> Result<(Vec<u8>, String), String> {
        use chacha20poly1305::aead::{Aead, KeyInit};
        let secret =
            hex::decode(secret_hex).map_err(|_| "link secret is damaged".to_string())?;
        let esk = x25519_dalek::StaticSecret::random_from_rng(rand::thread_rng());
        let epk = x25519_dalek::PublicKey::from(&esk);
        let dh = esk.diffie_hellman(&x25519_dalek::PublicKey::from(*receiver_pk));
        let key = pair_key(dh.as_bytes(), receiver_pk, epk.as_bytes());
        let cipher = chacha20poly1305::ChaCha20Poly1305::new((&key).into());
        let ct = cipher
            .encrypt((&[0u8; 12]).into(), secret.as_slice())
            .map_err(|_| "sealing the link secret failed".to_string())?;
        let ct_hash = blake3::hash(&ct).to_hex().to_string();
        let payload = json!({
            "wtch": "pair_secret",
            "v": 1,
            "epk": hex::encode(epk.as_bytes()),
            "ct": hex::encode(&ct),
        })
        .to_string()
        .into_bytes();
        Ok((payload, ct_hash))
    }

    /// Try to open one rendezvous-topic message as a secret sealed to
    /// our ephemeral key. None for anything else — foreign messages,
    /// damage, tampering, or a box for a different key.
    fn open_secret(
        esk: &x25519_dalek::StaticSecret,
        our_pk: &[u8; 32],
        payload: &[u8],
    ) -> Option<(String, String)> {
        use chacha20poly1305::aead::{Aead, KeyInit};
        let v: Value = serde_json::from_slice(payload).ok()?;
        if v["wtch"].as_str() != Some("pair_secret") {
            return None;
        }
        let mut epk = [0u8; 32];
        hex::decode_to_slice(v["epk"].as_str()?, &mut epk).ok()?;
        let ct = hex::decode(v["ct"].as_str()?).ok()?;
        let dh = esk.diffie_hellman(&x25519_dalek::PublicKey::from(epk));
        let key = pair_key(dh.as_bytes(), our_pk, &epk);
        let cipher = chacha20poly1305::ChaCha20Poly1305::new((&key).into());
        let secret = cipher.decrypt((&[0u8; 12]).into(), ct.as_slice()).ok()?;
        if secret.len() != 32 {
            return None;
        }
        Some((hex::encode(secret), blake3::hash(&ct).to_hex().to_string()))
    }

    fn is_pair_ack(payload: &[u8], ct_hash: &str) -> bool {
        serde_json::from_slice::<Value>(payload).is_ok_and(|v| {
            v["wtch"].as_str() == Some("pair_ack")
                && v["ct_hash"].as_str() == Some(ct_hash)
        })
    }

    /// A minimal agent for the receive side of pairing: own throwaway
    /// identity dir (wiped afterwards), no KV store — it exists only to
    /// sit on the rendezvous topic.
    async fn build_pair_agent(dir: &Path) -> Result<Arc<x0x::Agent>, String> {
        let _ = std::fs::create_dir_all(dir);
        let agent = x0x::Agent::builder()
            .with_machine_key(dir.join("machine.key"))
            .with_agent_key_path(dir.join("agent.key"))
            .with_identity_dir(dir)
            .with_peer_cache_dir(dir.join("peers"))
            .with_contact_store_path(dir.join("contacts.json"))
            .with_network_config(crate::x0x_tune::network_config())
            .build()
            .await
            .map_err(|e| format!("pairing agent build failed: {e}"))?;
        agent
            .join_network()
            .await
            .map_err(|e| format!("pairing network join failed: {e}"))?;
        crate::x0x_tune::quiet_agent(&agent, "mywatch-pair").await;
        let agent = Arc::new(agent);
        crate::datausage::spawn_x0x_sampler(
            crate::datausage::Component::MyWatch,
            Arc::downgrade(&agent),
        );
        Ok(agent)
    }

    /// The send half: republish the sealed secret on the rendezvous
    /// topic every few seconds until the receiver's ack (or the window
    /// closes). Runs on the main linked agent — subscribing joins the
    /// topic mesh, which is also what carries the ack back.
    async fn pair_send_task(
        agent: Arc<x0x::Agent>,
        topic: String,
        payload: Vec<u8>,
        ct_hash: String,
        state: Arc<std::sync::Mutex<PairState>>,
        cancel: tokio_util::sync::CancellationToken,
    ) {
        let fail = |msg: &str| {
            tracing::warn!("mywatch pairing (send) failed: {msg}");
            *state.lock().unwrap() = PairState::Failed(msg.into());
        };
        let mut sub = match agent.subscribe(&topic).await {
            Ok(s) => s,
            Err(e) => {
                fail(&format!("pairing subscribe failed: {e}"));
                return;
            }
        };
        let deadline = tokio::time::Instant::now() + PAIR_SEND_WINDOW;
        loop {
            if tokio::time::Instant::now() >= deadline {
                fail(
                    "no confirmation from the new device — it may still have \
                     linked (check its screen), or show a fresh code there \
                     and scan again",
                );
                return;
            }
            if let Err(e) = agent.publish(&topic, payload.clone()).await {
                tracing::debug!("mywatch pairing publish failed (will retry): {e}");
            }
            let wait = tokio::time::sleep(Duration::from_secs(PAIR_RESEND_SECS));
            tokio::pin!(wait);
            loop {
                tokio::select! {
                    _ = cancel.cancelled() => return,
                    _ = &mut wait => break,
                    m = sub.recv() => match m {
                        Some(m) if is_pair_ack(&m.payload, &ct_hash) => {
                            tracing::info!("mywatch pairing: receiver acknowledged");
                            *state.lock().unwrap() = PairState::Delivered;
                            return;
                        }
                        Some(_) => {}
                        None => {
                            fail("the pairing connection closed unexpectedly");
                            return;
                        }
                    },
                }
            }
        }
    }

    /// Gossip topic for a link. Derived, so the raw invite secret never
    /// appears in topic-shaped places on the wire; the sealed store
    /// values key themselves from the same secret independently
    /// ([`store_seal_key`] — different blake3 domain).
    ///
    /// The v2 domain is the store-encryption break: the same secret
    /// lands v2 builds on a DIFFERENT topic from v1 builds, so sealed
    /// and plaintext eras never mix in one store (no plaintext
    /// fallback, no downgrade) — and anyone who harvested a link's v1
    /// topic string from relayed envelopes loses the trail, because
    /// the v2 topic is underivable without the secret itself.
    fn topic_for(secret_hex: &str) -> String {
        let mut hasher = blake3::Hasher::new();
        hasher.update(b"watchit mywatch v2 topic");
        hasher.update(secret_hex.as_bytes());
        format!("wtch-mywatch-{}", hasher.finalize().to_hex())
    }

    // ---- store sealing --------------------------------------------------
    //
    // Everything the link publishes goes into an x0x SelfKeyed store,
    // whose own layer is signed but NOT encrypted: deltas are plain
    // bincode, relays forward envelopes for topics they are not
    // subscribed to, and any topic-holder can pull full state. So every
    // value is sealed here, app-side, under a key only link members can
    // derive — a payload-capturing relay (or a topic harvester) sees
    // random bytes, and anything a topic-holder WRITES without the
    // secret never decrypts, so it never reaches the merge.

    /// Magic + version prefix on every sealed store value.
    const STORE_SEAL_MAGIC: &[u8; 5] = b"wenc1";

    /// The link's store-sealing key: one symmetric ChaCha20-Poly1305
    /// key per link, derived from the 32-byte link secret — the same
    /// secret the invite/pairing already treats as the crown jewels,
    /// so there is no new secret to distribute. Domain-separated from
    /// [`topic_for`], [`art_auth`] and the pairing seal.
    fn store_seal_key(secret_hex: &str) -> Result<[u8; 32], String> {
        let secret =
            hex::decode(secret_hex).map_err(|_| "link secret is damaged".to_string())?;
        Ok(blake3::derive_key("watchit.mywatch.store.v1", &secret))
    }

    /// Seal one store value: `wenc1 ‖ nonce(12 random) ‖ AEAD(json)`.
    /// The AAD is the store KEY string, binding the ciphertext to its
    /// slot — even a link member (or a replayer) cannot copy device
    /// A's sealed record under device B's key. Random nonce per seal:
    /// values are whole-replace, and the app already skips
    /// republishing unchanged docs, so random nonces add no churn.
    /// Overhead is 33 bytes (5 magic + 12 nonce + 16 tag) — inside the
    /// headroom [`MAX_VALUE_BYTES`] leaves under the store's 64 KiB cap.
    fn seal_value(
        secret_hex: &str,
        store_key: &str,
        plain: &[u8],
    ) -> Result<Vec<u8>, String> {
        use chacha20poly1305::aead::{Aead, KeyInit, Payload};
        let key = store_seal_key(secret_hex)?;
        let cipher = chacha20poly1305::ChaCha20Poly1305::new((&key).into());
        let mut nonce = [0u8; 12];
        use rand::RngCore;
        rand::thread_rng().fill_bytes(&mut nonce);
        let ct = cipher
            .encrypt(
                (&nonce).into(),
                Payload { msg: plain, aad: store_key.as_bytes() },
            )
            .map_err(|_| "sealing a store value failed".to_string())?;
        let mut out = Vec::with_capacity(STORE_SEAL_MAGIC.len() + nonce.len() + ct.len());
        out.extend_from_slice(STORE_SEAL_MAGIC);
        out.extend_from_slice(&nonce);
        out.extend_from_slice(&ct);
        Ok(out)
    }

    /// Open one store value sealed by [`seal_value`] under the same
    /// link secret and slot. `None` for everything else — plaintext
    /// from an injector without the secret, garbage, a wrong-key or
    /// tampered box, or a sealed value replayed into another slot —
    /// and the caller skips the value, which IS the injection defense.
    fn open_value(secret_hex: &str, store_key: &str, value: &[u8]) -> Option<Vec<u8>> {
        use chacha20poly1305::aead::{Aead, KeyInit, Payload};
        let rest = value.strip_prefix(STORE_SEAL_MAGIC.as_slice())?;
        // 12-byte nonce + at least the 16-byte Poly1305 tag.
        if rest.len() < 12 + 16 {
            return None;
        }
        let (nonce, ct) = rest.split_at(12);
        let nonce: [u8; 12] = nonce.try_into().ok()?;
        let key = store_seal_key(secret_hex).ok()?;
        let cipher = chacha20poly1305::ChaCha20Poly1305::new((&key).into());
        cipher
            .decrypt(
                (&nonce).into(),
                Payload { msg: ct, aad: store_key.as_bytes() },
            )
            .ok()
    }

    /// Open + bucket every remote store entry into the `devices` array
    /// [`MyWatchStore::sync_docs`] returns. Pure (no store, no agent)
    /// so the seal/skip behaviour is unit-testable: a value that does
    /// not open under the link key and its own slot — plaintext from
    /// an injector, garbage, or a sealed value replayed under another
    /// key — is skipped and never reaches the app's merge.
    fn collect_sync_devices(
        secret_hex: &str,
        own: &str,
        entries: impl IntoIterator<Item = (String, Vec<u8>)>,
    ) -> Vec<Value> {
        let mut docs: std::collections::HashMap<String, Value> = Default::default();
        let mut parts: std::collections::HashMap<String, Vec<(usize, Value)>> =
            Default::default();
        let mut maps: std::collections::HashMap<String, serde_json::Map<String, Value>> =
            Default::default();
        for (key, value) in entries {
            let Some((agent, suffix)) = key.split_once('/') else {
                continue;
            };
            if agent == own {
                continue;
            }
            let Some(plain) = open_value(secret_hex, &key, &value) else {
                tracing::debug!("mywatch sync: unreadable store value at {key} skipped");
                continue;
            };
            if suffix == "sync" {
                if let Ok(doc) = serde_json::from_slice::<Value>(&plain) {
                    docs.insert(agent.to_string(), doc);
                }
            } else if let Some(idx) = suffix
                .strip_prefix("sync/")
                .and_then(|s| s.parse::<usize>().ok())
            {
                // Overflow parts of a sharded sync doc (large
                // libraries) — the app merges them with the main doc.
                if let Ok(doc) = serde_json::from_slice::<Value>(&plain) {
                    parts.entry(agent.to_string()).or_default().push((idx, doc));
                }
            } else if suffix.starts_with("maps/") {
                if let Ok(Value::Object(part)) = serde_json::from_slice::<Value>(&plain) {
                    maps.entry(agent.to_string()).or_default().extend(part);
                }
            }
        }
        docs.into_iter()
            .map(|(agent, doc)| {
                let m = maps.remove(&agent).unwrap_or_default();
                let mut extra = parts.remove(&agent).unwrap_or_default();
                extra.sort_by_key(|(idx, _)| *idx);
                let extra: Vec<Value> = extra.into_iter().map(|(_, d)| d).collect();
                json!({
                    "agent_id": agent,
                    "doc": doc,
                    "doc_parts": extra,
                    "maps": m,
                })
            })
            .collect()
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn art_auth_is_stable_and_bound_to_hash_and_secret() {
            let a = art_auth("aa".repeat(32).as_str(), &"11".repeat(32));
            assert_eq!(a, art_auth(&"aa".repeat(32), &"11".repeat(32)));
            assert_ne!(a, art_auth(&"aa".repeat(32), &"22".repeat(32)));
            assert_ne!(a, art_auth(&"bb".repeat(32), &"11".repeat(32)));
            // Domain-separated from the gossip topic derivation.
            assert!(!topic_for(&"aa".repeat(32)).contains(&a));
        }

        #[test]
        fn parse_invite_accepts_any_casing() {
            let secret = "ab".repeat(32);
            let canonical = format!("{INVITE_PREFIX}{secret}");
            assert_eq!(parse_invite(&canonical).unwrap(), secret);
            // TV remote keyboards capitalize freely: prefix and hex in
            // any case (plus stray whitespace) normalize to the same
            // lowercase secret.
            let shouty = format!(" WTCH2-{} ", secret.to_uppercase());
            assert_eq!(parse_invite(&shouty).unwrap(), secret);
            // Damage still refused.
            assert!(parse_invite("wtch2-abcd").is_err());
            assert!(parse_invite(&format!("wchn1-{secret}")).is_err());
        }

        #[test]
        fn old_codes_get_the_update_first_message() {
            let secret = "ab".repeat(32);
            // A pre-store-encryption invite is rejected with the one
            // actionable message, any casing — not the generic error.
            for code in [
                format!("{OLD_INVITE_PREFIX}{secret}"),
                format!(" WTCH1-{} ", secret.to_uppercase()),
            ] {
                let err = parse_invite(&code).unwrap_err();
                assert!(err.contains("older W@tch"), "got: {err}");
            }
            // Same for an old pairing code.
            let old_pair = format!("{OLD_PAIR_PREFIX}{}", "ab".repeat(48));
            let err = parse_pair_code(&old_pair).unwrap_err();
            assert!(err.contains("older W@tch"), "got: {err}");
            // Genuinely foreign strings keep the generic errors.
            assert!(!parse_invite("wchn1-abcd").unwrap_err().contains("older"));
            assert!(!parse_pair_code("junk").unwrap_err().contains("older"));
        }

        #[test]
        fn pair_code_round_trips_any_casing() {
            let pk = [0xAB_u8; 32];
            let nonce = [0x5C_u8; 16];
            let code = pair_code(&pk, &nonce);
            assert!(code.starts_with(PAIR_PREFIX));
            assert_eq!(parse_pair_code(&code).unwrap(), (pk, nonce));
            // Remote keyboards / QR generators capitalize freely.
            let shouty = format!(" {} ", code.to_uppercase());
            assert_eq!(parse_pair_code(&shouty).unwrap(), (pk, nonce));
            // Damage and foreign prefixes refused.
            assert!(parse_pair_code("wtchp2-abcd").is_err());
            assert!(parse_pair_code(&code[..code.len() - 2]).is_err());
            assert!(parse_pair_code(&code.replace(PAIR_PREFIX, "wtch2-")).is_err());
        }

        #[test]
        fn pair_topic_is_stable_and_domain_separated() {
            let nonce_hex = "5c".repeat(16);
            let topic = pair_topic(&nonce_hex);
            assert_eq!(topic, pair_topic(&nonce_hex));
            assert!(topic.starts_with("wtch-mywatch-pair-"));
            assert_ne!(topic, pair_topic(&"11".repeat(16)));
            // A link secret used as a nonce must not land on the link's
            // own store topic (different domain tags).
            let secret = "ab".repeat(32);
            assert_ne!(pair_topic(&secret), topic_for(&secret));
        }

        #[test]
        fn sealed_secret_opens_only_under_the_right_key() {
            let esk = x25519_dalek::StaticSecret::random_from_rng(rand::thread_rng());
            let pk = x25519_dalek::PublicKey::from(&esk);
            let secret_hex = "ab".repeat(32);
            let (payload, ct_hash) = seal_secret(&secret_hex, pk.as_bytes()).unwrap();
            let (opened, echoed) =
                open_secret(&esk, pk.as_bytes(), &payload).unwrap();
            assert_eq!(opened, secret_hex);
            assert_eq!(echoed, ct_hash);
            // The ack echoes exactly that hash.
            let ack = serde_json::json!({ "wtch": "pair_ack", "v": 1, "ct_hash": ct_hash })
                .to_string()
                .into_bytes();
            assert!(is_pair_ack(&ack, &echoed));
            assert!(!is_pair_ack(&ack, &"00".repeat(32)));
            assert!(!is_pair_ack(&payload, &echoed));
            // A different receiver key opens nothing.
            let other = x25519_dalek::StaticSecret::random_from_rng(rand::thread_rng());
            let other_pk = x25519_dalek::PublicKey::from(&other);
            assert!(open_secret(&other, other_pk.as_bytes(), &payload).is_none());
            // Tampered ciphertext refused.
            let mut v: Value = serde_json::from_slice(&payload).unwrap();
            let ct = v["ct"].as_str().unwrap().to_string();
            let flipped = if ct.starts_with('0') { "1" } else { "0" };
            v["ct"] = Value::String(format!("{flipped}{}", &ct[1..]));
            assert!(open_secret(&esk, pk.as_bytes(), v.to_string().as_bytes()).is_none());
            // Non-pairing chatter on the topic ignored.
            assert!(open_secret(&esk, pk.as_bytes(), b"{\"wtch\":\"other\"}").is_none());
            assert!(open_secret(&esk, pk.as_bytes(), b"not json").is_none());
        }

        #[tokio::test]
        async fn pair_status_reports_the_session_lifecycle() {
            let (store, _dir) = test_store("pairstatus");
            let v = store.pair_status().await;
            assert_eq!(v["active"], serde_json::json!(false));
            *store.pairing.lock().await = Some(PairingSession {
                role: "send",
                code: "wtchp1-00".into(),
                state: Arc::new(std::sync::Mutex::new(PairState::Failed(
                    "boom".into(),
                ))),
                cancel: tokio_util::sync::CancellationToken::new(),
            });
            let v = store.pair_status().await;
            assert_eq!(v["active"], serde_json::json!(true));
            assert_eq!(v["role"], serde_json::json!("send"));
            assert_eq!(v["state"], serde_json::json!("failed"));
            assert_eq!(v["message"], serde_json::json!("boom"));
            store.pair_cancel().await.unwrap();
            let v = store.pair_status().await;
            assert_eq!(v["active"], serde_json::json!(false));
        }

        #[test]
        fn store_seal_round_trip_and_refusals() {
            let secret = "ab".repeat(32);
            let key = format!("{}/sync", "aa".repeat(32));
            let plain = br#"{"lists":[],"watch":{}}"#;
            let sealed = seal_value(&secret, &key, plain).unwrap();
            // Versioned magic leads; nothing of the plaintext shows.
            assert!(sealed.starts_with(STORE_SEAL_MAGIC));
            assert_eq!(sealed.len(), plain.len() + 5 + 12 + 16);
            assert_eq!(open_value(&secret, &key, &sealed).unwrap(), plain);
            // Fresh random nonce per seal: two seals differ, both open.
            let sealed2 = seal_value(&secret, &key, plain).unwrap();
            assert_ne!(sealed, sealed2);
            assert_eq!(open_value(&secret, &key, &sealed2).unwrap(), plain);
            // Wrong secret refuses.
            assert!(open_value(&"cd".repeat(32), &key, &sealed).is_none());
            // Slot binding: a value sealed under one store key never
            // opens under another (cross-slot replay by a member).
            let other_key = format!("{}/sync", "bb".repeat(32));
            assert!(open_value(&secret, &other_key, &sealed).is_none());
            // Tampered ciphertext refused.
            let mut bad = sealed.clone();
            let last = bad.len() - 1;
            bad[last] ^= 1;
            assert!(open_value(&secret, &key, &bad).is_none());
            // Plaintext (an injector without the secret), garbage and
            // truncation all open as None.
            assert!(open_value(&secret, &key, br#"{"name":"evil"}"#).is_none());
            assert!(open_value(&secret, &key, b"").is_none());
            assert!(open_value(&secret, &key, b"wenc1short").is_none());
            // The sealing key is domain-separated from the topic hash.
            let derived = store_seal_key(&secret).unwrap();
            assert!(!topic_for(&secret).contains(&hex::encode(derived)));
        }

        #[test]
        fn topic_v2_is_a_deliberate_break_from_v1() {
            let secret = "ab".repeat(32);
            let topic = topic_for(&secret);
            assert!(topic.starts_with("wtch-mywatch-"));
            assert_eq!(topic, topic_for(&secret));
            // Pin the OLD v1 domain string: the same secret must land
            // on a DIFFERENT topic, so sealed (v2) and plaintext (v1)
            // builds never meet in one store — and a harvested v1
            // topic string reveals nothing about the v2 topic.
            let mut hasher = blake3::Hasher::new();
            hasher.update(b"watchit mywatch v1 topic");
            hasher.update(secret.as_bytes());
            let v1 = format!("wtch-mywatch-{}", hasher.finalize().to_hex());
            assert_ne!(topic, v1);
        }

        #[test]
        fn sync_collection_reads_sealed_values_and_skips_the_rest() {
            let secret = "ab".repeat(32);
            let own = "00".repeat(32);
            let peer = "11".repeat(32);
            let stranger = "22".repeat(32);
            let sealed = |key: &str, v: &Value| {
                (
                    key.to_string(),
                    seal_value(&secret, key, v.to_string().as_bytes()).unwrap(),
                )
            };
            let doc = serde_json::json!({ "lists": [], "v": 1 });
            let part1 = serde_json::json!({ "lists": [], "part": 1 });
            let maps = serde_json::json!({ "aa11": "bWFw" });
            let entries = vec![
                sealed(&format!("{peer}/sync"), &doc),
                sealed(&format!("{peer}/sync/1"), &part1),
                sealed(&format!("{peer}/maps/0"), &maps),
                // Our own publishes never count as a remote device.
                sealed(&format!("{own}/sync"), &serde_json::json!({ "own": true })),
                // An injector without the secret writes plaintext —
                // skipped, never reaches the merge.
                (
                    format!("{stranger}/sync"),
                    serde_json::json!({ "lists": ["planted"] })
                        .to_string()
                        .into_bytes(),
                ),
                // A member's sealed value replayed under another slot —
                // the AAD binding refuses it.
                (
                    format!("{stranger}/maps/0"),
                    seal_value(
                        &secret,
                        &format!("{peer}/maps/0"),
                        maps.to_string().as_bytes(),
                    )
                    .unwrap(),
                ),
            ];
            let devices = collect_sync_devices(&secret, &own, entries);
            assert_eq!(devices.len(), 1, "only the honest peer survives");
            let d = &devices[0];
            assert_eq!(d["agent_id"], serde_json::json!(peer));
            assert_eq!(d["doc"], doc);
            assert_eq!(d["doc_parts"], serde_json::json!([part1]));
            assert_eq!(d["maps"]["aa11"], serde_json::json!("bWFw"));
        }

        #[test]
        fn sha256_hex_matches_known_vector() {
            assert_eq!(
                sha256_hex(b"abc"),
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            );
        }

        fn test_store(name: &str) -> (MyWatchStore, PathBuf) {
            let dir = std::env::temp_dir()
                .join(format!("wi-mywatch-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            (MyWatchStore::new(dir.to_str()), dir)
        }

        #[tokio::test]
        async fn enabled_flag_persists_and_gates_status() {
            let (store, dir) = test_store("switch");
            assert!(store.enabled());
            store.set_enabled_flag(false).unwrap();
            assert!(!store.enabled());
            // Survives a process restart (a fresh store on the same dir).
            let again = MyWatchStore::new(dir.to_str());
            assert!(!again.enabled());
            // A linked-but-disabled device reads "off", not "starting" —
            // nothing is coming; the switch is off.
            again
                .save_config(&LinkConfig {
                    device_name: "test".into(),
                    secret_hex: "ab".repeat(32),
                    created_at_ms: 1,
                })
                .unwrap();
            let v = again.status().await;
            assert_eq!(v["enabled"], serde_json::json!(false));
            assert_eq!(v["state"], serde_json::json!("off"));
            assert_eq!(v["linked"], serde_json::json!(true));
            again.set_enabled_flag(true).unwrap();
            let v = again.status().await;
            assert_eq!(v["enabled"], serde_json::json!(true));
            assert_eq!(v["state"], serde_json::json!("starting"));
            // The unlink wipe must not flip the switch back on: the
            // marker lives beside the mywatch dir, not inside it.
            again.set_enabled_flag(false).unwrap();
            again.unlink().await.unwrap();
            assert!(!again.enabled());
        }
    }

    fn record_json(device_name: &str, lists: u64, entries: u64) -> String {
        json!({
            "name": device_name,
            "platform": std::env::consts::OS,
            "lists": lists,
            "entries": entries,
            "updated_at_ms": now_ms(),
        })
        .to_string()
    }

    async fn put_own_record(running: &Running, lists: u64, entries: u64) -> Result<(), String> {
        let key = hex::encode(running.agent.agent_id().as_bytes());
        let record = record_json(&running.config.device_name, lists, entries);
        let sealed = seal_value(&running.config.secret_hex, &key, record.as_bytes())?;
        running
            .store
            .put(key, sealed, "application/octet-stream".into())
            .await
            .map_err(|e| format!("record publish failed: {e}"))
    }
}

/// Stub for platforms without the x0x tree (iOS for now): same surface,
/// everything reports unsupported so the UI can say so instead of
/// erroring blind.
#[cfg(not(any(
    target_os = "linux",
    target_os = "windows",
    target_os = "macos",
    target_os = "android"
)))]
mod imp {
    use serde_json::{json, Value};

    const UNSUPPORTED: &str = "My W@tch is not available on this platform yet";

    pub struct MyWatchStore;

    impl MyWatchStore {
        pub fn new(_data_dir: Option<&str>) -> Self {
            Self
        }
        pub async fn autostart(&'static self) {}
        pub async fn status(&self) -> Value {
            json!({
                "supported": false,
                "enabled": true,
                "linked": false,
                "state": "off",
                "devices": [],
            })
        }
        pub async fn set_enabled(&'static self, _on: bool) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn create_link(&'static self, _name: &str) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn join_link(&'static self, _n: &str, _i: &str) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn invite(&self) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn pair_start(&'static self, _name: &str) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn pair_send(&'static self, _code: &str) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn pair_status(&self) -> Value {
            json!({ "active": false })
        }
        pub async fn pair_cancel(&self) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn announce(&self, _l: u64, _e: u64) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn publish_sync(
            &self,
            _docs: Vec<Value>,
            _maps: Vec<(String, String)>,
        ) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn sync_docs(&self) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub fn set_art_index(
            &self,
            _files: Vec<(String, std::path::PathBuf)>,
        ) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn fetch_art(&self, _agent: &str, _sha: &str) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
        pub async fn unlink(&self) -> Result<Value, String> {
            Err(UNSUPPORTED.into())
        }
    }
}
