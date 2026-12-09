#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT="${TMPDIR:-/tmp}/sylph-apply-aperture-test"
TEST_BIN="${TEST_ROOT}/bin"
CAPTURE_FILE="${TEST_ROOT}/payload.json"
URL_FILE="${TEST_ROOT}/urls.txt"
ENV_FILE_PATH="${TEST_ROOT}/.env"
MISSING_ENV_FILE="${TEST_ROOT}/missing-${PPID}.env"

# 기본은 .env가 없는 상태로 돈다. 실제 sylph/.env의 key가 payload에 남지 않게 하기 위해서다.
export ENV_FILE="$MISSING_ENV_FILE"
trap 'rm -rf "$TEST_ROOT"' EXIT

mkdir -p "$TEST_BIN"

cat > "${TEST_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

for argument in "$@"; do
    case "$argument" in
        http://*) printf '%s\n' "$argument" >> "${TEST_URL_FILE:-/dev/null}" ;;
    esac
done

if [[ " $* " == *" -X PUT "* ]]; then
    tee "$TEST_CAPTURE_FILE"
    printf '\n200'
else
    printf '{"hash":"test-hash","config":%s}' "${TEST_LIVE_CONFIG:-null}"
fi
EOF
chmod +x "${TEST_BIN}/curl"

cat > "${TEST_BIN}/kubectl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

touch "${BASH_SOURCE[0]%/*}/kubectl-called"

if [ "${TEST_EMPTY_SECRET:-}" = "1" ]; then
    exit 0
fi

printf 'dGVzdC1rdWJlcm5ldGVzLWtleQ=='
EOF
chmod +x "${TEST_BIN}/kubectl"

TEST_CAPTURE_FILE="$CAPTURE_FILE" \
LITELLM_API_KEY="test-litellm-key" \
PATH="${TEST_BIN}:${PATH}" \
APERTURE_HOST="test-aperture" \
bash "${REPO_ROOT}/scripts/apply-aperture.sh" >/dev/null

python3 - "$CAPTURE_FILE" <<'PY'
import json
import sys

with open(sys.argv[1]) as file:
    payload = json.load(file)

config = json.loads(payload["config"])
actual = config["providers"]["LiteLLM"]["apikey"]
assert actual == "test-litellm-key", f"expected injected API key, got {actual!r}"
PY

echo "PASS: injects LITELLM_API_KEY into Aperture payload"

: > "$CAPTURE_FILE"
rm -f "${TEST_BIN}/kubectl-called"

env -u LITELLM_API_KEY \
    ENV_FILE="$MISSING_ENV_FILE" \
    TEST_CAPTURE_FILE="$CAPTURE_FILE" \
    PATH="${TEST_BIN}:${PATH}" \
    APERTURE_HOST="test-aperture" \
    bash "${REPO_ROOT}/scripts/apply-aperture.sh" >/dev/null

if [ -e "${TEST_BIN}/kubectl-called" ]; then
    echo "FAIL: LiteLLM has no authentication, so the Kubernetes Secret must not be read"
    exit 1
fi

python3 - "$CAPTURE_FILE" "${REPO_ROOT}/aperture/config.json" <<'PY'
import json
import sys

with open(sys.argv[1]) as file:
    payload = json.load(file)

with open(sys.argv[2]) as file:
    expected = json.load(file)["providers"]

config = json.loads(payload["config"])
actual = config["providers"]["LiteLLM"]["apikey"]
assert actual == "", f"expected the config.json value, got {actual!r}"
# config.json의 apikey는 빈 값이거나 keyid 참조다. 실제 .env key로 바뀌지 않았는지만 본다.
for name in ("KiMi-Cloud-Anthropic", "DeepSeek-Cloud-OpenAI"):
    assert config["providers"][name]["apikey"] == expected[name]["apikey"], "must not read the real .env"
PY

echo "PASS: applies without a LiteLLM API key or Kubernetes Secret"

: > "$CAPTURE_FILE"

TEST_LIVE_CONFIG='{"providers":{"Alibaba-Cloud-OpenAI":{"apikey":"keyid:alibaba-live"}}}' \
LITELLM_API_KEY="test-litellm-key" \
TEST_CAPTURE_FILE="$CAPTURE_FILE" \
PATH="${TEST_BIN}:${PATH}" \
APERTURE_HOST="test-aperture" \
bash "${REPO_ROOT}/scripts/apply-aperture.sh" >/dev/null

python3 - "$CAPTURE_FILE" <<'PY'
import json
import sys

with open(sys.argv[1]) as file:
    payload = json.load(file)

providers = json.loads(payload["config"])["providers"]
assert providers["Alibaba-Cloud-OpenAI"]["apikey"] == "keyid:alibaba-live", \
    "a provider without a key in config.json must keep its live key"
assert providers["LiteLLM"]["apikey"] == "test-litellm-key"
PY

echo "PASS: keeps live keys for providers that have no key in config.json"

: > "$CAPTURE_FILE"
: > "$URL_FILE"

env -u APERTURE_HOST \
    TEST_CAPTURE_FILE="$CAPTURE_FILE" \
    TEST_URL_FILE="$URL_FILE" \
    LITELLM_API_KEY="test-litellm-key" \
    PATH="${TEST_BIN}:${PATH}" \
    bash "${REPO_ROOT}/scripts/apply-aperture.sh" >/dev/null

if ! grep -qx 'http://ai.bun-bull.ts.net/api/config' "$URL_FILE"; then
    echo "FAIL: expected default Aperture FQDN"
    exit 1
fi

python3 - "$CAPTURE_FILE" "${REPO_ROOT}/aperture/config.json" <<'PY'
import json
import sys

with open(sys.argv[1]) as file:
    payload = json.load(file)

with open(sys.argv[2]) as file:
    expected = json.load(file)["providers"]

providers = json.loads(payload["config"])["providers"]
for name in ("KiMi-Cloud-Anthropic", "DeepSeek-Cloud-OpenAI"):
    assert providers[name]["apikey"] == expected[name]["apikey"], "must not read the real .env"
PY

echo "PASS: uses Aperture FQDN by default and does not read the real .env"

printf 'LITELLM_API_KEY=test-env-file-key\nKIMI_API_KEY=test-env-kimi-key\nDEEPSEEK_API_KEY=test-env-deepseek-key\n' > "$ENV_FILE_PATH"
: > "$CAPTURE_FILE"

env -u LITELLM_API_KEY \
    ENV_FILE="$ENV_FILE_PATH" \
    TEST_CAPTURE_FILE="$CAPTURE_FILE" \
    PATH="${TEST_BIN}:${PATH}" \
    APERTURE_HOST="test-aperture" \
    bash "${REPO_ROOT}/scripts/apply-aperture.sh" >/dev/null

python3 - "$CAPTURE_FILE" <<'PY'
import json
import sys

with open(sys.argv[1]) as file:
    payload = json.load(file)

config = json.loads(payload["config"])
actual = config["providers"]["LiteLLM"]["apikey"]
assert actual == "test-env-file-key", f"expected .env API key, got {actual!r}"
assert config["providers"]["KiMi-Cloud-Anthropic"]["apikey"] == "test-env-kimi-key"
assert config["providers"]["KiMi-Cloud-OpenAI"]["apikey"] == "test-env-kimi-key"
assert config["providers"]["DeepSeek-Cloud-Anthropic"]["apikey"] == "test-env-deepseek-key"
assert config["providers"]["DeepSeek-Cloud-OpenAI"]["apikey"] == "test-env-deepseek-key"
PY

echo "PASS: reads provider API keys from .env"

: > "$CAPTURE_FILE"

TEST_CAPTURE_FILE="$CAPTURE_FILE" \
LITELLM_API_KEY="test-litellm-key" \
KIMI_API_KEY="test-kimi-key" \
PATH="${TEST_BIN}:${PATH}" \
APERTURE_HOST="test-aperture" \
bash "${REPO_ROOT}/scripts/apply-aperture.sh" >/dev/null

python3 - "$CAPTURE_FILE" <<'PY'
import json
import sys

with open(sys.argv[1]) as file:
    payload = json.load(file)

providers = json.loads(payload["config"])["providers"]
assert providers["KiMi-Cloud-Anthropic"]["apikey"] == "test-kimi-key"
assert providers["KiMi-Cloud-OpenAI"]["apikey"] == "test-kimi-key"
PY

echo "PASS: injects KIMI_API_KEY into both Kimi providers"

: > "$CAPTURE_FILE"

TEST_CAPTURE_FILE="$CAPTURE_FILE" \
LITELLM_API_KEY="test-litellm-key" \
DEEPSEEK_API_KEY="test-deepseek-key" \
PATH="${TEST_BIN}:${PATH}" \
APERTURE_HOST="test-aperture" \
bash "${REPO_ROOT}/scripts/apply-aperture.sh" >/dev/null

python3 - "$CAPTURE_FILE" <<'PY'
import json
import sys

with open(sys.argv[1]) as file:
    payload = json.load(file)

providers = json.loads(payload["config"])["providers"]
assert providers["DeepSeek-Cloud-Anthropic"]["apikey"] == "test-deepseek-key"
assert providers["DeepSeek-Cloud-OpenAI"]["apikey"] == "test-deepseek-key"
PY

echo "PASS: injects DEEPSEEK_API_KEY into both DeepSeek providers"
