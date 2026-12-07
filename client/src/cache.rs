//! The cache of the vault, so that the codes can be read without the server.
//!
//! The cache holds the codes the way the server holds them: sealed with the
//! key of the vault. No secret ever reaches the disk in the clear, and the
//! cache is only readable by someone who can open the vault.
//!
//! Every read that is not offline brings the cache up to date first, so the
//! reads that follow are answered from the disk.

use anyhow::{anyhow, Context, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::io::Write;
use std::path::PathBuf;

use crate::api::AuthEntity;

/// The shape of the cache on disk.
#[derive(Debug, Default, Serialize, Deserialize)]
pub struct State {
    /// The shape of the file itself, so a change can be told apart from
    /// damage.
    #[serde(default)]
    pub version: u32,
    /// The key of the vault, still wrapped, as the server handed it over.
    #[serde(default, rename = "wrappedKey")]
    pub wrapped_key: Option<WrappedKey>,
    /// The moment the server was last asked for changes.
    #[serde(default)]
    pub cursor: i64,
    /// The sealed codes, by id.
    #[serde(default)]
    pub entities: BTreeMap<String, SealedCode>,
}

/// The key of the vault, still wrapped.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WrappedKey {
    #[serde(rename = "encryptedKey")]
    pub encrypted_key: String,
    pub header: String,
}

/// One sealed code.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SealedCode {
    #[serde(rename = "updatedAt")]
    pub updated_at: i64,
    #[serde(rename = "encryptedData")]
    pub encrypted_data: String,
    pub header: String,
}

/// The shape of the cache this client writes.
const VERSION: u32 = 1;

/// Where the cache lives.
pub fn path() -> PathBuf {
    if let Ok(home) = std::env::var("ENTE_CLIENT_HOME") {
        return PathBuf::from(home).join("cache.json");
    }
    let state = std::env::var("XDG_STATE_HOME")
        .ok()
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| {
            format!(
                "{}/.local/state",
                std::env::var("HOME").unwrap_or_else(|_| "/root".to_string())
            )
        });
    PathBuf::from(state).join("io.github.scooutzz.ente-auth").join("cache.json")
}

/// The cache of the vault.
pub struct Cache {
    file: PathBuf,
    pub state: State,
}

impl Cache {
    /// Reads the cache, or starts an empty one.
    pub fn load() -> Self {
        let file = path();
        let state = std::fs::read_to_string(&file)
            .ok()
            .and_then(|text| serde_json::from_str::<State>(&text).ok())
            .filter(|state| state.version == VERSION)
            .unwrap_or_default();
        Self { file, state }
    }

    /// Whether the cache holds anything.
    pub fn is_empty(&self) -> bool {
        self.state.wrapped_key.is_none() && self.state.entities.is_empty()
    }

    /// The key of the vault the cache was filled with.
    pub fn wrapped_key(&self) -> Option<&WrappedKey> {
        self.state.wrapped_key.as_ref()
    }

    /// Starts the cache over with a key of the vault.
    pub fn reset(&mut self, wrapped: WrappedKey) {
        self.state = State {
            version: VERSION,
            wrapped_key: Some(wrapped),
            cursor: 0,
            entities: BTreeMap::new(),
        };
    }

    /// The codes that changed since the cursor, and where to ask from next.
    ///
    /// A page that is not full moves the cursor to its newest row; a full one
    /// steps back one, so the rows that share the newest moment are read
    /// again instead of being skipped.
    pub fn apply(&mut self, fetched: Vec<AuthEntity>, limit: usize) -> bool {
        let has_more = fetched.len() >= limit;
        let newest = fetched.iter().map(|entity| entity.updated_at).max();

        for entity in fetched {
            if entity.is_deleted {
                self.state.entities.remove(&entity.id);
                continue;
            }
            let (Some(encrypted_data), Some(header)) = (entity.encrypted_data, entity.header)
            else {
                self.state.entities.remove(&entity.id);
                continue;
            };
            self.state.entities.insert(
                entity.id,
                SealedCode {
                    updated_at: entity.updated_at,
                    encrypted_data,
                    header,
                },
            );
        }

        self.state.cursor = match newest {
            None => self.state.cursor,
            Some(newest) if !has_more => newest,
            Some(newest) => newest - 1,
        };
        has_more
    }

    /// Writes the cache, so that the next read is answered from the disk.
    pub fn save(&self) -> Result<()> {
        use std::os::unix::fs::PermissionsExt;

        let directory = self
            .file
            .parent()
            .ok_or_else(|| anyhow!("the cache has no directory"))?;
        std::fs::create_dir_all(directory)
            .with_context(|| format!("could not create {}", directory.display()))?;

        let text = serde_json::to_vec(&self.state)?;
        let temporary = self.file.with_extension("tmp");
        {
            let mut file = std::fs::OpenOptions::new()
                .write(true)
                .create(true)
                .truncate(true)
                .open(&temporary)
                .with_context(|| format!("could not write {}", temporary.display()))?;
            // Only the owner reads the cache, the way the Ente client keeps
            // its own data.
            file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
            file.write_all(&text)?;
            file.sync_all()?;
        }
        std::fs::rename(&temporary, &self.file)
            .with_context(|| format!("could not write {}", self.file.display()))?;
        Ok(())
    }

    /// The sealed codes of the cache.
    pub fn codes(&self) -> impl Iterator<Item = (&String, &SealedCode)> {
        self.state.entities.iter()
    }
}
