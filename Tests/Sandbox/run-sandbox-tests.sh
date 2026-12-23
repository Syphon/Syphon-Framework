#!/bin/bash
#
# run-sandbox-tests.sh
#
# Builds this Syphon.framework (patched) and an upstream one (stock), builds small ad-hoc-signed test
# apps, runs Syphon servers inside and outside the App Sandbox against patched and stock clients, and
# prints a PASS/FAIL table. Each scenario checks discovery, connection, at least MIN_FRAMES distinct
# frames, and retirement when the server quits.
#
# Usage: Tests/Sandbox/run-sandbox-tests.sh
# Environment:
#   WORK=<dir>            build and log folder (default: a new temporary folder)
#   STOCK_REF=<git ref>   upstream revision to build the stock framework from (default: merge-base with origin/main)
#   STOCK_FRAMEWORK=<dir> use this Syphon.framework as stock instead of building one
#                         (for example /Applications/OBS.app/Contents/Frameworks/Syphon.framework)
#
# Servers announce themselves to every Syphon client on this Mac while the tests run (names start
# with "SbTest"); quit other Syphon clients first if that matters.

set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
HERE="$ROOT/Tests/Sandbox"
WORK=${WORK:-$(mktemp -d -t syphon-sandbox-tests)}
MIN_FRAMES=${MIN_FRAMES:-100}
SERVER_SECONDS=${SERVER_SECONDS:-6}
mkdir -p "$WORK"
echo "Work folder: $WORK"

build_framework() { # <source dir> <derived data dir>
    nice -n 10 xcodebuild -project "$1/Syphon.xcodeproj" -scheme Syphon -configuration Release \
        -derivedDataPath "$2" ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build \
        > "$2.log" 2>&1 || { echo "Framework build failed, see $2.log"; exit 1; }
}

echo "Building patched framework from $ROOT"
build_framework "$ROOT" "$WORK/patched"
PATCHED="$WORK/patched/Build/Products/Release"

if [ -n "${STOCK_FRAMEWORK:-}" ]; then
    STOCK="$WORK/stock-fw"
    mkdir -p "$STOCK"
    ditto "$STOCK_FRAMEWORK" "$STOCK/Syphon.framework"
else
    STOCK_REF=${STOCK_REF:-$(git -C "$ROOT" merge-base HEAD origin/main)}
    echo "Building stock framework from $STOCK_REF"
    rm -rf "$WORK/stock-src"
    mkdir -p "$WORK/stock-src"
    git -C "$ROOT" archive "$STOCK_REF" | tar -x -C "$WORK/stock-src"
    build_framework "$WORK/stock-src" "$WORK/stock"
    STOCK="$WORK/stock/Build/Products/Release"
fi

BIN="$WORK/bin"
mkdir -p "$BIN"
# The public API is unchanged, so every tool compiles against the patched headers (a framework copied
# out of an app, like OBS's, often has none) and links and runs against the given framework.
compile() { # <source> <output> <framework dir>
    clang -c -fobjc-arc -fmodules -F"$PATCHED" "$HERE/$1" -o "$BIN/$2.o" \
        && clang "$BIN/$2.o" -F"$3" -framework Syphon -framework Metal -framework Foundation \
            -Wl,-rpath,@executable_path/../Frameworks -Wl,-rpath,"$3" -o "$BIN/$2" \
        || { echo "Failed to compile $1"; exit 1; }
}
for flavour in patched stock; do
    if [ $flavour = patched ]; then fw="$PATCHED"; else fw="$STOCK"; fi
    compile SyphonTestServer.m SyphonTestServer-$flavour "$fw"
    compile SyphonTestClient.m SyphonTestClient-$flavour "$fw"
done
clang -fobjc-arc -framework Foundation "$HERE/SyphonHostilePoster.m" -o "$BIN/SyphonHostilePoster" || exit 1

# make_app <name> <binary> <entitlements> <framework dir>: an ad-hoc-signed app bundle in $WORK/apps
APPS="$WORK/apps"
mkdir -p "$APPS"
make_app() {
    local app="$APPS/$1.app" executable
    executable=$(basename "$2")
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
    cp "$BIN/$2" "$app/Contents/MacOS/"
    ditto "$4/Syphon.framework" "$app/Contents/Frameworks/Syphon.framework"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>info.v002.Syphon.Tests.$1</string>
<key>CFBundleExecutable</key><string>$executable</string>
<key>CFBundleName</key><string>$1</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
    codesign -f -s - "$app/Contents/Frameworks/Syphon.framework" 2>/dev/null
    codesign -f -s - --entitlements "$HERE/Entitlements/$3.entitlements" "$app" 2>/dev/null
}
make_app SbGroupPatched SyphonTestServer-patched SandboxAppGroup "$PATCHED"
make_app SbGroupStock SyphonTestServer-stock SandboxAppGroup "$STOCK"
make_app SbPlainPatched SyphonTestServer-patched Sandbox "$PATCHED"
make_app SbTempExcPatched SyphonTestServer-patched SandboxTemporaryExceptions "$PATCHED"
make_app SbTempExcStock SyphonTestServer-stock SandboxTemporaryExceptions "$STOCK"
make_app SbSBPLPatched SyphonTestServer-patched SandboxSBPLOnly "$PATCHED"
make_app SbGroupClientPatched SyphonTestClient-patched SandboxAppGroup "$PATCHED"
make_app SbGroupTempExcPatched SyphonTestServer-patched SandboxAppGroupTemporaryExceptions "$PATCHED"
make_app SbGroupNoteRulePatched SyphonTestServer-patched SandboxAppGroupNotificationRule "$PATCHED"
make_app SbGroupRelayPatched SyphonTestServer-patched SandboxAppGroup "$PATCHED"
TEST_GROUP=ABCDE12345.info.v002.Syphon.Tests
RELAY_SCRIPT="$ROOT/Sandbox/SyphonLegacyRelay.js"
# Stand in for the user, who installs the relay in the app's Application Scripts folder; removed on exit
RELAY_FOLDER="$HOME/Library/Application Scripts/info.v002.Syphon.Tests.SbGroupRelayPatched"
mkdir -p "$RELAY_FOLDER"
cp "$RELAY_SCRIPT" "$RELAY_FOLDER/"
chmod +x "$RELAY_FOLDER/SyphonLegacyRelay.js"
trap 'rm -f "$RELAY_FOLDER/SyphonLegacyRelay.js"' EXIT

app_bin() { echo "$APPS/$1.app/Contents/MacOS/$2"; }

RESULTS=()
FAILED=0
record() { # <PASS|FAIL> <scenario> <detail>
    RESULTS+=("$(printf '%-4s  %-62s  %s' "$1" "$2" "$3")")
    [ "$1" = PASS ] || FAILED=1
    echo "$1  $2  $3"
}

# check_results <log> <expected server count>: every server found, enough distinct frames, retired
check_results() {
    local log=$1 expected=$2 count ok=1 line frames distinct retired
    count=$(grep -c '^RESULT .*found=1' "$log")
    [ "$count" -eq "$expected" ] || ok=0
    while read -r line; do
        frames=$(sed -E 's/.*frames=([0-9]+).*/\1/' <<< "$line")
        distinct=$(sed -E 's/.*distinct=([0-9]+).*/\1/' <<< "$line")
        retired=$(sed -E 's/.*retired=([0-9]+).*/\1/' <<< "$line")
        if [ "$frames" -lt "$MIN_FRAMES" ] || [ "$distinct" -lt 50 ] || [ "$retired" -ne 1 ]; then ok=0; fi
        if [ "${RENAME:-0}" = 1 ] && ! grep -q 'renamed=[^-]' <<< "$line"; then ok=0; fi
    done < <(grep '^RESULT .*found=1' "$log")
    echo $ok
}

summary() { # <log>: compact description of the client results
    grep '^RESULT' "$1" | sed -E 's/^RESULT ([^ ]+) uuid=[^ ]+ found=1 /\1 /' | tr '\n' ';' | sed 's/;$//'
}

# scenario <title> <expect: visible|invisible> <client> <name> <server command>...
# Runs one client and the given server commands one after another (SERVER_SECONDS each).
scenario() {
    local title=$1 expect=$2 client=$3 name=$4
    shift 4
    local log="$WORK/$name.client.log" seconds=$(( SERVER_SECONDS * $# + 5 ))
    "$client" "$name" "$seconds" > "$log" 2>&1 &
    local client_pid=$!
    sleep 1
    local i=0
    for command in "$@"; do
        i=$((i + 1))
        SYPHON_TEST_RENAME="${RENAME:-0}" SYPHON_TEST_RELAY="${RELAY_GROUP:-}" "$command" "$name" "$SERVER_SECONDS" > "$WORK/$name.server$i.log" 2>&1
    done
    wait $client_pid
    if [ "$expect" = visible ]; then
        if [ "$(check_results "$log" $#)" = 1 ]; then record PASS "$title" "$(summary "$log")"
        else record FAIL "$title" "$(summary "$log")"; fi
    else
        if grep -q '^RESULT none' "$log"; then record PASS "$title" "not visible, as expected"
        else record FAIL "$title" "$(summary "$log")"; fi
    fi
}

# two_servers <title> <client> <name> <server app binary>: two sandboxed servers at once
two_servers() {
    local title=$1 client=$2 name=$3 server=$4 log="$WORK/$3.client.log"
    "$client" "$name" $(( SERVER_SECONDS + 5 )) > "$log" 2>&1 &
    local client_pid=$!
    sleep 1
    "$server" "${name}A" "$SERVER_SECONDS" > "$WORK/$name.serverA.log" 2>&1 &
    local server_a=$!
    "$server" "${name}B" "$SERVER_SECONDS" > "$WORK/$name.serverB.log" 2>&1 &
    local server_b=$!
    wait $server_a $server_b $client_pid
    if [ "$(check_results "$log" 2)" = 1 ]; then record PASS "$title" "$(summary "$log")"
    else record FAIL "$title" "$(summary "$log")"; fi
}

# hostile <title> <client> <name> <server command>: spoofed and malformed encoded notifications mid-run
hostile() {
    local title=$1 client=$2 name=$3 server=$4 log="$WORK/$3.client.log" uuid
    "$client" "$name" $(( SERVER_SECONDS + 5 )) > "$log" 2>&1 &
    local client_pid=$!
    sleep 1
    "$server" "$name" "$SERVER_SECONDS" > "$WORK/$name.server1.log" 2>&1 &
    local server_pid=$!
    sleep 2
    uuid=$(sed -nE 's/.*uuid=([^ ]+).*/\1/p' "$WORK/$name.server1.log" | head -1)
    "$BIN/SyphonHostilePoster" "$uuid" > "$WORK/$name.hostile.log" 2>&1
    wait $server_pid
    if ! wait $client_pid; then record FAIL "$title" "client exited abnormally"; return; fi
    if [ "$(check_results "$log" 1)" = 1 ] && grep -q 'renamed=-' "$log"; then record PASS "$title" "$(summary "$log")"
    else record FAIL "$title" "$(summary "$log")"; fi
}

# init_fails <title> <server command>: the server cannot be created
init_fails() {
    local title=$1 command=$2 log="$WORK/initfail.$RANDOM.log"
    "$command" SbTestInit 1 > "$log" 2>&1
    if grep -q 'init=nil' "$log"; then record PASS "$title" "server init returns nil, as expected"
    else record FAIL "$title" "$(grep '^SERVER' "$log" | head -1)"; fi
}

P_CLIENT="$BIN/SyphonTestClient-patched"
S_CLIENT="$BIN/SyphonTestClient-stock"

echo
echo "Running scenarios (about $(( SERVER_SECONDS * 24 + 90 )) s)"
# App group only: no temporary exception, the Mac App Store case
scenario "sandbox+group, patched server -> patched client" visible "$P_CLIENT" SbTestG1 "$(app_bin SbGroupPatched SyphonTestServer-patched)"
scenario "sandbox+group, patched server -> stock client" invisible "$S_CLIENT" SbTestG2 "$(app_bin SbGroupPatched SyphonTestServer-patched)"
scenario "sandbox+group, server quits and relaunches -> patched client" visible "$P_CLIENT" SbTestG3 "$(app_bin SbGroupPatched SyphonTestServer-patched)" "$(app_bin SbGroupPatched SyphonTestServer-patched)"
two_servers "sandbox+group, two servers at once -> patched client" "$P_CLIENT" SbTestG4 "$(app_bin SbGroupPatched SyphonTestServer-patched)"
RENAME=1 scenario "sandbox+group, server renames itself -> patched client" visible "$P_CLIENT" SbTestG6 "$(app_bin SbGroupPatched SyphonTestServer-patched)"
scenario "sandbox+group, patched server -> sandboxed client, same group" visible "$(app_bin SbGroupClientPatched SyphonTestClient-patched)" SbTestG5 "$(app_bin SbGroupPatched SyphonTestServer-patched)"
init_fails "sandbox+group, stock server (needs the patch)" "$(app_bin SbGroupStock SyphonTestServer-stock)"
init_fails "sandbox only, patched server (needs an app group)" "$(app_bin SbPlainPatched SyphonTestServer-patched)"
# Temporary exceptions: legacy clients see the server, not acceptable on the Mac App Store
# App group plus the relay, which the server starts with NSUserUnixTask: older clients see the server
RELAY_GROUP=$TEST_GROUP scenario "sandbox+group+relay script, patched server -> stock client" visible "$S_CLIENT" SbTestR1 "$(app_bin SbGroupRelayPatched SyphonTestServer-patched)"
RELAY_GROUP=$TEST_GROUP RENAME=1 scenario "sandbox+group+relay script, rename and relaunch -> stock" visible "$S_CLIENT" SbTestR2 "$(app_bin SbGroupRelayPatched SyphonTestServer-patched)" "$(app_bin SbGroupRelayPatched SyphonTestServer-patched)"
RELAY_GROUP=$TEST_GROUP scenario "sandbox+group+relay script, patched server -> patched client" visible "$P_CLIENT" SbTestR3 "$(app_bin SbGroupRelayPatched SyphonTestServer-patched)"
scenario "sandbox+temporary exceptions, patched server -> stock client" visible "$S_CLIENT" SbTestT1 "$(app_bin SbTempExcPatched SyphonTestServer-patched)"
scenario "sandbox+temporary exceptions, patched server -> patched client" visible "$P_CLIENT" SbTestT2 "$(app_bin SbTempExcPatched SyphonTestServer-patched)"
scenario "sandbox+temporary exceptions, stock server -> stock client" visible "$S_CLIENT" SbTestT3 "$(app_bin SbTempExcStock SyphonTestServer-stock)"
scenario "sandbox+group+temporary exceptions, patched server -> stock client" visible "$S_CLIENT" SbTestT5 "$(app_bin SbGroupTempExcPatched SyphonTestServer-patched)"
scenario "sandbox+group+notification rule only, patched -> stock client" invisible "$S_CLIENT" SbTestT6 "$(app_bin SbGroupNoteRulePatched SyphonTestServer-patched)"
scenario "sandbox+group+notification rule only, patched -> patched client" visible "$P_CLIENT" SbTestT7 "$(app_bin SbGroupNoteRulePatched SyphonTestServer-patched)"
scenario "sandbox+SBPL only, patched server -> stock client" visible "$S_CLIENT" SbTestT4 "$(app_bin SbSBPLPatched SyphonTestServer-patched)"
# No sandbox: nothing changes on the wire
scenario "no sandbox, patched server -> stock client" visible "$S_CLIENT" SbTestN1 "$BIN/SyphonTestServer-patched"
scenario "no sandbox, stock server -> patched client" visible "$P_CLIENT" SbTestN2 "$BIN/SyphonTestServer-stock"
scenario "no sandbox, patched server -> patched client" visible "$P_CLIENT" SbTestN3 "$BIN/SyphonTestServer-patched"
RENAME=1 scenario "no sandbox, patched server renames itself -> stock client" visible "$S_CLIENT" SbTestN4 "$BIN/SyphonTestServer-patched"
hostile "spoofed/malformed encoded notifications -> patched client" "$P_CLIENT" SbTestH1 "$BIN/SyphonTestServer-patched"

echo
echo "================ Summary ================"
printf '%s\n' "${RESULTS[@]}"
echo "Logs: $WORK"
exit $FAILED
