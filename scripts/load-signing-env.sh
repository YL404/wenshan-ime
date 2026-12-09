#!/bin/sh
# 读取本地签名配置（signing.local.env，已 gitignore）并生成 build/Signing.local.xcconfig。
# 优先级：命令行显式传入的环境变量 > signing.local.env > 开源默认值。
# 传 SIGNING_ENV_FILE=/dev/null 可忽略本机 signing.local.env（用于验证纯净克隆构建）。

load_wenshan_signing_env() {
    _root="${1:-$(pwd)}"
    _env_file="${SIGNING_ENV_FILE:-$_root/signing.local.env}"

    # 记录调用方在命令行中显式传入的变量，避免被 signing.local.env 覆盖。
    _cli_team="${DEVELOPMENT_TEAM-}"
    _cli_bundle="${IOS_BUNDLE_ID-}"
    _cli_group="${APP_GROUP_ID-}"
    _cli_ck="${CLOUDKIT_CONTAINER_ID-}"
    _cli_ck_env="${CLOUDKIT_ENVIRONMENT-}"
    _cli_tf_group="${TESTFLIGHT_GROUP-}"
    _cli_kc_item="${ASC_KEYCHAIN_ITEM-}"
    _cli_kc_account="${ASC_KEYCHAIN_ACCOUNT-}"

    if [ -f "$_env_file" ]; then
        set -a
        # shellcheck disable=SC1090
        . "$_env_file"
        set +a
    fi

    [ -n "$_cli_team" ] && DEVELOPMENT_TEAM="$_cli_team"
    [ -n "$_cli_bundle" ] && IOS_BUNDLE_ID="$_cli_bundle"
    [ -n "$_cli_group" ] && APP_GROUP_ID="$_cli_group"
    [ -n "$_cli_ck" ] && CLOUDKIT_CONTAINER_ID="$_cli_ck"
    [ -n "$_cli_ck_env" ] && CLOUDKIT_ENVIRONMENT="$_cli_ck_env"
    [ -n "$_cli_tf_group" ] && TESTFLIGHT_GROUP="$_cli_tf_group"
    [ -n "$_cli_kc_item" ] && ASC_KEYCHAIN_ITEM="$_cli_kc_item"
    [ -n "$_cli_kc_account" ] && ASC_KEYCHAIN_ACCOUNT="$_cli_kc_account"

    DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"
    IOS_BUNDLE_ID="${IOS_BUNDLE_ID:-im.wenshan.ios}"
    APP_GROUP_ID="${APP_GROUP_ID:-group.${IOS_BUNDLE_ID}}"
    CLOUDKIT_CONTAINER_ID="${CLOUDKIT_CONTAINER_ID:-iCloud.${IOS_BUNDLE_ID}}"
    CLOUDKIT_ENVIRONMENT="${CLOUDKIT_ENVIRONMENT:-Production}"
    TESTFLIGHT_GROUP="${TESTFLIGHT_GROUP:-}"
    ASC_KEYCHAIN_ITEM="${ASC_KEYCHAIN_ITEM:-}"
    ASC_KEYCHAIN_ACCOUNT="${ASC_KEYCHAIN_ACCOUNT:-}"

    export DEVELOPMENT_TEAM IOS_BUNDLE_ID APP_GROUP_ID CLOUDKIT_CONTAINER_ID CLOUDKIT_ENVIRONMENT
    export TESTFLIGHT_GROUP ASC_KEYCHAIN_ITEM ASC_KEYCHAIN_ACCOUNT
}

write_wenshan_signing_xcconfig() {
    _root="${1:-$(pwd)}"
    mkdir -p "$_root/build"
    cat > "$_root/build/Signing.local.xcconfig" <<EOF
// 由 scripts/load-signing-env.sh 自动生成，不提交到 Git。
DEVELOPMENT_TEAM = ${DEVELOPMENT_TEAM}
WENSHAN_IOS_BUNDLE_ID = ${IOS_BUNDLE_ID}
WENSHAN_APP_GROUP_ID = ${APP_GROUP_ID}
WENSHAN_CLOUDKIT_CONTAINER_ID = ${CLOUDKIT_CONTAINER_ID}
WENSHAN_CLOUDKIT_ENVIRONMENT = ${CLOUDKIT_ENVIRONMENT}
EOF
}
