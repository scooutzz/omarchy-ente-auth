//! The one time passwords of the codes.
//!
//! The codes of the vault are time based: a secret is turned into a number
//! that changes every thirty seconds. The secrets are only base32, and the
//! number is cut out of an HMAC of the secret and the time.

use anyhow::{anyhow, bail, Result};
use hmac::{Hmac, Mac};
use sha1::Sha1;
use sha2::{Sha256, Sha512};

/// The algorithm a code uses.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Algorithm {
    Sha1,
    Sha256,
    Sha512,
}

impl Algorithm {
    /// Reads the algorithm out of a link.
    pub fn parse(value: &str) -> Result<Self> {
        let value = value.trim().to_ascii_lowercase();
        let value = value.strip_prefix("algorithm.").unwrap_or(&value);
        match value.replace('-', "").as_str() {
            "sha1" | "" => Ok(Self::Sha1),
            "sha256" => Ok(Self::Sha256),
            "sha512" => Ok(Self::Sha512),
            _ => bail!("unsupported algorithm: {value}"),
        }
    }
}

/// Reads a secret that is only base32.
pub fn decode_secret(secret: &str) -> Result<Vec<u8>> {
    let secret = secret.trim().replace(' ', "");
    let mut bytes = Vec::new();
    let mut buffer = 0u32;
    let mut bits = 0;
    for byte in secret.trim_end_matches('=').bytes().map(|byte| byte.to_ascii_uppercase()) {
        let value = match byte {
            b'A'..=b'Z' => byte - b'A',
            b'2'..=b'7' => byte - b'2' + 26,
            _ => bail!("the secret is not base32"),
        };
        buffer = (buffer << 5) | u32::from(value);
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            bytes.push((buffer >> bits) as u8);
        }
    }
    if bytes.is_empty() {
        bail!("the secret is empty");
    }
    Ok(bytes)
}

/// The number of a code at a moment in time.
pub fn totp(
    secret: &[u8],
    time: u64,
    period: u64,
    digits: u32,
    algorithm: Algorithm,
) -> Result<String> {
    if period == 0 || !(1..=10).contains(&digits) {
        bail!("the parameters of the code are not valid");
    }
    let value = u64::from(truncate(secret, time / period, algorithm)?);
    Ok(format!(
        "{:0width$}",
        value % 10u64.pow(digits),
        width = digits as usize
    ))
}

/// The number of a Steam code at a moment in time.
pub fn steam(secret: &[u8], time: u64) -> Result<String> {
    let alphabet = b"23456789BCDFGHJKMNPQRTVWXY";
    let mut value = truncate(secret, time / 30, Algorithm::Sha1)?;
    Ok((0..5)
        .map(|_| {
            let letter = alphabet[value as usize % alphabet.len()] as char;
            value /= alphabet.len() as u32;
            letter
        })
        .collect())
}

/// The moment in time a code stops being valid.
pub fn valid_until(time: u64, period: u64) -> u64 {
    (time / period + 1) * period
}

fn digest<M: Mac + hmac::KeyInit>(secret: &[u8], counter: u64) -> Result<Vec<u8>> {
    let mut mac = M::new_from_slice(secret).map_err(|_| anyhow!("the secret is not valid"))?;
    mac.update(&counter.to_be_bytes());
    Ok(mac.finalize().into_bytes().to_vec())
}

fn truncate(secret: &[u8], counter: u64, algorithm: Algorithm) -> Result<u32> {
    let digest = match algorithm {
        Algorithm::Sha1 => digest::<Hmac<Sha1>>(secret, counter),
        Algorithm::Sha256 => digest::<Hmac<Sha256>>(secret, counter),
        Algorithm::Sha512 => digest::<Hmac<Sha512>>(secret, counter),
    }?;
    let offset = (digest[digest.len() - 1] & 15) as usize;
    let bytes = &digest[offset..offset + 4];
    Ok(u32::from_be_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]) & 0x7fff_ffff)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_rfc6238_vectors_hold() {
        let sha1 = b"12345678901234567890";
        let sha256 = b"12345678901234567890123456789012";
        let sha512 =
            b"1234567890123456789012345678901234567890123456789012345678901234";
        for (time, expected) in [
            (59, ["94287082", "46119246", "90693936"]),
            (1111111109, ["07081804", "68084774", "25091201"]),
            (1111111111, ["14050471", "67062674", "99943326"]),
            (1234567890, ["89005924", "91819424", "93441116"]),
            (2000000000, ["69279037", "90698825", "38618901"]),
            (20000000000, ["65353130", "77737706", "47863826"]),
        ] {
            assert_eq!(
                totp(sha1, time, 30, 8, Algorithm::Sha1).unwrap(),
                expected[0]
            );
            assert_eq!(
                totp(sha256, time, 30, 8, Algorithm::Sha256).unwrap(),
                expected[1]
            );
            assert_eq!(
                totp(sha512, time, 30, 8, Algorithm::Sha512).unwrap(),
                expected[2]
            );
        }
    }

    #[test]
    fn a_secret_is_read_from_base32() {
        assert_eq!(
            decode_secret("JBSWY3DPEHPK3PXP").unwrap(),
            b"Hello!\xde\xad\xbe\xef".to_vec()
        );
    }
}
