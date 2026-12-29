# Changelog

## [0.5.5](https://github.com/bradsjm/mail-imap-mcp-rs/compare/v0.5.4...v0.5.5) (2026-12-29)


### Bug Fixes

* **deps:** update dependency node to v26 ([#12](https://github.com/bradsjm/mail-imap-mcp-rs/issues/12)) ([3c1c42f](https://github.com/bradsjm/mail-imap-mcp-rs/commit/3c1c42fa7cf4199d5dc6244c8e2f8fa975cad456))

## [0.5.4](https://github.com/bradsjm/mail-imap-mcp-rs/compare/v0.5.3...v0.5.4) (2026-12-29)


### Bug Fixes

* **deps:** update actions/setup-node action to v7 ([#10](https://github.com/bradsjm/mail-imap-mcp-rs/issues/10)) ([7519a77](https://github.com/bradsjm/mail-imap-mcp-rs/commit/7519a77a07f4f81642839350db3507181148acd5))

## [0.5.3](https://github.com/bradsjm/mail-imap-mcp-rs/compare/v0.5.2...v0.5.3) (2026-12-29)


### Bug Fixes

* **deps:** update actions/upload-artifact action to v7 ([#11](https://github.com/bradsjm/mail-imap-mcp-rs/issues/11)) ([a3cdfdd](https://github.com/bradsjm/mail-imap-mcp-rs/commit/a3cdfdd4cd34a2450c95b8f213cf83cf2b2de1d9))

## [0.5.2](https://github.com/bradsjm/mail-imap-mcp-rs/compare/v0.5.1...v0.5.2) (2026-12-29)


### Bug Fixes

* **deps:** update dependency ubuntu to v26 ([#13](https://github.com/bradsjm/mail-imap-mcp-rs/issues/13)) ([4929fed](https://github.com/bradsjm/mail-imap-mcp-rs/commit/4929fed7a064cb53b134ca8cded55059b3b68e3c))

## [0.5.1](https://github.com/bradsjm/mail-imap-mcp-rs/compare/v0.5.0...v0.5.1) (2026-12-29)


### Bug Fixes

* **deps:** update actions/checkout action to v7 ([#9](https://github.com/bradsjm/mail-imap-mcp-rs/issues/9)) ([75ed8da](https://github.com/bradsjm/mail-imap-mcp-rs/commit/75ed8dabd3093c608afe15c7e0fed232da40d6b3))

## [0.5.0]

### Breaking Changes

- In `imap_search_messages`, replace `"mailbox": "INBOX"` with `"mailboxes": ["INBOX"]`. Search up to 10 mailboxes at once and read results in mailbox order.
- Replace `snippet_max_chars` with `preview_max_chars` and read `preview` instead of `snippet`. Previews contain body text rather than the subject.
- Delete requires `UIDPLUS`. Move requires native `MOVE` or `UIDPLUS`. The server rejects unsupported operations before changing any messages.

### Added

- Search conversations by message ID, use Gmail search queries, and request live mailbox counts with `include_counts`.
- Read attachment text or download decoded bytes in chunks with `imap_get_attachment`.
- Read Gmail labels, message IDs, and thread IDs. Use `imap_update_message_labels` to change labels on servers that support `X-GM-EXT-1`.
- Get destination message IDs after copy or move when the server supplies a usable `COPYUID` mapping.

### Changed

- Updated Rust dependencies, including the MCP, IMAP, TLS, and message parsing libraries.
- HTTP clients must use a permitted host. For wildcard binds, configure reverse proxies to forward a loopback host.

### Fixed

- Keep writes in the operation worker and report uncertain outcomes as partial and non-retryable to prevent duplicate changes.
- Distinguish rejected mailbox opens from connection failures and name missing configuration variables at startup.
- Enforce strict search dates, character limits, and the one-year cursor lifetime limit.

## [0.4.0]

### Added

- Added optional streamable HTTP transport via `--transport http`, including configurable bind address and port with the MCP endpoint served at `/mcp`.
- Added tracked write-operation polling and cancellation through `imap_get_operation` and `imap_cancel_operation`.
- Added configurable read-session caching for read tools with `MAIL_IMAP_READ_SESSION_CACHE_TTL_SECONDS` and `MAIL_IMAP_READ_SESSION_CACHE_MAX_PER_ACCOUNT`.
- Added Linux `arm64` (`aarch64-unknown-linux-gnu`) to the npm/native release matrix.
- Published concrete output schemas for every MCP tool so clients can rely on server-declared response shapes.
- Added cursor-paginated `imap_list_mailboxes` responses with bounded snapshots, raw IMAP LIST attributes, normalized special-use roles, and selectable/provider-managed metadata.
- Added configurable message fetch, MIME decode/depth/part, and attachment extraction ceilings for bounded message processing.

### Changed

- Refactored write operations to run as tracked backend operations with progress metadata and reusable polling instructions in tool responses.
- Tightened `imap_search_messages` so searches matching more than 1,000 messages are rejected instead of allowing up to 20,000.
- Tightened message fetch bounds by reducing `imap_get_message_raw.max_bytes` to `1..64000` with a default of `16000`, and aligning `imap_get_message` body and attachment extraction limits to the current runtime validation ranges.
- Hardened MCP schema publication and validation so public tool inputs stay client-safe and documented contracts match the current server payloads.
- Shared mailbox cursors, cached read sessions, tracked operations, write locks, and MIME parsing capacity across MCP transport sessions.
- Large messages now use a bounded raw prefix: a conforming IMAP server is asked for at most the configured fetch budget, oversized messages return `partial` status with a fetch-budget issue, MIME-complexity overflow returns header-only metadata, incomplete messages never extract attachment text, and unknown or incomplete attachment sizes remain `null` rather than zero.

### Fixed

- Fixed mailbox rename orchestration to create missing destination parents before issuing exactly one `RENAME`, avoiding unsafe retries after indeterminate IMAP failures.
- Fixed attachment `size_bytes` to represent complete decoded payload size only, including cumulative decode-budget handling and `null` for metadata-only or incomplete payloads.

## [0.3.2]

### Added

- Added client-safe MCP input schema enforcement tests that validate every published tool schema and reject schema combinators that common MCP clients do not handle reliably.
- Expanded the GreenMail MCP inspector integration script into a contract-level test that checks tool discovery, parameter schema completeness, shared response envelope fields, and happy-path output shapes for all 8 MCP tools.

### Changed

- Refactored bulk writes so `imap_apply_to_messages` is id-only, added `imap_update_message_flags`, and batched message mutations by mailbox/UID set in the backend.
- Synced the documented MCP contract with the current server payloads, including URI fields on message-bearing tools and the flattened write-tool argument shapes.

## [0.3.0]

### Added

- Added `imap_apply_to_messages` to apply `move`, `copy`, `delete`, or `update_flags` to explicit message ids or search-selected messages.
- Added `imap_manage_mailbox` to create, rename, and delete mailboxes, including automatic parent mailbox creation for create and rename operations.

### Changed

- Reduced the MCP surface to 7 tools by consolidating single-message write operations into `imap_apply_to_messages` and replacing mailbox lifecycle gaps with `imap_manage_mailbox`.
- Removed `imap_verify_account` from the public surface and dropped redundant `confirm` parameters from destructive operations.

## [0.2.2]

### Added

- Added HTML-to-text fallback for `imap_get_message` so HTML-only messages still return `body_text`.
- Added MIME parsing regression tests covering HTML-only bodies and whitespace-only `text/plain` alternatives.
- Added search validation regression tests covering cursor pagination requests that replay the original filter payload.

### Changed

- `body_text` now prefers meaningful `text/plain` content and otherwise derives text from sanitized HTML.
- `imap_search_messages` now treats `cursor` as authoritative and ignores replayed search criteria on paginated requests while still honoring `limit`, `account_id`, and `mailbox`.

## [0.2.1]

### Added

- Added IMAP modified UTF-7 mailbox decoding for `imap_list_mailboxes`.
- Added compatibility-aware mailbox command encoding so legacy encoded mailbox names in older `message_id` values and cursors continue to work after upgrade.
- Added regression tests covering mailbox codec behavior, encoded/decoded cursor compatibility, and raw message fetch read-state preservation.

### Changed

- Switched full-message fetches from `RFC822` to `BODY.PEEK[]` for better iCloud IMAP compatibility and to avoid implicitly setting `\\Seen`.

### Fixed

- Fixed cursor resume to treat encoded and decoded mailbox forms as the same mailbox identity.
- Fixed mailbox operations on non-ASCII folders by re-encoding outbound mailbox arguments for IMAP commands.
- Preserved raw message fidelity by returning byte-faithful base64-encoded message source in tool responses.
