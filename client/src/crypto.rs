//! The cryptography the Ente Auth vault is protected with.
//!
//! The vault is protected the way the Ente client protects it: a libsodium
//! secret stream (XChaCha20-Poly1305) carries the codes of the vault, and a
//! secret box (XSalsa20-Poly1305) carries the key of the vault itself.
//!
//! The implementations live in the `crypto_secretstream` and
//! `crypto_secretbox` crates, which are the same ones the Ente client uses,
//! so both can read each other's vaults.

use anyhow::{anyhow, bail, Result};
use base64::engine::general_purpose::{STANDARD, URL_SAFE};
use base64::Engine;
use crypto_secretbox::aead::{Aead, KeyInit};
use crypto_secretbox::{Key as BoxKey, Nonce as BoxNonce, XSalsa20Poly1305};
use crypto_secretstream::{Header as StreamHeader, Key as StreamKey, PullStream, PushStream, Tag};
use rand_core::{OsRng, RngCore};

/// The length of the key of the vault, in bytes.
pub const KEY_BYTES: usize = 32;
/// The length of the nonce of a secret box, in bytes.
pub const NONCE_BYTES: usize = 24;
/// The length of the header of a secret stream, in bytes.
pub const HEADER_BYTES: usize = 24;

/// A key of the vault.
#[derive(Clone)]
pub struct Key(pub [u8; KEY_BYTES]);

impl Key {
    /// Reads a key from a slice of exactly thirty two bytes.
    pub fn from_slice(bytes: &[u8]) -> Result<Self> {
        let bytes: [u8; KEY_BYTES] = bytes
            .try_into()
            .map_err(|_| anyhow!("the key has the wrong length"))?;
        Ok(Self(bytes))
    }

    /// The bytes of the key.
    pub fn as_bytes(&self) -> &[u8; KEY_BYTES] {
        &self.0
    }
}

/// Opens a secret stream: the shape the Ente client uses for the codes of
/// the vault.
///
/// The sealed value carries the tag of the stream in its first byte and the
/// mac of the message in its last ones; both are taken care of here.
pub fn open_stream(sealed: &[u8], header: &[u8], key: &Key) -> Result<Vec<u8>> {
    let header = StreamHeader::try_from(header).map_err(|_| anyhow!("invalid header"))?;
    let key = StreamKey::from(*key.as_bytes());
    let mut stream = PullStream::init(header, &key);

    let mut buffer = sealed.to_vec();
    stream
        .pull(&mut buffer, &[])
        .map_err(|_| anyhow!("the value was not sealed with this key"))?;
    Ok(buffer)
}

/// Seals a value with a secret stream, returning the sealed value and the
/// header that opens it.
pub fn seal_stream(plain: &[u8], key: &Key) -> Result<(Vec<u8>, Vec<u8>)> {
    let key = StreamKey::from(*key.as_bytes());
    let (header, mut stream) = PushStream::init(OsRng, &key);
    let mut buffer = plain.to_vec();
    stream
        .push(&mut buffer, &[], Tag::Final)
        .map_err(|_| anyhow!("could not seal the value"))?;
    Ok((buffer, header.as_ref().to_vec()))
}

/// Opens a secret box: the shape the Ente client uses for the key of the
/// vault.
///
/// The sealed value carries the mac in its first bytes, the way the Ente
/// client writes it.
pub fn open_box(cipher: &[u8], nonce: &[u8], key: &Key) -> Result<Vec<u8>> {
    if nonce.len() != NONCE_BYTES {
        bail!("the nonce has the wrong length");
    }
    let nonce = BoxNonce::from_slice(nonce);
    let box_ = XSalsa20Poly1305::new(BoxKey::from_slice(key.as_bytes()));
    box_
        .decrypt(&nonce, cipher)
        .map_err(|_| anyhow!("the box did not open with this key"))
}

/// Seals a value with a secret box, returning the sealed value and the nonce
/// that opens it.
pub fn seal_box(plain: &[u8], key: &Key) -> Result<(Vec<u8>, Vec<u8>)> {
    let box_ = XSalsa20Poly1305::new(BoxKey::from_slice(key.as_bytes()));
    let mut nonce = [0u8; NONCE_BYTES];
    OsRng.fill_bytes(&mut nonce);
    let nonce = BoxNonce::from_slice(&nonce);
    let cipher = box_
        .encrypt(&nonce, plain)
        .map_err(|_| anyhow!("could not seal the value"))?;
    Ok((cipher, nonce.to_vec()))
}

/// Decodes a value the Ente client sealed, given the base64 text and the
/// base64 header.
pub fn open_sealed(text: &str, header: &str, key: &Key) -> Result<Vec<u8>> {
    let sealed = STANDARD
        .decode(text)
        .map_err(|error| anyhow!("invalid sealed value: {error}"))?;
    let header = STANDARD
        .decode(header)
        .map_err(|error| anyhow!("invalid header: {error}"))?;
    open_stream(&sealed, &header, key)
}

/// Seals a value the way the Ente client does, returning the base64 text and
/// the base64 header.
pub fn seal_value(plain: &[u8], key: &Key) -> Result<(String, String)> {
    let (sealed, header) = seal_stream(plain, key)?;
    Ok((STANDARD.encode(sealed), STANDARD.encode(header)))
}

/// Opens a secret box given the base64 cipher and the base64 nonce.
pub fn open_secretbox(cipher: &str, nonce: &str, key: &Key) -> Result<Vec<u8>> {
    let cipher = STANDARD
        .decode(cipher)
        .map_err(|error| anyhow!("invalid cipher: {error}"))?;
    let nonce = STANDARD
        .decode(nonce)
        .map_err(|error| anyhow!("invalid nonce: {error}"))?;
    open_box(&cipher, &nonce, key)
}

/// Seals a secret box, returning the base64 cipher and the base64 nonce.
pub fn seal_secretbox(plain: &[u8], key: &Key) -> Result<(String, String)> {
    let (cipher, nonce) = seal_box(plain, key)?;
    Ok((STANDARD.encode(cipher), STANDARD.encode(nonce)))
}

/// Decodes a token the way the Ente client encodes it for the header.
pub fn encode_token(token: &[u8]) -> String {
    URL_SAFE.encode(token)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key() -> Key {
        Key([7u8; KEY_BYTES])
    }

    #[test]
    fn a_stream_round_trips() {
        let plain = b"a code that only the vault knows";
        let (sealed, header) = seal_stream(plain, &key()).expect("the value is sealed");
        let opened = open_stream(&sealed, &header, &key()).expect("the value opens");
        assert_eq!(opened, plain);
    }

    #[test]
    fn a_stream_refuses_a_wrong_key() {
        let (sealed, header) = seal_stream(b"secret", &key()).expect("the value is sealed");
        let wrong = Key([8u8; KEY_BYTES]);
        assert!(open_stream(&sealed, &header, &wrong).is_err());
    }

    #[test]
    fn a_box_round_trips() {
        let plain = b"the key of the vault";
        let (cipher, nonce) = seal_box(plain, &key()).expect("the value is sealed");
        assert_eq!(open_box(&cipher, &nonce, &key()).unwrap(), plain);
    }

    #[test]
    fn a_box_refuses_a_wrong_key() {
        let (cipher, nonce) = seal_box(b"secret", &key()).expect("the value is sealed");
        let wrong = Key([8u8; KEY_BYTES]);
        assert!(open_box(&cipher, &nonce, &wrong).is_err());
    }
}
