#!/usr/bin/env bash
set -euo pipefail

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$NATIVE_DIR"

mkdir -p build

READY_FILE="$(mktemp -t sequoia-fixtures).json"
rm -f "$READY_FILE"

python3 Tests/Fixtures/fixture_server.py --ready-file "$READY_FILE" > build/fixture-server.log 2>&1 &
FIXTURE_PID=$!

cleanup() {
  if kill -0 "$FIXTURE_PID" 2>/dev/null; then
    kill "$FIXTURE_PID" 2>/dev/null || true
    wait "$FIXTURE_PID" 2>/dev/null || true
  fi
  rm -f "$READY_FILE"
}
trap cleanup EXIT

for _ in $(seq 1 50); do
  if [ -s "$READY_FILE" ]; then
    break
  fi
  sleep 0.1
done

if [ ! -s "$READY_FILE" ]; then
  echo "ERROR: fixture_server.py failed to write readiness file" >&2
  cat build/fixture-server.log >&2 || true
  exit 1
fi

ORIGIN_A="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["originA"])' "$READY_FILE")"
ORIGIN_B="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["originB"])' "$READY_FILE")"

echo "Fixture Origin A: $ORIGIN_A"
echo "Fixture Origin B: $ORIGIN_B"

xcodegen generate

PROJECT_ARGS=(
  -project SequoiaBrowser.xcodeproj
  -scheme SequoiaBrowser
  -destination 'platform=macOS,arch=arm64'
  -derivedDataPath "$NATIVE_DIR/build/DerivedData"
)

TEST_RUNNER_SEQUOIA_FIXTURE_ORIGIN_A="$ORIGIN_A" \
TEST_RUNNER_SEQUOIA_FIXTURE_ORIGIN_B="$ORIGIN_B" \
xcodebuild "${PROJECT_ARGS[@]}" -configuration Debug test "$@"
