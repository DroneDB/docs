#!/usr/bin/env bash
# One QGIS session on a virtual screen, inside the container of record.sh:
#   session.sh <scale> <width> <height> <clip|dialog>
# Records the screen (clip) or takes a picture of the window that adds the layer (dialog), into $DOCS_QGIS_OUT.
set -euo pipefail
scale="$1" size="$2x$3" what="$4"

export HOME; HOME="$(mktemp -d)"; chmod 700 "$HOME"
export DISPLAY=:77 XDG_RUNTIME_DIR="$HOME" LANG=C.UTF-8 QT_QPA_PLATFORM=xcb QT_SCALE_FACTOR="$scale" LIBGL_ALWAYS_SOFTWARE=1
[[ "$what" == clip ]] || export DOCS_QGIS_DIALOG_ONLY=1
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
out="$DOCS_QGIS_OUT"

# Waits for a file of drive.py
await() { # FILE SECONDS
    local i
    for ((i = 0; i < $2 * 10; i++)); do
        [[ ! -e "$out/failed" ]] || { cat "$out/failed" >&2; exit 1; }
        [[ ! -e "$out/$1" ]] || return 0
        sleep 0.1
    done
    echo "QGIS did not reach '$1' in $2 seconds" >&2; exit 1
}

Xvfb "$DISPLAY" -screen 0 "${size}x24" > /dev/null 2>&1 &
sleep 1
openbox > /dev/null 2>&1 &
qgis --nologo --noversioncheck --code "$(dirname "$0")/drive.py" > "$out/qgis.log" 2>&1 &
await ready 60

grab=(ffmpeg -v error -nostdin -y -f x11grab -video_size "$size")
if [[ "$what" == dialog ]]; then
    await dialog 60
    sleep 1
    read -r x y w h < "$out/dialog"
    "${grab[@]}" -draw_mouse 0 -i "$DISPLAY" -frames:v 1 -vf "crop=$w:$h:$x:$y" "$out/dialog.png"
else
    date +%s.%N > "$out/start"
    "${grab[@]}" -framerate 30 -i "$DISPLAY" -c:v libx264 -preset ultrafast -crf 12 -pix_fmt yuv420p "$out/qgis.mp4" &
    recorder=$!
    await done 150
    "${grab[@]}" -draw_mouse 0 -i "$DISPLAY" -frames:v 1 "$out/poster.png"
    kill -INT "$recorder"; wait "$recorder" || true
fi
