#!/usr/bin/env bash
# Surface compiler and XCTest failures in GitHub's check annotations.
set -euo pipefail
log=$(mktemp "${RUNNER_TEMP:-/tmp}/panbar-xcode.XXXXXXXX")
trap 'rm -f "$log"' EXIT
if ! xcodebuild "$@" 2>&1 | tee "$log"; then
    # The host app may log many unrelated Cocoa service errors at launch.
    # Reserve the first annotations for source diagnostics and failed tests.
    awk 'function report(line) {
        gsub(/%/, "%25", line)
        print "::error::" substr(line, 1, 1200)
    }
    /Test Case .*failed|XCTAssert.*failed|[.]swift:[0-9]+:.*error:|Fatal error:|Assertion failed:|error: Exited|Testing failed:|Executed [0-9]+ tests?, with [1-9]/ {
        if (!seen[$0]++ && ++n <= 12) report($0)
        next
    }
    /error:/ && !/\[Connection\]/ && !seen[$0]++ && count < 6 { extra[++count]=$0 }
    END {
        for (i=1; i<=count; ++i) report(extra[i])
        if (!n && !count) print "::error::xcodebuild failed without a compiler or XCTest diagnostic"
    }' "$log"
    exit 1
fi
# Keep the XCTest summary visible even if the full runner logs expire.
awk '/Executed [0-9]+ tests?,.*[0-9]+ failures?/ { summary=$0 }
     END { if (summary) print "::notice::XCTest " summary }' "$log"
