#!/bin/bash
# Uses the installed Glyph the way a person does and checks what happens. See CONTRIBUTING.md.
# Usage: scripts/selftest.sh [endurance] [hardware] [typing] [apps] [settings]
# GLYPH_PICTURES=folder keeps a picture of every settings page.
set -uo pipefail

APP=${GLYPH_APP:-/Applications/Glyph.app}
BIN=$APP/Contents/MacOS/Glyph
MODELS="$HOME/Library/Application Support/Glyph/Models"
WORK=$(mktemp -d)
WAS_RUNNING=$(pgrep -f "^/Applications/Glyph.app/Contents/MacOS/Glyph$" || true)

finish() {
    pkill -f -- "--target $WORK" 2>/dev/null
    # Apps that are still quitting write to their profile.
    rm -rf "$WORK" 2>/dev/null || { sleep 2; rm -rf "$WORK"; }
    if [[ -n $WAS_RUNNING ]] && ! pgrep -f "^/Applications/Glyph.app/Contents/MacOS/Glyph$" >/dev/null; then
        open -g /Applications/Glyph.app
    fi
}
trap finish EXIT

[[ -x $BIN ]] || { echo "$APP not found, run scripts/build.sh --install first" >&2; exit 1; }
say -v Tingting -o "$WORK/speech.wav" --data-format=LEF32@16000 "明天下午三点开会"

result=0
[[ $# -gt 0 ]] || set -- endurance hardware typing apps settings
for section in "$@"; do
    folder=$WORK/$section
    mkdir -p "$folder"
    # Deleting and downloading are tested on a copy, which takes no extra space on APFS.
    [[ $section == settings ]] && cp -cR "$MODELS" "$folder/models"
    # The app under test listens to the same shortcut.
    [[ $section == typing ]] && pkill -x -f "/Applications/Glyph.app/Contents/MacOS/Glyph" && sleep 1

    # Through `open`, so that macOS applies Glyph's permissions and not the terminal's.
    background=(); [[ $section == endurance || $section == hardware ]] && background=(-g)
    open -n ${background[@]+"${background[@]}"} "$APP" --args --selftest "$section" "$folder" "$WORK/speech.wav" -AppleLanguages "(zh-Hans)"
    echo "== $section"
    for _ in $(seq 150); do
        sleep 1
        grep -qE "^(DONE|STOPPED)" "$folder/$section.txt" 2>/dev/null && break
        pgrep -f -- "--selftest $section $folder" >/dev/null || { sleep 1; break; }
    done
    cat "$folder/$section.txt" 2>/dev/null || echo "no answer"
    grep -qE "^(DONE|STOPPED)" "$folder/$section.txt" 2>/dev/null || echo "FAIL Glyph quit or hung, see ~/Library/Logs/DiagnosticReports"
    [[ -n ${GLYPH_PICTURES:-} ]] && cp "$folder"/*.png "$GLYPH_PICTURES" 2>/dev/null
    grep -q "^DONE all passed" "$folder/$section.txt" 2>/dev/null || result=1
done
exit $result
