#!/bin/bash
# Films docs/dictation.gif again: two sentences spoken by macOS, recognized by dist/Glyph.app.
# Needs ffmpeg and the downloaded models. Nothing appears on screen.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

speak() {
    say -v Samantha -r 175 -o "$WORK/$1.aiff" "$2"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$WORK/$1.aiff" "$WORK/$1.wav"
}
PLAIN="Make the login page load faster, and fix that weird scroll bug on Safari."
CORRECTED="Um, let's ship it on Friday, no wait, on Monday."
speak plain "${1:-$PLAIN}"
speak corrected "${2:-$CORRECTED}"

mkdir "$WORK/frames"
dist/Glyph.app/Contents/MacOS/Glyph --demo "$WORK/frames" "$WORK/plain.wav" "$WORK/corrected.wav"
ffmpeg -v error -y -f concat -i "$WORK/frames/frames.txt" -vf \
    "fps=20,mpdecimate=hi=1:lo=1:frac=0,split[a][b];[a]palettegen=max_colors=64:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
    -fps_mode vfr docs/dictation.gif
ls -lh docs/dictation.gif | awk '{print $NF, $5}'
