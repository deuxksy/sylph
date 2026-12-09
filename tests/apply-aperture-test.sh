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

LITELLM_API_KEY="test-litellm-key" \
KIMI_API_KEY="test-kimi-key" \
TEST_LIVE_CONFIG='{"providers":{"Alibaba-Cloud-OpenAI":{"apikey":"keyid:alibaba-live"},"LiteLLM":{"apikey":"keyid:litellm-live"},"omlx":{"apikey":"keyid:omlx-live"}}}' \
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
assert "Alibaba-Cloud-OpenAI" not in providers
assert "KiMi-Cloud-Anthropic" not in providers
assert "KiMi-Cloud-OpenAI" not in providers
assert providers["DeepSeek-Cloud-Anthropic"]["disabled"] is True
assert providers["DeepSeek-Cloud-OpenAI"]["disabled"] is True
assert "omlx" not in providers
assert providers["LiteLLM"]["name"] == "LiteLLM"
assert providers["LiteLLM"]["auth_mode"] == "none"
assert not providers["LiteLLM"].get("apikey")
PY

echo "PASS: removes Kimi and Alibaba, disables DeepSeek, and sends no LiteLLM key"

if [ -e "${TEST_BIN}/kubectl-called" ]; then
    echo "FAIL: LiteLLM must not read the Kubernetes Secret"
    exit 1
fi

: > "$CAPTURE_FILE"
: > "$URL_FILE"

env -u APERTURE_HOST -u DEEPSEEK_API_KEY \
    TEST_CAPTURE_FILE="$CAPTURE_FILE" \
    TEST_URL_FILE="$URL_FILE" \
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
for name in ("DeepSeek-Cloud-Anthropic", "DeepSeek-Cloud-OpenAI"):
    assert providers[name]["apikey"] == expected[name]["apikey"], "must not read the real .env"
PY

echo "PASS: uses Aperture FQDN by default and does not read the real .env"

printf '%s\n' 'DEEPSEEK_API_KEY=test-env-deepseek-key' > "$ENV_FILE_PATH"
: > "$CAPTURE_FILE"

env -u DEEPSEEK_API_KEY \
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
assert config["providers"]["DeepSeek-Cloud-Anthropic"]["apikey"] == "test-env-deepseek-key"
assert config["providers"]["DeepSeek-Cloud-OpenAI"]["apikey"] == "test-env-deepseek-key"
PY

echo "PASS: reads provider API keys from .env"

: > "$CAPTURE_FILE"

TEST_CAPTURE_FILE="$CAPTURE_FILE" \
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
