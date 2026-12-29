#!/bin/bash
# run.sh COLS ROWS STEPS.lua: desktop.lua on the PC, with a stand-in for the GPU and for Jellyfin.
# FILES = a computer's folder with fonts/ and icons/ (tools/fonts.py, tools/icons.py)
# ROM = "lua/rom" from CC: Tweaked 1.21.1 (its files are not in this repo)
# PANEL=1 also starts autocraft's panel. Pictures go to out/.
# Needs lua5.4, ffmpeg, curl, python3 with numpy and pillow.
set -e
cd "$(dirname "$0")"
: "${FILES:?a computer folder with fonts/ and icons/}" "${ROM:?lua/rom from CC: Tweaked}"
[ -e film.mkv ] || ffmpeg -v error -f lavfi -i testsrc2=size=1280x720:rate=24 -f lavfi -i sine=440 -f lavfi -i sine=880 \
  -map 0 -map 1 -map 2 -t 40 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac film.mkv
D=$(mktemp -d)
mkdir -p out png rom root
rm -rf root/* out/* png/*
cp "$ROM"/apis/{colors,colours,keys,textutils,window}.lua "$ROM"/modules/main/cc/{expect,audio/dfpwm}.lua rom/
ln -s "$FILES/fonts" "$FILES/icons" root/
cp -r ../../computer/desktop root/
echo '{"jellyfin":"http://127.0.0.1:28097","port":28281,"token":"t"}' > "$D/config.json"
printf '{["backend"]="http://127.0.0.1:28281",["token"]="t"}' > root/desktop.cfg
python3 fake.py 28097 2>/dev/null & A=$!
DESK_DIR=$D PYTHONDONTWRITEBYTECODE=1 python3 ../../server/server.py >/dev/null & B=$!
trap 'kill $A $B; rm -r "$D"' EXIT
sleep .6
lua5.4 emu.lua "$1" "$2" "$3"
python3 raster.py
