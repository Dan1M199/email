#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -f "$work/check"; rmdir "$work"' EXIT
swiftc -parse-as-library -module-cache-path "${TMPDIR:-/tmp}/paper-mail-modules" \
    email/Model/OnDeviceWriter.swift Tests/OnDevice/main.swift -o "$work/check"
"$work/check" "$@"
