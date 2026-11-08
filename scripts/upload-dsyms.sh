#!/bin/bash
# Uploads dSYMs to the EU Sentry organization with sentry-cli.
#
# Usage: scripts/upload-dsyms.sh <org> <project> [dsym-path]
#   dsym-path defaults to $DWARF_DSYM_FOLDER_PATH (set by Xcode) or the current directory.
#
# Auth token: $SENTRY_AUTH_TOKEN, else the login Keychain item with service
# "sentry-auth-token" (add it with:
#   security add-generic-password -s sentry-auth-token -a "$USER" -w).
# The token is never read from, or written to, the repository.
set -euo pipefail

if [ "$#" -lt 2 ]; then
    echo "usage: $0 <org> <project> [dsym-path]" >&2
    exit 64
fi
ORG="$1"
PROJECT="$2"
DSYM_PATH="${3:-${DWARF_DSYM_FOLDER_PATH:-.}}"

if ! command -v sentry-cli >/dev/null 2>&1; then
    echo "error: sentry-cli not found (brew install getsentry/tools/sentry-cli)" >&2
    exit 69
fi

if [ -z "${SENTRY_AUTH_TOKEN:-}" ]; then
    SENTRY_AUTH_TOKEN="$(security find-generic-password -s sentry-auth-token -w 2>/dev/null || true)"
fi
if [ -z "${SENTRY_AUTH_TOKEN:-}" ]; then
    echo "error: set SENTRY_AUTH_TOKEN or add Keychain item 'sentry-auth-token'" >&2
    exit 78
fi
export SENTRY_AUTH_TOKEN

# EU region.
export SENTRY_URL="${SENTRY_URL:-https://de.sentry.io/}"

exec sentry-cli debug-files upload --org "$ORG" --project "$PROJECT" "$DSYM_PATH"
