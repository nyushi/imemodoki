#!/bin/bash
# Source from the release scripts. Never print the selected certificate fingerprint.
select_release_identity() {
    local config="${1:-.local/signing-identity}"
    local identities count
    if [[ ! -f "$config" ]]; then
        echo "Release signing requires .local/signing-identity (a selected Apple signing certificate fingerprint)." >&2
        return 1
    fi
    identity=$(<"$config")
    if [[ ! $identity =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "Invalid release signing certificate fingerprint." >&2
        return 1
    fi
    identity=$(printf %s "$identity" | /usr/bin/tr '[:lower:]' '[:upper:]')
    if ! identities=$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null); then
        echo "Could not read valid code signing identities from the local Keychain." >&2
        return 1
    fi
    count=$(printf '%s\n' "$identities" | /usr/bin/awk -v id="$identity" '
        $2 == id && /"(Apple Development|Developer ID Application):/ { n++ }
        END { print n+0 }')
    if [[ "$count" != 1 ]]; then
        echo "The selected release certificate is missing, invalid, ambiguous, or not an Apple app signing identity." >&2
        return 1
    fi
}

# Check both signature integrity and the exact expected leaf certificate.
# An ad-hoc signed archive has no such leaf and is rejected.
verify_release_signer() (
    local app="$1"
    local certdir actual
    /usr/bin/codesign --verify --strict "$app" || exit 1
    certdir=$(/usr/bin/mktemp -d)
    trap '/bin/rm -rf "$certdir"' EXIT
    if ! /usr/bin/codesign -d --extract-certificates="$certdir/cert" "$app" >/dev/null 2>&1 ||
       [[ ! -f "$certdir/cert0" ]]; then
        echo "Release signature has no signer certificate." >&2
        exit 1
    fi
    actual=$(/usr/bin/shasum -a 1 "$certdir/cert0" | /usr/bin/awk '{print toupper($1)}')
    if [[ "$actual" != "$identity" ]]; then
        echo "Release artifact does not match the selected signing certificate." >&2
        exit 1
    fi
)
