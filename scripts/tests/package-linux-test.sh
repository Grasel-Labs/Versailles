#!/bin/bash
# Tests of what scripts/package-linux.sh takes and of where the report address goes, with a stand-in for the compiler: nothing is
# built, installed nor sent. It needs a Debian or Ubuntu with dpkg-dev, and is skipped elsewhere.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
command -v dpkg-shlibdeps >/dev/null || { echo "SKIP: dpkg-dev is not here"; exit 0; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/versailles-package-linux-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/built" "$WORK/home"
cp /bin/true "$WORK/built/VersaillesLinuxApp"
cp /bin/true "$WORK/built/versailles-linux"
cat > "$WORK/bin/swift" <<END
#!/bin/sh
echo "\$*" >> "$WORK/asked"
case "\$*" in *--show-bin-path*) echo "$WORK/built" ;; esac
END
chmod +x "$WORK/bin/swift"

FAIL=0 CODE=0 OLD_BUILD="$WORK/home/.versailles-build/linux/swift/old"
package() {
    rm -rf "$WORK/asked" "$WORK/home/.versailles-build"
    mkdir -p "$WORK/home/.versailles-build/linux/swift" && touch "$OLD_BUILD"
    CODE=0
    env -u VERSAILLES_REPORT_URL HOME="$WORK/home" PATH="$WORK/bin:$PATH" ${ADDRESS:+VERSAILLES_REPORT_URL="$ADDRESS"} \
        "$ROOT/scripts/package-linux.sh" "$@" > "$WORK/log" 2>&1 || CODE=$?
}
check() {
    if "${@:2}"; then echo "  PASS: $1"; else echo "  FAIL: $1 (exit code $CODE)" >&2; sed 's/^/        /' "$WORK/log" >&2; FAIL=1; fi
}
refused() { [[ $CODE -ne 0 && ! -e "$WORK/asked" ]] && grep -qF -- "$1" "$WORK/log"; }
# The package has this address and nothing else, or none.
address_is() {
    local deb
    [[ $CODE -eq 0 ]] && deb="$(tail -1 "$WORK/log")" && rm -rf "$WORK/open" && dpkg-deb -x "$deb" "$WORK/open" || return 1
    [[ "$(cat "$WORK/open/usr/lib/versailles/report_url.txt" 2>/dev/null)" == "$1" ]]
}

ADDRESS=""
good="https://reports.example.test/failures"
package 9.8.7
check "with no address the package has none" address_is ""
package --report-url "$good" 9.8.7
check "the address goes beside the program" address_is "$good"
# Without these weights the app hears the name only when it is written, and only its log says so.
digest="$(sed -n 's/.*static let digest = "\([0-9a-f]\{64\}\)".*/\1/p' "$ROOT/Sources/VersaillesLinux/FromWindows/SoundOfTheName.swift")"
check "the sound of the name is beside the program, the one the app takes" test -n "$digest" -a \
    "$(sha256sum "$WORK/open/usr/lib/versailles/versailles.f16" 2>/dev/null | cut -d' ' -f1)" = "$digest"
check "only the administrator writes it" test "$(stat -c %a "$WORK/open/usr/lib/versailles/report_url.txt")" = 644
check "the extension says which package it came in" python3 -c 'import json, sys; sys.exit(json.load(open(sys.argv[1]))["version-name"] != "9.8.7")' \
    "$WORK/open/usr/share/gnome-shell/extensions/versailles@versailles.dev/metadata.json"
check "the installer of the next versions runs, and only the administrator writes it" test "$(stat -c %a "$WORK/open/usr/lib/versailles/versailles-install")" = 755
check "it checks them with the key of the app" cmp "$WORK/open/usr/lib/versailles/update-key.pem" <("$ROOT/scripts/update-public-key.sh")
check "the menu of the icon opens the way back, which brings all it needs" test -f "$WORK/open$(sed -n 's/^Exec=.*gjs -m //p' "$WORK/open/usr/share/applications/dev.versailles.Versailles.desktop")" \
    -a -f "$WORK/open/usr/lib/versailles/back.js"
check "the way back has a desktop name of its own" test -f "$WORK/open/usr/share/applications/dev.versailles.Versailles.WayBack.desktop"
check "the face of the window comes with its license" test -f "$WORK/open/usr/lib/versailles/AdwaitaSans-Regular.ttf" -a -f "$WORK/open/usr/share/doc/versailles/AdwaitaSans-OFL.txt"
check "the pill finds the face where the package puts it" test -f "$WORK/open/usr/lib/versailles/$(sed -n 's/.*{PROGRAMS}\([A-Za-z-]*\.ttf\).*/\1/p' "$WORK/open/usr/share/gnome-shell/extensions/versailles@versailles.dev/extension.js")"
check "the system asks for the password every time, and by that installer alone" python3 - "$WORK/open" <<'END'
import sys, xml.etree.ElementTree as tree
actions = tree.parse(sys.argv[1] + "/usr/share/polkit-1/actions/dev.versailles.install.policy").findall("action")
notes = [{note.get("key").rsplit(".", 1)[1]: note.text for note in action.findall("annotate")} for action in actions]
assert notes == [{"path": "/usr/lib/versailles/versailles-install", "argv1": word} for word in ("install", "back")], notes
for action in actions:
    assert [action.findtext("defaults/" + who) for who in ("allow_any", "allow_inactive", "allow_active")] == ["no", "no", "auth_admin"]
    assert {message.get("{http://www.w3.org/XML/1998/namespace}lang") for message in action.findall("message")} == {None, "pt", "pt_BR"}
END
check "the window takes the movement it imports" test -f "$WORK/open/usr/lib/versailles/key-press-motion.js"
check "a package to try takes what is left of the last build" test -e "$OLD_BUILD"
if command -v gjs >/dev/null; then
    check "the pill leaves a notice of the system in sight" gjs -m "$ROOT/scripts/tests/linux-pill.js"
    check "a window goes to its place, or says why it did not" gjs -m "$ROOT/scripts/tests/linux-place.js"
    check "the mouse of the person is told only when it moves, and never that of the program" gjs -m "$ROOT/scripts/tests/linux-mouse.js"
    check "a version that does not open three times offers the one before" gjs -m "$ROOT/scripts/tests/linux-back.js"
else
    echo "  SKIP: the pill and the way back need gjs"
fi
# The window of Settings, with the files as they are in a clone and as the package puts them.
# Off by default so CI checks only the package; set VERSAILLES_GRAPHICAL_TESTS=1 to draw the window.
if [[ "${VERSAILLES_GRAPHICAL_TESTS:-}" == "1" ]]; then
    if gjs -c 'imports.gi.versions.Gtk = "4.0"; imports.gi.versions.Adw = "1"; imports.gi.Adw; if (!imports.gi.Gtk.init_check()) throw new Error("no display");' >/dev/null 2>&1; then
        window_draws() { gjs -m "$1/scripts/tests/linux-settings.js" > "$WORK/log" 2>&1; }
        mkdir -p "$WORK/open/Resources" "$WORK/open/scripts/tests"
        ln -s ../usr/lib/versailles "$WORK/open/Resources/linux"
        cp "$ROOT/scripts/tests/linux-settings.js" "$WORK/open/scripts/tests/"
        check "the window draws its pages from a clone" window_draws "$ROOT"
        check "and from the package" window_draws "$WORK/open"
        # A computer with one face, and not that of the window.
        printf '<fontconfig><dir>/usr/share/fonts/truetype/dejavu</dir><cachedir>%s/fonts</cachedir></fontconfig>\n' "$WORK" > "$WORK/fonts.conf"
        few_faces() { FONTCONFIG_FILE="$WORK/fonts.conf" "$@"; }
        check "and where its face is not installed" few_faces window_draws "$WORK/open"
    else
        echo "  SKIP: the window of Settings needs gjs, GTK 4, libadwaita and a display"
    fi
else
    echo "  INFO: Settings window checks off (set VERSAILLES_GRAPHICAL_TESTS=1 to run)"
fi
ADDRESS="$good" package --for-release 9.8.7
check "the address may come from who packages" address_is "$good"
check "a package to publish is built from nothing" test ! -e "$OLD_BUILD"
ADDRESS="https://other.example.test" package --for-release --report-url "$good" 9.8.7
check "the one written in the command counts" address_is "$good"
package --for-release 9.8.7
check "a package to publish with no address is not built" refused "needs a report address"
package --for-release --report-url "" 9.8.7
check "nor with an empty one" refused "needs a report address"
package --for-release --report-url "$good" 9.8.7~beta
check "nor with a version that is not X.Y.Z" refused "X.Y.Z"
package --for-release --diagnostics --report-url "$good" 9.8.7
check "nor with the command of the tests in it" refused "usage"
package --report-url
check "an address that was forgotten" refused "usage"
for bad in "http://reports.example.test" "https://" "https://ana:123@reports.example.test/a" "https://reports.example.test/a?key=1" \
    "https://reports.example.test/a#top" "https://reports example.test" "https://reports.example.test/relatório" "file:///tmp/report" \
    $'https://reports.example.test/a\nhttps://other.example.test'; do
    package --report-url "$bad" 9.8.7
    check "refuses ${bad@Q}" refused "clean https"
done
exit "$FAIL"
