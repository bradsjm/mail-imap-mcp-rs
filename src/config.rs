//! Configuration module for IMAP accounts and server settings
//!
//! All configuration is loaded from environment variables following the pattern
//! `MAIL_IMAP_<SEGMENT>_<KEY>`. Account segments are discovered by scanning for
//! `MAIL_IMAP_*_HOST` variables.

use std::collections::BTreeMap;
use std::env;
use std::env::VarError;
use std::fs::File;
use std::io::BufReader;
use std::path::PathBuf;

use regex::Regex;
use rustls_pki_types::CertificateDer;
use secrecy::SecretString;

use crate::errors::{AppError, AppResult};

/// Environment value lookup: `Ok(Some)` is a Unicode value, `Ok(None)` is unset, and `Err` is a non-Unicode value.
type EnvLookup<'a> = &'a dyn Fn(&str) -> Result<Option<String>, VarError>;

/// Maximum accepted value for `MAIL_IMAP_CURSOR_TTL_SECONDS` in seconds (one year).
const MAX_CURSOR_TTL_SECONDS: u64 = 31_536_000;

/// IMAP account configuration
///
/// Holds connection details and credentials for a single IMAP account.
/// Passwords are stored using `SecretString` to prevent accidental logging.
#[derive(Debug, Clone)]
pub struct AccountConfig {
    /// Account identifier (lowercase, used as default `account_id` parameter)
    pub account_id: String,
    /// IMAP server hostname
    pub host: String,
    /// IMAP server port (typically 993 for TLS)
    pub port: u16,
    /// Whether to use TLS (currently enforced to `true`)
    pub secure: bool,
    /// Username for authentication
    pub user: String,
    /// Password stored in a type that prevents accidental logging
    pub pass: SecretString,
}

/// Server-wide configuration
///
/// Wraps all account configs and global server settings. Cloned into MCP tool
/// handlers via `Arc` for thread-safe shared access.
#[derive(Debug, Clone)]
pub struct ServerConfig {
    /// All configured accounts, keyed by `account_id`
    pub accounts: BTreeMap<String, AccountConfig>,
    /// Additional CA certificates trusted for IMAP TLS verification
    pub trusted_ca_certs: Vec<CertificateDer<'static>>,
    /// Whether write operations (copy, move, delete, flag updates) are enabled
    pub write_enabled: bool,
    /// TCP connection timeout in milliseconds
    pub connect_timeout_ms: u64,
    /// IMAP greeting/TLS handshake timeout in milliseconds
    pub greeting_timeout_ms: u64,
    /// Socket I/O timeout in milliseconds
    pub socket_timeout_ms: u64,
    /// Time-to-live for search cursors in seconds
    pub cursor_ttl_seconds: u64,
    /// Maximum number of cursors to retain (LRU eviction when exceeded)
    pub cursor_max_entries: usize,
    /// Time-to-live for cached read-only IMAP sessions in seconds
    pub read_session_cache_ttl_seconds: u64,
    /// Maximum idle read-only IMAP sessions cached per account
    pub read_session_cache_max_per_account: usize,
    /// Maximum number of completed write operations to retain in memory
    pub operation_max_entries: usize,
    /// Maximum number of bytes fetched from an IMAP message
    pub message_fetch_budget_bytes: usize,
    /// Maximum number of bytes decoded while processing an IMAP message
    #[allow(dead_code)]
    pub message_decode_budget_bytes: usize,
    /// Maximum depth of MIME nesting accepted while processing a message
    #[allow(dead_code)]
    pub mime_max_depth: usize,
    /// Maximum number of MIME parts accepted while processing a message
    #[allow(dead_code)]
    pub mime_max_parts: usize,
    /// Maximum number of attachment bytes extracted from an IMAP message
    pub attachment_extract_budget_bytes: usize,
}

impl ServerConfig {
    /// Load all configuration from environment variables
    ///
    /// Discovers accounts by scanning for `MAIL_IMAP_*_HOST` patterns.
    /// If no accounts are explicitly defined, a `default` account is required
    /// via `MAIL_IMAP_DEFAULT_HOST`, `MAIL_IMAP_DEFAULT_USER`, and
    /// `MAIL_IMAP_DEFAULT_PASS`.
    ///
    /// # Errors
    ///
    /// Returns `InvalidInput` if required environment variables are missing
    /// or malformed.
    ///
    /// # Example Environment
    ///
    /// ```text
    /// MAIL_IMAP_DEFAULT_HOST=imap.gmail.com
    /// MAIL_IMAP_DEFAULT_USER=user@gmail.com
    /// MAIL_IMAP_DEFAULT_PASS=app-password
    /// MAIL_IMAP_WORK_HOST=outlook.office365.com
    /// MAIL_IMAP_WORK_USER=user@company.com
    /// MAIL_IMAP_WORK_PASS=work-pass
    /// MAIL_IMAP_WRITE_ENABLED=false
    /// ```
    pub fn load_from_env() -> AppResult<Self> {
        // Build a lookup that preserves the distinction between unset and non-Unicode values.
        let lookup = |key: &str| match env::var(key) {
            Ok(value) => Ok(Some(value)),
            Err(VarError::NotPresent) => Ok(None),
            Err(error) => Err(error),
        };
        // Discover accounts from process environment keys only; non-Unicode keys are ignored.
        let keys = env::vars_os().filter_map(|(key, _)| key.into_string().ok());

        Self::load_from(lookup, keys)
    }

    /// Load configuration from an explicit environment source.
    ///
    /// `vars` reads one value, and `keys` supplies the names used for account
    /// discovery. Callers filter out keys that are not valid Unicode.
    fn load_from(
        vars: impl Fn(&str) -> Result<Option<String>, VarError>,
        keys: impl Iterator<Item = String>,
    ) -> AppResult<Self> {
        // Reuse one lookup reference for account parsing and server setting parsing.
        let lookup: EnvLookup<'_> = &vars;
        let account_pattern = Regex::new(r"^MAIL_IMAP_([A-Z0-9_]+)_HOST$")
            .map_err(|e| AppError::Internal(format!("invalid account regex: {e}")))?;

        let mut account_segments: Vec<String> = keys
            .filter_map(|key| {
                account_pattern
                    .captures(&key)
                    .and_then(|c| c.get(1).map(|m| m.as_str().to_owned()))
            })
            .collect();

        if account_segments.is_empty() {
            account_segments.push("DEFAULT".to_owned());
        }

        account_segments.sort();
        account_segments.dedup();

        let mut accounts = BTreeMap::new();
        for seg in account_segments {
            let account = load_account(lookup, &seg)?;
            accounts.insert(account.account_id.clone(), account);
        }

        Ok(Self {
            accounts,
            trusted_ca_certs: load_ca_certs_env(lookup, "MAIL_IMAP_CA_CERT_PATH")?,
            write_enabled: parse_bool_env(lookup, "MAIL_IMAP_WRITE_ENABLED", false)?,
            connect_timeout_ms: parse_u64_env(lookup, "MAIL_IMAP_CONNECT_TIMEOUT_MS", 30_000)?,
            greeting_timeout_ms: parse_u64_env(lookup, "MAIL_IMAP_GREETING_TIMEOUT_MS", 15_000)?,
            socket_timeout_ms: parse_u64_env(lookup, "MAIL_IMAP_SOCKET_TIMEOUT_MS", 300_000)?,
            cursor_ttl_seconds: parse_cursor_ttl_env(lookup)?,
            cursor_max_entries: parse_usize_env(lookup, "MAIL_IMAP_CURSOR_MAX_ENTRIES", 512)?,
            read_session_cache_ttl_seconds: parse_u64_env(
                lookup,
                "MAIL_IMAP_READ_SESSION_CACHE_TTL_SECONDS",
                120,
            )?,
            read_session_cache_max_per_account: parse_usize_env(
                lookup,
                "MAIL_IMAP_READ_SESSION_CACHE_MAX_PER_ACCOUNT",
                4,
            )?,
            operation_max_entries: parse_usize_env(lookup, "MAIL_IMAP_OPERATION_MAX_ENTRIES", 256)?,
            message_fetch_budget_bytes: parse_usize_env(
                lookup,
                "MAIL_IMAP_MESSAGE_FETCH_BUDGET_BYTES",
                8_388_608,
            )?,
            message_decode_budget_bytes: parse_usize_env(
                lookup,
                "MAIL_IMAP_MESSAGE_DECODE_BUDGET_BYTES",
                16_777_216,
            )?,
            mime_max_depth: parse_usize_env(lookup, "MAIL_IMAP_MIME_MAX_DEPTH", 32)?,
            mime_max_parts: parse_usize_env(lookup, "MAIL_IMAP_MIME_MAX_PARTS", 250)?,
            attachment_extract_budget_bytes: parse_usize_env(
                lookup,
                "MAIL_IMAP_ATTACHMENT_EXTRACT_BUDGET_BYTES",
                10_485_760,
            )?,
        })
    }

    /// Get account configuration by ID
    ///
    /// # Errors
    ///
    /// Returns `NotFound` if the account ID is not configured.
    pub fn get_account(&self, account_id: &str) -> AppResult<&AccountConfig> {
        self.accounts
            .get(account_id)
            .ok_or_else(|| AppError::NotFound(format!("account '{account_id}' is not configured")))
    }
}

/// Load a single account configuration from an explicit environment source
///
/// Reads `MAIL_IMAP_<SEGMENT>_HOST`, `_USER`, `_PASS`, `_PORT`, and `_SECURE`
/// through `vars`. Normalizes the segment name to lowercase for `account_id`
/// (except `DEFAULT` becomes `default`).
fn load_account(vars: EnvLookup<'_>, segment: &str) -> AppResult<AccountConfig> {
    let prefix = format!("MAIL_IMAP_{}_", sanitize_segment(segment));
    let host = required_env(vars, &format!("{prefix}HOST"))?;
    let user = required_env(vars, &format!("{prefix}USER"))?;
    let pass = required_env(vars, &format!("{prefix}PASS"))?;

    Ok(AccountConfig {
        account_id: if segment == "DEFAULT" {
            "default".to_owned()
        } else {
            segment.to_ascii_lowercase()
        },
        host,
        port: parse_u16_env(vars, &format!("{prefix}PORT"), 993)?,
        secure: parse_bool_env(vars, &format!("{prefix}SECURE"), true)?,
        user,
        pass: SecretString::new(pass.into()),
    })
}

/// Read a required environment variable, returning an error naming the key if missing or empty.
fn required_env(vars: EnvLookup<'_>, key: &str) -> AppResult<String> {
    match vars(key) {
        Ok(Some(value)) if !value.trim().is_empty() => Ok(value),
        _ => Err(AppError::InvalidInput(format!(
            "missing required environment variable: {key}"
        ))),
    }
}

/// Sanitize an account segment to uppercase alphanumeric/underscore
///
/// Non-alphanumeric characters are replaced with underscores, and leading/
/// trailing underscores are trimmed.
fn sanitize_segment(seg: &str) -> String {
    let mut out = String::with_capacity(seg.len());
    for ch in seg.chars() {
        if ch.is_ascii_alphanumeric() {
            out.push(ch.to_ascii_uppercase());
        } else {
            out.push('_');
        }
    }
    out.trim_matches('_').to_owned()
}

/// Parse a boolean environment variable with flexible values
///
/// Accepts: `1`, `true`, `yes`, `y`, `on` (truthy) or `0`, `false`, `no`,
/// `n`, `off` (falsy). Case-insensitive. Returns `default` if unset.
///
/// # Errors
///
/// Returns `InvalidInput` if the variable is set to an unrecognized value.
fn parse_bool_env(vars: EnvLookup<'_>, key: &str, default: bool) -> AppResult<bool> {
    match vars(key) {
        Ok(Some(value)) => parse_bool_value(&value).ok_or_else(|| {
            AppError::InvalidInput(format!(
                "invalid boolean environment variable {key}: '{value}'"
            ))
        }),
        Ok(None) | Err(VarError::NotPresent) => Ok(default),
        Err(VarError::NotUnicode(_)) => Err(AppError::InvalidInput(format!(
            "environment variable {key} contains non-unicode data"
        ))),
    }
}

fn parse_bool_value(value: &str) -> Option<bool> {
    match value.trim().to_ascii_lowercase().as_str() {
        "1" | "true" | "yes" | "y" | "on" => Some(true),
        "0" | "false" | "no" | "n" | "off" => Some(false),
        _ => None,
    }
}

/// Parse a `u16` environment variable with default fallback
///
/// Returns `default` if unset.
///
/// # Errors
///
/// Returns `InvalidInput` if the variable is set but not a valid `u16`.
fn parse_u16_env(vars: EnvLookup<'_>, key: &str, default: u16) -> AppResult<u16> {
    match vars(key) {
        Ok(Some(value)) => value.parse::<u16>().map_err(|_| {
            AppError::InvalidInput(format!("invalid u16 environment variable {key}: '{value}'"))
        }),
        Ok(None) | Err(VarError::NotPresent) => Ok(default),
        Err(VarError::NotUnicode(_)) => Err(AppError::InvalidInput(format!(
            "environment variable {key} contains non-unicode data"
        ))),
    }
}

/// Parse a `u64` environment variable with default fallback
///
/// Returns `default` if unset.
///
/// # Errors
///
/// Returns `InvalidInput` if the variable is set but not a valid `u64`.
fn parse_u64_env(vars: EnvLookup<'_>, key: &str, default: u64) -> AppResult<u64> {
    match vars(key) {
        Ok(Some(value)) => value.parse::<u64>().map_err(|_| {
            AppError::InvalidInput(format!("invalid u64 environment variable {key}: '{value}'"))
        }),
        Ok(None) | Err(VarError::NotPresent) => Ok(default),
        Err(VarError::NotUnicode(_)) => Err(AppError::InvalidInput(format!(
            "environment variable {key} contains non-unicode data"
        ))),
    }
}

/// Parse `MAIL_IMAP_CURSOR_TTL_SECONDS` and reject values above one year.
///
/// Returns the default of 600 seconds when the variable is unset.
///
/// # Errors
///
/// Returns `InvalidInput` if the value is not a valid `u64` or exceeds
/// `MAX_CURSOR_TTL_SECONDS`.
fn parse_cursor_ttl_env(vars: EnvLookup<'_>) -> AppResult<u64> {
    let ttl = parse_u64_env(vars, "MAIL_IMAP_CURSOR_TTL_SECONDS", 600)?;
    if ttl > MAX_CURSOR_TTL_SECONDS {
        return Err(AppError::InvalidInput(format!(
            "MAIL_IMAP_CURSOR_TTL_SECONDS must not exceed {MAX_CURSOR_TTL_SECONDS} seconds"
        )));
    }
    Ok(ttl)
}

/// Parse a `usize` environment variable with default fallback
///
/// Returns `default` if unset.
///
/// # Errors
///
/// Returns `InvalidInput` if the variable is set but not a valid `usize`.
fn parse_usize_env(vars: EnvLookup<'_>, key: &str, default: usize) -> AppResult<usize> {
    match vars(key) {
        Ok(Some(value)) => value.parse::<usize>().map_err(|_| {
            AppError::InvalidInput(format!(
                "invalid usize environment variable {key}: '{value}'"
            ))
        }),
        Ok(None) | Err(VarError::NotPresent) => Ok(default),
        Err(VarError::NotUnicode(_)) => Err(AppError::InvalidInput(format!(
            "environment variable {key} contains non-unicode data"
        ))),
    }
}

/// Load additional trusted CA certificates from a PEM bundle path in the environment.
fn load_ca_certs_env(vars: EnvLookup<'_>, key: &str) -> AppResult<Vec<CertificateDer<'static>>> {
    match vars(key) {
        Ok(Some(value)) => {
            let trimmed = value.trim();
            if trimmed.is_empty() {
                return Err(AppError::InvalidInput(format!(
                    "environment variable {key} must not be empty"
                )));
            }

            let path = PathBuf::from(trimmed);
            let file = File::open(&path).map_err(|e| {
                AppError::InvalidInput(format!(
                    "failed to open CA certificate bundle {key} at {}: {e}",
                    path.display()
                ))
            })?;
            let mut reader = BufReader::new(file);
            let certs = rustls_pemfile::certs(&mut reader)
                .collect::<Result<Vec<_>, _>>()
                .map_err(|e| {
                    AppError::InvalidInput(format!(
                        "failed to parse CA certificate bundle {key} at {}: {e}",
                        path.display()
                    ))
                })?;

            if certs.is_empty() {
                return Err(AppError::InvalidInput(format!(
                    "CA certificate bundle {key} at {} did not contain any PEM certificates",
                    path.display()
                )));
            }

            Ok(certs)
        }
        Ok(None) | Err(VarError::NotPresent) => Ok(Vec::new()),
        Err(VarError::NotUnicode(_)) => Err(AppError::InvalidInput(format!(
            "environment variable {key} contains non-unicode data"
        ))),
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::env::VarError;

    use crate::errors::AppResult;

    use super::{ServerConfig, load_ca_certs_env, parse_bool_value, parse_u64_env, required_env};

    /// Build a lookup over a test environment map.
    fn lookup(
        vars: &BTreeMap<String, String>,
    ) -> impl Fn(&str) -> Result<Option<String>, VarError> + '_ {
        move |key| Ok(vars.get(key).cloned())
    }

    /// Build a test environment map from literal key/value pairs.
    fn env_map(entries: &[(&str, &str)]) -> BTreeMap<String, String> {
        entries
            .iter()
            .map(|(key, value)| ((*key).to_owned(), (*value).to_owned()))
            .collect()
    }

    /// Return the minimal valid default account environment.
    fn default_account_env() -> BTreeMap<String, String> {
        env_map(&[
            ("MAIL_IMAP_DEFAULT_HOST", "imap.example.com"),
            ("MAIL_IMAP_DEFAULT_USER", "user@example.com"),
            ("MAIL_IMAP_DEFAULT_PASS", "secret"),
        ])
    }

    /// Load server configuration from a test environment map.
    fn load_test_config(vars: &BTreeMap<String, String>) -> AppResult<ServerConfig> {
        ServerConfig::load_from(lookup(vars), vars.keys().cloned())
    }

    #[test]
    fn parse_bool_value_accepts_common_truthy_and_falsy_values() {
        for truthy in ["1", "true", "TRUE", " yes ", "Y", "on"] {
            assert_eq!(parse_bool_value(truthy), Some(true));
        }

        for falsy in ["0", "false", "FALSE", " no ", "N", "off"] {
            assert_eq!(parse_bool_value(falsy), Some(false));
        }
    }

    #[test]
    fn parse_bool_value_rejects_unrecognized_values() {
        for invalid in ["", "2", "maybe", "enabled", "disabled"] {
            assert_eq!(parse_bool_value(invalid), None);
        }
    }

    #[test]
    fn load_ca_certs_env_rejects_empty_value() {
        let key = "MAIL_IMAP_CA_CERT_PATH";
        let env = env_map(&[(key, "   ")]);

        let err = load_ca_certs_env(&lookup(&env), key).expect_err("empty CA path must fail");
        assert!(err.to_string().contains("must not be empty"));
    }

    #[test]
    fn required_env_names_the_missing_key() {
        let key = "MAIL_IMAP_TEST_REQUIRED_USER";
        let env: BTreeMap<String, String> = BTreeMap::new();

        let err = required_env(&lookup(&env), key).expect_err("missing variable must fail");
        assert_eq!(
            err.to_string(),
            format!("invalid input: missing required environment variable: {key}")
        );
    }

    #[test]
    fn load_from_uses_read_session_cache_defaults() {
        let env = default_account_env();

        let config = load_test_config(&env).expect("config loads");
        assert_eq!(config.read_session_cache_ttl_seconds, 120);
        assert_eq!(config.read_session_cache_max_per_account, 4);
        assert_eq!(config.message_fetch_budget_bytes, 8_388_608);
        assert_eq!(config.message_decode_budget_bytes, 16_777_216);
        assert_eq!(config.mime_max_depth, 32);
        assert_eq!(config.mime_max_parts, 250);
        assert_eq!(config.attachment_extract_budget_bytes, 10_485_760);
    }

    #[test]
    fn load_from_rejects_invalid_read_session_cache_size() {
        let mut env = default_account_env();
        env.insert(
            "MAIL_IMAP_READ_SESSION_CACHE_MAX_PER_ACCOUNT".to_owned(),
            "oops".to_owned(),
        );

        let err = load_test_config(&env).expect_err("invalid cache size must fail");
        assert!(
            err.to_string()
                .contains("MAIL_IMAP_READ_SESSION_CACHE_MAX_PER_ACCOUNT")
        );
    }

    #[test]
    fn load_from_rejects_cursor_ttl_above_one_year() {
        let mut env = default_account_env();
        env.insert(
            "MAIL_IMAP_CURSOR_TTL_SECONDS".to_owned(),
            u64::MAX.to_string(),
        );

        let err = load_test_config(&env).expect_err("oversized cursor TTL must fail");
        let message = err.to_string();
        assert!(message.contains("MAIL_IMAP_CURSOR_TTL_SECONDS"));
        assert!(message.contains("31536000"));
    }

    #[test]
    fn load_from_accepts_cursor_ttl_of_one_year() {
        let mut env = default_account_env();
        env.insert(
            "MAIL_IMAP_CURSOR_TTL_SECONDS".to_owned(),
            "31536000".to_owned(),
        );

        let config = load_test_config(&env).expect("maximum cursor TTL loads");
        assert_eq!(config.cursor_ttl_seconds, 31_536_000);
    }

    #[test]
    fn parse_u64_env_reports_non_unicode_value() {
        let key = "MAIL_IMAP_CURSOR_TTL_SECONDS";
        let vars = |_: &str| -> Result<Option<String>, VarError> {
            Err(VarError::NotUnicode("600".into()))
        };

        let err = parse_u64_env(&vars, key, 600).expect_err("non-unicode value must fail");
        assert!(err.to_string().contains(key));
        assert!(err.to_string().contains("non-unicode"));
    }
}
