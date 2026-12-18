#!/bin/zsh
# Runs every SkillsManagerTests suite inside the app host without Xcode's LaunchServices
# launcher. Xcode 27.0 (27A5194q) asserts "childPID > 0" in `xcodebuild test` after it
# starts the host, then leaves the host running.
#
# Usage: scripts/run-tests.sh [--no-build] [log-file]
# Exit: 0 passed, 1 failed, 2 build error, 3 no final result (see the log).
set -u

REPO=${0:A:h:h}
NOBUILD=0
if [[ "${1:-}" == "--no-build" ]]; then
  NOBUILD=1
  shift
fi
LOG=${1:-${TMPDIR:-/tmp}/skills-manager-test-run.log}

cd "$REPO" || exit 2
if (( ! NOBUILD )); then
  BUILD_OUTPUT=$(xcodebuild build-for-testing -project SkillsManager.xcodeproj -scheme SkillsManager \
    -destination 'platform=macOS,arch=arm64' -quiet 2>&1)
  if [[ $? -ne 0 ]]; then
    print -r -- "$BUILD_OUTPUT" | grep -E "error:" | head -20
    exit 2
  fi
fi

PRODUCTS=$(xcodebuild -project SkillsManager.xcodeproj -scheme SkillsManager -showBuildSettings 2>/dev/null \
  | awk -F' = ' '/ BUILT_PRODUCTS_DIR /{print $2; exit}')
DEVELOPER=$(xcode-select -p)/Platforms/MacOSX.platform/Developer
HOST="$PRODUCTS/Skills Manager.app/Contents/MacOS/Skills Manager"

# Export in this shell. /usr/bin/env is SIP-protected and would strip the DYLD_* variables.
export DYLD_INSERT_LIBRARIES="$DEVELOPER/usr/lib/libXCTestBundleInject.dylib"
export XCInjectBundleInto="$HOST"
export XCTestBundlePath="$PRODUCTS/Skills Manager.app/Contents/PlugIns/SkillsManagerTests.xctest"
export DYLD_FRAMEWORK_PATH="$PRODUCTS:$PRODUCTS/PackageFrameworks:$DEVELOPER/Library/Frameworks:$DEVELOPER/Library/PrivateFrameworks"
export DYLD_LIBRARY_PATH="$PRODUCTS:$DEVELOPER/usr/lib"

# Assertions quote the English text, so the host runs in English on every Mac.
"$HOST" -ApplePersistenceIgnoreState YES -AppleLanguages "(en)" > "$LOG" 2>&1 &
HOST_PID=$!
unset DYLD_INSERT_LIBRARIES DYLD_FRAMEWORK_PATH DYLD_LIBRARY_PATH XCInjectBundleInto XCTestBundlePath

for _ in {1..300}; do
  kill -0 $HOST_PID 2>/dev/null || break
  grep -qE "Test run with [0-9]+ tests? .*(passed|failed)" "$LOG" && break
  sleep 1
done
kill $HOST_PID 2>/dev/null

grep -E "recorded an issue|failed after" "$LOG" | head -40
if ! grep -E "Test run with [0-9]+ tests?" "$LOG"; then
  echo "No final result. Log: $LOG"
  exit 3
fi
grep -qE "Test run with .* failed" "$LOG" && exit 1
exit 0
