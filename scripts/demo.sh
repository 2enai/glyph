#!/bin/bash
# Films docs/demo.gif again: two sentences spoken by macOS, recognized by dist/Glyph.app.
# Needs ffmpeg and the downloaded models. Nothing appears on screen.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

speak() {
    say -v "$2" -r 175 -o "$WORK/$1.aiff" "$3"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$WORK/$1.aiff" "$WORK/$1.wav"
}
MIXED="明天的 meeting 改到下午三点，你跟 design team 说一声。"
CORRECTED="Um, let's ship it on Friday, no wait, on Monday."
speak mixed Tingting "${1:-$MIXED}"
speak corrected Samantha "${2:-$CORRECTED}"

mkdir "$WORK/frames"
dist/Glyph.app/Contents/MacOS/Glyph --demo "$WORK/frames" "$WORK/mixed.wav" "$WORK/corrected.wav"
ffmpeg -v error -y -f concat -i "$WORK/frames/frames.txt" -vf \
    "fps=20,mpdecimate=hi=1:lo=1:frac=0,split[a][b];[a]palettegen=max_colors=64:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
    -fps_mode vfr docs/demo.gif
ls -lh docs/demo.gif | awk '{print $NF, $5}'
