//! The Ente Auth API, the part the vault lives on.

use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};

/// The key of the vault, as the server hands it over: still wrapped with the
/// master key of the account.
#[derive(Debug, Deserialize)]
pub struct AuthKey {
    #[serde(rename = "userID")]
    pub user_id: i64,
    #[serde(rename = "encryptedKey")]
    pub encrypted_key: String,
    pub header: String,
}

/// One sealed code of the vault.
#[derive(Debug, Clone, Deserialize)]
pub struct AuthEntity {
    pub id: String,
    #[serde(rename = "encryptedData")]
    pub encrypted_data: Option<String>,
    pub header: Option<String>,
    #[serde(rename = "isDeleted")]
    pub is_deleted: bool,
    #[serde(rename = "createdAt")]
    pub created_at: i64,
    #[serde(rename = "updatedAt")]
    pub updated_at: i64,
}

/// What the server wants when a code is created.
#[derive(Debug, Serialize)]
pub struct CreateEntityRequest {
    #[serde(rename = "encryptedData")]
    pub encrypted_data: String,
    pub header: String,
}

/// What the server wants when a code is changed.
#[derive(Debug, Serialize)]
pub struct UpdateEntityRequest {
    pub id: String,
    #[serde(rename = "encryptedData")]
    pub encrypted_data: String,
    pub header: String,
}

/// A client of the Ente Auth API.
pub struct Client {
    http: reqwest::blocking::Client,
    base: String,
    token: String,
}

impl Client {
    /// A client that talks to the server at `base` with the given token.
    pub fn new(base: &str, token: String) -> Result<Self> {
        let http = reqwest::blocking::Client::builder()
            .timeout(std::time::Duration::from_secs(30))
            .build()?;
        Ok(Self {
            http,
            base: base.trim_end_matches('/').to_string(),
            token,
        })
    }

    fn request(&self, method: reqwest::Method, path: &str) -> reqwest::blocking::RequestBuilder {
        self.http
            .request(method, format!("{}{}", self.base, path))
            .header("X-Auth-Token", &self.token)
            .header("X-Client-Package", "io.ente.auth")
    }

    /// Sends a request, telling a server that could not be reached apart from
    /// a server that answered.
    fn send(
        request: reqwest::blocking::RequestBuilder,
    ) -> Result<reqwest::blocking::Response> {
        request
            .send()
            .map_err(|error| anyhow!("could not reach the server: {error}"))
    }

    /// The key of the vault, still wrapped.
    pub fn auth_key(&self) -> Result<AuthKey> {
        let response = Self::send(self.request(reqwest::Method::GET, "/authenticator/key"))?;
        let response = check(response)?;
        Ok(response.json::<AuthKey>()?)
    }

    /// The codes that changed since a moment in time.
    pub fn entity_diff(&self, since_time: i64, limit: usize) -> Result<Vec<AuthEntity>> {
        let response = Self::send(
            self.request(reqwest::Method::GET, "/authenticator/entity/diff")
                .query(&[("sinceTime", since_time.to_string()), ("limit", limit.to_string())]),
        )?;
        let response = check(response)?;
        #[derive(Deserialize)]
        struct Diff {
            diff: Vec<AuthEntity>,
        }
        Ok(response.json::<Diff>()?.diff)
    }

    /// Adds a code to the vault.
    pub fn create_entity(&self, request: &CreateEntityRequest) -> Result<AuthEntity> {
        let response = Self::send(
            self.request(reqwest::Method::POST, "/authenticator/entity")
                .json(request),
        )?;
        let response = check(response)?;
        Ok(response.json::<AuthEntity>()?)
    }

    /// Changes a code of the vault.
    pub fn update_entity(&self, request: &UpdateEntityRequest) -> Result<()> {
        let response = Self::send(
            self.request(reqwest::Method::PUT, "/authenticator/entity")
                .json(request),
        )?;
        check(response)?;
        Ok(())
    }

    /// Removes a code of the vault.
    pub fn delete_entity(&self, id: &str) -> Result<()> {
        let response = Self::send(
            self.request(reqwest::Method::DELETE, "/authenticator/entity")
                .query(&[("id", id)]),
        )?;
        check(response)?;
        Ok(())
    }
}

/// Turns an answer that is not a success into an error that says what went
/// wrong.
fn check(response: reqwest::blocking::Response) -> Result<reqwest::blocking::Response> {
    let status = response.status();
    if status.is_success() {
        return Ok(response);
    }
    let body = response.text().unwrap_or_default();
    bail!("the server answered {}: {}", status, body.trim());
}
