#!/bin/bash
set -euo pipefail
umask 077

work="$(mktemp -d "${TMPDIR:-/tmp}/tablescribe-signing.XXXXXXXX")"
keychain="$work/signing.keychain-db"
cleanup() {
    security delete-keychain "$keychain" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

if [[ -n "${TABLESCRIBE_SIGN_P12:-}" ]]; then
    printf '%s' "$TABLESCRIBE_SIGN_P12" | base64 -D > "$work/certificate.p12"
    p12="$work/certificate.p12"
    password="${TABLESCRIBE_SIGN_P12_PASSWORD:?Укажите пароль файла PKCS#12.}"
else
    p12="$HOME/Library/Application Support/TableScribe Release Signing/TableScribe.p12"
    if [[ ! -f "$p12" ]]; then
        echo 'Нет сертификата выпуска TableScribe. Укажите TABLESCRIBE_SIGN_P12.' >&2
        exit 1
    fi
    password="$(security find-generic-password -s local.tablescribe.release-signing -a tablescribe-release-p12 -w)"
fi

keychain_password="$(openssl rand -base64 32)"
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"
security import "$p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" "$keychain" >/dev/null
unset password keychain_password TABLESCRIBE_SIGN_P12 TABLESCRIBE_SIGN_P12_PASSWORD
rm -f "$work/certificate.p12"

export TABLESCRIBE_SIGN_KEYCHAIN="$keychain"
"$@"
