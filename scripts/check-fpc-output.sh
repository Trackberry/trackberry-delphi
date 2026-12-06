#!/bin/sh
# Recurring: fails (exit 1) when a Free Pascal compiler log contains a warning, a hint, an
# error or a fatal message. Usage: scripts/check-fpc-output.sh LOGFILE
#
# Copied from openapi-pascal's scripts/check-fpc-output.sh; keep the two filters in step.
#
# Allowed: the two hints about reading the compiler configuration file. Notes (-vn) are not
# checked: the RTL's generics units report "marked as inline is not inlined" at every
# specialization, which we cannot fix.
set -eu
log="$1"
[ -f "$log" ] || { echo "check-fpc-output: no such log file: $log" >&2; exit 1; }
bad="$(grep -E '(Warning|Hint|Error|Fatal):' "$log" | grep -v 'reading config file' || true)"
if [ -n "$bad" ]; then
  echo "Compiler warnings or hints (the build must be clean):" >&2
  echo "$bad" >&2
  exit 1
fi
