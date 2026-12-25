#!/usr/bin/env bash
# Makes the two shots of the QGIS program (sharing.yaml, `desktop: qgis`), which capture.mjs cannot take:
#   sharing/qgis--qgis-dialog   the window that adds a raster layer, with the URL from Hub
#   sharing/qgis--add-layer     the clip: copy the URL in Hub, then add the layer in QGIS
#
#   bash media-capture/qgis/record.sh        then: npm run media:index
#
# QGIS runs in its Docker image on a virtual screen, so nothing shows on the desktop. Both halves use the public
# dataset odm/brighton-beach of hub.dronedb.app: the URL in the pictures is one that a reader can use.
#
# Environment: DOCS_QGIS_IMAGE (default qgis/qgis:ltr), DOCS_QGIS_HUB (default https://hub.dronedb.app)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CAPTURE="$(dirname "$HERE")"
MEDIA="$CAPTURE/../static/media/sharing"
IMAGE="${DOCS_QGIS_IMAGE:-qgis/qgis:ltr}"
HUB="${DOCS_QGIS_HUB:-https://hub.dronedb.app}"
WORK="$(mktemp -d)"
CTR="ddb-docs-qgis-$$"
trap 'docker rm -f "$CTR" > /dev/null 2>&1 || true; rm -rf "$WORK"' EXIT
log() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" >&2; }

# The URL that the Share dialog of Hub shows: the COG of the current build
log "QGIS URL of the orthophoto"
URL="$(cd "$CAPTURE" && node --input-type=module -e "
import {chromium} from 'playwright';
const browser = await chromium.launch({channel: 'chromium'});
const page = await browser.newPage();
await page.goto('$HUB/r/odm/brighton-beach', {waitUntil: 'domcontentloaded', timeout: 60000});
await page.click(\"[aria-label='Folders'] >> text=odm_orthophoto\");
await page.click(\"[role='option']:has-text('odm_orthophoto.tif')\", {button: 'right'});
await page.click(\"role=menuitem[name='Share/Embed']\");
await page.click('#share-mode');
await page.click(\"role=option[name='QGIS']\");
console.log(await page.inputValue(\"[aria-label='QGIS URL']\"));
await browser.close();")"
[[ "$URL" == "$HUB"/*.tif ]] || { echo "not the URL of a COG: $URL" >&2; exit 1; }

log "QGIS container"
mkdir -p "$WORK/clip" "$WORK/dialog" "$WORK/shots"
docker run -d --name "$CTR" -v "$HERE:/qgis:ro" -v "$WORK:/work" --entrypoint sleep "$IMAGE" infinity > /dev/null
# fonts-open-sans: without it QGIS downloads the font and says so over the map
docker exec "$CTR" sh -c 'command -v openbox xdotool ffmpeg pkill && exit
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    --no-install-recommends openbox xdotool ffmpeg procps fonts-dejavu-core fonts-open-sans' > /dev/null 2>&1

session() { # OUT ARGUMENTS OF session.sh
    docker exec -e DOCS_QGIS_URL="$URL" -e DOCS_QGIS_OUT="/work/$1" "$CTR" bash /qgis/session.sh "${@:2}"
    docker exec "$CTR" chmod -R a+rwX /work
}
log "Window that adds the layer"
session dialog 2 3840 2400 dialog
bash "$CAPTURE/encode.sh" webp "$WORK/dialog/dialog.png" "$MEDIA/qgis--qgis-dialog.webp"

log "Clip, QGIS half"
session clip 1.25 1920 1200 clip
log "Clip, Hub half"
cp "$HERE/hub-part.yaml" "$WORK/shots/"
(cd "$CAPTURE" && node capture.mjs --shots "$WORK/shots" --base "$HUB" --out "$WORK/media" --video-out "$WORK/hub")

# QGIS reads the raster over the internet: the wait after Add is cut, from 1.5 s after the click to the layer
read -r cut_from cut_to < <(python3 -I - "$WORK/clip" <<'EOF'
import sys
start, add, loaded = (float(open(f'{sys.argv[1]}/{name}').read()) for name in ('start', 'add', 'loaded'))
cut_from = add - start + 1.5
print(f'{cut_from:.2f} {max(cut_from, loaded - start - 0.3):.2f}')
EOF
)
ffmpeg -hide_banner -loglevel error -nostdin -y -i "$WORK/hub/sharing/qgis--hub-part.mp4" -i "$WORK/clip/qgis.mp4" -filter_complex "
    [0:v]fps=30,scale=1920:1200,setsar=1[hub];
    [1:v]trim=0:$cut_from,setpts=PTS-STARTPTS,fps=30,setsar=1[before];
    [1:v]trim=start=$cut_to,setpts=PTS-STARTPTS,fps=30,setsar=1[after];
    [hub][before][after]concat=n=3:v=1,format=yuv420p" -c:v libx264 -crf 12 -preset veryfast "$WORK/joined.mp4"
seconds="$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$WORK/joined.mp4")"
bash "$CAPTURE/encode.sh" clip "$WORK/joined.mp4" "$CAPTURE/out/sharing/qgis--add-layer.mp4" 0 "$seconds" \
    "$WORK/clip/poster.png" "$MEDIA/qgis--add-layer.webp"
log "Done: npm run media:index"
