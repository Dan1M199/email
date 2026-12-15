#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -f "$work/check"; rmdir "$work"' EXIT
swiftc -module-cache-path "${TMPDIR:-/tmp}/paper-mail-modules" \
    email/Model/FraudCheck.swift email/Model/PhishingFeed.swift \
    Tests/Fraud/main.swift -o "$work/check"
"$work/check" "$@"
