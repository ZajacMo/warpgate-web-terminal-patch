#!/bin/sh
# Re-apply the warpgate web-terminal patch after a warpgate upgrade.
#
# The warpgate frontend assets carry a content hash in their file name, so an
# upgrade changes the file names and the nginx overrides in
# /etc/nginx/conf.d/warpgate.conf stop matching. This script re-detects the
# current asset names, rebuilds the patched files and updates the overrides.
#
# Usage:  sh /www/wg-patch/reapply.sh [--force]
#
#   --force   re-apply even when the asset names did not change
#
# Patch contents:
#   1) terminal font -> locally installed monospace font
#      (a lazily downloaded web font makes xterm measure the fallback font and
#       never re-measure -> clipped / misaligned output until the font size is
#       changed)
#   2) Ctrl+C (with a selection) and Ctrl+V are handed back to the browser so
#      the native copy/paste events actually happen
#   3) IME / voice input:
#      a) while an IME composition is running no key press may commit the
#         pre-edit text any more (voice IMEs emit virtual keys such as
#         keyCode 252, which made xterm send half of the sentence early and
#         then send the re-organised sentence again -> the sentence appeared
#         twice)
#      b) input events that delete or replace text are translated into
#         backspaces + the new text
set -e

BASE="https://ssh.example.com"
# Always talk to warpgate directly (127.0.0.1) when downloading: through the
# public URL the assets are already replaced by the patched copies below.
LOCAL="https://127.0.0.1:38888"
CONF="/etc/nginx/conf.d/warpgate.conf"
DIR="/www/wg-patch"
WORK="/tmp/wg-reapply"
FORCE=0
[ "$1" = "--force" ] && FORCE=1

mkdir -p "$WORK"

echo "== 1/5 fetch current asset names =="
HTML=$(curl -sk "$LOCAL/@warpgate/")
CSS_NAME=$(echo "$HTML" | grep -o "assets/wrap-[A-Za-z0-9_-]*\.css" | head -1 | sed 's|assets/||')
GATEWAY_NAME=$(echo "$HTML" | grep -o "assets/gateway-[A-Za-z0-9_-]*\.js" | head -1 | sed 's|assets/||')
# the xterm bundle is a lazy route chunk, it is only listed in the gateway manifest
JS_NAME=$(curl -sk "$LOCAL/@warpgate/assets/$GATEWAY_NAME" | grep -o "assets/xterm-[A-Za-z0-9_-]*\.js" | head -1 | sed 's|assets/||')
if [ -z "$CSS_NAME" ] || [ -z "$JS_NAME" ]; then
    echo "!! could not detect asset names from $LOCAL/@warpgate/ (css=$CSS_NAME js=$JS_NAME)" >&2
    exit 1
fi
echo "   css = $CSS_NAME"
echo "   js  = $JS_NAME"

if [ "$FORCE" -eq 0 ] && [ -f "$DIR/$JS_NAME" ] && [ -f "$DIR/$CSS_NAME" ]; then
    echo "== assets unchanged, nothing to do (use --force to rebuild) =="
    exit 0
fi

echo "== 2/5 download original assets from warpgate =="
curl -sk -o "$WORK/xterm.js" "$LOCAL/@warpgate/assets/$JS_NAME"
curl -sk -o "$WORK/wrap.css" "$LOCAL/@warpgate/assets/$CSS_NAME"
ls -l "$WORK"

echo "== 3/5 build patched files =="
# 3a) append the behaviour patch to the xterm bundle
if grep -q "wg-patch" "$WORK/xterm.js"; then
    echo "!! source bundle already contains the patch, refusing to double-patch" >&2
    exit 1
fi
# the source bundle has no trailing newline, so the patch must start on its
# own line -- otherwise it is swallowed by the trailing "//# sourceMappingURL"
# comment and the block comment of the patch never opens (syntax error).
{ cat "$WORK/xterm.js"; printf '\n'; cat "$DIR/wg-patch.js"; } > "$WORK/$JS_NAME"
if ! grep -q "^/\* ===== warpgate web-terminal patch" "$WORK/$JS_NAME"; then
    echo "!! patch is not on its own line, refusing to install a broken bundle" >&2
    exit 1
fi
# 3b) replace the lazily loaded web font with locally installed fonts
sed 's|@font-face{font-family:monospace-fallback;src:url(/@warpgate/assets/CaskaydiaCove-Regular-BsVL-c3F.otf)format("opentype");font-weight:400}|@font-face{font-family:monospace-fallback;src:local("Cascadia Mono"),local("Cascadia Code"),local("Consolas"),local("DejaVu Sans Mono"),local("Courier New");font-weight:400}|g' \
  "$WORK/wrap.css" > "$WORK/$CSS_NAME"
sed -i 's|@font-face{font-family:monospace-fallback;src:url(/@warpgate/assets/CaskaydiaCove-Bold-BIAd7dZp.otf)format("opentype");font-weight:700}|@font-face{font-family:monospace-fallback;src:local("Cascadia Mono Bold"),local("Cascadia Code Bold"),local("Consolas Bold"),local("DejaVu Sans Mono Bold"),local("Courier New Bold");font-weight:700}|g' \
  "$WORK/$CSS_NAME"

if grep -q "wg-patch" "$WORK/$JS_NAME"; then
    echo "   patch appended"
else
    echo "!! patch marker missing in $JS_NAME" >&2
    exit 1
fi

echo "== 4/5 install files =="
cp "$WORK/$JS_NAME" "$DIR/$JS_NAME"
cp "$WORK/$CSS_NAME" "$DIR/$CSS_NAME"
chmod 644 "$DIR/$JS_NAME" "$DIR/$CSS_NAME"

echo "== 5/5 update nginx overrides =="
cp -p "$CONF" "$CONF.bak-$(date +%Y%m%d-%H%M%S)"
sed -i "s|/www/wg-patch/xterm-[A-Za-z0-9_-]*\.js|/www/wg-patch/$JS_NAME|g" "$CONF"
sed -i "s|/www/wg-patch/wrap-[A-Za-z0-9_-]*\.css|/www/wg-patch/$CSS_NAME|g" "$CONF"
nginx -t -c /etc/nginx/uci.conf
/etc/init.d/nginx reload
sleep 1
echo "== done =="
grep -A2 "location = /@warpgate/assets/" "$CONF"
