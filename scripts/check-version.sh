#!/usr/bin/env bash
# Recurring: checks that every place that carries the release version agrees. The source of truth
# is TrackberrySdkVersion in src/Trackberry.Client.pas. Run it before tagging a release; CI runs
# it on every push and the release workflow runs it with the tag.
#
#   scripts/check-version.sh          # the files agree with each other
#   scripts/check-version.sh v0.1.0   # ... and with the tag
#
# Checks boss.json, Delphinus.Info.json (when it has a "version"), packages/lazarus/trackberry.lpk
# (Major, Minor, Release) and the first "## X.Y.Z" heading of CHANGELOG.md.
set -euo pipefail
cd "$(dirname "$0")/.."

status=0
fail() { echo "version mismatch: $*" >&2; status=1; }

version="$(sed -n "s/^[[:space:]]*TrackberrySdkVersion[[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" src/Trackberry.Client.pas | head -n 1)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "TrackberrySdkVersion in src/Trackberry.Client.pas is not X.Y.Z: '$version'" >&2; exit 1; }
echo "TrackberrySdkVersion: $version"

# JSON "version" value (first one in the file), empty when absent.
json_version() { sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$1" | head -n 1; }

found="$(json_version boss.json)"
[ "$found" = "$version" ] || fail "boss.json has '${found:-nothing}'"

found="$(json_version Delphinus.Info.json)"
if [ -n "$found" ] && [ "$found" != "$version" ]; then fail "Delphinus.Info.json has '$found'"; fi

# Lazarus omits zero-valued attributes when it saves (0.1.0 becomes <Version Minor="1"/>).
line="$(grep -m 1 '<Version \(Major\|Minor\|Release\)=' packages/lazarus/trackberry.lpk || true)"
lpk_part() { local v; v="$(echo "$line" | sed -n "s/.*[[:space:]]$1=\"\([0-9]*\)\".*/\1/p")"; echo "${v:-0}"; }
found="$(lpk_part Major).$(lpk_part Minor).$(lpk_part Release)"
[ "$found" = "$version" ] || fail "packages/lazarus/trackberry.lpk has '${found:-nothing}' (Major, Minor, Release)"

found="$(sed -n 's/^## \([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' CHANGELOG.md | head -n 1)"
[ "$found" = "$version" ] || fail "the top entry of CHANGELOG.md is '${found:-missing}'"

if [ $# -gt 0 ]; then
  [ "$1" = "v$version" ] || fail "the tag is '$1', expected 'v$version'"
fi

[ $status -eq 0 ] && echo "All version strings are $version${1:+ and match $1}."
exit $status
