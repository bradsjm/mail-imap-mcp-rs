<div align="center">

# mail-imap-mcp-rs

**Search, read, and organize IMAP email from your MCP client.**

[![npm version](https://img.shields.io/npm/v/@bradsjm/mail-imap-mcp-rs?color=09665c)](https://www.npmjs.com/package/@bradsjm/mail-imap-mcp-rs)
[![GitHub release](https://img.shields.io/github/v/release/bradsjm/mail-imap-mcp-rs?color=09665c)](https://github.com/bradsjm/mail-imap-mcp-rs/releases/latest)
[![Monthly npm downloads](https://img.shields.io/npm/dm/@bradsjm/mail-imap-mcp-rs?color=09665c)](https://www.npmjs.com/package/@bradsjm/mail-imap-mcp-rs)
[![License](https://img.shields.io/github/license/bradsjm/mail-imap-mcp-rs?color=09665c)](LICENSE)

[Quick Start](#quick-start) · [Install Options](#install-options) · [Tools](#tools) · [Configuration](#configuration) · [Troubleshooting](#troubleshooting)

<img src="docs/inbox-search.svg" width="100%" alt="Example inbox search: a request for the trip itinerary finds an email with itinerary.pdf attached.">

</div>

## Quick Start

With Node.js and npm installed, check that `npx` can run the server without a global install:

```bash
npx @bradsjm/mail-imap-mcp-rs@latest --help
```

Your Model Context Protocol (MCP) client starts the server over standard input and output (`stdio`).
The server connects to your mail provider over TLS. **Writes are off by default.**

1. Enable IMAP access for your account.
2. Add this entry to your client's MCP configuration. The example uses Gmail.
3. Replace the host, email address, and app password with your account details.

```json
{
  "mcpServers": {
    "mail": {
      "command": "npx",
      "args": ["-y", "@bradsjm/mail-imap-mcp-rs@latest"],
      "env": {
        "MAIL_IMAP_DEFAULT_HOST": "imap.gmail.com",
        "MAIL_IMAP_DEFAULT_USER": "your-email@gmail.com",
        "MAIL_IMAP_DEFAULT_PASS": "your-app-password"
      }
    }
  }
}
```

> [!IMPORTANT]
> Use an app password, not your account password. Follow your provider's instructions to create one.
> Keep the configuration file private.

Restart your client and ask: **“List the mailboxes in my default account.”**
`imap_list_mailboxes` checks the IMAP connection. `imap_list_accounts` only checks which accounts the server loaded.

## What You Can Do

- 🔎 **Find messages** by sender, subject, date, or unread status. Use a cursor for the next page.
- 📬 **Switch accounts** by name without starting a separate server for each one.
- 📄 **Read messages** as plain text or sanitized HTML, inspect headers, or request the raw source.
- 📎 **Inspect attachments** and request text from PDF files.
- 🗂️ **Organize mail** with flags, moves, copies, and mailbox changes when you enable writes.

### Example Search

> Find unread messages in my inbox with “itinerary” in the subject.

In `v0.5.0`, the client can call `imap_search_messages` with these arguments:

```json
{
  "mailboxes": ["INBOX"],
  "subject": "itinerary",
  "unread_only": true
}
```

Pass a returned `message_id` to `imap_get_message` to read the message and inspect its attachments.

**Upgrading from `v0.4.0`?** Replace `mailbox` with `mailboxes` and `snippet_max_chars` with `preview_max_chars`.
Read body text from `preview` instead of `snippet`. See the [migration notes](CHANGELOG.md#050).

## Install Options

If you already set the account environment variables, start the server directly with `npx`:

```bash
npx @bradsjm/mail-imap-mcp-rs@latest
```

In `stdio` mode, the server waits for an MCP client. It does not show an interactive prompt.

<details>
<summary>Supported npm and native platforms</summary>

| Platform | Rust target |
| --- | --- |
| macOS, Apple Silicon | `aarch64-apple-darwin` |
| macOS, Intel | `x86_64-apple-darwin` |
| Linux, ARM64 (glibc) | `aarch64-unknown-linux-gnu` |
| Linux, x64 (glibc) | `x86_64-unknown-linux-gnu` |
| Linux, x64 (musl or Alpine) | `x86_64-unknown-linux-musl` |
| Windows, x64 (MSVC) | `x86_64-pc-windows-msvc` |

</details>

<details>
<summary>Install globally with npm</summary>

```bash
npm install -g @bradsjm/mail-imap-mcp-rs
mail-imap-mcp-rs
```

</details>

<details>
<summary>Install a pinned release on Linux or macOS</summary>

Download the installer from [GitHub Releases](https://github.com/bradsjm/mail-imap-mcp-rs/releases).
Inspect the script before you run it.

```bash
url=https://github.com/bradsjm/mail-imap-mcp-rs/releases/download/v0.5.0/mail-imap-mcp-rs-installer.sh
curl --proto '=https' --tlsv1.2 -LsSf -o mail-imap-mcp-rs-installer.sh "$url"
```

```bash
sh mail-imap-mcp-rs-installer.sh
```

The installer selects the native build for your platform, including Apple Silicon.
After installation, run `mail-imap-mcp-rs --version` to confirm the version.

To run the same installer directly without inspecting it first:

```bash
curl --proto '=https' --tlsv1.2 -LsSf https://github.com/bradsjm/mail-imap-mcp-rs/releases/download/v0.5.0/mail-imap-mcp-rs-installer.sh | sh
```

</details>

<details>
<summary>Run with Docker</summary>

Put the [account variables](#configuration) in a private `.env` file, one `KEY=value` pair per line.
Pull the multi-architecture image from GitHub Container Registry and run it over `stdio`:

```bash
docker pull ghcr.io/bradsjm/mail-imap-mcp-rs:latest
docker run --rm -i --env-file .env ghcr.io/bradsjm/mail-imap-mcp-rs:latest
```

To build the image from this checkout instead:

```bash
docker build -t mail-imap-mcp-rs .
docker run --rm -i --env-file .env mail-imap-mcp-rs
```

For [HTTP](#transport-modes), bind to all interfaces inside the container and publish the port on host loopback only.
Other containers on the same network can still reach the server.

```bash
docker run --rm -p 127.0.0.1:8000:8000 --env-file .env \
  ghcr.io/bradsjm/mail-imap-mcp-rs:latest --transport http --http-bind-address 0.0.0.0
```

</details>

<details>
<summary>Build from source with Rust and Cargo</summary>

From the repository root, run:

```bash
cargo install --path .
```

By default, Cargo installs the executable at `$HOME/.cargo/bin/mail-imap-mcp-rs` on Linux and macOS.

</details>

## Tools

See the [tool contract](docs/tool-contract.md) for parameters, response fields, and examples.

### Read Mail

| Tool | Use it to |
| --- | --- |
| `imap_list_accounts` | List configured accounts without passwords. |
| `imap_list_mailboxes` | List mailboxes and optionally request live total and unread counts for the page. |
| `imap_search_messages` | Search 1 to 10 mailboxes and page through results grouped by mailbox. |
| `imap_get_message` | Read headers, body, flags, attachment details, and Gmail metadata. |
| `imap_get_message_raw` | Inspect a range of the original RFC 822 message bytes. |
| `imap_get_attachment` | Read one attachment as text or fetch decoded bytes in chunks. |

### Change Mail and Track Progress

[Enable writes](#enable-writes) before you change messages or mailboxes.

| Tool | Use it to |
| --- | --- |
| `imap_apply_to_messages` | Move, copy, or delete selected messages. |
| `imap_update_message_flags` | Add, remove, or replace flags on selected messages. |
| `imap_update_message_labels` | Add, remove, or replace Gmail labels on selected messages. |
| `imap_manage_mailbox` | Create, rename, or delete a mailbox. |
| `imap_get_operation` | Check progress and optionally get the final result. |
| `imap_cancel_operation` | Request cancellation of a running operation. |

<details>
<summary>Differences from v0.4.0 and provider requirements</summary>

- **Search:** Use `mailboxes` and `preview_max_chars` instead of `mailbox` and `snippet_max_chars`.
- **New in `v0.5.0`:** `include_counts`, `imap_get_attachment`, `imap_update_message_labels`,
  Gmail metadata, and conversation search (`thread_of_message_id`).
- **Conversations:** Conversation search uses Gmail thread IDs or a limited search of message headers.
  Header matches can miss replies.
- **Gmail:** The server reads labels, message IDs, and thread IDs.
  `imap_update_message_labels` and `gmail_query` require `X-GM-EXT-1`.
  These Gmail features are not verified against a live Gmail account.
- **Message actions:** Delete requires `UIDPLUS`. Move requires `MOVE` or `UIDPLUS`. Copy requires neither.

</details>

<details>
<summary>How to read a tool response</summary>

The server returns a short `summary`, tool-specific `data`, and timing information in `meta`.
This example shows the structure with the data omitted:

```json
{
  "summary": "Human-readable outcome",
  "data": {},
  "meta": {
    "now_utc": "2024-02-26T10:30:45.123Z",
    "duration_ms": 245
  }
}
```

If `data.status` is `partial`, check `data.issues` before you use the results.
See the [tool contract](docs/tool-contract.md) for input and output schemas, limits, and errors.

</details>

## Configuration

Set the account variables in your client's `env` object or in the server process environment.
Each account needs a host, username, and app password. The server uses implicit TLS on port `993` by default.

<details>
<summary>Multiple accounts and optional port settings</summary>

The account name comes from the variable prefix. For example, `MAIL_IMAP_WORK_HOST` identifies `account_id` `work`.
If you omit `account_id` in a tool call, the server uses `default`.

```bash
# Default account with the default port and TLS settings
MAIL_IMAP_DEFAULT_HOST=imap.gmail.com
MAIL_IMAP_DEFAULT_USER=user@gmail.com
MAIL_IMAP_DEFAULT_PASS=app-password
MAIL_IMAP_DEFAULT_PORT=993
MAIL_IMAP_DEFAULT_SECURE=true

# Work account
MAIL_IMAP_WORK_HOST=imap.example.com
MAIL_IMAP_WORK_USER=user@company.com
MAIL_IMAP_WORK_PASS=work-password

# Personal account
MAIL_IMAP_PERSONAL_HOST=imap.fastmail.com
MAIL_IMAP_PERSONAL_USER=user@fastmail.com
MAIL_IMAP_PERSONAL_PASS=personal-password
```

</details>

<details>
<summary>Private certificates, timeouts, and limits</summary>

To trust a private or self-signed IMAP certificate, set the path to a PEM bundle of trusted certificates:

```bash
MAIL_IMAP_CA_CERT_PATH=/path/to/ca-certificates.pem
```

Certificate and hostname verification stay on. See [Advanced Configuration](docs/advanced-configuration.md)
for timeouts, cursor settings, read-session caching, and message size limits.

</details>

### Enable Writes

To allow message changes and mailbox management, set this variable in the server environment and restart the server:

```bash
MAIL_IMAP_WRITE_ENABLED=true
```

This setting applies to **all configured accounts** and permits destructive actions, including deletion.

### Transport Modes

Use `stdio` for most desktop clients. If your client needs streamable HTTP, use the default endpoint
`http://127.0.0.1:8000/mcp`.

> [!WARNING]
> The server provides no HTTP authentication or TLS termination. Keep the listener on localhost unless you protect access
> with a trusted reverse proxy, firewall, or private network.

<details>
<summary>Start the HTTP server and set the bind address</summary>

With `npx`:

```bash
npx @bradsjm/mail-imap-mcp-rs@latest --transport http
```

With the installed binary:

```bash
mail-imap-mcp-rs --transport http
```

To set the bind address and port explicitly:

```bash
mail-imap-mcp-rs --transport http --http-bind-address 127.0.0.1 --http-port 8000
```

</details>

### Security

The server rejects insecure IMAP connections. It does not log or return account passwords.
It limits body, HTML, and attachment output and sanitizes HTML with `ammonia`.
See [Security Considerations](docs/security.md) for details.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| `tcp connect timeout` | Check the host and port. Increase `MAIL_IMAP_CONNECT_TIMEOUT_MS` if needed (default: 30,000 ms). |
| `AUTHENTICATIONFAILED` | Verify the username, app password, and IMAP access with your provider. |
| `write tools are disabled` | [Enable writes](#enable-writes) only if you intend to change mail. |
| `cursor is invalid or expired` | Repeat the search or mailbox list without a cursor. See [Cursor Pagination](docs/cursor-pagination.md). |
| Search exceeds 1,000 matches | Narrow `last_days`, `from`, `subject`, or the date range. Search fewer mailboxes. |
| `mailbox snapshot changed` | The mailbox's `UIDVALIDITY` changed. Repeat the search for new [message IDs](docs/message-id-format.md). |

## Documentation

- [Tool Contract](docs/tool-contract.md): schemas, validation rules, and examples for this checkout
- [Message ID Format](docs/message-id-format.md): how to identify a message across calls
- [Cursor Pagination](docs/cursor-pagination.md): page size, expiration, and recovery
- [Security Considerations](docs/security.md): transport, credentials, and access controls
- [Advanced Configuration](docs/advanced-configuration.md): timeouts, caching, and resource limits

## Contributing

The server uses Rust and Tokio. Before you submit a change, run:

```bash
cargo fmt -- --check
cargo clippy --all-targets -- -D warnings
cargo test
```

Use a Conventional Commit title for your pull request. The squash commit uses that title.
With release automation enabled, `fix:` and `fix(deps):` request a patch, `feat:` requests a minor
release, and `feat!:` requests a major release. Documentation and maintenance changes alone
do not trigger a release. Release Please updates the changelog and version in a pull request.
After checks pass, that pull request merges automatically. Its GitHub release triggers the
native downloads, npm package, and Docker images.

## License

[MIT](LICENSE)

## Acknowledgement

Contributors used [OpenCode](https://opencode.ai/) with several models, including
[OpenAI](https://openai.com/) GPT-5 models, to help write the code and documentation.

[↑ Back to top](#mail-imap-mcp-rs)
