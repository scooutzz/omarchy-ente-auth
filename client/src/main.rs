//! A client for the Ente Auth vault.
//!
//! The codes of the vault are read from the server and sealed with the key
//! of the account, so this client needs the state the Ente client keeps on
//! this machine: the key in the keyring, and the vault of the account.
//!
//! ```text
//! ente-client status            # whether the vault opens
//! ente-client list              # every code
//! ente-client view <id>         # the number of a code right now
//! ente-client show <id>         # the link of a code
//! ente-client export            # every code, as otpauth:// links
//! ente-client add <link>        # add a code
//! ente-client edit <id> <link>  # change a code
//! ente-client delete <id>       # remove a code
//! ```
//!
//! The codes are cached the way the server keeps them, sealed, so a read
//! that follows a read is answered from the disk, and `--offline` never
//! touches the network.

mod api;
mod cache;
mod crypto;
mod local;
mod otp;
mod vault;

use anyhow::{Context, Result};
use clap::{Parser, Subcommand};
use serde::Serialize;

use local::Session;
use vault::Vault;

/// The summary of a code, the way the Ente client shows it.
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct Summary {
    id: String,
    name: String,
    issuer: String,
    account_name: String,
    #[serde(rename = "type")]
    kind: String,
}

/// A code with its number, the way the Ente client shows it.
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct View {
    #[serde(flatten)]
    summary: Summary,
    otp: String,
    valid_until: String,
}

#[derive(Parser)]
#[command(name = "ente-client", about = "A client for the Ente Auth vault.", version)]
struct Cli {
    /// Whether the answer is a json object instead of text.
    #[arg(long, global = true)]
    json: bool,

    /// Whether the server is left alone and the cache answers.
    #[arg(long, global = true)]
    offline: bool,

    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Whether the vault opens.
    Status,
    /// Every code of the vault.
    List,
    /// The number of a code right now.
    View { id: String },
    /// The link of a code, so that it can be changed.
    Show { id: String },
    /// Every code of the vault, as otpauth:// links.
    Export,
    /// Add a code, given as an otpauth:// link.
    Add { link: String },
    /// Change a code, given as an otpauth:// link.
    Edit { id: String, link: String },
    /// Remove a code.
    Delete { id: String },
}

fn main() -> Result<()> {
    let cli = Cli::parse();

    let session = Session::open().context("could not open the session of the account")?;
    let mut vault =
        Vault::open(&session, cli.offline).context("could not open the vault")?;

    // A read that is not offline brings the cache up to date first, so the
    // reads that follow are answered from the disk.
    if !cli.offline && matches!(cli.command, Command::List | Command::View { .. } | Command::Export) {
        vault.refresh().context("could not reach the server")?;
    }

    match cli.command {
        Command::Status => {
            let codes = vault.codes().map(|codes| codes.len()).unwrap_or(0);
            if cli.json {
                println!(
                    "{}",
                    serde_json::json!({
                        "email": session.email,
                        "userId": session.user_id,
                        "origin": session.origin,
                        "codes": codes,
                        "offline": cli.offline,
                    })
                );
            } else {
                println!("account: {} ({})", session.email, session.user_id);
                println!("server:  {}", session.origin);
                println!("codes:   {codes}");
            }
        }
        Command::List => {
            let codes = vault.codes()?;
            if cli.json {
                let summaries: Vec<Summary> = codes.iter().map(summary).collect();
                println!("{}", serde_json::to_string(&summaries)?);
            } else {
                for code in &codes {
                    println!(
                        "{}\t{}\t{}\t{}",
                        code.id,
                        code.issuer,
                        code.account,
                        code.kind.as_str()
                    );
                }
            }
        }
        Command::View { id } => {
            let codes = vault.codes()?;
            let code = codes
                .iter()
                .find(|code| code.id == id)
                .ok_or_else(|| anyhow::anyhow!("no code with the id {id}"))?;

            let time = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .context("the clock of the computer is before the Unix epoch")?
                .as_secs();
            let (number, valid_until) = code.generate(time)?;

            if cli.json {
                let view = View {
                    summary: summary(code),
                    otp: number,
                    valid_until: format_timestamp(valid_until),
                };
                println!("{}", serde_json::to_string(&view)?);
            } else {
                println!("{}\n{number}", code.name());
            }
        }
        Command::Show { id } => {
            let codes = vault.codes()?;
            let code = codes
                .iter()
                .find(|code| code.id == id)
                .ok_or_else(|| anyhow::anyhow!("no code with the id {id}"))?;
            println!("{}", code.link);
        }
        Command::Export => {
            for code in vault.codes()? {
                println!("{}", code.link);
            }
        }
        Command::Add { link } => {
            vault::check_link(&link)?;
            let id = vault.add(&link)?;
            println!("added {id}");
        }
        Command::Edit { id, link } => {
            vault::check_link(&link)?;
            vault.update(&id, &link)?;
            println!("changed {id}");
        }
        Command::Delete { id } => {
            vault.delete(&id)?;
            println!("removed {id}");
        }
    }

    Ok(())
}

/// The summary of a code.
fn summary(code: &vault::Code) -> Summary {
    Summary {
        id: code.id.clone(),
        name: code.name(),
        issuer: code.issuer.clone(),
        account_name: code.account.clone(),
        kind: code.kind.as_str().to_string(),
    }
}

/// Writes a moment in time the way the Ente client writes it.
fn format_timestamp(seconds: u64) -> String {
    chrono::DateTime::from_timestamp(seconds as i64, 0)
        .map(|time| time.to_rfc3339_opts(chrono::SecondsFormat::Secs, true))
        .unwrap_or_default()
}
