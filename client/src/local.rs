//! The state the Ente client keeps on this machine.
//!
//! The Ente client that is signed in holds everything a second client
//! needs: the master key of the account and the token of the session, in
//! its vault file. The vault file is sealed with a secret stream, and the
//! key of that stream lives in the keyring.
//!
//! Reading the state of the client that is already signed in means no
//! password is ever asked for, and nothing is ever written to disk.

use anyhow::{anyhow, bail, Context, Result};
use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use serde::Deserialize;
use std::path::PathBuf;

use crate::crypto::{self, Key};

/// Where the Ente client keeps its data.
pub fn data_dir() -> PathBuf {
    if let Ok(home) = std::env::var("ENTE_CLI_HOME") {
        return PathBuf::from(home);
    }
    let home = std::env::var("HOME").unwrap_or_else(|_| "/root".to_string());
    PathBuf::from(home).join(".local/share/ente-cli")
}

/// The file the Ente client keeps its vault in.
fn vault_file() -> PathBuf {
    data_dir().join("vault.json")
}

/// The key the Ente client keeps in the keyring.
///
/// The key is named after the service and the home of the client, so a
/// second client on the same machine finds the same key.
fn vault_key() -> Result<Key> {
    let home = std::fs::canonicalize(data_dir())
        .unwrap_or_else(|_| data_dir())
        .to_string_lossy()
        .to_string();

    let entry = keyring::Entry::new("io.ente.cli", &home)
        .map_err(|error| anyhow!("the keyring entry of the Ente client is not there: {error}"))?;
    let secret = entry
        .get_secret()
        .map_err(|error| anyhow!("the keyring entry of the Ente client cannot be read: {error}"))?;

    // The client writes the key as base64, but a raw key is accepted too.
    let bytes = match STANDARD.decode(String::from_utf8_lossy(&secret).trim()) {
        Ok(bytes) if bytes.len() == crypto::KEY_BYTES => bytes,
        _ => secret,
    };
    Key::from_slice(&bytes).context("the key of the Ente client is not a key")
}

/// The sealed vault of the Ente client.
#[derive(Debug, Deserialize)]
struct SealedVault {
    data: String,
}

/// The state inside the vault.
#[derive(Debug, Deserialize)]
struct VersionedState {
    #[serde(rename = "schema_version")]
    schema_version: u8,
    state: State,
}

/// The accounts of the vault.
#[derive(Debug, Deserialize)]
struct State {
    accounts: Vec<Account>,
    #[serde(default)]
    selected: Option<String>,
}

/// One account of the vault.
#[derive(Debug, Deserialize)]
struct Account {
    #[serde(rename = "storage_id")]
    storage_id: String,
    name: String,
    email: String,
    origin: String,
    #[serde(rename = "user_id")]
    user_id: i64,
    identity: Identity,
    sessions: std::collections::BTreeMap<String, StoredSession>,
}

/// The keys of an account.
#[derive(Debug, Deserialize)]
struct Identity {
    #[serde(rename = "master_key")]
    master_key: Vec<u8>,
}

/// The session of an account for one app.
#[derive(Debug, Deserialize)]
struct StoredSession {
    token: Vec<u8>,
}

/// The account of the vault, opened.
pub struct Session {
    pub storage_id: String,
    pub name: String,
    pub email: String,
    /// The server the account lives on.
    pub origin: String,
    pub user_id: i64,
    /// The master key of the account: it opens the key of the vault.
    pub master_key: Key,
    /// The token of the session, the way the header wants it.
    pub token: String,
}

impl Session {
    /// Reads the state of the Ente client that is signed in.
    ///
    /// The account for the Auth app is the one that is wanted; when the
    /// client has several accounts, the one that is selected wins.
    pub fn open() -> Result<Session> {
        let file = vault_file();
        if !file.exists() {
            bail!(
                "the Ente client has no vault in {}: sign in with `ente account login --app auth` first",
                file.display()
            );
        }

        let key = vault_key()?;
        let text = std::fs::read_to_string(&file)
            .with_context(|| format!("could not read {}", file.display()))?;
        let sealed: SealedVault =
            serde_json::from_str(&text).context("the vault of the Ente client is not readable")?;

        let data = STANDARD
            .decode(sealed.data)
            .map_err(|error| anyhow!("the vault of the Ente client is damaged: {error}"))?;
        let plain = crypto::open_stream(&data[crate::crypto::HEADER_BYTES..], &data[..crate::crypto::HEADER_BYTES], &key)
            .context("the vault of the Ente client did not open with the key of the keyring")?;

        let versioned: VersionedState =
            serde_json::from_slice(&plain).context("the vault of the Ente client is damaged")?;
        if versioned.schema_version != 1 {
            bail!(
                "the vault of the Ente client is version {}; this client reads version 1",
                versioned.schema_version
            );
        }

        let state = versioned.state;
        if state.accounts.is_empty() {
            bail!("the Ente client has no accounts: sign in with `ente account login --app auth` first");
        }

        // The selected account comes first, then the one that has a session
        // for the Auth app.
        let selected = state
            .accounts
            .iter()
            .position(|account| Some(&account.storage_id) == state.selected.as_ref());
        let chosen = selected
            .into_iter()
            .chain((0..state.accounts.len()).filter(|index| Some(*index) != selected))
            .find_map(|index| {
                let account = &state.accounts[index];
                let session = account.sessions.get("auth")?;
                Some((account, session))
            })
            .ok_or_else(|| {
                anyhow!("the Ente client is not signed in to Auth: sign in with `ente account login --app auth` first")
            })?;

        let (account, session) = chosen;
        Ok(Session {
            storage_id: account.storage_id.clone(),
            name: account.name.clone(),
            email: account.email.clone(),
            origin: account.origin.clone(),
            user_id: account.user_id,
            master_key: Key::from_slice(&account.identity.master_key)
                .context("the master key of the account is not a key")?,
            token: crypto::encode_token(&session.token),
        })
    }
}
