#!/bin/sh
# 从环境变量或登录钥匙串加载 App Store Connect API 认证参数供 xcodebuild 使用。
# 用法：. scripts/asc-auth.sh && asc_prepare_xcodebuild_auth
# 成功后设置 ASC_AUTH_TMPDIR、ASC_KEY_PATH、ASC_KEY_ID、ASC_ISSUER_ID。
# 必须在调用方 trap 中调用 asc_cleanup_auth 清理临时密钥文件。

ASC_AUTH_TMPDIR=""
ASC_KEY_PATH=""
ASC_KEY_ID="${ASC_KEY_ID:-}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-}"

asc_cleanup_auth() {
    if [ -n "${ASC_AUTH_TMPDIR:-}" ] && [ -d "$ASC_AUTH_TMPDIR" ]; then
        rm -rf "$ASC_AUTH_TMPDIR"
    fi
    ASC_AUTH_TMPDIR=""
    ASC_KEY_PATH=""
}

asc_prepare_xcodebuild_auth() {
    if [ -n "${ASC_KEY_FILE:-}" ] && [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
        if [ -f "$ASC_KEY_FILE" ]; then
            ASC_KEY_PATH="$ASC_KEY_FILE"
            return 0
        fi
    fi

    keychain_item="${ASC_KEYCHAIN_ITEM:-}"
    keychain_account="${ASC_KEYCHAIN_ACCOUNT:-}"
    [ -n "$keychain_item" ] && [ -n "$keychain_account" ] || return 1
    raw_json=$(security find-generic-password -a "$keychain_account" -s "$keychain_item" -w 2>/dev/null || true)
    [ -n "$raw_json" ] || return 1

    ASC_AUTH_TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/wenshan-asc.XXXXXX")
    chmod 700 "$ASC_AUTH_TMPDIR"
    ASC_KEY_PATH="$ASC_AUTH_TMPDIR/AuthKey.p8"

    parsed=$(printf '%s' "$raw_json" | python3 -c '
import json, os, sys
data = json.load(sys.stdin)
key_id = str(data.get("keyID", "")).strip()
issuer_id = str(data.get("issuerID", "")).strip()
pem = str(data.get("privateKeyPEM", ""))
if not (key_id and issuer_id and pem.strip()):
    sys.exit(1)
out_path = sys.argv[1]
fd = os.open(out_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write(pem)
print(key_id)
print(issuer_id)
' "$ASC_KEY_PATH" 2>/dev/null) || {
        asc_cleanup_auth
        return 1
    }

    ASC_KEY_ID=$(printf '%s\n' "$parsed" | sed -n '1p')
    ASC_ISSUER_ID=$(printf '%s\n' "$parsed" | sed -n '2p')
    [ -n "$ASC_KEY_ID" ] && [ -n "$ASC_ISSUER_ID" ] && [ -s "$ASC_KEY_PATH" ]
}
