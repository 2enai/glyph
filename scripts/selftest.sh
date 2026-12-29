#!/bin/bash
# Uses the installed Glyph the way a person does and checks what happens. See CONTRIBUTING.md.
# Usage: scripts/selftest.sh [endurance] [overlap] [recorder] [menu] [keys] [update] [hardware] [cursor] [typing] [apps] [settings] [words] [speed]
# words is a part of settings, and speed only measures. Both run only when asked for.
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
[[ $# -gt 0 ]] || set -- endurance overlap recorder menu keys update hardware cursor typing apps settings
for section in "$@"; do
    folder=$WORK/$section
    mkdir -p "$folder"
    # Deleting and downloading are tested on a copy, which takes no extra space on APFS.
    [[ $section == settings ]] && cp -cR "$MODELS" "$folder/models"
    [[ $section == speed || $section == apps ]] && say -v Samantha -o "$folder/english.wav" --data-format=LEF32@16000 \
        "Can you move the meeting to Thursday afternoon and let everybody know about it?"
    if [[ $section == speed ]]; then
        say -v Tingting -o "$folder/fillers.wav" --data-format=LEF32@16000 "嗯，我们周五上线，那个，让测试先看一下，然后你通知一下设计师。"
        say -v Tingting -o "$folder/long.wav" --data-format=LEF32@16000 "今天的会议主要讲三件事。第一，新版本下周一发布，发布之前要把登录的问题修好。第二，设计稿已经更新了，大家看完以后直接留言。第三，下个月的预算还没有定，财务那边需要我们先给一个大概的数字。"
    fi
    # The app under test listens to the same shortcut.
    [[ $section == typing ]] && pkill -x -f "/Applications/Glyph.app/Contents/MacOS/Glyph" && sleep 1

    # Through `open`, so that macOS applies Glyph's permissions and not the terminal's.
    background=(); [[ $section == endurance || $section == overlap || $section == recorder || $section == menu || $section == keys || $section == update || $section == hardware || $section == speed || $section == cursor ]] && background=(-g)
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
