#!/bin/zsh
# Собирает «Крышку» и кладёт в ~/Applications. Запуск: ./sobrat.sh
# Собрать и упаковать для учеников:               ./sobrat.sh zip
set -e
cd "${0:A:h}"
APP="$HOME/Applications/Kryshka.app"
TMP=$(mktemp -d)
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macosx14.0 -file-prefix-map "$PWD=." \
    main.swift Core.swift App.swift Panel.swift Checks.swift -o "$TMP/$arch" &
done
wait
lipo -create "$TMP/arm64" "$TMP/x86_64" -output "$TMP/Kryshka"
strip -S -x "$TMP/Kryshka" 2>/dev/null
codesign --force --sign - "$TMP/Kryshka" 2>/dev/null
"$TMP/Kryshka" --selftest | tail -1
pkill -x Kryshka 2>/dev/null && sleep 1 || true
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [[ ! -f AppIcon.icns ]]; then
  "$TMP/Kryshka" --icon "$TMP/icon.png"
  mkdir "$TMP/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o AppIcon.icns
fi
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$TMP/Kryshka" "$APP/Contents/MacOS/Kryshka"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.kryshka</string>
<key>CFBundleName</key><string>Крышка</string>
<key>CFBundleDisplayName</key><string>Крышка</string>
<key>CFBundleExecutable</key><string>Kryshka</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP" 2>/dev/null
echo "Готово: $APP"
if [[ "$1" == zip ]]; then
  BOX="$TMP/box/Kryshka"; mkdir -p "$BOX/kod"
  ditto --noextattr "$APP" "$BOX/Kryshka.app"
  cp Yoriqnoma.html "$BOX/"
  cp main.swift Core.swift App.swift Panel.swift Checks.swift AppIcon.icns Yoriqnoma.html sobrat.sh "$BOX/kod/"
  rm -f Kryshka.zip
  ditto -c -k --norsrc --noextattr --keepParent "$BOX" Kryshka.zip
  echo "Готово: $PWD/Kryshka.zip"
fi
rm -rf "$TMP"
