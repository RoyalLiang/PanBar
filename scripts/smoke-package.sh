#!/usr/bin/env bash
# Exercise the exact mounted Release binary on a fresh GitHub-hosted Mac.
set -euo pipefail
[[ "$(uname -s)" = Darwin && "${GITHUB_ACTIONS:-}" = true && "${RUNNER_ENVIRONMENT:-}" = github-hosted ]] || exit 1
bundle=${1:?Mounted app required}
stage=${2:?Staging directory required}
app="$stage/installed/PanBar.app"
db="$HOME/Library/Application Support/PanBar/panbar.sqlite"
[[ ! -e "$db" && ! -e "$app" ]] || { echo "::error::Smoke test requires a fresh Mac"; exit 1; }
mkdir "$stage/installed"
ditto "$bundle" "$app"
codesign --verify --deep --strict "$app"
pid=""
stop_test_app() {
    if [[ -n "$pid" ]]; then
        kill -TERM "$pid" 2>/dev/null || true
        wait "$pid" || true
        pid=""
    fi
}
trap stop_test_app EXIT
for pass in 1 2; do
    "$app/Contents/MacOS/PanBar" >"$stage/launch-$pass.log" 2>&1 &
    pid=$!
    ready=0
    for _ in {1..40}; do
        sleep 1
        kill -0 "$pid" || { echo "::error::PanBar exited during launch $pass"; exit 1; }
        if [[ -f "$db" ]] && [[ "$(sqlite3 -readonly "$db" "SELECT COUNT(*) FROM grdb_migrations WHERE identifier='v11_asset_classes'" 2>/dev/null || true)" = 1 ]]; then
            ready=1
            break
        fi
    done
    [[ "$ready" = 1 ]] || { echo "::error::PanBar failed to initialize its database"; exit 1; }
    sleep 5
    kill -0 "$pid"
    [[ "$(sqlite3 -readonly "$db" 'PRAGMA quick_check')" = ok ]]
    stop_test_app
    echo "::notice::Installed PanBar launch $pass and SQLite checks passed"
done
