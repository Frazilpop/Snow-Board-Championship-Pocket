#!/bin/sh
# Build and run tb_video.sv (Verilator --binary). Build tree under build/.
# REF=<commit> also runs that commit's pocket_video beside it, compared
# cycle for cycle on every frame sent without the border.
set -e
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
fpga=$repo/pocket/src/fpga
out=$repo/build/pocket_tb
mkdir -p "$out"
ref=
if [ -n "$REF" ]; then
  git -C "$repo" show "$REF:pocket/src/fpga/core/pocket_video.sv" \
    | sed 's/^module pocket_video (/module pocket_video_ref (/' \
    > "$out/pocket_video_ref.sv"
  ref="+define+REF $out/pocket_video_ref.sv"
fi
rm -rf "$out/video"
verilator --binary --timing -j 0 -Wno-fatal -Wno-lint -Wno-style \
  --top-module tb_video -Mdir "$out/video" $ref \
  "$here/tb_video.sv" "$fpga/core/pocket_video.sv" \
  > "$out/build_video.log" 2>&1 || { tail -40 "$out/build_video.log"; exit 1; }
"$out/video/Vtb_video"
