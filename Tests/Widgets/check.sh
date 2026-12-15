#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -f "$work/check"; rmdir "$work"' EXIT
swiftc -module-cache-path "${TMPDIR:-/tmp}/paper-mail-modules" \
    email/Model/ShelfLayout.swift email/Model/PersonalSender.swift \
    email/Model/MixRules.swift email/Model/InboxReportModel.swift \
    Tests/Widgets/main.swift -o "$work/check"
"$work/check"
