//! Internal upload wallet: key storage, BIP-39 derivation, balances.
//! Everything that SIGNS with the key (payments, the backup identity)
//! goes through signer.rs — the raw key never reaches ant-core.
//!
//! The private key lives in the OS keychain (Secret Service / Windows
//! Credential Manager / macOS Keychain) when one is available, else in a
//! mode-0600 file under the app data dir — some Linux setups (headless,
//! minimal WMs) have no Secret Service daemon, and refusing to work there
//! would strand exactly the users the AppImage exists for. The backend in
//! use is reported to the UI so a file-stored key is never silently
//! "secure". The mnemonic is never stored anywhere: generation returns it
//! once for the paper-backup ceremony, only the derived key persists.

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::RwLock;

use chacha20poly1305::aead::{Aead, KeyInit};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce};
use rand::RngCore;
use zeroize::{Zeroize, Zeroizing};

const KEYCHAIN_SERVICE: &str = "watchit";
const KEYCHAIN_USER: &str = "upload-wallet";

/// First token of a passphrase-encrypted fallback file:
/// `wenck1:<public address>:<salt hex>:<nonce hex>:<ciphertext hex>`.
/// The address rides along in the clear (it is public anyway) so the
/// locked wallet still shows WHICH wallet is waiting for its passphrase.
const ENC_FILE_PREFIX: &str = "wenck1";

/// Marker prefix a hardware wallet stores in place of a private key.
/// Everything in the marker is public: the address, the (non-secret)
/// backup pointer address, and the backup line's public fingerprint — so
/// the Backup screen can show the identity and its last-backup record
/// with the device unplugged. The content READ key, if the user kept it,
/// lives in its own store entry (Engine::trezor_keys); the WRITE half is
/// never persisted anywhere.
pub const TREZOR_MARKER_PREFIX: &str = "trezor:v1:";

/// What the wallet store holds, decoded.
#[derive(Debug, PartialEq)]
pub enum StoredWallet {
    /// A raw secp256k1 private key (0x-hex), the classic software wallet.
    Software { key_hex: String },
    /// A hardware wallet: the key never leaves the device, only its
    /// public identity is stored.
    Trezor {
        address: String,
        pointer: [u8; 32],
        /// `backup::identity_fingerprint` of the backup line — public-safe
        /// by construction, keeps the last-backup record readable without
        /// the device or the read key.
        fingerprint: String,
    },
}

/// Build the stored marker for a hardware wallet.
pub fn trezor_marker(address: &str, pointer: &[u8; 32], fingerprint: &str) -> String {
    format!("{TREZOR_MARKER_PREFIX}{address}:{}:{fingerprint}", hex::encode(pointer))
}

/// Decode a wallet-store value. Anything without the hardware marker is
/// a software key (stored normalized since alpha.55).
pub fn parse_stored(stored: &str) -> Result<StoredWallet, String> {
    const MALFORMED: &str = "the stored hardware-wallet marker is damaged — \
                             re-run the hardware wallet setup";
    let v = stored.trim();
    let Some(rest) = v.strip_prefix(TREZOR_MARKER_PREFIX) else {
        return Ok(StoredWallet::Software { key_hex: v.to_string() });
    };
    let parts: Vec<&str> = rest.split(':').collect();
    if parts.len() != 3 {
        return Err(MALFORMED.into());
    }
    let (address, ptr_hex, fingerprint) = (parts[0], parts[1], parts[2]);
    let addr_ok = address.len() == 42
        && address.starts_with("0x")
        && address[2..].chars().all(|c| c.is_ascii_hexdigit());
    let fp_ok = fingerprint.len() == 16
        && fingerprint.chars().all(|c| c.is_ascii_hexdigit());
    let pointer = crate::backup::addr_from_hex(ptr_hex);
    match (addr_ok, fp_ok, pointer) {
        (true, true, Some(pointer)) => Ok(StoredWallet::Trezor {
            address: address.to_string(),
            pointer,
            fingerprint: fingerprint.to_string(),
        }),
        _ => Err(MALFORMED.into()),
    }
}

/// The public address of a stored wallet value (either kind) — what a
/// locked file may show without revealing anything secret.
fn display_address(stored: &str) -> Option<String> {
    match parse_stored(stored).ok()? {
        StoredWallet::Software { key_hex } => address_of(&key_hex).ok(),
        StoredWallet::Trezor { address, .. } => Some(address),
    }
}

/// Argon2id over the passphrase (default params: 19 MiB, t=2) → the
/// ChaCha20-Poly1305 file key. Wiped on drop.
fn passphrase_key(passphrase: &str, salt: &[u8]) -> Result<Zeroizing<[u8; 32]>, String> {
    let mut key = Zeroizing::new([0u8; 32]);
    argon2::Argon2::default()
        .hash_password_into(passphrase.as_bytes(), salt, key.as_mut())
        .map_err(|e| format!("passphrase derivation failed: {e}"))?;
    Ok(key)
}

/// Encrypt a stored wallet value for the fallback file.
fn encrypt_stored(stored: &str, passphrase: &str) -> Result<String, String> {
    let mut salt = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut salt);
    let mut nonce = [0u8; 12];
    rand::thread_rng().fill_bytes(&mut nonce);
    let key = passphrase_key(passphrase, &salt)?;
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key.as_ref()));
    let ct = cipher
        .encrypt(Nonce::from_slice(&nonce), stored.as_bytes())
        .map_err(|e| format!("wallet file encryption failed: {e}"))?;
    Ok(format!(
        "{ENC_FILE_PREFIX}:{}:{}:{}:{}",
        display_address(stored).unwrap_or_default(),
        hex::encode(salt),
        hex::encode(nonce),
        hex::encode(ct),
    ))
}

/// Decrypt an encrypted fallback file; a bad passphrase (or tampered
/// file) reads as "wrong passphrase" — AEAD can't tell them apart.
fn decrypt_stored(file_text: &str, passphrase: &str) -> Result<Zeroizing<String>, String> {
    let parts: Vec<&str> = file_text.trim().splitn(5, ':').collect();
    if parts.len() != 5 || parts[0] != ENC_FILE_PREFIX {
        return Err("the wallet file is not passphrase-protected".into());
    }
    let salt = hex::decode(parts[2]).map_err(|_| "wallet file damaged".to_string())?;
    let nonce = hex::decode(parts[3]).map_err(|_| "wallet file damaged".to_string())?;
    let ct = hex::decode(parts[4]).map_err(|_| "wallet file damaged".to_string())?;
    if nonce.len() != 12 {
        return Err("wallet file damaged".into());
    }
    let key = passphrase_key(passphrase, &salt)?;
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key.as_ref()));
    let plain = Zeroizing::new(
        cipher
            .decrypt(Nonce::from_slice(&nonce), ct.as_slice())
            .map_err(|_| "wrong passphrase".to_string())?,
    );
    let text = std::str::from_utf8(&plain)
        .map_err(|_| "wrong passphrase".to_string())?
        .to_string();
    Ok(Zeroizing::new(text))
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Storage {
    Keychain,
    File,
}

impl Storage {
    pub fn as_str(self) -> &'static str {
        match self {
            Storage::Keychain => "keychain",
            Storage::File => "file",
        }
    }
}

pub struct WalletStore {
    /// Fallback key file (`wallet.key` in the data dir); `None` when the
    /// engine runs without a data dir (devserver/tests) — keychain-only.
    file_path: Option<PathBuf>,
    /// Keychain entry name within the shared keychain service.
    keychain_user: &'static str,
    /// Whether the OS keychain is tried at all. Off in tests so `cargo
    /// test` can never write into a developer's real keychain.
    use_keychain: AtomicBool,
    cached: RwLock<Option<(String, Storage)>>,
}

impl WalletStore {
    pub fn new(data_dir: Option<&str>, use_keychain: bool) -> Self {
        Self::named(data_dir, use_keychain, KEYCHAIN_USER, "wallet.key")
    }

    /// A store for a different secret under the same service.
    pub fn named(
        data_dir: Option<&str>,
        use_keychain: bool,
        keychain_user: &'static str,
        file_name: &str,
    ) -> Self {
        Self {
            file_path: data_dir
                .filter(|d| !d.trim().is_empty())
                .map(|d| PathBuf::from(d).join(file_name)),
            keychain_user,
            use_keychain: AtomicBool::new(use_keychain),
            cached: RwLock::new(None),
        }
    }

    /// Force the file backend (tests must never touch a real keychain).
    pub fn disable_keychain(&self) {
        self.use_keychain.store(false, Ordering::SeqCst);
    }

    /// The stored key (0x-prefixed hex) and where it lives, if configured.
    pub fn load(&self) -> Option<(String, Storage)> {
        if let Some(hit) = self.cached.read().unwrap().clone() {
            return Some(hit);
        }
        let found = self
            .keychain_get()
            .map(|k| (k, Storage::Keychain))
            .or_else(|| self.file_get().map(|k| (k, Storage::File)))?;
        *self.cached.write().unwrap() = Some(found.clone());
        Some(found)
    }

    /// Is the fallback file passphrase-encrypted? True whether or not it
    /// has been unlocked this run.
    pub fn passphrase_protected(&self) -> bool {
        self.file_path
            .as_ref()
            .and_then(|p| std::fs::read_to_string(p).ok())
            .map(|t| t.trim().starts_with(ENC_FILE_PREFIX))
            .unwrap_or(false)
    }

    /// The passphrase-encrypted file is present but has NOT been unlocked
    /// this run → the public address it carries (possibly empty). `None`
    /// when not locked (no file, plaintext file, or already unlocked).
    /// Callers reach here after `load()` returned `None`, so the keychain
    /// has already been ruled out.
    pub fn locked_address(&self) -> Option<String> {
        if self.cached.read().unwrap().is_some() {
            return None;
        }
        let text = std::fs::read_to_string(self.file_path.as_ref()?).ok()?;
        let t = text.trim();
        if !t.starts_with(ENC_FILE_PREFIX) {
            return None;
        }
        Some(t.splitn(5, ':').nth(1).unwrap_or("").to_string())
    }

    pub fn locked(&self) -> bool {
        self.locked_address().is_some()
    }

    /// Decrypt the passphrase-protected file into the in-memory cache so
    /// the wallet works for the rest of this run. The file stays
    /// encrypted on disk.
    pub fn unlock(&self, passphrase: &str) -> Result<(), String> {
        let path = self
            .file_path
            .as_ref()
            .ok_or("no wallet file on this install")?;
        let text = std::fs::read_to_string(path)
            .map_err(|_| "no wallet file on this install".to_string())?;
        let stored = decrypt_stored(&text, passphrase)?;
        *self.cached.write().unwrap() =
            Some((stored.trim().to_string(), Storage::File));
        Ok(())
    }

    /// Encrypt the fallback file under a passphrase. Only meaningful for
    /// file-stored SOFTWARE keys: the keychain already protects at rest,
    /// and a hardware marker is public by construction. The wallet stays
    /// unlocked for the rest of this run.
    pub fn set_passphrase(&self, passphrase: &str) -> Result<(), String> {
        let (stored, storage) = self
            .load()
            .ok_or("no wallet to protect — set one up (or unlock it) first")?;
        if storage != Storage::File {
            return Err(
                "the key lives in the OS keychain — it is already protected at rest".into(),
            );
        }
        if stored.starts_with(TREZOR_MARKER_PREFIX) {
            return Err(
                "a hardware wallet stores only a public marker on this computer — \
                 there is nothing secret to protect"
                    .into(),
            );
        }
        let enc = encrypt_stored(&stored, passphrase)?;
        self.file_set(&enc)
    }

    /// Rewrite the fallback file in the clear (requires the wallet to be
    /// unlocked/loaded). A no-op when it was never protected.
    pub fn clear_passphrase(&self) -> Result<(), String> {
        let (stored, storage) = self
            .load()
            .ok_or("unlock the wallet first")?;
        if storage != Storage::File || !self.passphrase_protected() {
            return Ok(());
        }
        self.file_set(&stored)
    }

    /// Persist a key, keychain first, file fallback. Returns the backend
    /// that took it. Replacing the wallet writes a fresh plaintext file —
    /// any previous passphrase protection belongs to the old key and is
    /// dropped with it.
    pub fn store(&self, key_hex: &str) -> Result<Storage, String> {
        let storage = if self.keychain_set(key_hex) {
            // A stale fallback file must not shadow (or outlive) the
            // keychain copy.
            self.file_delete();
            Storage::Keychain
        } else {
            self.file_set(key_hex)?;
            Storage::File
        };
        *self.cached.write().unwrap() = Some((key_hex.to_string(), storage));
        Ok(storage)
    }

    /// Remove the key from every backend it could live in (and wipe the
    /// in-memory copy).
    pub fn remove(&self) {
        self.keychain_delete();
        self.file_delete();
        if let Some((mut key, _)) = self.cached.write().unwrap().take() {
            key.zeroize();
        }
    }

    /// Run a keyring operation on a dedicated plain thread. The Secret
    /// Service backend drives zbus with a `block_on`, which must never
    /// run on (or panic) a tokio worker — callers reach here from the
    /// engine's connect path and axum handlers. A panicked closure
    /// degrades to `None` (treated as "no keychain") instead of taking
    /// the caller down.
    #[cfg(any(target_os = "linux", target_os = "windows", target_os = "macos"))]
    fn with_keychain<T: Send + 'static>(
        &self,
        f: impl FnOnce(keyring::Entry) -> T + Send + 'static,
    ) -> Option<T> {
        if !self.use_keychain.load(Ordering::SeqCst) {
            return None;
        }
        let user = self.keychain_user;
        std::thread::spawn(move || {
            let entry = keyring::Entry::new(KEYCHAIN_SERVICE, user).ok()?;
            Some(f(entry))
        })
        .join()
        .ok()
        .flatten()
    }

    #[cfg(any(target_os = "linux", target_os = "windows", target_os = "macos"))]
    fn keychain_get(&self) -> Option<String> {
        let key = self.with_keychain(|e| e.get_password().ok())??;
        (!key.trim().is_empty()).then(|| key.trim().to_string())
    }

    #[cfg(any(target_os = "linux", target_os = "windows", target_os = "macos"))]
    fn keychain_set(&self, key: &str) -> bool {
        let key = key.to_string();
        match self.with_keychain(move |e| e.set_password(&key)) {
            Some(Ok(())) => true,
            Some(Err(err)) => {
                tracing::warn!("keychain store failed, using file fallback: {err}");
                false
            }
            None => false,
        }
    }

    #[cfg(any(target_os = "linux", target_os = "windows", target_os = "macos"))]
    fn keychain_delete(&self) {
        let _ = self.with_keychain(|e| e.delete_credential());
    }

    #[cfg(not(any(target_os = "linux", target_os = "windows", target_os = "macos")))]
    fn keychain_get(&self) -> Option<String> {
        None
    }
    #[cfg(not(any(target_os = "linux", target_os = "windows", target_os = "macos")))]
    fn keychain_set(&self, _key: &str) -> bool {
        false
    }
    #[cfg(not(any(target_os = "linux", target_os = "windows", target_os = "macos")))]
    fn keychain_delete(&self) {}

    fn file_get(&self) -> Option<String> {
        let path = self.file_path.as_ref()?;
        let key = std::fs::read_to_string(path).ok()?;
        // A passphrase-encrypted file can't be read without unlock(); it
        // must never be mistaken for a (junk) plaintext key.
        if key.trim().starts_with(ENC_FILE_PREFIX) {
            return None;
        }
        (!key.trim().is_empty()).then(|| key.trim().to_string())
    }

    fn file_set(&self, key: &str) -> Result<(), String> {
        let path = self
            .file_path
            .as_ref()
            .ok_or("no keychain available and no data dir for the fallback file")?;
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        std::fs::write(path, key).map_err(|e| format!("key file write failed: {e}"))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
        }
        Ok(())
    }

    fn file_delete(&self) {
        if let Some(path) = &self.file_path {
            let _ = std::fs::remove_file(path);
        }
    }
}

/// A fresh 12-word BIP-39 mnemonic plus the wallet it derives —
/// `(phrase, private_key_hex, address)`. Nothing is stored; the caller
/// runs the backup ceremony and imports the phrase on confirm.
pub fn generate() -> Result<(String, String, String), String> {
    use alloy_signer_local::coins_bip39::{English, Mnemonic};
    use rand::RngCore;
    // 128 bits from the OS-seeded CSPRNG = 12 words. Drawn here and handed
    // over as entropy so the rand crate version coins-bip39 uses inside
    // (it changed in 0.14) does not matter; the array is wiped by the
    // conversion.
    let mut entropy = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut entropy);
    let mnemonic: Mnemonic<English> = Mnemonic::new_from_entropy(entropy.into());
    let phrase = mnemonic.to_phrase();
    let key = key_from_mnemonic(&phrase)?;
    let address = address_of(&key)?;
    Ok((phrase.to_string(), key, address))
}

/// Derive the EVM private key from a BIP-39 phrase at m/44'/60'/0'/0/0 —
/// the standard path, so the same words restore the same wallet in
/// MetaMask/Trust/any BIP-44 wallet app.
pub fn key_from_mnemonic(phrase: &str) -> Result<String, String> {
    use alloy_signer_local::MnemonicBuilder;
    use alloy_signer_local::coins_bip39::English;
    let normalized = phrase.split_whitespace().collect::<Vec<_>>().join(" ");
    let signer = MnemonicBuilder::<English>::default()
        .phrase(normalized.to_lowercase())
        .index(0)
        .map_err(|e| format!("derivation path invalid: {e}"))?
        .build()
        .map_err(|e| format!("not a valid seed phrase: {e}"))?;
    let raw = Zeroizing::new(signer.to_bytes().0);
    Ok(format!("0x{}", hex::encode(raw.as_slice())))
}

/// Validate a pasted private key and return its canonical 0x-hex form.
pub fn normalize_private_key(input: &str) -> Result<String, String> {
    use alloy_signer_local::PrivateKeySigner;
    let cleaned = input.trim().trim_start_matches("0x");
    let signer: PrivateKeySigner = cleaned
        .parse()
        .map_err(|_| "not a valid private key (expect 64 hex characters)".to_string())?;
    let raw = Zeroizing::new(signer.to_bytes().0);
    Ok(format!("0x{}", hex::encode(raw.as_slice())))
}

/// EIP-55 checksummed address of a stored key.
pub fn address_of(key_hex: &str) -> Result<String, String> {
    use alloy_signer_local::PrivateKeySigner;
    let signer: PrivateKeySigner = key_hex
        .trim()
        .trim_start_matches("0x")
        .parse()
        .map_err(|_| "stored wallet key is not a valid private key".to_string())?;
    Ok(signer.address().to_string())
}

/// ANT + ETH balances on Arbitrum One as raw base-unit decimal strings
/// `(ant_atto, eth_wei)`. Talks to the public RPC, not the Autonomi
/// network — works while the ant client is still connecting. The wallet
/// object comes from the signer seam (signer.rs) like every other
/// evmlib wallet in the app.
pub async fn balances(key_hex: &str) -> Result<(String, String, Option<bool>), String> {
    balances_of_address(&address_of(key_hex)?).await
}

/// Balances for an ADDRESS alone — the hardware-wallet path, where no
/// key exists to build a signing wallet from. Same RPC the signing
/// variant uses, via evmlib's free functions.
///
/// The third value says whether the payment vault already holds a token
/// allowance from this wallet (`None` when that read failed) — without
/// one, the first payment asks for an extra confirmation.
pub async fn balances_of_address(
    address: &str,
) -> Result<(String, String, Option<bool>), String> {
    let account: ant_core::data::EvmAddress = address
        .trim()
        .parse()
        .map_err(|_| "stored wallet address is invalid".to_string())?;
    let network = ant_core::data::EvmNetwork::ArbitrumOne;
    let ant = evmlib::wallet::balance_of_tokens(account, &network)
        .await
        .map_err(|e| format!("ANT balance query failed: {e}"))?;
    let eth = evmlib::wallet::balance_of_gas_tokens(account, &network)
        .await
        .map_err(|e| format!("ETH balance query failed: {e}"))?;
    let allowance =
        evmlib::wallet::token_allowance(&network, account, *network.payment_vault_address())
            .await
            .ok()
            .map(|granted| granted >= (evmlib::common::U256::MAX >> 1));
    Ok((ant.to_string(), eth.to_string(), allowance))
}

#[cfg(test)]
mod tests {
    use super::*;

    // The canonical all-`test` BIP-39 vector (hardhat/foundry account 0):
    // both the phrase and its m/44'/60'/0'/0/0 key must land on the same
    // well-known address, proving the derivation path is the standard one.
    const VECTOR_PHRASE: &str =
        "test test test test test test test test test test test junk";
    const VECTOR_KEY: &str =
        "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80";
    const VECTOR_ADDR: &str = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266";

    #[test]
    fn mnemonic_derives_standard_path() {
        let key = key_from_mnemonic(VECTOR_PHRASE).unwrap();
        assert_eq!(key, VECTOR_KEY);
        assert_eq!(address_of(&key).unwrap(), VECTOR_ADDR);
    }

    #[test]
    fn mnemonic_tolerates_case_and_whitespace() {
        let messy = format!("  Test  test test\ttest test test\n test test test test TEST junk ");
        assert_eq!(key_from_mnemonic(&messy).unwrap(), VECTOR_KEY);
    }

    #[test]
    fn bad_mnemonic_rejected() {
        assert!(key_from_mnemonic("not a real seed phrase at all").is_err());
        assert!(key_from_mnemonic("").is_err());
    }

    #[test]
    fn private_key_normalizes_with_and_without_prefix() {
        assert_eq!(normalize_private_key(VECTOR_KEY).unwrap(), VECTOR_KEY);
        assert_eq!(
            normalize_private_key(&format!("  {} ", &VECTOR_KEY[2..])).unwrap(),
            VECTOR_KEY
        );
        assert!(normalize_private_key("0x1234").is_err());
        assert!(normalize_private_key("zz").is_err());
    }

    #[test]
    fn generate_makes_importable_wallets() {
        let (phrase, key, address) = generate().unwrap();
        assert_eq!(phrase.split_whitespace().count(), 12);
        // Re-importing the phrase must land on the identical wallet.
        assert_eq!(key_from_mnemonic(&phrase).unwrap(), key);
        assert_eq!(address_of(&key).unwrap(), address);
        // Two generations must differ (sanity check on the entropy path).
        let (phrase2, ..) = generate().unwrap();
        assert_ne!(phrase, phrase2);
    }

    #[test]
    fn store_round_trips_via_file_fallback() {
        let dir = std::env::temp_dir().join(format!("wi-wallet-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        // use_keychain=false: tests must never touch a real keychain.
        let store = WalletStore::new(dir.to_str(), false);
        assert!(store.load().is_none());
        assert_eq!(store.store(VECTOR_KEY).unwrap(), Storage::File);
        assert_eq!(
            store.load().unwrap(),
            (VECTOR_KEY.to_string(), Storage::File)
        );
        // A fresh store (cold cache) reads the same key back from disk.
        let store2 = WalletStore::new(dir.to_str(), false);
        assert_eq!(
            store2.load().unwrap(),
            (VECTOR_KEY.to_string(), Storage::File)
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(dir.join("wallet.key"))
                .unwrap()
                .permissions()
                .mode();
            assert_eq!(mode & 0o777, 0o600);
        }
        store.remove();
        assert!(store.load().is_none());
        assert!(WalletStore::new(dir.to_str(), false).load().is_none());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn trezor_marker_round_trips() {
        let pointer = [7u8; 32];
        let marker = trezor_marker(VECTOR_ADDR, &pointer, "00aabbccddeeff11");
        assert_eq!(
            parse_stored(&marker).unwrap(),
            StoredWallet::Trezor {
                address: VECTOR_ADDR.to_string(),
                pointer,
                fingerprint: "00aabbccddeeff11".to_string(),
            }
        );
        // A plain key stays a software wallet.
        assert_eq!(
            parse_stored(VECTOR_KEY).unwrap(),
            StoredWallet::Software { key_hex: VECTOR_KEY.to_string() }
        );
    }

    #[test]
    fn damaged_trezor_markers_are_refused() {
        for bad in [
            "trezor:v1:0x1234",                                     // missing fields
            &format!("trezor:v1:{VECTOR_ADDR}:zz:00aabbccddeeff11"), // bad pointer
            &format!("trezor:v1:nothex:{}:00aabbccddeeff11", "0".repeat(64)), // bad address
            &format!("trezor:v1:{VECTOR_ADDR}:{}:short", "0".repeat(64)), // bad fingerprint
        ] {
            let err = parse_stored(bad).unwrap_err();
            assert!(err.contains("hardware-wallet marker"), "{bad}: {err}");
        }
    }

    #[test]
    fn passphrase_round_trip_on_the_file_fallback() {
        let dir = std::env::temp_dir().join(format!("wi-wallet-pp-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let store = WalletStore::new(dir.to_str(), false);
        store.store(VECTOR_KEY).unwrap();
        assert!(!store.passphrase_protected());
        store.set_passphrase("correct horse battery").unwrap();
        assert!(store.passphrase_protected());
        // Still unlocked for the rest of this run.
        assert_eq!(store.load().unwrap().0, VECTOR_KEY);
        assert!(store.locked_address().is_none());
        // On disk: ciphertext carrying only the public address.
        let text = std::fs::read_to_string(dir.join("wallet.key")).unwrap();
        assert!(text.starts_with("wenck1:"));
        assert!(text.contains(VECTOR_ADDR));
        assert!(!text.to_lowercase().contains(&VECTOR_KEY[2..10]));
        // A fresh store (an app restart) is LOCKED: no load, address only.
        let cold = WalletStore::new(dir.to_str(), false);
        assert!(cold.load().is_none());
        assert_eq!(cold.locked_address().unwrap(), VECTOR_ADDR);
        assert!(cold.locked());
        let err = cold.unlock("not the passphrase").unwrap_err();
        assert!(err.contains("wrong passphrase"), "{err}");
        cold.unlock("correct horse battery").unwrap();
        assert_eq!(cold.load().unwrap(), (VECTOR_KEY.to_string(), Storage::File));
        assert!(!cold.locked());
        assert!(cold.passphrase_protected());
        // Clearing rewrites the file in the clear.
        cold.clear_passphrase().unwrap();
        assert!(!cold.passphrase_protected());
        let fresh = WalletStore::new(dir.to_str(), false);
        assert_eq!(fresh.load().unwrap().0, VECTOR_KEY);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn passphrase_refused_for_hardware_markers() {
        let dir = std::env::temp_dir().join(format!("wi-wallet-ppm-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let store = WalletStore::new(dir.to_str(), false);
        let marker = trezor_marker(VECTOR_ADDR, &[7u8; 32], "00aabbccddeeff11");
        store.store(&marker).unwrap();
        let err = store.set_passphrase("whatever passphrase").unwrap_err();
        assert!(err.contains("public marker"), "{err}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn storing_a_new_wallet_drops_old_protection() {
        // Hardhat/foundry account 1 — a second well-known test key.
        const KEY2: &str =
            "0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d";
        let dir = std::env::temp_dir().join(format!("wi-wallet-ppn-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let store = WalletStore::new(dir.to_str(), false);
        store.store(VECTOR_KEY).unwrap();
        store.set_passphrase("correct horse battery").unwrap();
        store.store(KEY2).unwrap();
        assert!(!store.passphrase_protected());
        let fresh = WalletStore::new(dir.to_str(), false);
        assert_eq!(fresh.load().unwrap().0, KEY2);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn no_data_dir_and_no_keychain_errors_clearly() {
        let store = WalletStore::new(None, false);
        let err = store.store(VECTOR_KEY).unwrap_err();
        assert!(err.contains("no keychain"));
    }
}
