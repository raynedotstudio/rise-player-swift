#!/bin/bash
# Builds the app and puts it on a disk image, beside a shortcut to Applications: build/dmg/Rise-Player-<version>.dmg.
# Set RISE_EMBED_EXTENSIONS to have extensions in it, as in embed-extensions.sh.
# Finder lays the window out, so it has to be allowed to be scripted, and a window comes up for a moment.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/build/dmg"
project="$root/Rise Player.xcodeproj"
mkdir -p "$out"
work="$(mktemp -d "$out/work.XXXXXX")"
disk=""
cleanup() {
  [ -z "$disk" ] || hdiutil detach "$disk" -quiet -force || true
  rm -rf "$work"
}
trap cleanup EXIT

# Finder mixes up two images of the same name, and the new one would come out without its background.
check_closed() {
  local other
  for other in "/Volumes/Rise Player" "/Volumes/Rise Player "[0-9]*; do
    [ ! -d "$other" ] || { echo "error: eject the disk image at $other first, then run this again"; exit 1; }
  done
}
check_closed

# The build number says how finished it is, and with that what it looks like. See "Versions" in docs/BUILD.md.
version="$(sed -n 's/.*MARKETING_VERSION = \([0-9.]*\);.*/\1/p' "$project/project.pbxproj" | head -1)"
case "${version##*.}" in
  1??) art=experimental-wordmark icon=AppIconExperimental ;;
  2??) art=preview-wordmark icon=AppIconPreview ;;
  *) art=release-wordmark icon=AppIcon ;;
esac

# An app that is built over the last one keeps its date, and then the Mac goes on showing the icon it had before.
app="$root/build/dmg-build/Build/Products/Release/Rise Player.app"
rm -rf "$app"

echo "Building Rise Player ${version}…"
xcodebuild -project "$project" -scheme "Rise Player" -configuration Release -derivedDataPath "$root/build/dmg-build" \
  ASSETCATALOG_COMPILER_APPICON_NAME="$icon" ${RISE_CORE_DIR:+RISE_CORE_DIR="$RISE_CORE_DIR"} ${RISE_EMBED_EXTENSIONS:+RISE_EMBED_EXTENSIONS="$RISE_EMBED_EXTENSIONS"} build > "$out/build.log" 2>&1 \
  || { tail -20 "$out/build.log"; echo "error: it did not build, see build/dmg/build.log"; exit 1; }
codesign --verify --deep --strict "$app"

echo "Laying it out…"
# One picture for plain screens and one for Retina, in the same file.
sips -s format tiff -z 400 600 "$root/scripts/dmg/$art.png" --out "$work/plain.tiff" > /dev/null
sips -s format tiff "$root/scripts/dmg/$art.png" --out "$work/sharp.tiff" > /dev/null
# The size goes in by itself, as it is lost when the format changes too.
sips -s dpiWidth 72 -s dpiHeight 72 "$work/plain.tiff" > /dev/null
sips -s dpiWidth 144 -s dpiHeight 144 "$work/sharp.tiff" > /dev/null
tiffutil -cat "$work/plain.tiff" "$work/sharp.tiff" -out "$work/background.tiff" 2> /dev/null

room=$(($(du -sm "$app" | cut -f1) + 40))
check_closed
hdiutil create -quiet -size "${room}m" -fs HFS+ -volname "Rise Player" "$work/open.dmg"
attached="$(hdiutil attach "$work/open.dmg" -readwrite -noverify -noautoopen)"
disk="$(echo "$attached" | awk 'NR == 1 { print $1 }')"
volume="$(echo "$attached" | sed -n 's/.*\(\/Volumes\/.*\)/\1/p' | head -1)"
ditto "$app" "$volume/Rise Player.app"
ln -s /Applications "$volume/Applications"
mkdir "$volume/.background"
cp "$work/background.tiff" "$volume/.background/background.tiff"

# The window's height is that of the picture and the title bar.
osascript - "$volume" > /dev/null <<'SCRIPT'
on run arguments
  set place to POSIX file (item 1 of arguments) as alias
  tell application "Finder"
    open place
    delay 1
    set pane to container window of place
    set current view of pane to icon view
    set toolbar visible of pane to false
    set statusbar visible of pane to false
    try
      set pathbar visible of pane to false
    end try
    set bounds of pane to {300, 200, 900, 632}
    set looks to icon view options of pane
    set arrangement of looks to not arranged
    set icon size of looks to 96
    set text size of looks to 12
    set label position of looks to bottom
    set background picture of looks to file ".background:background.tiff" of place
    set position of item "Rise Player.app" of place to {165, 200}
    set position of item "Applications" of place to {435, 200}
    set extension hidden of item "Rise Player.app" of place to true
    update place without registering applications
    delay 2
    close pane
  end tell
end run
SCRIPT
# Finder writes the layout down a little later, and the file is there before the layout is in it: icvp is how the
# window looks, Iloc is where the icons are.
saved() { LC_ALL=C grep -aq icvp "$volume/.DS_Store" 2> /dev/null && LC_ALL=C grep -aq Iloc "$volume/.DS_Store"; }
for _ in $(seq 40); do saved && break; sleep 0.5; done
saved || { echo "error: Finder did not save the layout"; exit 1; }
# Finder would have taken this away again.
if [ -f "$app/Contents/Resources/$icon.icns" ]; then
  cp "$app/Contents/Resources/$icon.icns" "$volume/.VolumeIcon.icns"
  xcrun SetFile -a C "$volume"
fi
rm -rf "$volume/.fseventsd" "$volume/.Trashes"
sync
for _ in 1 2 3 4 5; do hdiutil detach "$disk" -quiet && { disk=""; break; }; sleep 2; done
[ -z "$disk" ] || { echo "error: the image is still in use"; exit 1; }

echo "Packing…"
made="$out/Rise-Player-$version.dmg"
hdiutil convert -quiet "$work/open.dmg" -format ULMO -o "$work/packed.dmg"
hdiutil verify -quiet "$work/packed.dmg"
mv -f "$work/packed.dmg" "$made"
echo "$made ($(du -h "$made" | cut -f1 | tr -d ' '))"
