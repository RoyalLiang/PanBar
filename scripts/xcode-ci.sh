#!/usr/bin/env bash
# Surface compiler and XCTest failures in GitHub's check annotations.
set -euo pipefail
log=$(mktemp "${RUNNER_TEMP:-/tmp}/panbar-xcode.XXXXXXXX")
trap 'rm -f "$log"' EXIT
if ! xcodebuild "$@" 2>&1 | tee "$log"; then
    awk '/error:|Test Case .* failed|XCTAssert.*failed/ && !seen[$0]++ {
        gsub(/%/, "%25")
        print "::error::" substr($0, 1, 1200)
        if (++n == 10) exit
    }' "$log"
    exit 1
fi
# Keep the XCTest summary visible even if the full runner logs expire.
awk '/Executed [0-9]+ tests?,.*[0-9]+ failures?/ { summary=$0 }
     END { if (summary) print "::notice::XCTest " summary }' "$log"
