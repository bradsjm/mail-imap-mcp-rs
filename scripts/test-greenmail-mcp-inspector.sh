#!/usr/bin/env bash
set -euo pipefail

IMAGE="greenmail/standalone:2.1.19"
NAME="mail-imap-mcp-rs-greenmail-inspector-test"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

EXTERNAL_ENDPOINT=0
if [[ -n "${GREENMAIL_HOST+x}" || -n "${GREENMAIL_SMTP_PORT+x}" || -n "${GREENMAIL_IMAP_PORT+x}" ]]; then
  EXTERNAL_ENDPOINT=1
fi

GREENMAIL_HOST="${GREENMAIL_HOST:-127.0.0.1}"
GREENMAIL_SMTP_PORT="${GREENMAIL_SMTP_PORT:-4025}"
GREENMAIL_IMAP_PORT="${GREENMAIL_IMAP_PORT:-4143}"
GREENMAIL_USER="${GREENMAIL_USER:-test@localhost}"
GREENMAIL_PASS="${GREENMAIL_PASS:-test}"
GREENMAIL_PRELOAD_DIR="${GREENMAIL_PRELOAD_DIR:-$REPO_ROOT/tests/fixtures/greenmail-preload}"

GREENMAIL_OPTS_DEFAULT="-Dgreenmail.setup.test.all -Dgreenmail.hostname=0.0.0.0 -Dgreenmail.users=test:${GREENMAIL_PASS}@localhost -Dgreenmail.users.login=email -Dgreenmail.preload.dir=/greenmail-preload -Dgreenmail.verbose"
GREENMAIL_OPTS="${GREENMAIL_OPTS:-$GREENMAIL_OPTS_DEFAULT}"

started_local_container=0
GREENMAIL_TLS_DIR=""
GREENMAIL_CA_CERT=""
BOUNDED_PREFIX_TLS_DIR=""
cleanup() {
  if [[ -n "$GREENMAIL_TLS_DIR" ]]; then
    rm -rf "$GREENMAIL_TLS_DIR" >/dev/null 2>&1 || true
  fi
  if [[ -n "$BOUNDED_PREFIX_TLS_DIR" ]]; then
    rm -rf "$BOUNDED_PREFIX_TLS_DIR" >/dev/null 2>&1 || true
  fi
  if [[ -n "$GREENMAIL_CA_CERT" ]]; then
    rm -f "$GREENMAIL_CA_CERT" >/dev/null 2>&1 || true
  fi
  if [[ "$started_local_container" -eq 1 ]]; then
    docker rm -f "$NAME" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

probe_greenmail() {
  python3 - "$GREENMAIL_HOST" "$GREENMAIL_SMTP_PORT" "$GREENMAIL_IMAP_PORT" <<'PY'
import socket
import sys

host = sys.argv[1]
ports = [int(sys.argv[2]), int(sys.argv[3])]

for port in ports:
    try:
        with socket.create_connection((host, port), timeout=1.5):
            pass
    except Exception as exc:
        print(exc)
        sys.exit(1)
PY
}

make_temp_file() {
  mktemp "${TMPDIR:-/tmp}/$1.XXXXXX"
}

create_greenmail_tls_bundle() {
  mkdir -p "$REPO_ROOT/target"
  GREENMAIL_TLS_DIR="$(mktemp -d "$REPO_ROOT/target/greenmail-tls.XXXXXX")"
  local ca_cert_path="$GREENMAIL_TLS_DIR/test-ca-cert.pem"
  local ca_key_path="$GREENMAIL_TLS_DIR/test-ca-key.pem"
  local cert_path="$GREENMAIL_TLS_DIR/localhost-cert.pem"
  local csr_path="$GREENMAIL_TLS_DIR/localhost.csr"
  local key_path="$GREENMAIL_TLS_DIR/localhost-key.pem"
  local ext_path="$GREENMAIL_TLS_DIR/localhost-ext.cnf"
  local p12_path="$GREENMAIL_TLS_DIR/greenmail.p12"

  openssl req \
    -x509 \
    -newkey rsa:2048 \
    -keyout "$ca_key_path" \
    -out "$ca_cert_path" \
    -days 2 \
    -nodes \
    -subj "/CN=GreenMail Test CA" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1

  openssl req \
    -newkey rsa:2048 \
    -keyout "$key_path" \
    -out "$csr_path" \
    -nodes \
    -subj "/CN=localhost" >/dev/null 2>&1

  cat >"$ext_path" <<'EOF'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost,IP:127.0.0.1
EOF

  openssl x509 \
    -req \
    -in "$csr_path" \
    -CA "$ca_cert_path" \
    -CAkey "$ca_key_path" \
    -CAcreateserial \
    -out "$cert_path" \
    -days 2 \
    -extfile "$ext_path" >/dev/null 2>&1

  openssl pkcs12 \
    -export \
    -inkey "$key_path" \
    -in "$cert_path" \
    -certfile "$ca_cert_path" \
    -out "$p12_path" \
    -name greenmail \
    -passout pass:changeit >/dev/null 2>&1
  chmod 755 "$GREENMAIL_TLS_DIR"
  chmod 644 "$p12_path"

  GREENMAIL_CA_CERT="$ca_cert_path"
}

wait_for_greenmail() {
  local attempts=60
  local last_probe_error=""

  echo "Waiting for GreenMail on ${GREENMAIL_HOST}:${GREENMAIL_SMTP_PORT} and ${GREENMAIL_HOST}:${GREENMAIL_IMAP_PORT}"

  for _ in $(seq 1 "$attempts"); do
    if last_probe_error=$(probe_greenmail 2>&1); then
      return 0
    fi
    sleep 1
  done

  echo "GreenMail unreachable at ${GREENMAIL_HOST}:${GREENMAIL_IMAP_PORT} after ${attempts}s: ${last_probe_error}" >&2
  return 1
}

ensure_docker_available() {
  if ! command -v docker >/dev/null 2>&1; then
    cat >&2 <<EOF
docker is required to start GreenMail automatically.

Options:
  1) Install Docker (or provide a docker-compatible CLI on PATH)
  2) Use an externally managed GreenMail endpoint by setting one or more of:
     GREENMAIL_HOST, GREENMAIL_SMTP_PORT, GREENMAIL_IMAP_PORT
EOF
    exit 1
  fi
}

if [[ "$EXTERNAL_ENDPOINT" -eq 1 ]]; then
  echo "Using externally managed GreenMail endpoint"
else
  ensure_docker_available

  if [[ ! -d "$GREENMAIL_PRELOAD_DIR" ]]; then
    echo "missing preload fixture directory: $GREENMAIL_PRELOAD_DIR" >&2
    exit 1
  fi

  create_greenmail_tls_bundle
  GREENMAIL_OPTS="$GREENMAIL_OPTS -Dgreenmail.tls.keystore.file=/greenmail-tls/greenmail.p12 -Dgreenmail.tls.keystore.password=changeit -Dgreenmail.tls.key.password=changeit"

  docker rm -f "$NAME" >/dev/null 2>&1 || true
  docker pull "$IMAGE"

  docker run -d --rm --name "$NAME" \
    -e GREENMAIL_OPTS="$GREENMAIL_OPTS" \
    -v "$GREENMAIL_PRELOAD_DIR:/greenmail-preload:ro" \
    -v "$GREENMAIL_TLS_DIR:/greenmail-tls:ro" \
    -p "$GREENMAIL_SMTP_PORT:3025" \
    -p "$GREENMAIL_IMAP_PORT:3993" \
    "$IMAGE"

  started_local_container=1
fi

wait_for_greenmail

if ! command -v jq >/dev/null 2>&1; then
  echo "jq is required for inspector assertions" >&2
  exit 1
fi

if ! command -v npx >/dev/null 2>&1; then
  echo "npx is required for inspector execution" >&2
  exit 1
fi

if ! command -v openssl >/dev/null 2>&1; then
  echo "openssl is required to extract the GreenMail test certificate" >&2
  exit 1
fi

cd "$REPO_ROOT"

echo "Building server binary"
cargo build --quiet

SERVER_BIN="$REPO_ROOT/target/debug/mail-imap-mcp-rs"

if [[ -z "$GREENMAIL_CA_CERT" ]]; then
  GREENMAIL_CA_CERT="$(make_temp_file greenmail-ca-cert)"
  openssl s_client \
    -showcerts \
    -connect "${GREENMAIL_HOST}:${GREENMAIL_IMAP_PORT}" \
    -servername "${GREENMAIL_HOST}" \
    </dev/null 2>/dev/null \
    | awk '
        /-----BEGIN CERTIFICATE-----/ { capture=1 }
        capture { print }
        /-----END CERTIFICATE-----/ { capture=0 }
      ' >"$GREENMAIL_CA_CERT"
fi

if [[ ! -s "$GREENMAIL_CA_CERT" ]]; then
  echo "failed to extract GreenMail TLS certificate from ${GREENMAIL_HOST}:${GREENMAIL_IMAP_PORT}" >&2
  exit 1
fi

export MAIL_IMAP_DEFAULT_HOST="$GREENMAIL_HOST"
export MAIL_IMAP_DEFAULT_PORT="$GREENMAIL_IMAP_PORT"
export MAIL_IMAP_DEFAULT_SECURE="true"
export MAIL_IMAP_DEFAULT_USER="$GREENMAIL_USER"
export MAIL_IMAP_DEFAULT_PASS="$GREENMAIL_PASS"
export MAIL_IMAP_CA_CERT_PATH="$GREENMAIL_CA_CERT"
export MAIL_IMAP_WRITE_ENABLED="true"

run_inspector() {
  # Inspector v2 filters the child environment. Pass the test settings without putting credentials in argv.
  jq -n --arg bin "$SERVER_BIN" '{
    mcpServers: {mail: {command: $bin, env: (env | {
      MAIL_IMAP_DEFAULT_HOST, MAIL_IMAP_DEFAULT_PORT, MAIL_IMAP_DEFAULT_SECURE,
      MAIL_IMAP_DEFAULT_USER, MAIL_IMAP_DEFAULT_PASS, MAIL_IMAP_CA_CERT_PATH, MAIL_IMAP_WRITE_ENABLED
    })}}
  }' | npx --yes @modelcontextprotocol/inspector --cli --quiet --config /dev/stdin --server mail "$@"
}

list_mailbox_pages() {
  python3 - "$SERVER_BIN" <<'PY'
import json
import selectors
import subprocess
import sys
import time

server = subprocess.Popen(
    [sys.argv[1]],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    text=True,
)


def send(message):
    server.stdin.write(json.dumps(message, separators=(",", ":")) + "\n")
    server.stdin.flush()


def response(response_id):
    deadline = time.monotonic() + 30
    selector = selectors.DefaultSelector()
    selector.register(server.stdout, selectors.EVENT_READ)
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not selector.select(remaining):
            raise RuntimeError(f"timed out waiting for MCP response {response_id}")
        line = server.stdout.readline()
        if not line:
            raise RuntimeError(
                f"MCP server exited before response {response_id} "
                f"(status {server.poll()})"
            )
        try:
            message = json.loads(line)
        except json.JSONDecodeError as exc:
            raise RuntimeError(f"invalid JSON from MCP server: {line.rstrip()}") from exc
        if message.get("id") != response_id:
            continue
        if "error" in message:
            raise RuntimeError(
                f"MCP error for response {response_id}: "
                f"{json.dumps(message['error'], separators=(',', ':'))}"
            )
        if "result" not in message:
            raise RuntimeError(f"MCP response {response_id} has no result")
        return message["result"]


try:
    send({
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {
            "protocolVersion": "2025-03-26",
            "capabilities": {},
            "clientInfo": {
                "name": "greenmail-pagination-smoke",
                "version": "1.0",
            },
        },
    })
    initialized = response(1)
    if initialized.get("protocolVersion") != "2025-03-26":
        raise RuntimeError(
            "MCP server negotiated unexpected protocol version: "
            f"{initialized.get('protocolVersion')!r}"
        )
    send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    send({
        "jsonrpc": "2.0",
        "id": 2,
        "method": "tools/call",
        "params": {
            "name": "imap_list_mailboxes",
            "arguments": {"account_id": "default", "limit": 1},
        },
    })
    first = response(2)
    if not isinstance(first, dict) or first.get("isError") is True:
        raise RuntimeError(f"first mailbox call failed: {json.dumps(first)}")
    first_data = (first.get("structuredContent") or {}).get("data")
    first_data = first_data or first.get("data") or {}
    cursor = first_data.get("next_cursor")
    if not isinstance(cursor, str) or not cursor:
        raise RuntimeError("first mailbox call returned no continuation cursor")

    send({
        "jsonrpc": "2.0",
        "id": 3,
        "method": "tools/call",
        "params": {
            "name": "imap_list_mailboxes",
            "arguments": {
                "account_id": "default",
                "cursor": cursor,
                "limit": 1,
            },
        },
    })
    second = response(3)
    if not isinstance(second, dict) or second.get("isError") is True:
        raise RuntimeError(f"second mailbox call failed: {json.dumps(second)}")
    print(json.dumps({"first": first, "second": second}, separators=(",", ":")))
finally:
    if server.stdin:
        try:
            server.stdin.close()
        except BrokenPipeError:
            pass
    try:
        exit_code = server.wait(timeout=5)
    except subprocess.TimeoutExpired:
        server.terminate()
        try:
            exit_code = server.wait(timeout=5)
        except subprocess.TimeoutExpired:
            server.kill()
            exit_code = server.wait()
    if sys.exc_info() == (None, None, None) and exit_code != 0:
        raise RuntimeError(f"MCP server exited with status {exit_code}")
PY
}

expect_failure_with_text() {
  local expected_text="$1"
  shift
  set +e
  local output
  output=$(run_inspector "$@" 2>&1)
  local exit_code=$?
  set -e

  if [[ "$exit_code" -eq 0 ]]; then
    echo "Expected inspector call to fail" >&2
    echo "$output" >&2
    exit 1
  fi

  if [[ "$output" != *"$expected_text"* ]]; then
    echo "Inspector failure did not include expected text: ${expected_text}" >&2
    echo "$output" >&2
    exit 1
  fi
}

assert_json() {
  local description="$1"
  local json="$2"
  local jq_program="$3"
  shift 3

  if ! printf '%s\n' "$json" | jq -e "$@" "$jq_program" >/dev/null; then
    echo "Assertion failed: ${description}" >&2
    printf '%s\n' "$json" >&2
    exit 1
  fi
}

assert_tool_schema() {
  local tool_name="$1"
  local description="$2"
  local jq_program="$3"

  if ! printf '%s\n' "$TOOLS_JSON" | jq -e --arg name "$tool_name" "$jq_program" >/dev/null; then
    echo "Schema assertion failed for ${tool_name}: ${description}" >&2
    printf '%s\n' "$TOOLS_JSON" >&2
    exit 1
  fi
}

assert_operation_wrapper() {
  local description="$1"
  local json="$2"
  local kind="$3"

  assert_json "$description" "$json" '
    def envelope_ok:
      (.isError != true)
      and ((.structuredContent.summary // .summary) | type == "string")
      and (((.structuredContent.meta // .meta).now_utc | type) == "string")
      and (((.structuredContent.meta // .meta).duration_ms | type) == "number");
    (.structuredContent.data // .data) as $data
    | envelope_ok
      and (($data.status | type) == "string")
      and (($data.issues | type) == "array")
      and (($data.operation.operation_id | type) == "string")
      and ($data.operation.kind == $kind)
      and (($data.operation.state | type) == "string")
      and (($data.operation.done | type) == "boolean")
      and (($data.operation.cancel_supported | type) == "boolean")
      and ((($data.operation.created_at == null) or (($data.operation.created_at | type) == "string")))
      and ((($data.operation.started_at == null) or (($data.operation.started_at | type) == "string")))
      and ((($data.operation.finished_at == null) or (($data.operation.finished_at | type) == "string")))
      and (($data.operation.progress.total_units | type) == "number")
      and (($data.operation.progress.completed_units | type) == "number")
      and (($data.operation.progress.failed_units | type) == "number")
      and (($data.operation.progress.remaining_units | type) == "number")
      and ((($data.operation.progress.current_mailbox == null) or (($data.operation.progress.current_mailbox | type) == "string")))
      and (($data.operation.progress.phase | type) == "string")
      and (
        ($data.operation.done == true and (($data.result | type) == "object") and (($data | has("next_action")) | not))
        or
        ($data.operation.done == true and ($data.result == null) and ($data.next_action.tool == "imap_get_operation") and ($data.next_action.arguments.operation_id == $data.operation.operation_id) and ($data.next_action.arguments.include_result == true))
        or
        ($data.operation.done == false and ($data.result == null) and ($data.next_action.tool == "imap_get_operation") and ($data.next_action.arguments.operation_id == $data.operation.operation_id))
      )
  ' --arg kind "$kind"
}

wait_for_terminal_operation_json() {
  local description="$1"
  local json="$2"
  local max_attempts="${3:-30}"
  local operation_id
  local kind
  local done

  operation_id=$(printf '%s\n' "$json" | jq -r '(.structuredContent.data // .data).operation.operation_id // empty')
  if [[ -z "$operation_id" ]]; then
    echo "Missing operation_id while waiting for ${description}" >&2
    printf '%s\n' "$json" >&2
    exit 1
  fi

  kind=$(printf '%s\n' "$json" | jq -r '(.structuredContent.data // .data).operation.kind // empty')
  if [[ -z "$kind" ]]; then
    echo "Missing operation kind while waiting for ${description}" >&2
    printf '%s\n' "$json" >&2
    exit 1
  fi

  assert_operation_wrapper "${description} operation wrapper" "$json" "$kind"
  done=$(printf '%s\n' "$json" | jq -r '(.structuredContent.data // .data).operation.done')
  if [[ "$done" == "true" ]]; then
    if printf '%s\n' "$json" | jq -e '((.structuredContent.data // .data).result == null) and ((.structuredContent.data // .data).next_action.arguments.include_result == true)' >/dev/null; then
      run_inspector \
        --method tools/call \
        --tool-name imap_get_operation \
        --tool-arg "operation_id=${operation_id}" \
        --tool-arg include_result=true
      return 0
    fi
    printf '%s\n' "$json"
    return 0
  fi

  local polled_json=""
  for _ in $(seq 1 "$max_attempts"); do
    sleep 1
    polled_json=$(run_inspector \
      --method tools/call \
      --tool-name imap_get_operation \
      --tool-arg "operation_id=${operation_id}")
    assert_operation_wrapper "${description} polled operation wrapper" "$polled_json" "$kind"
    done=$(printf '%s\n' "$polled_json" | jq -r '(.structuredContent.data // .data).operation.done')
    if [[ "$done" == "true" ]]; then
      if printf '%s\n' "$polled_json" | jq -e '((.structuredContent.data // .data).result == null) and ((.structuredContent.data // .data).next_action.arguments.include_result == true)' >/dev/null; then
        run_inspector \
          --method tools/call \
          --tool-name imap_get_operation \
          --tool-arg "operation_id=${operation_id}" \
          --tool-arg include_result=true
        return 0
      fi
      printf '%s\n' "$polled_json"
      return 0
    fi
  done

  echo "Timed out waiting for terminal operation state for ${description}" >&2
  printf '%s\n' "$polled_json" >&2
  exit 1
}

echo "Checking MCP tool discovery and parameter contracts"
TOOLS_JSON=$(run_inspector --method tools/list)
assert_json "all expected tools are listed" "$TOOLS_JSON" '
  (.tools | length) == 12
  and (.tools | map(.name) as $names
  | [
      "imap_list_accounts",
      "imap_list_mailboxes",
      "imap_search_messages",
      "imap_get_message",
      "imap_get_message_raw",
      "imap_get_attachment",
      "imap_apply_to_messages",
      "imap_update_message_flags",
      "imap_update_message_labels",
      "imap_manage_mailbox",
      "imap_get_operation",
      "imap_cancel_operation"
    ]
  | all(. as $tool | ($names | index($tool) != null))
  )
'
assert_json "all published input schemas remain client-safe" "$TOOLS_JSON" '
  def unsafe_node:
    .. | objects | select(
      has("oneOf")
      or has("anyOf")
      or has("allOf")
      or has("not")
      or has("if")
      or has("then")
      or has("else")
      or has("dependentSchemas")
      or has("dependentRequired")
      or has("patternProperties")
      or has("unevaluatedProperties")
      or has("propertyNames")
      or ((has("additionalProperties")) and (.additionalProperties != false))
    );
  (.tools | all(.inputSchema.type == "object" and (.inputSchema.properties | type == "object")))
  and (([.tools[] | .inputSchema | unsafe_node] | length) == 0)
'

assert_json "all tools publish object output schemas" "$TOOLS_JSON" '
  .tools | all(
    .outputSchema.type == "object"
    and (.outputSchema.properties | type) == "object"
  )
'
assert_tool_schema "imap_list_accounts" "no-input contract" '
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.properties | length) == 0)
    and ((($schema.required // []) | length) == 0)
'
assert_tool_schema "imap_list_mailboxes" "pagination parameter contract" '
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.properties | has("account_id")))
    and ($schema.properties.account_id.type == "string")
    and ($schema.properties.account_id.pattern == "^[A-Za-z0-9_-]+$")
    and ((($schema.required // []) | index("account_id")) == null)
    and (($schema.properties | has("cursor")))
    and (
      if (($schema.properties.cursor.type | type) == "array")
      then (($schema.properties.cursor.type | index("string")) != null)
      else ($schema.properties.cursor.type == "string")
      end
    )
    and ((($schema.required // []) | index("cursor")) == null)
    and (($schema.properties | has("include_counts")))
    and ($schema.properties.include_counts.type == "boolean")
    and ((($schema.required // []) | index("include_counts")) == null)
    and (($schema.properties | has("limit")))
    and ($schema.properties.limit.type == "integer")
    and ($schema.properties.limit.minimum == 1)
    and ($schema.properties.limit.maximum == 200)
    and ($schema.properties.limit.default == 50)
    and ((($schema.required // []) | index("limit")) == null)
'
assert_tool_schema "imap_search_messages" "search parameter contract" '
  def has_type($schema; $wanted):
    ($schema.type == $wanted) or ((($schema.type | type) == "array") and (($schema.type | index($wanted)) != null));
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("mailboxes") != null)
    and (($schema.required // []) | index("mailbox") == null)
    and (($schema.properties | has("account_id")))
    and (($schema.properties | has("mailboxes")))
    and ($schema.properties.mailboxes.type == "array")
    and ($schema.properties.mailboxes.minItems == 1)
    and ($schema.properties.mailboxes.maxItems == 10)
    and ($schema.properties.mailboxes.items.type == "string")
    and ($schema.properties.mailboxes.items.minLength == 1)
    and ($schema.properties.mailboxes.items.maxLength == 256)
    and (($schema.properties | has("mailbox") | not))
    and (($schema.properties | has("cursor")))
    and (($schema.properties | has("query")))
    and (($schema.properties | has("from")))
    and (($schema.properties | has("to")))
    and (($schema.properties | has("subject")))
    and (($schema.properties | has("unread_only")))
    and (($schema.properties | has("flagged")))
    and has_type($schema.properties.flagged; "boolean")
    and (($schema.properties | has("answered")))
    and has_type($schema.properties.answered; "boolean")
    and (($schema.properties | has("keyword")))
    and has_type($schema.properties.keyword; "string")
    and ($schema.properties.keyword.minLength == 1)
    and ($schema.properties.keyword.maxLength == 64)
    and (($schema.properties | has("message_id_header")))
    and has_type($schema.properties.message_id_header; "string")
    and ($schema.properties.message_id_header.minLength == 1)
    and ($schema.properties.message_id_header.maxLength == 256)
    and (($schema.properties | has("gmail_query")))
    and has_type($schema.properties.gmail_query; "string")
    and ($schema.properties.gmail_query.minLength == 1)
    and ($schema.properties.gmail_query.maxLength == 256)
    and (($schema.properties | has("thread_of_message_id")))
    and has_type($schema.properties.thread_of_message_id; "string")
    and (($schema.properties | has("last_days")))
    and ($schema.properties.last_days.minimum == 1)
    and ($schema.properties.last_days.maximum == 365)
    and (($schema.properties | has("start_date")))
    and ($schema.properties.start_date.pattern == "^\\d{4}-\\d{2}-\\d{2}$")
    and (($schema.properties | has("end_date")))
    and ($schema.properties.end_date.pattern == "^\\d{4}-\\d{2}-\\d{2}$")
    and has_type($schema.properties.limit; "integer")
    and ($schema.properties.limit.minimum == 1)
    and ($schema.properties.limit.maximum == 100)
    and (($schema.properties | has("preview_max_chars")))
    and ($schema.properties.preview_max_chars.minimum == 50)
    and ($schema.properties.preview_max_chars.maximum == 500)
    and (($schema.properties | keys) == [
      "account_id",
      "answered",
      "cursor",
      "end_date",
      "flagged",
      "from",
      "gmail_query",
      "keyword",
      "last_days",
      "limit",
      "mailboxes",
      "message_id_header",
      "preview_max_chars",
      "query",
      "start_date",
      "subject",
      "thread_of_message_id",
      "to",
      "unread_only"
    ])
'
assert_tool_schema "imap_get_message" "get_message parameter contract" '
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("message_id") != null)
    and (($schema.properties | has("account_id") | not))
    and (($schema.properties | has("message_id")))
    and (($schema.properties | has("body_max_chars")))
    and ($schema.properties.body_max_chars.minimum == 1)
    and ($schema.properties.body_max_chars.maximum == 16000)
    and (($schema.properties | has("body_mode")))
    and (($schema.properties | has("include_headers")))
    and (($schema.properties | has("include_all_headers")))
    and (($schema.properties | has("attachment_mode")))
    and (($schema.properties | has("attachment_text_max_chars")))
    and ($schema.properties.attachment_text_max_chars.minimum == 1)
    and ($schema.properties.attachment_text_max_chars.maximum == 64000)
    and (($schema.properties | has("include_html") | not))
    and (($schema.properties | has("extract_attachment_text") | not))
'
assert_tool_schema "imap_get_message_raw" "get_message_raw parameter contract" '
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("message_id") != null)
    and (($schema.properties | has("account_id") | not))
    and (($schema.properties | has("message_id")))
    and (($schema.properties | has("max_bytes")))
    and ($schema.properties.max_bytes.minimum == 1)
    and ($schema.properties.max_bytes.maximum == 64000)
    and (($schema.properties | has("offset_bytes")))
'
assert_tool_schema "imap_get_attachment" "get_attachment parameter contract" '
  def resolved($root; $node):
    if (($node | type) == "object") and ($node | has("$ref"))
    then $root | getpath(($node["$ref"] | ltrimstr("#/") | split("/")))
    else $node
    end;
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("message_id") != null)
    and (($schema.required // []) | index("part_id") != null)
    and (($schema.properties | has("account_id") | not))
    and (($schema.properties | has("message_id")))
    and (($schema.properties | has("part_id")))
    and ($schema.properties.part_id.type == "string")
    and ($schema.properties.part_id.minLength == 1)
    and ($schema.properties.part_id.maxLength == 64)
    and (($schema.properties | has("mode")))
    and (resolved($schema; $schema.properties.mode).enum == ["text", "bytes"])
    and (($schema.properties | has("max_chars")))
    and ($schema.properties.max_chars.minimum == 1)
    and ($schema.properties.max_chars.maximum == 64000)
    and (($schema.properties | has("offset_bytes")))
    and (($schema.properties | has("max_bytes")))
    and ($schema.properties.max_bytes.minimum == 1)
    and ($schema.properties.max_bytes.maximum == 64000)
'
assert_tool_schema "imap_apply_to_messages" "apply_to_messages parameter contract" '
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("message_ids") != null)
    and (($schema.required // []) | index("action") != null)
    and (($schema.properties | has("account_id") | not))
    and (($schema.properties | has("message_ids")))
    and ($schema.properties.message_ids.minItems == 1)
    and ($schema.properties.message_ids.maxItems == 250)
    and ($schema.properties.message_ids.items.type == "string")
    and (($schema.properties | has("action")))
    and ($schema.properties.action.enum == ["move", "copy", "delete"])
    and (($schema.properties | has("destination_mailbox")))
    and (($schema.properties | has("dry_run") | not))
'
assert_tool_schema "imap_update_message_flags" "update_message_flags parameter contract" '
  def resolved($root; $node):
    if (($node | type) == "object") and ($node | has("$ref"))
    then $root | getpath(($node["$ref"] | ltrimstr("#/") | split("/")))
    else $node
    end;
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("message_ids") != null)
    and (($schema.required // []) | index("operation") != null)
    and (($schema.required // []) | index("flags") != null)
    and (($schema.properties | has("account_id") | not))
    and (($schema.properties | has("message_ids")))
    and ($schema.properties.message_ids.minItems == 1)
    and ($schema.properties.message_ids.maxItems == 250)
    and ($schema.properties.message_ids.items.type == "string")
    and (($schema.properties | has("operation")))
    and (resolved($schema; $schema.properties.operation).enum == ["add", "remove", "replace"])
    and (($schema.properties | has("flags")))
    and ($schema.properties.flags.minItems == 1)
    and ($schema.properties.flags.maxItems == 32)
    and ($schema.properties.flags.items.type == "string")
    and (($schema.properties | has("dry_run") | not))
'
assert_tool_schema "imap_update_message_labels" "update_message_labels parameter contract" '
  def resolved($root; $node):
    if (($node | type) == "object") and ($node | has("$ref"))
    then $root | getpath(($node["$ref"] | ltrimstr("#/") | split("/")))
    else $node
    end;
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("message_ids") != null)
    and (($schema.required // []) | index("operation") != null)
    and (($schema.required // []) | index("labels") != null)
    and (($schema.properties | has("account_id") | not))
    and (($schema.properties | has("message_ids")))
    and ($schema.properties.message_ids.minItems == 1)
    and ($schema.properties.message_ids.maxItems == 250)
    and ($schema.properties.message_ids.items.type == "string")
    and (($schema.properties | has("operation")))
    and (resolved($schema; $schema.properties.operation).enum == ["add", "remove", "replace"])
    and (($schema.properties | has("labels")))
    and ((($schema.properties.labels.minItems == null) or ($schema.properties.labels.minItems == 0)))
    and ($schema.properties.labels.maxItems == 32)
    and ($schema.properties.labels.items.type == "string")
    and ((($schema.properties.labels.items.minLength == null) or ($schema.properties.labels.items.minLength == 1)))
    and ((($schema.properties.labels.items.maxLength == null) or ($schema.properties.labels.items.maxLength == 256)))
    and (($schema.properties | has("dry_run") | not))
'
assert_tool_schema "imap_manage_mailbox" "manage_mailbox parameter contract" '
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("action") != null)
    and (($schema.required // []) | index("mailbox") != null)
    and (($schema.properties | has("account_id")))
    and (($schema.properties | has("action")))
    and ($schema.properties.action.enum == ["create", "rename", "delete"])
    and (($schema.properties | has("mailbox")))
    and (($schema.properties | has("destination_mailbox")))
'
assert_tool_schema "imap_get_operation" "get_operation parameter contract" '
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("operation_id") != null)
    and (($schema.properties | has("operation_id")))
    and (($schema.properties | has("include_result")))
    and ($schema.properties.include_result.type == "boolean")
'
assert_tool_schema "imap_cancel_operation" "cancel_operation parameter contract" '
  .tools[] | select(.name == $name) | .inputSchema as $schema
  | ($schema.type == "object")
    and (($schema.required // []) | index("operation_id") != null)
    and (($schema.properties | has("operation_id")))
'

echo "Checking imap_list_accounts output contract"
LIST_ACCOUNTS_JSON=$(run_inspector --method tools/call --tool-name imap_list_accounts)
assert_json "imap_list_accounts output contract" "$LIST_ACCOUNTS_JSON" '
  def envelope_ok:
    (.isError != true)
    and ((.structuredContent.summary // .summary) | type == "string")
    and (((.structuredContent.meta // .meta).now_utc | type) == "string")
    and (((.structuredContent.meta // .meta).duration_ms | type) == "number");
  (.structuredContent.data // .data) as $data
  | envelope_ok
    and (($data.accounts | type) == "array")
    and (($data.accounts | length) > 0)
    and ($data.accounts[0].account_id == "default")
    and (($data.accounts[0].host | type) == "string")
    and (($data.accounts[0].port | type) == "number")
    and (($data.accounts[0].secure | type) == "boolean")
    and (($data.next_action.instruction | type) == "string")
    and ($data.next_action.tool == "imap_list_mailboxes")
    and ($data.next_action.arguments.account_id == "default")
'

PAGINATION_MAILBOX="Inspector Pagination $(date +%s%N)-$$"
echo "Creating a unique mailbox for pagination checks"
PAGINATION_CREATE_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_manage_mailbox \
  --tool-arg account_id=default \
  --tool-arg action=create \
  --tool-arg "mailbox=${PAGINATION_MAILBOX}")
PAGINATION_CREATE_TERMINAL_JSON=$(wait_for_terminal_operation_json "imap_manage_mailbox create pagination mailbox" "$PAGINATION_CREATE_JSON")
assert_json "imap_manage_mailbox create pagination mailbox terminal result contract" "$PAGINATION_CREATE_TERMINAL_JSON" '
  (.structuredContent.data // .data).result as $result
  | ($result.status == "ok")
    and ($result.account_id == "default")
    and ($result.action == "create")
    and ($result.mailbox == $mailbox)
' --arg mailbox "$PAGINATION_MAILBOX"

echo "Checking imap_list_mailboxes paginated output contract"
MAILBOX_PAGES_JSON=$(list_mailbox_pages)
MAILBOXES_JSON=$(printf '%s\n' "$MAILBOX_PAGES_JSON" | jq -c '.first')
assert_json "imap_list_mailboxes first page output contract" "$MAILBOXES_JSON" '
  def envelope_ok:
    (.isError != true)
    and ((.structuredContent.summary // .summary) | type == "string")
    and (((.structuredContent.meta // .meta).now_utc | type) == "string")
    and (((.structuredContent.meta // .meta).duration_ms | type) == "number");
  def mailbox_ok:
    (.name | type) == "string"
    and ((.delimiter == null) or ((.delimiter | type) == "string"))
    and ((.attributes | type) == "array")
    and (.attributes | all(type == "string"))
    and ((.role == null) or (.role == "inbox") or (.role == "all") or (.role == "archive") or (.role == "drafts") or (.role == "flagged") or (.role == "important") or (.role == "junk") or (.role == "sent") or (.role == "trash"))
    and ((.selectable | type) == "boolean")
    and ((.provider_managed | type) == "boolean")
    and (.total_messages == null)
    and (.unread_messages == null);
  (.structuredContent.data // .data) as $data
  | envelope_ok
    and ($data.status == "ok")
    and (($data.issues | type) == "array")
    and ($data.account_id == "default")
    and (($data.mailboxes | type) == "array")
    and (($data.mailboxes | length) == 1)
    and ($data.mailboxes[0] | mailbox_ok)
    and (($data.returned | type) == "number")
    and ($data.returned == 1)
    and (($data.total == null) or (($data.total | type) == "number"))
    and (($data.has_more | type) == "boolean")
    and ($data.has_more == true)
    and (($data.next_cursor | type) == "string")
    and (($data.next_cursor | length) > 0)
    and (($data.truncated | type) == "boolean")
    and (($data.next_action.instruction | type) == "string")
    and ($data.next_action.tool == "imap_list_mailboxes")
    and ($data.next_action.arguments.account_id == "default")
    and ($data.next_action.arguments.cursor == $data.next_cursor)
    and ($data.next_action.arguments.limit == 1)
    and (($data.next_action.arguments | has("include_counts")) | not)
'
MAILBOX_CURSOR=$(printf '%s\n' "$MAILBOXES_JSON" | jq -r '(.structuredContent.data // .data).next_cursor // empty')
FIRST_MAILBOX_NAME=$(printf '%s\n' "$MAILBOXES_JSON" | jq -r '(.structuredContent.data // .data).mailboxes[0].name // empty')

MAILBOXES_SECOND_JSON=$(printf '%s\n' "$MAILBOX_PAGES_JSON" | jq -c '.second')
assert_json "imap_list_mailboxes second page output contract" "$MAILBOXES_SECOND_JSON" '
  def envelope_ok:
    (.isError != true)
    and ((.structuredContent.summary // .summary) | type == "string")
    and (((.structuredContent.meta // .meta).now_utc | type) == "string")
    and (((.structuredContent.meta // .meta).duration_ms | type) == "number");
  def mailbox_ok:
    (.name | type) == "string"
    and ((.delimiter == null) or ((.delimiter | type) == "string"))
    and ((.attributes | type) == "array")
    and (.attributes | all(type == "string"))
    and ((.role == null) or (.role == "inbox") or (.role == "all") or (.role == "archive") or (.role == "drafts") or (.role == "flagged") or (.role == "important") or (.role == "junk") or (.role == "sent") or (.role == "trash"))
    and ((.selectable | type) == "boolean")
    and ((.provider_managed | type) == "boolean")
    and (.total_messages == null)
    and (.unread_messages == null);
  (.structuredContent.data // .data) as $data
  | envelope_ok
    and ($data.status == "ok")
    and (($data.issues | type) == "array")
    and ($data.account_id == "default")
    and (($data.mailboxes | type) == "array")
    and (($data.mailboxes | length) == 1)
    and ($data.mailboxes[0] | mailbox_ok)
    and (($data.returned | type) == "number")
    and ($data.returned == 1)
    and (($data.total == null) or (($data.total | type) == "number"))
    and (($data.has_more | type) == "boolean")
    and ((($data.next_cursor == null) or (($data.next_cursor | type) == "string")))
    and (($data.truncated | type) == "boolean")
    and ($data.mailboxes[0].name != $first_name)
' --arg first_name "$FIRST_MAILBOX_NAME"

echo "Checking imap_list_mailboxes count mode"
MAILBOX_COUNTS_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_list_mailboxes \
  --tool-arg account_id=default \
  --tool-arg include_counts=true \
  --tool-arg limit=1)
assert_json "imap_list_mailboxes count mode output contract" "$MAILBOX_COUNTS_JSON" '
  def envelope_ok:
    (.isError != true)
    and ((.structuredContent.summary // .summary) | type == "string")
    and (((.structuredContent.meta // .meta).now_utc | type) == "string")
    and (((.structuredContent.meta // .meta).duration_ms | type) == "number");
  (.structuredContent.data // .data) as $data
  | envelope_ok
    and (($data.status == "ok") or ($data.status == "partial"))
    and (($data.issues | type) == "array")
    and ($data.account_id == "default")
    and (($data.mailboxes | type) == "array")
    and (($data.mailboxes | length) == 1)
    and (($data.returned | type) == "number")
    and ($data.returned == 1)
    and (($data.mailboxes[0].total_messages == null) or (($data.mailboxes[0].total_messages | type) == "number"))
    and (($data.mailboxes[0].unread_messages == null) or (($data.mailboxes[0].unread_messages | type) == "number"))
    and (($data.has_more != true) or ($data.next_action.arguments.include_counts == true))
'

echo "Checking imap_search_messages output contract"
SEARCH_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_search_messages \
  --tool-arg account_id=default \
  --tool-arg 'mailboxes=["INBOX"]' \
  --tool-arg limit=2)
# Keep this search independent of partial FETCH formatting. The strict IMAP peer in
# scripts/bounded-prefix-mcp-smoke.py checks bounded prefix fetches separately.
assert_json "imap_search_messages first page output contract" "$SEARCH_JSON" '
  def envelope_ok:
    (.isError != true)
    and ((.structuredContent.summary // .summary) | type == "string")
    and (((.structuredContent.meta // .meta).now_utc | type) == "string")
    and (((.structuredContent.meta // .meta).duration_ms | type) == "number");
  (.structuredContent.data // .data) as $data
  | envelope_ok
    and ($data.status == "ok")
    and (($data.issues | type) == "array")
    and (($data.next_action.instruction | type) == "string")
    and ($data.next_action.tool == "imap_search_messages")
    and ($data.account_id == "default")
    and ($data.mailboxes == ["INBOX"])
    and (($data.total | type) == "number")
    and (($data.attempted | type) == "number")
    and (($data.returned | type) == "number")
    and (($data.failed | type) == "number")
    and ($data.thread_method == null)
    and ($data.thread_possibly_incomplete == false)
    and (($data.messages | type) == "array")
    and (($data.messages | length) == $data.returned)
    and (($data.messages | length) == 2)
    and ($data.has_more == true)
    and (($data.next_cursor | type) == "string")
    and ($data.next_action.arguments.account_id == "default")
    and ($data.next_action.arguments.mailboxes == ["INBOX"])
    and ($data.next_action.arguments.cursor == $data.next_cursor)
    and ($data.next_action.arguments.limit == 2)
    and (($data.next_action.arguments | has("mailbox") | not))
    and (($data.next_action.arguments | keys) == ["account_id", "cursor", "limit", "mailboxes"])
    and (($data.messages[0].message_id | type) == "string")
    and (($data.messages[0].message_uri | type) == "string")
    and (($data.messages[0].message_raw_uri | type) == "string")
    and ($data.messages[0].mailbox == "INBOX")
    and (($data.messages[0].uidvalidity | type) == "number")
    and (($data.messages[0].uid | type) == "number")
    and (($data.messages[0].date | type) == "string")
    and (($data.messages[0].from | type) == "string")
    and (($data.messages[0].subject | type) == "string")
    and (($data.messages[0].flags | type) == "array")
    and ($data.messages[0].preview == null)
    and ($data.messages[0].gmail_labels == null)
    and ($data.messages[0].gmail_message_id == null)
    and ($data.messages[0].gmail_thread_id == null)
'

MESSAGE_ID=$(printf '%s\n' "$SEARCH_JSON" | jq -r '(.structuredContent.data // .data).messages[0].message_id // empty')
if [[ -z "$MESSAGE_ID" ]]; then
  echo "Failed to capture search message id" >&2
  exit 1
fi


echo "Checking imap_get_message conforming bounded raw prefix output contract"
mkdir -p "$REPO_ROOT/target"
BOUNDED_PREFIX_TLS_DIR="$(mktemp -d "$REPO_ROOT/target/bounded-prefix-tls.XXXXXX")"
BOUNDED_PREFIX_CERT="$BOUNDED_PREFIX_TLS_DIR/loopback-cert.pem"
BOUNDED_PREFIX_KEY="$BOUNDED_PREFIX_TLS_DIR/loopback-key.pem"
openssl req \
  -x509 \
  -newkey rsa:2048 \
  -keyout "$BOUNDED_PREFIX_KEY" \
  -out "$BOUNDED_PREFIX_CERT" \
  -days 2 \
  -nodes \
  -subj "/CN=localhost" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
  -addext "extendedKeyUsage=serverAuth" \
  -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" >/dev/null 2>&1
GET_BOUNDED_PREFIX_JSON=$(python3 scripts/bounded-prefix-mcp-smoke.py \
  "$SERVER_BIN" \
  "$BOUNDED_PREFIX_CERT" \
  "$BOUNDED_PREFIX_KEY")
assert_json "imap_get_message conforming bounded raw prefix output contract" "$GET_BOUNDED_PREFIX_JSON" '
  def envelope_ok:
    (.isError != true)
    and ((.structuredContent.summary // .summary) | type == "string")
    and (((.structuredContent.meta // .meta).now_utc | type) == "string")
    and (((.structuredContent.meta // .meta).duration_ms | type) == "number");
  (.structuredContent.data // .data) as $data
  | envelope_ok
    and ($data.status == "partial")
    and (($data.issues | type) == "array")
    and ($data.issues | any(.code == "limit_exceeded" and .stage == "fetch_budget"))
    and ($data.message.subject == "Build Alert")
    and (($data.message.flags | type) == "array")
    and ($data.message.gmail_labels == null)
    and ($data.message.gmail_message_id == null)
    and ($data.message.gmail_thread_id == null)
    and (($data.message.attachments | type) == "array")
    and ($data.message.attachments | all(.extracted_text == null))
    and ($data.message.attachments | any(
      .filename == "summary.txt"
      and .content_type == "text/plain"
      and .part_id == "1.2"
      and .size_bytes == null
      and .extracted_text == null
    ))
'


MAILBOX_BASE="Inspector MCP $(date +%s)"
MAILBOX_COPY="${MAILBOX_BASE}/Copied"
MAILBOX_CREATE="${MAILBOX_BASE}/Child"
MAILBOX_RENAME="${MAILBOX_BASE}/Renamed"

echo "Checking imap_manage_mailbox output contracts"
MANAGE_COPY_CREATE_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_manage_mailbox \
  --tool-arg account_id=default \
  --tool-arg action=create \
  --tool-arg "mailbox=${MAILBOX_COPY}")
MANAGE_COPY_CREATE_TERMINAL_JSON=$(wait_for_terminal_operation_json "imap_manage_mailbox create copy mailbox" "$MANAGE_COPY_CREATE_JSON")
assert_json "imap_manage_mailbox create copy mailbox terminal result contract" "$MANAGE_COPY_CREATE_TERMINAL_JSON" '
  (.structuredContent.data // .data).result as $result
  | ($result.status == "ok")
    and (($result.issues | type) == "array")
    and ($result.account_id == "default")
    and ($result.action == "create")
    and ($result.mailbox == $mailbox)
' --arg mailbox "$MAILBOX_COPY"

MANAGE_CREATE_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_manage_mailbox \
  --tool-arg account_id=default \
  --tool-arg action=create \
  --tool-arg "mailbox=${MAILBOX_CREATE}")
MANAGE_CREATE_TERMINAL_JSON=$(wait_for_terminal_operation_json "imap_manage_mailbox create" "$MANAGE_CREATE_JSON")
assert_json "imap_manage_mailbox create terminal result contract" "$MANAGE_CREATE_TERMINAL_JSON" '
  (.structuredContent.data // .data).result as $result
  | ($result.status == "ok")
    and (($result.issues | type) == "array")
    and ($result.account_id == "default")
    and ($result.action == "create")
    and ($result.mailbox == $mailbox)
    and (($result.destination_mailbox == null) or ($result.destination_mailbox == ""))
' --arg mailbox "$MAILBOX_CREATE"

echo "Checking imap_apply_to_messages output contracts"
APPLY_COPY_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_apply_to_messages \
  --tool-arg "message_ids=[\"${MESSAGE_ID}\"]" \
  --tool-arg action=copy \
  --tool-arg "destination_mailbox=${MAILBOX_COPY}")
APPLY_COPY_TERMINAL_JSON=$(wait_for_terminal_operation_json "imap_apply_to_messages copy" "$APPLY_COPY_JSON")
assert_json "imap_apply_to_messages copy terminal result contract" "$APPLY_COPY_TERMINAL_JSON" '
  (.structuredContent.data // .data).result as $result
  | (($result.status == "ok") or ($result.status == "partial"))
    and (($result.issues | type) == "array")
    and ($result.account_id == "default")
    and ($result.action == "copy")
    and ($result.matched == 1)
    and ($result.attempted == 1)
    and (($result.partial | type) == "number")
    and ((($result.succeeded + $result.partial + $result.failed) == 1))
    and (($result.results | type) == "array")
    and (($result.results | length) == 1)
    and (($result.results[0].message_id | type) == "string")
    and (($result.results[0].issues | type) == "array")
    and (($result.results[0].source_mailbox | type) == "string")
    and ($result.results[0].destination_mailbox == $mailbox)
    and (($result.results[0].flags == null) or (($result.results[0].flags | type) == "array"))
    and ($result.results[0].labels == null)
    and ((($result.results[0].new_message_id == null) or (($result.results[0].new_message_id | type) == "string")))
' --arg mailbox "$MAILBOX_COPY"

COPIED_MESSAGE_SEARCH_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_search_messages \
  --tool-arg account_id=default \
  --tool-arg "mailboxes=[\"${MAILBOX_COPY}\"]" \
  --tool-arg limit=1)
assert_json "imap_search_messages follow-up next_action for single copied message" "$COPIED_MESSAGE_SEARCH_JSON" '
  (.structuredContent.data // .data) as $data
  | ($data.status == "ok")
    and ($data.mailboxes == [$mailbox])
    and (($data.messages | type) == "array")
    and (($data.messages | length) == 1)
    and ($data.has_more == false)
    and ($data.next_action.tool == "imap_get_message")
    and ($data.next_action.arguments.message_id == $data.messages[0].message_id)
    and (($data.next_action.arguments | has("account_id")) | not)
' --arg mailbox "$MAILBOX_COPY"
COPIED_MESSAGE_ID=$(printf '%s\n' "$COPIED_MESSAGE_SEARCH_JSON" | jq -r '(.structuredContent.data // .data).messages[0].message_id // empty')
if [[ -z "$COPIED_MESSAGE_ID" ]]; then
  echo "Failed to capture copied message id from ${MAILBOX_COPY}" >&2
  printf '%s\n' "$COPIED_MESSAGE_SEARCH_JSON" >&2
  exit 1
fi

APPLY_DELETE_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_apply_to_messages \
  --tool-arg "message_ids=[\"${COPIED_MESSAGE_ID}\"]" \
  --tool-arg action=delete)
APPLY_DELETE_TERMINAL_JSON=$(wait_for_terminal_operation_json "imap_apply_to_messages delete" "$APPLY_DELETE_JSON")
assert_json "imap_apply_to_messages delete terminal result contract" "$APPLY_DELETE_TERMINAL_JSON" '
  (.structuredContent.data // .data).result as $result
  | (($result.status == "ok") or ($result.status == "partial"))
    and (($result.issues | type) == "array")
    and ($result.account_id == "default")
    and ($result.action == "delete")
    and ($result.matched == 1)
    and ($result.attempted == 1)
    and (($result.partial | type) == "number")
    and ((($result.succeeded + $result.partial + $result.failed) == 1))
    and (($result.results | type) == "array")
    and (($result.results | length) == 1)
    and (($result.results[0].issues | type) == "array")
    and (($result.results[0].source_mailbox | type) == "string")
    and (($result.results[0].destination_mailbox == null) or ($result.results[0].destination_mailbox == ""))
    and ($result.results[0].labels == null)
    and ($result.results[0].new_message_id == null)
'

echo "Checking imap_update_message_flags output contracts"
UPDATE_FLAGS_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_update_message_flags \
  --tool-arg "message_ids=[\"${MESSAGE_ID}\"]" \
  --tool-arg operation=add \
  --tool-arg 'flags=["\\Seen"]')
UPDATE_FLAGS_TERMINAL_JSON=$(wait_for_terminal_operation_json "imap_update_message_flags" "$UPDATE_FLAGS_JSON")
assert_json "imap_update_message_flags terminal result contract" "$UPDATE_FLAGS_TERMINAL_JSON" '
  (.structuredContent.data // .data).result as $result
  | (($result.status == "ok") or ($result.status == "partial"))
    and (($result.issues | type) == "array")
    and ($result.account_id == "default")
    and ($result.operation == "add")
    and ($result.matched == 1)
    and ($result.attempted == 1)
    and (($result.succeeded | type) == "number")
    and (($result.partial | type) == "number")
    and (($result.failed | type) == "number")
    and (($result.results | type) == "array")
    and (($result.results | length) == 1)
    and ((($result.results[0].status == "ok") or ($result.results[0].status == "partial") or ($result.results[0].status == "failed")))
    and (($result.results[0].issues | type) == "array")
    and (($result.results[0].source_mailbox | type) == "string")
    and (($result.results[0].flags == null) or (($result.results[0].flags | type) == "array"))
    and ($result.results[0].labels == null)
'

echo "Checking imap_update_message_labels server requirement"
expect_failure_with_text "Gmail labels require a server that advertises X-GM-EXT-1" \
  --method tools/call \
  --tool-name imap_update_message_labels \
  --tool-arg "message_ids=[\"${MESSAGE_ID}\"]" \
  --tool-arg operation=add \
  --tool-arg 'labels=["Work"]'

MANAGE_RENAME_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_manage_mailbox \
  --tool-arg account_id=default \
  --tool-arg action=rename \
  --tool-arg "mailbox=${MAILBOX_CREATE}" \
  --tool-arg "destination_mailbox=${MAILBOX_RENAME}")
MANAGE_RENAME_TERMINAL_JSON=$(wait_for_terminal_operation_json "imap_manage_mailbox rename" "$MANAGE_RENAME_JSON")
assert_json "imap_manage_mailbox rename terminal result contract" "$MANAGE_RENAME_TERMINAL_JSON" '
  (.structuredContent.data // .data).result as $result
  | ($result.status == "ok")
    and (($result.issues | type) == "array")
    and ($result.account_id == "default")
    and ($result.action == "rename")
    and ($result.mailbox == $mailbox)
    and ($result.destination_mailbox == $destination)
' --arg mailbox "$MAILBOX_CREATE" --arg destination "$MAILBOX_RENAME"

MANAGE_DELETE_JSON=$(run_inspector \
  --method tools/call \
  --tool-name imap_manage_mailbox \
  --tool-arg account_id=default \
  --tool-arg action=delete \
  --tool-arg "mailbox=${MAILBOX_RENAME}")
MANAGE_DELETE_TERMINAL_JSON=$(wait_for_terminal_operation_json "imap_manage_mailbox delete" "$MANAGE_DELETE_JSON")
assert_json "imap_manage_mailbox delete terminal result contract" "$MANAGE_DELETE_TERMINAL_JSON" '
  (.structuredContent.data // .data).result as $result
  | (($result.status == "ok") or ($result.status == "failed"))
    and (($result.issues | type) == "array")
    and ($result.account_id == "default")
    and ($result.action == "delete")
    and ($result.mailbox == $mailbox)
    and (($result.destination_mailbox == null) or ($result.destination_mailbox == ""))
' --arg mailbox "$MAILBOX_RENAME"

echo "Checking write-path policy enforcement over MCP"
export MAIL_IMAP_WRITE_ENABLED="false"

expect_failure_with_text "write tools are disabled; set MAIL_IMAP_WRITE_ENABLED=true" \
  --method tools/call \
  --tool-name imap_apply_to_messages \
  --tool-arg "message_ids=[\"${MESSAGE_ID}\"]" \
  --tool-arg action=delete

expect_failure_with_text "write tools are disabled; set MAIL_IMAP_WRITE_ENABLED=true" \
  --method tools/call \
  --tool-name imap_update_message_flags \
  --tool-arg "message_ids=[\"${MESSAGE_ID}\"]" \
  --tool-arg operation=add \
  --tool-arg 'flags=["\\Seen"]'

expect_failure_with_text "write tools are disabled; set MAIL_IMAP_WRITE_ENABLED=true" \
  --method tools/call \
  --tool-name imap_update_message_labels \
  --tool-arg "message_ids=[\"${MESSAGE_ID}\"]" \
  --tool-arg operation=replace \
  --tool-arg 'labels=[]'

expect_failure_with_text "write tools are disabled; set MAIL_IMAP_WRITE_ENABLED=true" \
  --method tools/call \
  --tool-name imap_manage_mailbox \
  --tool-arg account_id=default \
  --tool-arg action=create \
  --tool-arg "mailbox=${MAILBOX_BASE}/Disabled"

echo "MCP inspector GreenMail integration checks passed"
