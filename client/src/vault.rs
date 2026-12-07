//! The vault of codes: reading them, adding one, changing one and removing
//! one.
//!
//! Every code of the vault is one otpauth:// link, sealed with the key of
//! the vault. The notes and the tags of a code travel with it, in the
//! codeDisplay part of the link.

use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use url::Url;

use crate::api::{Client, CreateEntityRequest, UpdateEntityRequest};
use crate::cache::Cache;
use crate::crypto::{self, Key};
use crate::local::Session;
use crate::otp::{self, Algorithm};

/// What the vault holds beside a code: the notes, the tags and the rest.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Display {
    #[serde(rename = "pinned", default)]
    pub pinned: bool,
    #[serde(rename = "trashed", default)]
    pub trashed: bool,
    #[serde(rename = "lastUsedAt", default)]
    pub last_used_at: i64,
    #[serde(rename = "tapCount", default)]
    pub tap_count: i64,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(rename = "note", default)]
    pub note: String,
    #[serde(default)]
    pub position: i64,
    #[serde(rename = "iconSrc", default = "default_icon_src")]
    pub icon_src: String,
    #[serde(rename = "iconID", default)]
    pub icon_id: String,
}

/// The icon a code carries when it has none of its own.
fn default_icon_src() -> String {
    "ente".to_string()
}

/// The kind of a code.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Totp,
    Hotp,
    Steam,
}

impl Kind {
    /// The name the kind is known by.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Totp => "totp",
            Self::Hotp => "hotp",
            Self::Steam => "steam",
        }
    }
}

/// One code of the vault.
#[derive(Debug, Clone)]
pub struct Code {
    /// The id the server knows the code by.
    pub id: String,
    /// The link the vault holds.
    pub link: String,
    /// The issuer of the code.
    pub issuer: String,
    /// The account the code belongs to.
    pub account: String,
    /// The secret of the code.
    pub secret: String,
    /// The kind of the code.
    pub kind: Kind,
    /// The number of digits of the code.
    pub digits: u32,
    /// The seconds a code lasts.
    pub period: u32,
    /// The algorithm of the code.
    pub algorithm: Algorithm,
    /// Whether the code is in the trash.
    pub trashed: bool,
    /// The notes of the code.
    pub note: String,
    /// The tags of the code.
    pub tags: Vec<String>,
    /// Whether the code is pinned.
    pub pinned: bool,
}

impl Code {
    /// Reads a code from the link the vault holds.
    pub fn from_link(id: &str, link: &str) -> Result<Self> {
        let link = link.trim_end().replace('#', "%23");
        let url = Url::parse(&link).with_context(|| format!("that is not a code: {link}"))?;

        let label = url.path().trim_start_matches('/');
        let label = percent_decode(label);

        let query: std::collections::HashMap<String, String> =
            url.query_pairs().into_owned().collect();

        let mut issuer = query.get("issuer").cloned().unwrap_or_default();
        if issuer.is_empty() {
            issuer = label
                .split_once(':')
                .map(|(issuer, _)| issuer.to_string())
                .unwrap_or_else(|| label.clone());
        }
        let account = label
            .strip_prefix(&format!("{issuer}:"))
            .map(str::to_string)
            .or_else(|| label.split_once(':').map(|(_, account)| account.to_string()))
            .unwrap_or_else(|| label.clone());

        let kind = match url.host_str().unwrap_or_default().to_ascii_lowercase().as_str() {
            "totp" if issuer.eq_ignore_ascii_case("steam") => Kind::Steam,
            "totp" => Kind::Totp,
            "steam" => Kind::Steam,
            "hotp" => Kind::Hotp,
            _ => bail!("that link holds no code"),
        };

        let secret = query
            .get("secret")
            .cloned()
            .ok_or_else(|| anyhow!("that link holds no secret"))?;

        let digits = query
            .get("digits")
            .and_then(|value| value.parse().ok())
            .unwrap_or(6);
        let period = query
            .get("period")
            .and_then(|value| value.parse().ok())
            .unwrap_or(30);
        let algorithm = Algorithm::parse(query.get("algorithm").map_or("sha1", String::as_str))?;

        let mut display = Display::default();
        if let Some(value) = query.get("codeDisplay") {
            if let Ok(parsed) = serde_json::from_str::<Display>(value) {
                display = parsed;
            }
        }

        Ok(Self {
            id: id.to_string(),
            // The canonical form of the link, so that whatever reads it
            // again gets something well formed.
            link: url.to_string(),
            issuer,
            account,
            secret,
            kind,
            digits,
            period,
            algorithm,
            trashed: display.trashed,
            note: display.note,
            tags: display.tags,
            pinned: display.pinned,
        })
    }

    /// The name the code is shown by.
    pub fn name(&self) -> String {
        match (self.issuer.is_empty(), self.account.is_empty()) {
            (true, _) => self.account.clone(),
            (_, true) => self.issuer.clone(),
            _ => format!("{} ({})", self.issuer, self.account),
        }
    }

    /// The number of the code at a moment in time, and the moment it stops
    /// being valid.
    pub fn generate(&self, time: u64) -> Result<(String, u64)> {
        if self.kind == Kind::Hotp {
            bail!("HOTP codes are not supported yet");
        }
        let secret = otp::decode_secret(&self.secret)?;
        if self.kind == Kind::Steam {
            return Ok((otp::steam(&secret, time)?, otp::valid_until(time, 30)));
        }
        let value = otp::totp(&secret, time, self.period as u64, self.digits, self.algorithm)?;
        Ok((value, otp::valid_until(time, self.period as u64)))
    }

    /// Builds the link of a code, with the notes and the tags in it.
    pub fn to_link(
        issuer: &str,
        account: &str,
        secret: &str,
        kind: &str,
        digits: u32,
        period: u32,
        note: &str,
        tags: &[String],
    ) -> String {
        let label = if account.is_empty() {
            issuer.to_string()
        } else if issuer.is_empty() {
            account.to_string()
        } else {
            format!("{issuer}:{account}")
        };

        let mut url = Url::parse(&format!("otpauth://{kind}/{}", percent_encode(&label)))
            .unwrap_or_else(|_| Url::parse("otpauth://totp/").expect("a static url"));
        url.query_pairs_mut()
            .append_pair("secret", secret)
            .append_pair("issuer", issuer);

        let display = Display {
            note: note.to_string(),
            tags: tags.to_vec(),
            ..Display::default()
        };
        if let Ok(json) = serde_json::to_string(&display) {
            url.query_pairs_mut().append_pair("codeDisplay", &json);
        }
        if kind == "totp" {
            url.query_pairs_mut()
                .append_pair("digits", &digits.to_string())
                .append_pair("period", &period.to_string());
        }

        url.to_string()
    }
}

/// The vault, opened with the keys of an account.
pub struct Vault {
    client: Client,
    key: Key,
    cache: Cache,
}

impl Vault {
    /// Opens the vault of the account.
    ///
    /// When the vault is opened offline, the key comes from the cache and the
    /// server is never asked.
    pub fn open(session: &Session, offline: bool) -> Result<Self> {
        let client = Client::new(&session.origin, session.token.clone())?;
        let mut cache = Cache::load();

        // The server hands the key of the vault over wrapped with the master
        // key of the account.
        let wrapped = if offline {
            cache
                .wrapped_key()
                .cloned()
                .ok_or_else(|| anyhow!("there is no cache to read offline"))?
        } else {
            let fetched = client.auth_key().context("could not read the key of the vault")?;
            if fetched.user_id != session.user_id {
                bail!("the vault belongs to another account");
            }
            let wrapped = crate::cache::WrappedKey {
                encrypted_key: fetched.encrypted_key,
                header: fetched.header,
            };
            // A new key of the vault means the cache is sealed with a key
            // that no longer opens it.
            if cache.wrapped_key() != Some(&wrapped) {
                cache.reset(wrapped.clone());
            }
            wrapped
        };

        let opened =
            crypto::open_secretbox(&wrapped.encrypted_key, &wrapped.header, &session.master_key)
                .context("could not open the key of the vault")?;
        let key = Key::from_slice(&opened).context("the key of the vault is not a key")?;

        Ok(Self { client, key, cache })
    }

    /// Brings the cache up to date with the server.
    pub fn refresh(&mut self) -> Result<()> {
        loop {
            let fetched = self
                .client
                .entity_diff(self.cache.state.cursor, PAGE)
                .context("could not read the codes of the vault")?;
            if !self.cache.apply(fetched, PAGE) {
                break;
            }
        }
        self.cache.save()
    }

    /// Every code of the vault, the ones in the trash left out.
    pub fn codes(&self) -> Result<Vec<Code>> {
        self.all_codes()
            .map(|codes| codes.into_iter().filter(|code| !code.trashed).collect())
    }

    /// Every code of the vault, the ones in the trash included.
    pub fn all_codes(&self) -> Result<Vec<Code>> {
        let mut codes = Vec::new();
        for (id, sealed) in self.cache.codes() {
            let plain = crypto::open_sealed(&sealed.encrypted_data, &sealed.header, &self.key)
                .with_context(|| format!("could not open the code {id}"))?;

            // The vault holds the link as a json string.
            let link: String = serde_json::from_slice(&plain)
                .with_context(|| format!("could not read the code {id}"))?;
            codes.push(Code::from_link(id, &link)?);
        }
        Ok(codes)
    }

    /// Adds a code, given as an otpauth:// link.
    pub fn add(&mut self, link: &str) -> Result<String> {
        let (encrypted, header) = self.seal(link)?;
        let created = self
            .client
            .create_entity(&CreateEntityRequest {
                encrypted_data: encrypted,
                header,
            })
            .context("could not add the code")?;
        self.refresh()?;
        Ok(created.id)
    }

    /// Changes a code, given as an otpauth:// link.
    ///
    /// The link only has to say what changes: the parts the code already
    /// carries and the new link leaves out are kept, so that an edit cannot
    /// quietly drop the notes, the tags or the counter of a code.
    pub fn update(&mut self, id: &str, link: &str) -> Result<()> {
        let link = self.carry_over(id, link)?;
        let (encrypted, header) = self.seal(&link)?;
        self.client
            .update_entity(&UpdateEntityRequest {
                id: id.to_string(),
                encrypted_data: encrypted,
                header,
            })
            .context("could not change the code")?;
        self.refresh()
    }

    /// Adds to a link the parts the code already has and the link leaves out.
    fn carry_over(&self, id: &str, link: &str) -> Result<String> {
        let existing = self
            .all_codes()?
            .into_iter()
            .find(|code| code.id == id)
            .ok_or_else(|| anyhow!("no code with the id {id}"))?;

        let old = Url::parse(&existing.link)
            .with_context(|| format!("the code {id} does not hold a link"))?;
        let mut new = Url::parse(link).context("that is not an otpauth:// link")?;

        let carried: Vec<(String, String)> = old
            .query_pairs()
            .filter(|(name, _)| !new.query_pairs().any(|(other, _)| other == *name))
            .map(|(name, value)| (name.into_owned(), value.into_owned()))
            .collect();
        if carried.is_empty() {
            return Ok(link.to_string());
        }

        {
            let mut query = new.query_pairs_mut();
            for (name, value) in carried {
                query.append_pair(&name, &value);
            }
        }
        Ok(new.to_string())
    }

    /// Removes a code.
    pub fn delete(&mut self, id: &str) -> Result<()> {
        self.client
            .delete_entity(id)
            .context("could not remove the code")?;
        self.refresh()
    }

    fn seal(&self, link: &str) -> Result<(String, String)> {
        // The vault holds the link as a json string.
        let json = serde_json::to_string(link).unwrap_or_else(|_| "\"\"".to_string());
        let (sealed, header) = crypto::seal_stream(json.as_bytes(), &self.key)?;
        Ok((base64_encode(&sealed), base64_encode(&header)))
    }
}

/// How many codes are asked for at a time.
const PAGE: usize = 500;

/// Decodes the parts of a link the standard does not decode.
fn percent_decode(value: &str) -> String {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' && index + 2 < bytes.len() {
            if let Ok(byte) = u8::from_str_radix(&value[index + 1..index + 3], 16) {
                out.push(byte);
                index += 3;
                continue;
            }
        }
        out.push(bytes[index]);
        index += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Encodes the parts of a link the standard does not encode.
fn percent_encode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for byte in value.as_bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(*byte as char)
            }
            _ => out.push_str(&format!("%{byte:02X}")),
        }
    }
    out
}

/// Encodes bytes the way the server keeps them.
fn base64_encode(bytes: &[u8]) -> String {
    use base64::engine::general_purpose::STANDARD;
    use base64::Engine;
    STANDARD.encode(bytes)
}

/// Checks that a link holds a secret.
pub fn check_link(link: &str) -> Result<()> {
    if !link.starts_with("otpauth://") {
        bail!("that is not an otpauth:// link");
    }
    let url = Url::parse(link).map_err(|_| anyhow!("that is not an otpauth:// link"))?;
    if !url
        .query_pairs()
        .any(|(name, value)| name == "secret" && !value.is_empty())
    {
        bail!("that link holds no secret");
    }
    Ok(())
}
