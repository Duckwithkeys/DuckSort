#!/bin/bash
# Check for reentrant sidebar layout at launch using isolated preferences.
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ ${1:-} == --help || $# -gt 1 ]]; then
    echo "Usage: Tests/UI/sidebar-launch.sh [DuckSort executable path relative to package]"
    echo "Run after swift build on a Mac with a GUI and System Events access."
    exit 0
fi
binary=${1:-.build/debug/DuckSort}
[[ -x "$binary" ]] || { echo "Missing $binary. Build DuckSort first." >&2; exit 2; }
mkdir -p .build
root=$(mktemp -d "$PWD/.build/sidebar-test.XXXXXXXX")
echo "Launch logs: $root"
mkdir "$root/Photos"
sips -s format jpeg DuckSort/Resources/AppIcons/AppIcon-Light.png --out "$root/Photos/Sample.jpg" >/dev/null
pid=
stop_test_app() {
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid"
        wait "$pid" || [[ $? == 143 ]]
    fi
    pid=
}
trap stop_test_app EXIT
status=0
for scenario in empty restored; do
    home="$root/$scenario"
    mkdir "$home"
    sources='()'
    if [[ $scenario == restored ]]; then sources="(\"$root/Photos\")"; fi
    HOME="$home" CFFIXED_USER_HOME="$home" LLVM_PROFILE_FILE="$home/duck.profraw" \
        "$binary" -lastSourceDirectories "$sources" -lastLooseFiles '()' \
        -hasCompletedOnboarding YES -NSQuitAlwaysKeepsWindows NO >"$home/app.log" 2>&1 &
    pid=$!
    # The default library, sources, expanded status and seeded tags fill 26 rows.
    expected=26
    if [[ $scenario == restored ]]; then expected=$((expected + 1)); fi
    osascript - "$pid" "$expected" <<'APPLESCRIPT'
on run argv
    set testPID to (item 1 of argv) as integer
    set expectedRows to (item 2 of argv) as integer
    tell application "System Events"
        repeat 100 times
            if exists (first process whose unix id is testPID) then
                tell (first process whose unix id is testPID)
                    if exists outline 1 of scroll area 1 of group 1 of window 1 then
                        if (count rows of outline 1 of scroll area 1 of group 1 of window 1) is expectedRows then
                            click (first button of window 1 whose subrole is "AXCloseButton")
                            return
                        end if
                    end if
                end tell
            end if
            delay 0.1
        end repeat
    end tell
    error "DuckSort did not present the expected " & expectedRows & " sidebar rows"
end run
APPLESCRIPT
    for ((attempt = 0; attempt < 100; attempt++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
        echo "$scenario: DuckSort did not quit after closing its window" >&2
        exit 1
    fi
    wait "$pid"
    pid=
    if [[ -s "$home/app.log" ]]; then
        cat "$home/app.log" >&2
        echo "$scenario: unexpected application output" >&2
        status=1
    else
        echo "$scenario: no reentrant table layout"
    fi
done
exit "$status"
