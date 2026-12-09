#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/../aperture/config.json"
ENV_FILE="${ENV_FILE:-${SCRIPT_DIR}/../.env}"
APERTURE_HOST="${APERTURE_HOST:-ai.bun-bull.ts.net}"
APERTURE_URL="http://${APERTURE_HOST}/api/config"

# LiteLLM provider는 인증 없이 tailnet에만 노출된다. key는 있을 때만 넣는다.
if [ -z "${LITELLM_API_KEY:-}" ] && [ -f "$ENV_FILE" ]; then
    LITELLM_API_KEY=$(sed -n 's/^LITELLM_API_KEY=//p' "$ENV_FILE" | tail -n 1)
fi

if [ -z "${KIMI_API_KEY:-}" ] && [ -f "$ENV_FILE" ]; then
    KIMI_API_KEY=$(sed -n 's/^KIMI_API_KEY=//p' "$ENV_FILE" | tail -n 1)
fi

if [ -z "${DEEPSEEK_API_KEY:-}" ] && [ -f "$ENV_FILE" ]; then
    DEEPSEEK_API_KEY=$(sed -n 's/^DEEPSEEK_API_KEY=//p' "$ENV_FILE" | tail -n 1)
fi

export LITELLM_API_KEY
export KIMI_API_KEY
export DEEPSEEK_API_KEY

if [ ! -f "$CONFIG_FILE" ]; then
    echo "Error: config not found at $CONFIG_FILE"
    exit 1
fi

echo "Validating config..."
if python3 -c "import json; json.load(open('$CONFIG_FILE'))"; then
    echo "Valid JSON"
else
    echo "Invalid JSON"
    exit 1
fi

echo "Fetching current config..."
APERTURE_CURRENT=$(curl -s "$APERTURE_URL")
export APERTURE_CURRENT
echo "Current hash: $(printf '%s' "$APERTURE_CURRENT" | python3 -c "import sys,json; print(json.load(sys.stdin)['hash'])")"

echo "Applying config to Aperture ($APERTURE_URL)..."
PAYLOAD=$(python3 -c "
import json
import os

current = json.loads(os.environ['APERTURE_CURRENT'])
live = current.get('config')
live = json.loads(live) if isinstance(live, str) else (live or {})

config = json.load(open('$CONFIG_FILE'))
if os.environ.get('LITELLM_API_KEY'):
    config['providers']['LiteLLM']['apikey'] = os.environ['LITELLM_API_KEY']
if os.environ.get('KIMI_API_KEY'):
    config['providers']['KiMi-Cloud-Anthropic']['apikey'] = os.environ['KIMI_API_KEY']
    config['providers']['KiMi-Cloud-OpenAI']['apikey'] = os.environ['KIMI_API_KEY']
if os.environ.get('DEEPSEEK_API_KEY'):
    config['providers']['DeepSeek-Cloud-Anthropic']['apikey'] = os.environ['DEEPSEEK_API_KEY']
    config['providers']['DeepSeek-Cloud-OpenAI']['apikey'] = os.environ['DEEPSEEK_API_KEY']
# config.json에 key가 없는 provider는 live의 key(keyid: 참조)를 지킨다
for name, provider in config['providers'].items():
    live_key = (live.get('providers') or {}).get(name, {}).get('apikey')
    if not provider.get('apikey') and live_key:
        provider['apikey'] = live_key
print(json.dumps({'hash': current['hash'], 'config': json.dumps(config, indent=4)}))
")
RESPONSE=$(echo "$PAYLOAD" | curl -s -w "\n%{http_code}" -X PUT "$APERTURE_URL" -d @- -H "Content-Type: application/json")
HTTP_CODE=$(echo "$RESPONSE" | tail -1)
BODY=$(echo "$RESPONSE" | sed '$d')

if [ "$HTTP_CODE" -eq 200 ]; then
    echo "Success: config applied"
else
    echo "Error (HTTP $HTTP_CODE): $BODY"
    echo "Warning: Aperture config was not updated."
    exit 1
fi
