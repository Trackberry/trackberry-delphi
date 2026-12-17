#!/usr/bin/env bash
# Recurring: compiles the test suite and the examples (ErpPolling, ErpWorker) with Free Pascal
# (heaptrc on, all warnings and hints on) and runs the suite. Exits non-zero when compilation
# fails or prints any warning or hint (scripts/check-fpc-output.sh), an assertion fails, or
# heaptrc reports unfreed memory.
# The Delphi-only files (examples/VclDemo, tools/DelphiCheck, packages/delphi) are not compiled.
#
#   scripts/test.sh
#
# Set TRACKBERRY_BASE_URL=http://127.0.0.1:4010 (a Prism mock of openapi/openapi.json, see
# README) to run the smoke tests too; without it they are skipped. The suite runs twice, the
# second time with the system code page forced to 1252 (TRACKBERRY_TEST_CP) to simulate Windows,
# where an AnsiString would lose non-ANSI text.
set -euo pipefail
cd "$(dirname "$0")/.."
FPC="${FPC:-$(command -v fpc || echo /opt/homebrew/bin/fpc)}"

# Hand-written sources must be pure ASCII: FPC on Linux does not assume UTF-8 source, so a
# non-ASCII literal is read differently there. Write characters as #$00E9 etc.
# (The generated units and the vendored runtime are checked by their own generator and tests.)
TAB="$(printf '\t\r')"
BAD="$(LC_ALL=C grep -l "[^ -~$TAB]" src/*.pas tests/*.pas tests/*.dpr examples/*.dpr examples/ErpWorker/*.pas examples/ErpWorker/*.dpr examples/VclDemo/*.pas examples/VclDemo/*.dpr examples/VclDemo/*.dfm examples/VclDemo/*.dproj tools/DelphiCheck/*.dpr tools/DelphiCheck/*.dproj packages/delphi/*.dpk packages/delphi/*.dproj 2> /dev/null || true)"
if [ -n "$BAD" ]; then
  echo "Non-ASCII bytes found (use #\$XXXX character codes instead):" >&2
  echo "$BAD" >&2
  exit 1
fi

mkdir -p build/units build/example
FLAGS="-MDELPHIUNICODE -Sh -vewnh -Fusrc -Fusrc/runtime -Fusrc/generated -Fuexamples/ErpWorker -FUbuild/units"
# -B: a unit compiled earlier prints its warnings only once, so rebuild everything every time.
if ! "$FPC" -B $FLAGS -O1 -gh -Futests -FEbuild tests/TrackberryTests.dpr > build/compile.log 2>&1; then
  cat build/compile.log >&2
  echo "compilation failed" >&2
  exit 1
fi
scripts/check-fpc-output.sh build/compile.log || { echo "the test suite must compile without warnings or hints" >&2; exit 1; }
# No -B here: the units were just compiled, with the same flags, by the -B test build above.
if ! "$FPC" $FLAGS -FEbuild/example examples/ErpPolling.dpr > build/example.log 2>&1; then
  cat build/example.log >&2
  echo "the example failed to compile" >&2
  exit 1
fi
scripts/check-fpc-output.sh build/example.log || { echo "the example must compile without warnings or hints" >&2; exit 1; }
if ! "$FPC" $FLAGS -FEbuild/example examples/ErpWorker/ErpWorker.dpr > build/erpworker.log 2>&1; then
  cat build/erpworker.log >&2
  echo "the ERP worker example failed to compile" >&2
  exit 1
fi
scripts/check-fpc-output.sh build/erpworker.log || { echo "the ERP worker example must compile without warnings or hints" >&2; exit 1; }
tail -n 3 build/compile.log

exe=build/TrackberryTests
[ -f "$exe.exe" ] && exe="$exe.exe"

# heaptrc prints "N unfreed memory blocks : B" at exit (on Linux and Windows even when N is 0,
# after a "Heap dump by heaptrc" header): only a non-zero N is a leak.
run_suite() {
  label="$1"
  out="build/test-output-$label.log"
  set +e
  "$exe" > "$out" 2>&1
  code=$?
  set -e
  cat "$out"
  if grep -Eq "^[[:space:]]*[1-9][0-9]* unfreed memory blocks" "$out"; then
    echo "heaptrc reported leaked memory in the $label run" >&2
    code=1
  fi
  return $code
}

# The token-from-environment tests need both states: the default runs have no token variable,
# the third run has one (the other tests do not depend on it).
status=0
unset TRACKBERRY_API_TOKEN
run_suite default || status=1
TRACKBERRY_TEST_CP=1252 run_suite cp1252 || status=1
TRACKBERRY_API_TOKEN=tb_token_from_the_environment_for_tests run_suite env || status=1
exit $status
