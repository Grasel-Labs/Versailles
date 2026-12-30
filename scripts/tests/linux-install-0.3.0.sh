#!/bin/bash -p
# Puts a new version of Versailles in, or the one before it back. The system runs it as the administrator (`pkexec`) after the
# person typed the password in the system's own window: the app never sees it.
#
#   versailles-install install VERSION DIGEST_LIST SIGNATURE < package     the last two in base64
#   versailles-install back
#
# Whoever asks is not trusted. No file of that person is opened here, nor any place they choose: the package comes in by the
# input. All that the password can do is to put in a newer version, signed by who publishes, or the one that was here before.
set -euo pipefail

# The tests change these four lines, and nothing else.
PATH=/usr/sbin:/usr/bin:/sbin:/bin
ROOT=
PROGRAMS=$ROOT/usr/lib/versailles
KEPT=$ROOT/var/lib/versailles

export PATH LC_ALL=C DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1
unset CDPATH ENV BASH_ENV TMPDIR APT_CONFIG
umask 022
cd /
# Ten times what a package has today.
LIMIT=$((300 * 1024 * 1024))

# What the app reads in the exit code: `LinuxUpdateInstall.swift` has the same numbers. 126 and 127 are of `pkexec`.
SIGNATURE=10 DIGEST=11 VERSION=12 BUSY=13 FAILED=14 PUT_BACK=15 STUCK=16 NO_ROOM=17
refuse() { echo "versailles-install: $2" >&2; exit "$1"; }

state() { dpkg-query -W -f '${db:Status-Status} ${Version}' versailles 2>/dev/null || true; }

# Never takes a program of the person out to make room, and waits a minute for another installer. What it says is not written
# anywhere: the disk may be full.
put_in() {
    local said
    if said="$(apt-get install -y --no-remove -o DPkg::Lock::Timeout=60 "${@:2}" "$1" 2>&1 < /dev/null 9>&-)"; then return 0; fi
    if grep -Eqi 'could not get lock|unable to (acquire|lock)' <<< "$said"; then return "$BUSY"; fi
    return "$FAILED"
}

# How much a package takes when it is open, in kilobytes.
size() { if [[ "$1" =~ ^[0-9]{1,9}$ ]]; then echo "$1"; else echo $((LIMIT / 1024)); fi; }

# dpkg puts the files of a version beside the ones of the other before it takes those out.
needs_room() {
    local place free
    for place in "$KEPT" "$PROGRAMS"; do
        free="$(df -Pk "$place" | awk 'NR == 2 { print $4 }')"
        [[ "$free" =~ ^[0-9]+$ ]] && (( free >= $1 )) || refuse "$NO_ROOM" "it takes $1 KB, and there are $free"
    done
}

# The package of what is installed now, made again from its files: whoever put it in may have thrown the download away.
pack_the_installed() {
    local stage="$work/installed" script file
    install -d "$stage/DEBIAN"
    dpkg-query -s versailles | grep -v '^Status: ' > "$stage/DEBIAN/control"
    for script in preinst postinst prerm postrm; do
        if dpkg-query --control-path versailles "$script" > "$work/script" 2>/dev/null && [[ -s "$work/script" ]]; then
            install -m 755 "$(cat "$work/script")" "$stage/DEBIAN/$script"
        fi
    done
    # A computer may be told to leave out the documents of every package: those are listed and are not there.
    dpkg-query -L versailles | sed -n 's#^/\([^.].*\)#\1#p' | while IFS= read -r file; do
        if [[ -e "$ROOT/$file" || -L "$ROOT/$file" ]]; then printf '%s\n' "$file"; fi
    done > "$work/files"
    tar -C "$ROOT/" --no-recursion -cf - -T "$work/files" | tar -C "$stage" -xpf -
    # The person waits for this: half a second, in place of the 15 of the smallest package.
    dpkg-deb --root-owner-group -Zzstd -z3 --build "$stage" "$1" > /dev/null
    rm -rf "$stage"
}

# The new program is started only for it to say its version and leave, by the person and never by the administrator.
starts() {
    local said
    said="$(setpriv --reuid "$person" --regid "$group" --init-groups --reset-env --no-new-privs -- \
        timeout -k 5 60 "$PROGRAMS/VersaillesLinuxApp" --update-probe 2>/dev/null < /dev/null 9>&-)" || return 1
    [[ "$said" == "$1" ]]
}

is_in() { [[ "$(state)" == "installed $1" ]] && starts "$1"; }

# Puts a version that was here before in its place again, whatever is there now. What it needs of the system is here already, so `dpkg`
# alone does it when `apt` is in trouble too: it refuses everything after an exchange that stopped in the middle.
restore() {
    local result=0
    put_in "$1" --allow-downgrades --reinstall || result=$?
    if is_in "$2"; then return 0; fi
    # That one has the lock of the system: `dpkg` would not go in either.
    if (( result == BUSY )); then return "$BUSY"; fi
    dpkg -i "$1" > /dev/null 2>&1 < /dev/null 9>&- || true
    is_in "$2" || return "$FAILED"
}

# A copy that serves. Its version is in its name: there is never one without the other.
is_whole() { [[ "$(dpkg-deb -f "$1" Version 2>/dev/null)" == "$2" ]] && dpkg-deb --fsys-tarfile "$1" > /dev/null 2>&1; }

install_new() {
    local version="$1" name digest installed before room copy other result=0
    [[ "$version" =~ ^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}$ ]] || refuse "$VERSION" "not a version"
    (( ${#2} <= 4096 && ${#3} <= 4096 )) || refuse "$SIGNATURE" "the list is too long"
    { base64 -d <<< "$2" > "$work/list" && base64 -d <<< "$3" > "$work/signature"; } 2>/dev/null || refuse "$SIGNATURE" "not base64"
    openssl dgst -sha256 -verify "$PROGRAMS/update-key.pem" -signature "$work/signature" "$work/list" > /dev/null 2>&1 ||
        refuse "$SIGNATURE" "the signature is not of who publishes"
    name="versailles_${version}_amd64.deb"
    [[ "$(cat "$work/list")" =~ ^([0-9a-f]{64})\ [\ *]"$name"$ ]] || refuse "$DIGEST" "the list is of another file"
    digest="${BASH_REMATCH[1]}"

    before="$(state)"
    [[ "$before" == "installed "* ]] || refuse "$FAILED" "Versailles is not installed"
    installed="${before#installed }"
    dpkg --compare-versions "$version" gt "$installed" || refuse "$VERSION" "not newer than $installed"

    # Twice what is here: the copy of it, and its way back beside what did not serve.
    room=$((2 * $(size "$(dpkg-query -W -f '${Installed-Size}' versailles)")))
    needs_room "$room"
    head -c $((LIMIT + 1)) > "$work/$name" || refuse "$NO_ROOM" "the package does not fit"
    [[ "$(sha256sum < "$work/$name")" == "$digest  -" ]] || refuse "$DIGEST" "the package is not the one of the list"
    [[ "$(dpkg-deb -f "$work/$name" Package)" == versailles && "$(dpkg-deb -f "$work/$name" Version)" == "$version" ]] ||
        refuse "$VERSION" "the package is of something else"

    needs_room $((room + $(size "$(dpkg-deb -f "$work/$name" Installed-Size)")))

    # All that is written is written before anything changes: from here on, a disk that fills up or a power cut finds the way back made.
    printf '%s\n' "$version" > "$work/refused"
    pack_the_installed "$work/previous.deb"
    is_whole "$work/previous.deb" "$installed" || refuse "$FAILED" "what is here could not be copied"
    sync "$work/previous.deb"
    copy="$KEPT/previous-$installed.deb"
    mv -f "$work/previous.deb" "$copy"

    put_in "$work/$name" || result=$?
    if (( result != 0 )) && [[ "$(state)" == "$before" ]]; then
        rm -f "$copy"
        refuse "$result" "nothing was installed"
    fi
    if (( result == 0 )) && is_in "$version"; then
        for other in "$KEPT"/previous-*.deb "$KEPT/refused"; do
            if [[ "$other" != "$copy" ]]; then rm -f "$other" || true; fi
        done
        return 0
    fi
    rm -f "$work/$name" || true
    mv -f "$work/refused" "$KEPT/refused" || true
    restore "$copy" "$installed" || refuse "$STUCK" "neither version is whole"
    rm -f "$copy" || true
    refuse "$PUT_BACK" "$version does not start: $installed is back"
}

put_back() {
    local before here file name version="" copy="" result=0
    before="$(state)"
    here="${before##* }"
    for file in "$KEPT"/previous-*.deb; do
        name="${file#"$KEPT/previous-"}"
        name="${name%.deb}"
        [[ "$name" =~ ^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}$ ]] && dpkg --compare-versions "$name" le "$here" || continue
        # The copy of what is here is of a time that stopped in the middle. With this one whole, it is of no use.
        if [[ "$name" == "$here" ]] && is_in "$here"; then
            rm -f "$file" || true
        elif [[ -z "$version" ]] || dpkg --compare-versions "$name" gt "$version"; then
            version="$name" copy="$file"
        fi
    done
    [[ -n "$copy" ]] && is_whole "$copy" "$version" || refuse "$FAILED" "there is no version to go back to"
    needs_room "$(size "$(dpkg-deb -f "$copy" Installed-Size)")"
    printf '%s\n' "$here" > "$work/refused"

    # The copy stays until the version is whole and starts: what stopped in the middle is asked for again.
    restore "$copy" "$version" || result=$?
    if (( result == BUSY )) || { (( result != 0 )) && [[ "$before" == "installed "* ]]; }; then
        if [[ "$(state)" == "$before" ]]; then refuse "$result" "nothing changed"; fi
    fi
    (( result == 0 )) || refuse "$STUCK" "neither version is whole"
    if [[ "$version" != "$here" ]]; then mv -f "$work/refused" "$KEPT/refused" || true; fi
    rm -f "$copy" || true
}

case "${1:-} $#" in
    "install 4" | "back 1") ;;
    *) refuse 2 "usage: install VERSION DIGEST_LIST SIGNATURE, or back" ;;
esac
person="${PKEXEC_UID:-}"
[[ "$person" =~ ^[1-9][0-9]*$ ]] && group="$(id -g "$person" 2>/dev/null)" || refuse 2 "only for a person, by pkexec"

install -d -m 755 "$KEPT"
exec 9> "$KEPT/lock"
flock -n 9 || refuse "$BUSY" "it is already installing"
# Of a time the power went out in the middle.
rm -rf "$KEPT"/work.*
work="$(mktemp -d "$KEPT/work.XXXXXX")"
trap 'rm -rf "$work" 2> /dev/null || true' EXIT
# The window that asked may be closed, or the app ended: what began goes to its end.
trap '' HUP PIPE INT TERM

if [[ "$1" == install ]]; then install_new "$2" "$3" "$4"; else put_back; fi
