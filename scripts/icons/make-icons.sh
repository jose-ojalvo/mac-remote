#!/bin/zsh
# Genera los iconos del iPhone y del Mac y el logo de la pantalla de arranque a partir de
# scripts/icons/render.swift (dibujo vectorial con CoreGraphics). Uso: scripts/icons/make-icons.sh
set -euo pipefail
ROOT=${0:A:h:h:h}
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
swiftc -O "$ROOT/scripts/icons/render.swift" -o "$WORK/render"
R="$WORK/render"

IOS="$ROOT/iOSApp/Assets.xcassets"
MAC="$ROOT/MacAgent/Assets.xcassets"
mkdir -p "$IOS/AppIcon.appiconset" "$IOS/LaunchBackground.colorset" "$MAC/AppIcon.appiconset"
print '{"info":{"author":"xcode","version":1}}' > "$IOS/Contents.json"
print '{"info":{"author":"xcode","version":1}}' > "$MAC/Contents.json"

# iPhone: un solo tamaño (1024) con variantes oscura y teñida.
$R icon 1024 "$IOS/AppIcon.appiconset/icon.png"
$R dark 1024 "$IOS/AppIcon.appiconset/icon-dark.png"
$R tinted 1024 "$IOS/AppIcon.appiconset/icon-tinted.png"
cat > "$IOS/AppIcon.appiconset/Contents.json" <<'J'
{
  "images" : [
    { "filename" : "icon.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ], "filename" : "icon-dark.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "tinted" } ], "filename" : "icon-tinted.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
J

# Fondo de la pantalla de arranque: el azul medio del degradado (la animación sigue en SplashView).
cat > "$IOS/LaunchBackground.colorset/Contents.json" <<'J'
{
  "colors" : [
    { "color" : { "color-space" : "srgb", "components" : { "alpha" : "1.000", "red" : "0.118", "green" : "0.388", "blue" : "0.914" } }, "idiom" : "universal" },
    { "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ], "color" : { "color-space" : "srgb", "components" : { "alpha" : "1.000", "red" : "0.118", "green" : "0.388", "blue" : "0.914" } }, "idiom" : "universal" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
J

# Mac: todos los tamaños, con forma y sombra propias de macOS.
images=()
for pt in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((pt * scale)); name="mac-${pt}@${scale}x.png"
    $R mac $px "$MAC/AppIcon.appiconset/$name"
    images+=("{ \"filename\" : \"$name\", \"idiom\" : \"mac\", \"scale\" : \"${scale}x\", \"size\" : \"${pt}x${pt}\" }")
  done
done
print -r -- "{ \"images\" : [ ${(j:, :)images} ], \"info\" : { \"author\" : \"xcode\", \"version\" : 1 } }" > "$MAC/AppIcon.appiconset/Contents.json"
print "Iconos generados."
