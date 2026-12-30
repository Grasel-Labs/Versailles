#!/bin/sh
# Runs on a Mac the same tests the CI runs (.github/workflows/ci-mac.yml calls this script).
# Extra arguments go to `swift test`, for example:
#   scripts/test.sh --filter VersaillesCoreTests
#   scripts/test.sh --graphical --filter DobraPanelTests
#
# Tests that need a window, a screen, real input or drawing carry the `.graphical` trait and
# stay off unless `--graphical` (or `VERSAILLES_GRAPHICAL_TESTS=1`) is passed.
#
# The `--skip` list below covers only tests that need macOS permissions (TCC), microphone
# capture, Keychain writes, file-backed SpeechAnalyzer fixtures or real TTS. Run them locally
# via VersaillesTestHost in an Aqua session (docs/arquitetura/testhost.md). Concrete provider
# construction skips itself with a reason when the pt-BR SpeechTranscriber locale is unavailable.
set -eu

cd "$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"

graphical=0
count=$#
while [ "$count" -gt 0 ]; do
    arg=$1
    shift
    if [ "$arg" = "--graphical" ]; then
        graphical=1
    else
        set -- "$@" "$arg"
    fi
    count=$((count - 1))
done
if [ "$graphical" -eq 1 ]; then
    export VERSAILLES_GRAPHICAL_TESTS=1
fi

# Swift Testing starts every test of a target at once. The Runtime ones are thousands: on a CI runner with three cores
# some waited minutes for a turn in the middle of a request, and its time limit ran out. 64 at a time also finish sooner.
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-64}"

# `swift test --filter` builds every target and every test before it runs one. When only one test target can match the
# filter, naming its product builds that target and what it needs, nothing else. This prints that target, or nothing
# when the filter is unusual or more than one target may match: then everything is built, as before.
only_target() {
    # On Linux the product comes without the runner that `swift test` starts, so there everything is still built.
    [ "$(uname)" = Darwin ] || return 0
    patterns=
    while [ $# -gt 0 ]; do
        case "$1" in
            --test-product | --test-product=* | --build-system | --build-system=*) return 0 ;;
            --package-path | --package-path=*) return 0 ;; # The tests are in another tree.
            --filter) [ $# -ge 2 ] || return 0; patterns="$patterns|$2"; shift ;;
            --filter=*) patterns="$patterns|${1#--filter=}" ;;
        esac
        shift
    done
    [ -n "$patterns" ] || return 0

    # One alternative per line, as plain words separated by dots. Any other regex syntax gives up.
    printf '%s\n' "${patterns#|}" | tr '|' '\n' |
        sed -e 's/\\[.()]/./g' -e 's/\.[*+]/./g' -e 's/()//g' -e 's/^^//' -e 's/$$//' -e 's|/|.|g' | {
        found=
        while IFS= read -r words; do
            case "$words" in *[!A-Za-z0-9_.]*) return 0 ;; esac
            words=$(printf %s "$words" | tr -s . ' ')
            [ -n "${words# }" ] || return 0
            first=${words# } first=${first%% *}
            for directory in Tests/*Tests; do
                target=${directory#Tests/}
                # A test is named after its target, file, types and function: a target without one of the words, in its
                # text or in a file name, has no test that matches.
                for word in $words; do
                    [ "$word" != "$target" ] || continue
                    # The name of another target is often in a comment or a path. Only a declaration makes it part of a test.
                    if [ "$word" = "$first" ] && [ -d "Tests/$first" ]; then
                        grep -rqE "(struct|class|enum|actor|extension|func) .*$word" "$directory" && continue
                    else
                        grep -rqF -- "$word" "$directory" && continue
                    fi
                    find "$directory" -name "*$word*" | grep -q . || continue 2
                done
                [ -z "$found" ] || [ "$found" = "$target" ] || return 0
                found=$target
            done
        done
        printf %s "$found"
    }
}

target=$(only_target "$@")
case " $* " in
    *' --skip-build '*)
        echo "test.sh: each target runs as it was last built; a filtered run builds only its own." >&2 ;;
    *) [ -z "$target" ] || echo "test.sh: only $target can match the filter; building just that target." >&2 ;;
esac
[ -z "$target" ] || set -- --test-product "$target" "$@"

# Without the libraries of the desktop, Linux builds and tests only what is portable. Swift says so once, and then remembers.
if [ "$(uname)" = Linux ]; then
    for header in $(sed -n 's/^let desktopLibraries = \[\(.*\)\]$/\1/p' Package.swift | tr -d '",'); do
        [ -e "/usr/include/$header" ] || echo "test.sh: VersaillesLinux is left out, untested: /usr/include has no $header." >&2
    done
fi

# Says where the tests stopped, if they do. `exec` keeps this process number, so it knows which run is its own.
scripts/where-tests-stop.sh $$ &

exec swift test -Xswiftc -warnings-as-errors \
    --skip 'screenCaptureKitListsDisplaysInGlobalPoints' \
    --skip 'screenCaptureKitCapturesOneJPEGFrameWithinPixelBudget' \
    --skip 'screenCaptureKitStreamsFirstFrameThenHonorsCancellation' \
    --skip 'accessibilityReaderSnapshotsFrontmostApplicationWithStructuralInvariants' \
    --skip 'accessibilityReaderRecordsSnapshotLatencyMeasurements' \
    --skip 'accessibilityReaderHitTestsTopLeftGlobalPoints' \
    --skip 'accessibilityReaderValidatesActionsAndMissingElementsBeforePerformingEffects' \
    --skip 'eventTapStartsAndStopsWhenInputMonitoringGranted' \
    --skip 'droppingDriverWhileMonitoringDoesNotLeak' \
    --skip 'liveCapture' \
    --skip 'AppleSpeechFileTranscriptionTests' \
    --skip 'AppleTTSTerminationTests' \
    --skip 'keychainSecretStoreRoundTripsAndDeletesTestSecret' \
    --skip 'keychainRoundTripOverwriteSingleFallbackLogAndConcurrentSameNewKey' \
    --skip 'keychainErrorsNeverContainSecretValuesAndSurfaceAsSystem' \
    "$@"
