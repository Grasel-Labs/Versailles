#!/bin/sh
# Says whether a folder has everything that a version is published with, for the Mac, Windows and Linux. It changes
# and publishes nothing.
#
# Usage:
#   scripts/check-release-files.sh <folder> <version>
#
# Fails when one of the eight files is missing, a digest is not the one of its file, a signature was not made with the
# pair of the public key in the code, or VERSAILLES_REPORT_URL is not set: a version to publish needs the report
# address, and the Windows installer and the Linux package have to be built with the same one (package-windows.ps1
# -ForRelease, package-linux.sh --for-release).
set -eu

SCRIPTS=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ $# -eq 2 ] || { echo "Usage: scripts/check-release-files.sh <folder> <version>" >&2; exit 2; }
VERSION=$2
printf '%s\n' "$VERSION" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' && [ "$(printf '%s\n' "$VERSION" | wc -l)" -eq 1 ] ||
    { echo "check-release-files: the version has to be X.Y.Z" >&2; exit 2; }
cd -- "$1"

FAILED=0
report() {
    # report <ok:0|1> <what>
    if [ "$1" -eq 0 ]; then echo "ok      $2"; else echo "FAILED  $2" >&2; FAILED=1; fi
}

MAC="Versailles-$VERSION.dmg"
WINDOWS="Versailles-Setup-$VERSION.exe"
LINUX="versailles_${VERSION}_amd64.deb"
for file in "$MAC" "$MAC.sha256" "$WINDOWS" "$WINDOWS.sha256" "$WINDOWS.sha256.sig" "$LINUX" "$LINUX.sha256" "$LINUX.sha256.sig"; do
    if [ -f "$file" ] && [ -s "$file" ]; then found=0; else found=1; fi
    report "$found" "$file is here"
done

if [ -n "${VERSAILLES_REPORT_URL:-}" ]; then found=0; else found=1; fi
report "$found" "VERSAILLES_REPORT_URL is set (rebuild the Windows installer with -ForRelease -ReportUrl, or the Linux package with --for-release --report-url, when it was built without the address)"

for file in "$MAC" "$WINDOWS" "$LINUX"; do
    [ -f "$file" ] && [ -f "$file.sha256" ] || continue
    if [ "$(cat "$file.sha256")" = "$(shasum -a 256 "$file")" ]; then same=0; else same=1; fi
    report "$same" "$file.sha256 is the digest of $file"
done

WORK=$(mktemp -d "${TMPDIR:-/tmp}/versailles-release-files.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
for file in "$WINDOWS" "$LINUX"; do
    [ -f "$file.sha256" ] && [ -f "$file.sha256.sig" ] || continue
    sh "$SCRIPTS/update-public-key.sh" >"$WORK/public.pem"
    if openssl dgst -sha256 -verify "$WORK/public.pem" -signature "$file.sha256.sig" "$file.sha256" >/dev/null 2>&1
    then signed=0; else signed=1; fi
    report "$signed" "$file.sha256.sig was made with the key of the app"
done

[ "$FAILED" -eq 0 ] || { echo "check-release-files: do NOT publish $VERSION" >&2; exit 1; }
echo "The eight files of $VERSION can be published."
