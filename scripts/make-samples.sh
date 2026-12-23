#!/usr/bin/env bash
# Generates small fake recordings for the integration tests. Usage: scripts/make-samples.sh DIR
# FFMPEG=/path/to/ffmpeg overrides the bundled one.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
F="${FFMPEG:-$ROOT/vendor/bin/ffmpeg}"
mkdir -p "$1"; cd "$1"
R="s=640x480:r=30000/1001"
NOISE="anoisesrc=r=48000:a=0.2:c=pink"
LOGO=",drawbox=x=40:y=390:w=90:h=50:color=white:t=5,drawbox=x=60:y=402:w=50:h=26:color=black:t=5"
clip() { # name seconds video audio [filter]
  "$F" -v error -y -f lavfi -i "$3" -f lavfi -i "$4" -t "$2" -vf "setsar=1${5:-}" \
    -c:v mpeg2video -b:v 2M -pix_fmt yuv420p -c:a mp2 -ar 48000 -ac 2 -f mpegts "$1.ts"
}
join() { # output clips...
  local out=$1; shift
  for p in "$@"; do echo "file '$p.ts'"; done > "$out.txt"
  "$F" -v error -y -f concat -safe 0 -i "$out.txt" -c copy "$out.ts"
}
clip part_show1 150 "testsrc2=${R}" "sine=440:r=48000" &
clip part_show2 150 "smptehdbars=${R}" "sine=330:r=48000" &
clip part_long 300 "testsrc2=${R}" "$NOISE" &
clip part_longlogo 300 "testsrc=${R}" "$NOISE" "$LOGO" &
wait
clip part_logo 200 "testsrc2=${R}" "$NOISE" "$LOGO" &
clip part_credits 40 "rgbtestsrc=${R}" "sine=550:r=48000" &
clip part_black 0.5 "color=black:${R}" "anullsrc=r=48000:cl=stereo" &
clip part_ad1 30 "smptebars=${R}" "$NOISE" &
clip part_ad2 30 "yuvtestsrc=${R}" "$NOISE" &
wait
# Show 150 / ads ~61 / show 150. Only the second half looks like it has a logo.
join basic part_show1 part_black part_ad1 part_black part_ad2 part_black part_show2
# Show / ads / 40 s of credits.
join credits part_show1 part_black part_show2 part_black part_ad1 part_black part_ad2 part_black part_credits
# A 5-minute stretch of show without the logo, then ads, then show with the logo.
join latelogo part_long part_black part_ad1 part_black part_ad2 part_black part_longlogo
# Logo throughout the show, one long 156 s ad break made of a single ad.
clip part_longad 156 "smptebars=${R}" "$NOISE"
join longad part_logo part_black part_longad part_black part_longlogo
rm -f part_*.ts ./*.txt
