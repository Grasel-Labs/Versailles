#!/bin/bash
# Tests of Resources/linux/versailles-install with the real dpkg, in a folder that stands in for the whole computer: nothing of this
# one is installed, and no password is asked. The packages are small and the key is made here and thrown away. It needs fakeroot.
set -euo pipefail
umask 022

HERE="$(cd "$(dirname "$0")/../.." && pwd)"
for tool in fakeroot dpkg-deb openssl; do command -v "$tool" > /dev/null || { echo "SKIP: $tool is not here"; exit 0; }; done
if [[ "${1:-}" != in-session ]]; then
    # In a session of its own, which ends with this one, however it ends: one of its tests kills the installer and leaves orphans. And
    # with nothing open that came from outside: an orphan would hold the lock of whoever runs this.
    for open in /proc/$$/fd/*; do
        open="${open##*/}"
        if (( open > 2 && open != 255 )); then eval "exec $open>&-"; fi
    done
    export WORK="$(mktemp -d "${TMPDIR:-/tmp}/versailles-install-test.XXXXXX")"
    setsid "$0" in-session &
    session=$!
    trap 'pkill -KILL -s "$session" || true; rm -rf "$WORK"' EXIT
    trap 'exit 1' HUP INT TERM
    wait "$session"
    exit
fi
export ROOT="$WORK/computer"
PROGRAMS="$ROOT/usr/lib/versailles" KEPT="$ROOT/var/lib/versailles"
mkdir -p "$WORK/bin"

# The database of that folder in place of the one of this computer. `apt` finds what is missing and calls dpkg, which here is all.
# What happens to this computer is said by files with these names: "is-..." while the file is there, the others once.
real="$(command -v dpkg) --root=$ROOT --force-not-root --force-script-chrootless --log=$WORK/dpkg.log"
cat > "$WORK/bin/dpkg" <<END
#!/bin/sh
if [ "\$1" = --compare-versions ]; then exec $(command -v dpkg) "\$@"; fi
[ ! -e "$WORK/is-stuck" ] || exit 2
exec $real "\$@"
END
cat > "$WORK/bin/dpkg-query" <<END
#!/bin/sh
exec $(command -v dpkg-query) --admindir=$ROOT/var/lib/dpkg "\$@"
END
cat > "$WORK/bin/apt-get" <<END
#!/bin/sh
echo "\$*" >> "$WORK/asked"
[ ! -e "$WORK/is-busy" ] || { echo "E: Could not get lock /var/lib/dpkg/lock-frontend."; exit 100; }
[ ! -e "$WORK/is-offline" ] || { echo "E: Failed to fetch something"; exit 100; }
[ ! -e "$WORK/is-interrupted" ] || { echo "E: dpkg was interrupted, you must manually run 'dpkg --configure -a' to correct the problem."; exit 100; }
if [ -e "$WORK/holds-at-apt" ]; then rm "$WORK/holds-at-apt"; : > "$WORK/at-apt"; while [ ! -e "$WORK/go-apt" ]; do sleep 0.05; done; rm -f "$WORK/go-apt"; fi
for package; do case "\$package" in *.deb) break ;; esac; done
if [ -e "$WORK/power-goes" ]; then rm "$WORK/power-goes"; $real --unpack "\$package"; exec env -u LD_PRELOAD timeout 20 "$WORK/bin/cuts-the-power" "\$PPID"; fi
if [ -e "$WORK/fills-the-disk" ]; then rm "$WORK/fills-the-disk"; $real -i "\$package"; code=\$?; env -u LD_PRELOAD chmod -R a-w "$KEPT"; exit \$code; fi
if [ -e "$WORK/stops-halfway" ]; then rm "$WORK/stops-halfway"; [ ! -e "$WORK/is-offline-after" ] || mv "$WORK/is-offline-after" "$WORK/is-offline"; $real --unpack "\$package"; exit 100; fi
exec $real -i "\$package"
END
# Kills the installer. Without the library of fakeroot: it waits forever for an answer of a fakeroot that ended.
cat > "$WORK/bin/cuts-the-power" <<'END'
#!/bin/sh
parent=$1
while tr '\0' ' ' < "/proc/$parent/cmdline" | grep -q '^/bin/bash -p'; do next=$(cut -d' ' -f4 "/proc/$parent/stat"); kill -9 "$parent"; parent=$next; done
END
real_timeout="$(command -v timeout)"
cat > "$WORK/bin/timeout" <<END
#!/bin/sh
if [ "\$4" = head ]; then
    exec $real_timeout -k 1 1 "\$4" "\$5" "\$6"
fi
exec $real_timeout "\$@"
END
real_head="$(command -v head)"
cat > "$WORK/bin/head" <<END
#!/bin/sh
if [ -e "$WORK/fills-the-copy" ]; then
    rm -f "$WORK/fills-the-copy"
    exec $real_head "\$@" > /dev/full
fi
exec $real_head "\$@"
END
real_mv="$(command -v mv)"
cat > "$WORK/bin/mv" <<END
#!/bin/sh
for last; do :; done
if [ "\$JOB" = migrating ] && [ -e "$WORK/waits-migration" ] && [ "\$last" = "$KEPT/lock" ]; then
    rm -f "$WORK/waits-migration"
    : > "$WORK/open"
    while [ ! -e "$WORK/opened" ]; do sleep 0.05; done
fi
if [ -e "$WORK/fills-the-move" ] && [ "\$1" = -f ] && [ "\$last" = "$KEPT/refused" ]; then
    rm -f "$WORK/fills-the-move"
    echo "mv: cannot create regular file '$KEPT/refused': No space left on device" >&2
    exit 1
fi
exec $real_mv "\$@"
END
real_install="$(command -v install)"
cat > "$WORK/bin/install" <<END
#!/bin/sh
if [ "\$JOB" = waiting ] && [ ! -e "$WORK/started" ]; then
    : > "$WORK/started"
    while [ ! -e "$WORK/open" ]; do sleep 0.05; done
fi
exec $real_install "\$@"
END
real_flock="$(command -v flock)"
cat > "$WORK/bin/flock" <<END
#!/bin/sh
if [ "\$JOB" = waiting ] && [ ! -e "$WORK/opened" ]; then
    : > "$WORK/opened"
    while [ ! -e "$WORK/try" ]; do sleep 0.05; done
fi
exec $real_flock "\$@"
END
real_chmod="$(command -v chmod)"
cat > "$WORK/bin/chmod" <<END
#!/bin/sh
for last; do :; done
if [ -e "$WORK/fails-old-chmod" ] && [ "\$last" = "$KEPT/lock.old" ]; then
    n=0
    [ ! -e "$WORK/chmod-old-count" ] || n="\$(cat "$WORK/chmod-old-count")"
    n=\$((n + 1))
    echo "\$n" > "$WORK/chmod-old-count"
    if [ "\$n" = 2 ]; then
        rm -f "$WORK/fails-old-chmod"
        echo "chmod: cannot access '\$last': simulated failure" >&2
        exit 1
    fi
fi
exec $real_chmod "\$@"
END
real_rm="$(command -v rm)"
cat > "$WORK/bin/rm" <<END
#!/bin/sh
for last; do :; done
if [ "\$JOB" = migrating ] && [ -e "$WORK/waits-migration" ] && [ "\$last" = "$KEPT/lock" ]; then
    rm -f "$WORK/waits-migration"
    : > "$WORK/open"
    while [ ! -e "$WORK/opened" ]; do sleep 0.05; done
fi
exec $real_rm "\$@"
END
cat > "$WORK/bin/df" <<END
#!/bin/sh
if [ -e "$WORK/is-full" ]; then printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nx 9 9 %s 99%% /\n' "\$(cat "$WORK/is-full")"; else exec $(command -v df) "\$@"; fi
END
printf '#!/bin/sh\nwhile [ "$1" != -- ]; do echo "$1" >> "$WORK/became"; shift; done; shift; exec "$@"\n' > "$WORK/bin/setpriv"
chmod +x "$WORK/bin"/*
sed -e "s#^PATH=.*#PATH=$WORK/bin:/usr/sbin:/usr/bin:/sbin:/bin#" -e "s#^ROOT=.*#ROOT=$ROOT#" "$HERE/Resources/linux/versailles-install" > "$WORK/versailles-install"
chmod +x "$WORK/versailles-install"
key() { openssl ecparam -name prime256v1 -genkey -noout -out "$WORK/$1.pem"; openssl ec -in "$WORK/$1.pem" -pubout -out "$WORK/$1.pub" 2> /dev/null; }
key ours; key another

# package <version> <what the program does when it is only asked to start>
package() {
    local stage="$WORK/stage"
    rm -rf "$stage"
    mkdir -p "$stage/DEBIAN" "$stage/usr/lib/versailles" "$stage/usr/share/versailles"
    printf 'Package: %s\nVersion: %s\nArchitecture: amd64\nMaintainer: Nobody <nobody@example.test>\nInstalled-Size: 100\nDescription: a test\n more of it\n' \
        "${3:-versailles}" "$1" > "$stage/DEBIAN/control"
    printf '#!/bin/sh\nif [ "$1" != upgrade ]; then rm -rf "$DPKG_ROOT/var/lib/versailles"; fi\n' > "$stage/DEBIAN/postrm"
    chmod 755 "$stage/DEBIAN/postrm"
    printf '#!/bin/sh\n%s\n' "$2" > "$stage/usr/lib/versailles/VersaillesLinuxApp"
    chmod 755 "$stage/usr/lib/versailles/VersaillesLinuxApp"
    local installer="$HERE/Resources/linux/versailles-install"
    if [[ "$1" == 1.0.0 ]]; then installer="$HERE/scripts/tests/linux-install-0.3.0.sh"; fi
    install -m 755 "$installer" "$stage/usr/lib/versailles/versailles-install"
    cp "$WORK/ours.pub" "$stage/usr/lib/versailles/update-key.pem"
    echo "$1" > "$stage/usr/lib/versailles/version.txt"
    # Some computers leave the documents of the packages out.
    echo "a document" > "$stage/usr/lib/versailles/left-out"
    echo "only in $1" > "$stage/usr/share/versailles/only-$1"
    dpkg-deb --root-owner-group --build "$stage" "$WORK/versailles_$1_amd64.deb" > /dev/null
}
# publish <version> [key]: the digest of its package, and who says it is so.
publish() {
    list="$(cd "$WORK" && sha256sum "versailles_$1_amd64.deb" | base64 -w0)"
    signature="$(base64 -d <<< "$list" | openssl dgst -sha256 -sign "$WORK/${2:-ours}.pem" | base64 -w0)"
}
computer_with() {
    chmod -R u+w "$ROOT" 2> /dev/null || true
    rm -rf "$ROOT" "$WORK/asked" "$WORK/became"
    mkdir -p "$ROOT/var/lib/dpkg/updates" "$ROOT/var/lib/dpkg/info" "$ROOT/var/lib"
    touch "$ROOT/var/lib/dpkg/status" "$WORK/asked"
    fakeroot "$WORK/bin/dpkg" -i "$WORK/versailles_$1_amd64.deb" > "$WORK/log" 2>&1 || { cat "$WORK/log" >&2; exit 1; }
}
asks() {
    CODE=0
    PKEXEC_UID="${PERSON-1000}" timeout -k 5 60 fakeroot "$WORK/versailles-install" "$@" < "${INPUT:-/dev/null}" > "$WORK/log" 2>&1 || CODE=$?
}
updates_to() { INPUT="$WORK/versailles_${2:-$1}_amd64.deb" asks install "$1" "$list" "$signature"; }

FAIL=0
check() {
    if "${@:2}"; then echo "  PASS: $1"; else echo "  FAIL: $1 (exit code $CODE)" >&2; sed 's/^/        /' "$WORK/log" >&2; FAIL=1; fi
}
# The whole of that version and nothing of another one, and nothing left behind.
has() {
    [[ "$("$WORK/bin/dpkg-query" -W -f '${db:Status-Status} ${Version}' versailles)" == "installed $1" && "$(cat "$PROGRAMS/version.txt")" == "$1" &&
        "$(ls "$ROOT/usr/share/versailles")" == "only-$1" && -z "$(ls -d "$KEPT"/work.* 2> /dev/null)" ]]
}
ended() { [[ "$CODE" == "$1" ]] && has "$2"; }
untouched() { ended "$1" 1.0.0 && [[ ! -s "$WORK/asked" && -z "$(kept)" && ! -e "$KEPT/refused" ]]; }
# The versions there is a copy of.
kept() { ls "$KEPT" 2> /dev/null | sed -n 's/^previous-\(.*\)\.deb$/\1/p' | xargs; }
keeps() { [[ "$(kept)" == "$1" ]]; }
is_half() { [[ "$("$WORK/bin/dpkg-query" -W -f '${db:Status-Status} ${Version}' versailles)" == "unpacked $1" ]]; }
note() { [[ "$(cat "$KEPT/$1" 2> /dev/null)" == "$2" ]]; }
waits_for() { local i; for i in $(seq 1 200); do if [ -e "$1" ]; then return 0; fi; sleep 0.05; done; return 1; }
no_old_helpers() {
    local i
    for i in $(seq 1 60); do
        if ! pgrep -f 'old-lock-holder' > /dev/null 2>&1; then return 0; fi
        sleep 0.05
    done
    return 1
}

# Runs the published 0.3.0 installer for the first update, then the new back while an old 0.3.0 instance opens the old
# lock after the inspection point.
migration_window() {
    local reader_mode="$1" active_file
    computer_with 1.0.0
    publish 1.0.1
    check "the installed 0.3.0 installer is the published one" cmp -s "$PROGRAMS/versailles-install" "$HERE/scripts/tests/linux-install-0.3.0.sh"
    sed -e "s#^PATH=.*#PATH=$WORK/bin:/usr/sbin:/usr/bin:/sbin:/bin#" -e "s#^ROOT=.*#ROOT=$ROOT#" "$PROGRAMS/versailles-install" > "$WORK/old-install"
    chmod +x "$WORK/old-install"
    rm -f "$WORK"/started "$WORK"/open "$WORK"/opened "$WORK"/try "$WORK"/at-apt "$WORK"/go-apt "$WORK"/waits-migration "$WORK"/new-code "$WORK"/restored-* "$WORK"/reader-* "$WORK"/waiting-code
    ( code=0; JOB=waiting PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/old-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/waiting.log" 2>&1 || code=$?; echo "$code" > "$WORK/waiting-code" ) &
    local waiting=$!
    waits_for "$WORK/started"
    CODE=0
    PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/old-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/log" 2>&1 || CODE=$?
    check "the first update through the old installer goes in" ended 0 1.0.1
    if [[ "$reader_mode" = open ]]; then
        ( exec 8< "$KEPT/lock"
          : > "$WORK/reader-ready"
          while [ ! -e "$WORK/reader-go" ]; do sleep 0.05; done
          if flock -n 8; then echo 0 > "$WORK/reader-code"; else echo 1 > "$WORK/reader-code"; fi
          : > "$WORK/reader-tried"
          while [ ! -e "$WORK/reader-done" ]; do sleep 0.05; done ) &
        local reader=$!
        waits_for "$WORK/reader-ready"
    fi
    touch "$WORK/waits-migration"
    ( code=0; JOB=migrating PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/versailles-install" back > "$WORK/log" 2>&1 < /dev/null || code=$?; echo "$code" > "$WORK/new-code" ) &
    local backjob=$!
    waits_for "$WORK/open"
    waits_for "$WORK/opened"
    wait "$backjob"
    CODE="$(cat "$WORK/new-code")"
    check "back across the opened old lock is 0" ended 0 1.0.0
    check "the returned 0.3.0 installer is the published one" cmp -s "$PROGRAMS/versailles-install" "$HERE/scripts/tests/linux-install-0.3.0.sh"
    if [[ "$reader_mode" = open ]]; then
        touch "$WORK/reader-go"
        waits_for "$WORK/reader-tried"
    fi
    sed -e "s#^PATH=.*#PATH=$WORK/bin:/usr/sbin:/usr/bin:/sbin:/bin#" -e "s#^ROOT=.*#ROOT=$ROOT#" "$PROGRAMS/versailles-install" > "$WORK/restored-install"
    chmod +x "$WORK/restored-install"
    rm -f "$WORK/at-apt" "$WORK/go-apt" "$WORK/new-code"
    touch "$WORK/holds-at-apt"
    ( code=0; PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/restored-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/log" 2>&1 || code=$?; echo "$code" > "$WORK/new-code" ) &
    local active=$!
    waits_for "$WORK/at-apt"
    active_file="$(echo "$KEPT"/work.*/versailles_1.0.1_amd64.deb)"
    check "the active installation has its package" test -s "$active_file"
    touch "$WORK/try"
    wait "$waiting"
    CODE="$(cat "$WORK/waiting-code")"
    check "the waiting old installer is refused busy" test "$CODE" = 13
    check "and the active package is still there" test -s "$active_file"
    touch "$WORK/go-apt"
    wait "$active"
    CODE="$(cat "$WORK/new-code")"
    check "and the active update finishes" ended 0 1.0.1
    check "and the copy of the version before is kept" keeps 1.0.0
    if [[ "$reader_mode" = open ]]; then
        touch "$WORK/reader-done"
        wait "$reader"
    fi
    for _ in $(seq 1 60); do
        [[ ! -e "$KEPT/lock.old" ]] || flock -n "$KEPT/lock.old" true 2>/dev/null && break
        sleep 0.05
    done
}

# A single failure while protecting the old lock must not let the repeat skip a writer that opened it before the swap.
migration_failure_retries() {
    local waiting active active_file
    computer_with 1.0.0
    publish 1.0.1
    sed -e "s#^PATH=.*#PATH=$WORK/bin:/usr/sbin:/usr/bin:/sbin:/bin#" -e "s#^ROOT=.*#ROOT=$ROOT#" "$PROGRAMS/versailles-install" > "$WORK/old-install"
    chmod +x "$WORK/old-install"
    rm -f "$WORK"/started "$WORK"/open "$WORK"/opened "$WORK"/try "$WORK"/at-apt "$WORK"/go-apt "$WORK"/waits-migration "$WORK"/new-code "$WORK"/restored-* "$WORK"/waiting-code "$WORK"/fails-old-chmod "$WORK"/chmod-old-count
    ( code=0; JOB=waiting PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/old-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/waiting.log" 2>&1 || code=$?; echo "$code" > "$WORK/waiting-code" ) &
    waiting=$!
    waits_for "$WORK/started"
    CODE=0
    PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/old-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/log" 2>&1 || CODE=$?
    check "the first update through the old installer goes in" ended 0 1.0.1
    touch "$WORK/waits-migration" "$WORK/fails-old-chmod"
    CODE=0
    JOB=migrating PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/versailles-install" back > "$WORK/log" 2>&1 < /dev/null || CODE=$?
    check "a single failure while protecting the old lock exits 14" test "$CODE" = 14
    check "and leaves the old lock and its record to protect" test -e "$KEPT/lock.old" -a -e "$KEPT/lock.old.state"
    check "while the old writer is still paused" test ! -e "$WORK/waiting-code"
    asks back
    check "the repeat protects the paused old writer" ended 0 1.0.0
    sed -e "s#^PATH=.*#PATH=$WORK/bin:/usr/sbin:/usr/bin:/sbin:/bin#" -e "s#^ROOT=.*#ROOT=$ROOT#" "$PROGRAMS/versailles-install" > "$WORK/restored-install"
    chmod +x "$WORK/restored-install"
    rm -f "$WORK/at-apt" "$WORK/go-apt" "$WORK/new-code"
    touch "$WORK/holds-at-apt"
    ( code=0; PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/restored-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/log" 2>&1 || code=$?; echo "$code" > "$WORK/new-code" ) &
    active=$!
    waits_for "$WORK/at-apt"
    active_file="$(echo "$KEPT"/work.*/versailles_1.0.1_amd64.deb)"
    check "the active old installation has its package" test -s "$active_file"
    touch "$WORK/try"
    wait "$waiting"
    CODE="$(cat "$WORK/waiting-code")"
    check "the paused old writer is refused busy" test "$CODE" = 13
    check "and the active package is still there" test -s "$active_file"
    touch "$WORK/go-apt"
    wait "$active"
    CODE="$(cat "$WORK/new-code")"
    check "and the active old update finishes" ended 0 1.0.1
    check "and the copy of the version before is kept" keeps 1.0.0
    for _ in $(seq 1 100); do
        [[ ! -e "$KEPT/lock.old" && ! -e "$KEPT/lock.old.state" ]] && break
        sleep 0.05
    done
    check "the old lock and its record are removed once no writer remains" test ! -e "$KEPT/lock.old" -a ! -e "$KEPT/lock.old.state"
    check "and no helper is left" no_old_helpers
}

# A prolonged reader with an old writer cannot be protected asynchronously; refusing busy before changes is safe, and a
# reader alone must not stop the next attempt after the writer ends.
migration_reader_writer_busy() {
    local waiting reader backjob
    computer_with 1.0.0
    publish 1.0.1
    sed -e "s#^PATH=.*#PATH=$WORK/bin:/usr/sbin:/usr/bin:/sbin:/bin#" -e "s#^ROOT=.*#ROOT=$ROOT#" "$PROGRAMS/versailles-install" > "$WORK/old-install"
    chmod +x "$WORK/old-install"
    rm -f "$WORK"/started "$WORK"/open "$WORK"/opened "$WORK"/try "$WORK"/waits-migration "$WORK"/new-code "$WORK"/waiting-code "$WORK"/reader-*
    ( code=0; JOB=waiting PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/old-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/waiting.log" 2>&1 || code=$?; echo "$code" > "$WORK/waiting-code" ) &
    waiting=$!
    waits_for "$WORK/started"
    CODE=0
    PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/old-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/log" 2>&1 || CODE=$?
    check "the first update through the old installer goes in" ended 0 1.0.1
    ( exec 8< "$KEPT/lock"
      : > "$WORK/reader-ready"
      if flock -n 8; then echo 0 > "$WORK/reader-code"; else echo 1 > "$WORK/reader-code"; fi
      : > "$WORK/reader-locked"
      while [ ! -e "$WORK/reader-done" ]; do sleep 0.05; done ) &
    reader=$!
    waits_for "$WORK/reader-ready"
    waits_for "$WORK/reader-locked"
    check "the reader locks the old file" test "$(cat "$WORK/reader-code")" = 0
    mkdir -p "$KEPT/work.first"
    echo first > "$KEPT/work.first/here"
    touch "$WORK/waits-migration"
    ( code=0; JOB=migrating PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/versailles-install" back > "$WORK/log" 2>&1 < /dev/null || code=$?; echo "$code" > "$WORK/new-code" ) &
    backjob=$!
    waits_for "$WORK/open"
    waits_for "$WORK/opened"
    wait "$backjob"
    CODE="$(cat "$WORK/new-code")"
    check "with a holding reader and an open old writer, back refuses busy" test "$CODE" = 13
    check "and the installed version is untouched" test "$("$WORK/bin/dpkg-query" -W -f '${db:Status-Status} ${Version}' versailles)" = "installed 1.0.1"
    check "and its work is left alone" test -e "$KEPT/work.first/here"
    check "and no helper was launched for the held lock" no_old_helpers
    touch "$WORK/try"
    wait "$waiting"
    CODE="$(cat "$WORK/waiting-code")"
    check "the old writer gives up against its own reader" test "$CODE" = 13
    check "the reader still holds the old lock" test ! -e "$WORK/reader-done"
    check "and no helper survives the writer" no_old_helpers
    asks back
    check "with only the reader the next back goes in" ended 0 1.0.0
    check "and no helper remains" no_old_helpers
    touch "$WORK/reader-done"
    wait "$reader"
}

id 1000 > /dev/null 2>&1 || PERSON="$(id -u)"
says='echo'
package 1.0.0 "$says 1.0.0"; package 1.0.1 "$says 1.0.1"; package 1.0.2 "exit 127"; package 0.9.0 "$says 0.9.0"
cp "$WORK/versailles_1.0.1_amd64.deb" "$WORK/whole.deb"

echo "Only what who publishes signed, and newer"
computer_with 1.0.0
publish 1.0.1 another; updates_to 1.0.1
check "signed by another" untouched 10
publish 1.0.1; signature="$(base64 -w0 <<< "nothing")"; updates_to 1.0.1
check "a signature that is none" untouched 10
publish 1.0.1; list="$(base64 -d <<< "$list" | sed -e 's/^0/x/' -e 's/^[^x]/0/' -e 's/^x/1/' | base64 -w0)"; updates_to 1.0.1
check "a list changed after it was signed" untouched 10
publish 1.0.2; updates_to 1.0.1
check "the list of another version" untouched 11
publish 1.0.1; updates_to 1.0.1 1.0.2
check "another package than the one of the list" untouched 11
head -c 300 "$WORK/whole.deb" > "$WORK/versailles_1.0.1_amd64.deb"; updates_to 1.0.1
check "half a package" untouched 11
publish 0.9.0; updates_to 0.9.0
check "an older one" untouched 12
publish 1.0.0; updates_to 1.0.0
check "the one that is here" untouched 12
cp "$WORK/versailles_0.9.0_amd64.deb" "$WORK/versailles_1.0.1_amd64.deb"; publish 1.0.1; updates_to 1.0.1
check "an older one with the name of a newer" untouched 12
package 1.0.1 "$says 1.0.1" another; publish 1.0.1; updates_to 1.0.1
check "a package of another program" untouched 12
cp "$WORK/whole.deb" "$WORK/versailles_1.0.1_amd64.deb"; publish 1.0.1
for version in 1.0 1.0.1~x "1.0.1 -o x=y" ../1.0.1 --help; do updates_to "$version" 1.0.1; check "not a version: $version" untouched 12; done
PERSON="" asks back; check "not by pkexec" untouched 2
PERSON=0 asks back; check "nor by the administrator" untouched 2
asks install 1.0.1; check "half of what it needs" untouched 2
asks /tmp/any.deb; check "a file" untouched 2
asks back; check "nothing to go back to" untouched 14

echo "In, and back"
touch "$WORK/is-busy"; updates_to 1.0.1; rm "$WORK/is-busy"
check "another installer is at work" ended 13 1.0.0
touch "$WORK/is-offline"; updates_to 1.0.1; rm "$WORK/is-offline"
check "something of the system does not come" ended 14 1.0.0
check "and that version may be tried again" test ! -e "$KEPT/refused"
rm -f "$WORK/asked" "$PROGRAMS/left-out"; updates_to 1.0.1
check "the new one is in" ended 0 1.0.1
check "the old lock path shares the private lock" test -d "$KEPT/lock.d" -a "$KEPT/lock" -ef "$KEPT/lock.d/lock" -a "$(stat -c %a "$KEPT/lock")" = 600
check "only its owner enters the folder" test "$(stat -c %a "$KEPT/lock.d")" = 700
check "only its owner opens the lock" test "$(stat -c %a "$KEPT/lock.d/lock")" = 600
check "it waits for another installer, and takes no program out" grep -qF -- "-y --no-remove -o DPkg::Lock::Timeout=60" "$WORK/asked"
check "it was started as nobody, not the person" sh -c "grep -qx nobody \"$WORK/became\" && ! grep -qx \"${PERSON:-1000}\" \"$WORK/became\""
check "the one before is kept" keeps 1.0.0
asks back
check "back to the one before" ended 0 1.0.0
check "the one that did not serve is known" note refused 1.0.1
asks back
check "only once" ended 14 1.0.0
check "with its own files as they were" cmp "$PROGRAMS/VersaillesLinuxApp" <(printf '#!/bin/sh\necho 1.0.0\n')
updates_to 1.0.1
check "asked for again it goes in" ended 0 1.0.1
check "and is not refused any more" test ! -e "$KEPT/refused"

echo "One that does not start"
computer_with 1.0.0
publish 1.0.2; updates_to 1.0.2
check "the one before comes back by itself" ended 15 1.0.0
check "and the new one is known" note refused 1.0.2
check "nothing is kept to go back to" keeps ""
package 1.0.2 "$says 1.0.1"; publish 1.0.2; updates_to 1.0.2
check "one that says it is another" ended 15 1.0.0
publish 1.0.1; touch "$WORK/stops-halfway"; updates_to 1.0.1
check "one that stopped halfway" ended 15 1.0.0
touch "$WORK/stops-halfway" "$WORK/is-offline-after"; updates_to 1.0.1; rm -f "$WORK/is-offline"
check "and with nothing of the system to help it" ended 15 1.0.0

echo "No room on the disk"
computer_with 1.0.0
publish 1.0.1; echo 200 > "$WORK/is-full"; updates_to 1.0.1; rm "$WORK/is-full"
check "said before anything changes" untouched 17
touch "$WORK/fills-the-disk"; updates_to 1.0.1; chmod -R u+w "$KEPT"; rm -rf "$KEPT"/work.*
check "it fills up as the new one goes in: that one works, and stays" ended 0 1.0.1
check "with the one before still there" keeps 1.0.0
echo 50 > "$WORK/is-full"; asks back; rm "$WORK/is-full"
check "nor is there room to go back" ended 17 1.0.1
check "which may be asked for again" keeps 1.0.0
computer_with 1.0.0
package 1.0.2 "exit 127"; publish 1.0.2; touch "$WORK/fills-the-disk"; updates_to 1.0.2; chmod -R u+w "$KEPT"; rm -rf "$KEPT"/work.*
check "it fills up and the new one does not start: the one before is back" ended 15 1.0.0
check "and the version that did not start is known" note refused 1.0.2

computer_with 1.0.0
publish 1.0.1; updates_to 1.0.1
touch "$WORK/fills-the-disk" "$WORK/fills-the-move"; asks back
rm -f "$WORK/fills-the-move"; chmod -R u+w "$KEPT"; rm -rf "$KEPT"/work.*
check "it fills up on the way back: the one before is back" ended 0 1.0.0
check "and the version it left is known" note refused 1.0.1
check "and the copy is no longer kept" keeps ""

computer_with 1.0.0
publish 1.0.1; touch "$WORK/fills-the-copy"; updates_to 1.0.1
check "the disk fills up while the package comes: it may be tried again" untouched 17
updates_to 1.0.1
check "and asked for again it goes in" ended 0 1.0.1

echo "What stopped in the middle is done again"
computer_with 1.0.0
publish 1.0.1; updates_to 1.0.1
touch "$WORK/stops-halfway" "$WORK/is-offline-after" "$WORK/is-stuck"; asks back; rm -f "$WORK/is-stuck" "$WORK/is-offline"
check "going back, it stopped halfway" test "$CODE" = 16
check "neither is whole, and the copy is there" is_half 1.0.0
check "to be used again" keeps 1.0.0
check "and the version it left is already known" note refused 1.0.1
asks back
check "the second time it is back" ended 0 1.0.0
check "and the version it left is still known" note refused 1.0.1
check "and then the copy is of no use" keeps ""
updates_to 1.0.1
touch "$WORK/power-goes"; asks back
check "the power went" is_half 1.0.0
asks back
check "back after that too" ended 0 1.0.0
touch "$WORK/stops-halfway"; updates_to 1.0.1; updates_to 1.0.1; cp "$KEPT/previous-1.0.0.deb" "$KEPT/previous-1.0.1.deb"; touch "$WORK/stops-halfway"; asks back
check "stopped halfway, with the system still able to end it, it ends at once" ended 0 1.0.0
updates_to 1.0.1
touch "$WORK/is-interrupted"; asks back
check "apt refuses all until the system is put in order: dpkg alone goes back" ended 0 1.0.0
rm "$WORK/is-interrupted"; updates_to 1.0.1
printf '0.8.0\n' > "$KEPT/refused"
touch "$WORK/is-interrupted" "$WORK/is-stuck"; asks back; rm "$WORK/is-interrupted" "$WORK/is-stuck"
check "neither of the two works: nothing changed" ended 14 1.0.1
check "and the record before is kept" note refused 0.8.0
check "and the copy waits" keeps 1.0.0
touch "$WORK/is-busy"; asks back; rm "$WORK/is-busy"
check "nor with another installer at work" ended 13 1.0.1
computer_with 1.0.0
touch "$WORK/power-goes"; updates_to 1.0.1
check "the power went as the new one went in" is_half 1.0.1
check "the one before was already kept" keeps 1.0.0
asks back
check "and comes back" ended 0 1.0.0
updates_to 1.0.1
rm -f "$KEPT"/previous*; asks back
check "somebody took the copy away" ended 14 1.0.1
computer_with 1.0.0; updates_to 1.0.1
head -c 400 "$KEPT/previous-1.0.0.deb" > "$WORK/half"; cat "$WORK/half" > "$KEPT/previous-1.0.0.deb"; asks back
check "or half of it" ended 14 1.0.1

echo "A package above the limit, no room, and two at the same time"
computer_with 1.0.0
dd if=/dev/zero bs=1M count=301 of="$WORK/over-limit" status=none
cp "$WORK/versailles_1.0.1_amd64.deb" "$WORK/over.deb"
( cd "$WORK" && ar r over.deb over-limit )
mv "$WORK/over.deb" "$WORK/versailles_1.0.1_amd64.deb"
publish 1.0.1
INPUT="$WORK/versailles_1.0.1_amd64.deb" asks install 1.0.1 "$list" "$signature"
# The limit cuts the input before the digest is taken, so an oversized package is refused and
# no more than LIMIT + 1 bytes ever reach the disk.
check "bigger than the limit" untouched 11
check "and the disk did not fill up" test "$(du -sk "$KEPT" | cut -f1)" -lt 1000
cp "$WORK/whole.deb" "$WORK/versailles_1.0.1_amd64.deb"; publish 1.0.1
echo 199 > "$WORK/is-full"
INPUT="$WORK/versailles_1.0.1_amd64.deb" asks install 1.0.1 "$list" "$signature"
rm "$WORK/is-full"
check "no room before anything changes" untouched 17
# Hold the lock as the first installer does, and ask for another install while it is held.
( exec 9> "$KEPT/lock.d/lock"; flock 9; sleep 2 ) &
holder=$!
sleep 0.3
INPUT="$WORK/versailles_1.0.1_amd64.deb" asks install 1.0.1 "$list" "$signature"
wait "$holder"
check "while another installer holds the lock" ended 13 1.0.0
updates_to 1.0.1
check "and once it is gone the same package goes in" ended 0 1.0.1

echo "The old lock is migrated and a stalled package does not hold it"
computer_with 1.0.0
mkdir -p "$KEPT"; echo old > "$KEPT/lock"
old_inode="$(stat -c %i "$KEPT/lock")"
publish 1.0.1; updates_to 1.0.1
check "the old public lock is replaced by the private one" test "$(stat -c %i "$KEPT/lock")" != "$old_inode" -a "$KEPT/lock" -ef "$KEPT/lock.d/lock" -a "$(stat -c %a "$KEPT/lock")" = 600
computer_with 1.0.0
mkdir -p "$KEPT"; echo old > "$KEPT/lock"
publish 1.0.1
( exec 8> "$KEPT/lock"; flock 8
  for fd in $(seq 9 200); do eval "exec $fd< /dev/null"; done
  sleep 2 ) &
holder=$!
sleep 0.3
mkdir -p "$KEPT/work.first"; echo first > "$KEPT/work.first/here"
updates_to 1.0.1
check "an old installer at work keeps the new one waiting" test "$CODE" = 13
check "and nothing changes" test "$("$WORK/bin/dpkg-query" -W -f '${db:Status-Status} ${Version}' versailles)" = "installed 1.0.0" -a ! -s "$WORK/asked"
check "and its work is left alone" test -e "$KEPT/work.first/here"
check "and its old lock is not removed" test -e "$KEPT/lock"
wait "$holder"
updates_to 1.0.1
check "once it ends, the old lock is migrated and the new one goes in" ended 0 1.0.1
check "with the old lock now private" test "$KEPT/lock" -ef "$KEPT/lock.d/lock" -a "$(stat -c %a "$KEPT/lock")" = 600
computer_with 1.0.0
mkdir -p "$KEPT"; echo old > "$KEPT/lock"
old_inode="$(stat -c %i "$KEPT/lock")"
publish 1.0.1
( exec 8< "$KEPT/lock"; flock 8; exec 9< "$KEPT/lock"
  for fd in $(seq 10 200); do eval "exec $fd< /dev/null"; done
  sleep 2 ) &
reader=$!
sleep 0.3
updates_to 1.0.1
check "a read-only lock on the old file does not stop the install" ended 0 1.0.1
check "and the old public file is replaced by the private lock" test "$(stat -c %i "$KEPT/lock")" != "$old_inode" -a "$KEPT/lock" -ef "$KEPT/lock.d/lock" -a "$(stat -c %a "$KEPT/lock")" = 600
wait "$reader"

echo "A reader that opens the old lock before migration does not block the next change"
computer_with 1.0.0
mkdir -p "$KEPT"; echo old > "$KEPT/lock"; chmod 644 "$KEPT/lock"
old_lock_inode="$(stat -c %i "$KEPT/lock")"
publish 1.0.1
rm -f "$WORK"/reader-*
( exec 8< "$KEPT/lock"
  : > "$WORK/reader-ready"
  while [ ! -e "$WORK/reader-go" ]; do sleep 0.05; done
  if flock -n 8; then echo 0 > "$WORK/reader-code"; else echo 1 > "$WORK/reader-code"; fi
  : > "$WORK/reader-locked"
  while [ ! -e "$WORK/reader-done" ]; do sleep 0.05; done ) &
reader=$!
waits_for "$WORK/reader-ready"
updates_to 1.0.1
check "with a reader that has not locked yet the install goes in" ended 0 1.0.1
check "the old public file is not made the private lock" test "$(stat -c %i "$KEPT/lock")" != "$old_lock_inode" -a "$KEPT/lock" -ef "$KEPT/lock.d/lock"
touch "$WORK/reader-go"
waits_for "$WORK/reader-locked"
check "the old reader takes its old lock" test "$(cat "$WORK/reader-code")" = 0
asks back
check "and the next change goes in, not busy" ended 0 1.0.0
touch "$WORK/reader-done"
wait "$reader"

echo "An old installer cannot pass the lock during a change or a return"
computer_with 1.0.0
mkdir -p "$KEPT"; publish 1.0.1
rm -f "$WORK"/old-* "$WORK"/at-apt "$WORK"/go-apt "$WORK"/new-code
( exec 9> "$KEPT/lock"
  : > "$WORK/old-ready"
  while [ ! -e "$WORK/old-go" ]; do sleep 0.05; done
  if flock -n 9; then : > "$WORK/old-ran"; echo 0 > "$WORK/old-code"; else echo 1 > "$WORK/old-code"; fi ) &
old=$!
waits_for "$WORK/old-ready"
touch "$WORK/holds-at-apt"
( code=0; PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/versailles-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/log" 2>&1 || code=$?; echo "$code" > "$WORK/new-code" ) &
new=$!
waits_for "$WORK/at-apt"
touch "$WORK/old-go"
wait "$old"
check "an old installer opened before cannot lock while the new one works" test "$(cat "$WORK/old-code")" != 0 -a ! -e "$WORK/old-ran"
touch "$WORK/go-apt"
wait "$new"
CODE="$(cat "$WORK/new-code")"
check "and the new one still goes in" ended 0 1.0.1
computer_with 1.0.0
publish 1.0.1
rm -f "$WORK"/old-* "$WORK"/at-apt "$WORK"/go-apt "$WORK"/new-code
touch "$WORK/holds-at-apt"
( code=0; PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/versailles-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/log" 2>&1 || code=$?; echo "$code" > "$WORK/new-code" ) &
new=$!
waits_for "$WORK/at-apt"
check "the old lock stays private while the new one works" test -f "$KEPT/lock" -a "$(stat -c %a "$KEPT/lock")" = 600
( exec 9> "$KEPT/lock"
  if flock -n 9; then : > "$WORK/old-ran"; echo 0 > "$WORK/old-code"; else echo 1 > "$WORK/old-code"; fi ) &
old=$!
wait "$old"
check "an old installer that arrives late cannot take the lock" test "$(cat "$WORK/old-code")" != 0 -a ! -e "$WORK/old-ran"
touch "$WORK/go-apt"
wait "$new"
CODE="$(cat "$WORK/new-code")"
check "and the new one still goes in" ended 0 1.0.1
computer_with 1.0.0
publish 1.0.1; updates_to 1.0.1
rm -f "$WORK"/old-* "$WORK"/at-apt "$WORK"/go-apt "$WORK"/new-code
( exec 9> "$KEPT/lock"
  : > "$WORK/old-ready"
  while [ ! -e "$WORK/old-go" ]; do sleep 0.05; done
  if flock -n 9; then : > "$WORK/old-ran"; echo 0 > "$WORK/old-code"; else echo 1 > "$WORK/old-code"; fi ) &
old=$!
waits_for "$WORK/old-ready"
touch "$WORK/holds-at-apt"
( code=0; PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/versailles-install" back > "$WORK/log" 2>&1 < /dev/null || code=$?; echo "$code" > "$WORK/new-code" ) &
new=$!
waits_for "$WORK/at-apt"
touch "$WORK/old-go"
wait "$old"
check "going back also keeps the old lock while it works" test "$(cat "$WORK/old-code")" != 0 -a ! -e "$WORK/old-ran"
touch "$WORK/go-apt"
wait "$new"
CODE="$(cat "$WORK/new-code")"
check "and the version before is back" ended 0 1.0.0

echo "The old lock stays the same through a return and the next change"
computer_with 1.0.0
publish 1.0.1; updates_to 1.0.1
rm -f "$WORK"/restored-* "$WORK"/at-apt "$WORK"/go-apt "$WORK"/new-code
touch "$WORK/holds-at-apt"
( code=0; PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/versailles-install" back > "$WORK/log" 2>&1 < /dev/null || code=$?; echo "$code" > "$WORK/new-code" ) &
backjob=$!
waits_for "$WORK/at-apt"
( exec 9> "$KEPT/lock"
  : > "$WORK/restored-ready"
  while [ ! -e "$WORK/restored-go" ]; do sleep 0.05; done
  if flock -n 9; then rm -rf "$KEPT"/work.*; : > "$WORK/restored-ran"; echo 0 > "$WORK/restored-code"; else echo 1 > "$WORK/restored-code"; fi ) &
old=$!
waits_for "$WORK/restored-ready"
touch "$WORK/go-apt"
wait "$backjob"
CODE="$(cat "$WORK/new-code")"
check "the version before is back" ended 0 1.0.0
check "and the old lock path still shares the private lock" test "$KEPT/lock" -ef "$KEPT/lock.d/lock" -a "$(stat -c %a "$KEPT/lock")" = 600
check "the restored package put the old installer back" cmp -s "$PROGRAMS/versailles-install" "$HERE/scripts/tests/linux-install-0.3.0.sh"
sed -e "s#^PATH=.*#PATH=$WORK/bin:/usr/sbin:/usr/bin:/sbin:/bin#" -e "s#^ROOT=.*#ROOT=$ROOT#" "$PROGRAMS/versailles-install" > "$WORK/restored-install"
chmod +x "$WORK/restored-install"
rm -f "$WORK/at-apt" "$WORK/go-apt" "$WORK/new-code"
touch "$WORK/holds-at-apt"
( code=0; PKEXEC_UID="${PERSON:-1000}" timeout -k 5 60 fakeroot "$WORK/restored-install" install 1.0.1 "$list" "$signature" < "$WORK/versailles_1.0.1_amd64.deb" > "$WORK/log" 2>&1 || code=$?; echo "$code" > "$WORK/new-code" ) &
nextjob=$!
waits_for "$WORK/at-apt"
touch "$WORK/restored-go"
wait "$old"
check "a restored instance that opened the lock cannot pass the next change" test "$(cat "$WORK/restored-code")" != 0 -a ! -e "$WORK/restored-ran"
touch "$WORK/go-apt"
wait "$nextjob"
CODE="$(cat "$WORK/new-code")"
check "and the next version goes in" ended 0 1.0.1

echo "The old installer opened in the migration window is excluded"
migration_window none
migration_window open

echo "A failed protection is retried and still excludes the old writer"
migration_failure_retries

echo "A prolonged reader with an old writer is refused busy and later succeeds"
migration_reader_writer_busy

computer_with 1.0.0
publish 1.0.1
mkfifo "$WORK/stalled"
( sleep 3 > "$WORK/stalled" ) &
writer=$!
CODE=0
( INPUT="$WORK/stalled" PKEXEC_UID="${PERSON:-1000}" timeout -k 1 4 fakeroot "$WORK/versailles-install" install 1.0.1 "$list" "$signature" < "$WORK/stalled" > "$WORK/log" 2>&1 ) || CODE=$?
check "a package that does not finish is refused" ended 11 1.0.0
kill "$writer" 2>/dev/null || true
wait "$writer" 2>/dev/null || true
computer_with 1.0.0
publish 1.0.1
( sleep 2 > "$WORK/stalled" ) &
writer=$!
( PKEXEC_UID="${PERSON:-1000}" timeout -k 1 6 fakeroot "$WORK/versailles-install" install 1.0.1 "$list" "$signature" < "$WORK/stalled" > "$WORK/log" 2>&1; echo $? > "$WORK/stopped-code" ) &
job=$!
said_pid=""
for _ in $(seq 1 60); do
    said_pid="$(pgrep -f "^/bin/bash -p $WORK/versailles-install " || true)"
    [ -n "$said_pid" ] && break
    sleep 0.05
done
[ -n "$said_pid" ]
sleep 0.2
kill -TERM "$said_pid" 2>/dev/null || true
alive=1
for _ in $(seq 1 20); do
    if ! kill -0 "$said_pid" 2>/dev/null; then alive=0; break; fi
    sleep 0.05
done
[ "$alive" = 0 ] || kill -KILL "$said_pid" 2>/dev/null || true
kill "$writer" 2>/dev/null || true
wait "$writer" 2>/dev/null || true
wait "$job" 2>/dev/null || true
check "a stopped package lets go at once" test "$alive" = 0

echo "The person's settings stay as they were"
computer_with 1.0.0
mkdir -p "$ROOT/home/person/.config/versailles"
echo '{"locale":"pt-BR"}' > "$ROOT/home/person/.config/versailles/providers.json"
echo '{"completedSteps":["welcome"]}' > "$ROOT/home/person/.config/versailles/onboarding.json"
cp "$ROOT/home/person/.config/versailles/providers.json" "$WORK/providers.before"
cp "$ROOT/home/person/.config/versailles/onboarding.json" "$WORK/onboarding.before"
publish 1.0.1; updates_to 1.0.1
check "settings survive the new version" cmp "$WORK/providers.before" "$ROOT/home/person/.config/versailles/providers.json" && \
    cmp "$WORK/onboarding.before" "$ROOT/home/person/.config/versailles/onboarding.json"
asks back
check "and survive going back" cmp "$WORK/providers.before" "$ROOT/home/person/.config/versailles/providers.json" && \
    cmp "$WORK/onboarding.before" "$ROOT/home/person/.config/versailles/onboarding.json"
fakeroot "$WORK/bin/dpkg" -r versailles > "$WORK/log" 2>&1
check "taken out, nothing of it stays" test ! -e "$KEPT"
ends_alone() { ! pgrep -s 0 -f "^/bin/sh $WORK/bin/|^faked" > "$WORK/log"; }
check "and nothing of these tests is still running" ends_alone
exit "$FAIL"
