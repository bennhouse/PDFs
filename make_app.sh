#!/bin/bash
# Compila PDFs in release e crea PDFs.app (con supporto apertura PDF dal Finder).
# Uso:  ./make_app.sh         -> crea ./PDFs.app
#       ./make_app.sh install -> crea ./PDFs.app e la copia in /Applications
# Icona (chiara attenuata Reeder):
#   ICON_SAT=0.72 ICON_BRI=0.88 swift "../IconKit/Reeder/make-icon.swift" doc.text.fill 0 /tmp/pdfs-icon.png 0.46
#   "../IconKit/Reeder/make-icns.sh" /tmp/pdfs-icon.png Resources/AppIcon.icns
set -e
cd "$(dirname "$0")"

swift build -c release ${FOLIO_SWIFT_FLAGS:-}

APP="PDFs.app"
rm -rf "$APP" "Folio.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/Folio" "$APP/Contents/MacOS/PDFs"
cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>PDFs</string>
    <key>CFBundleDisplayName</key><string>PDFs</string>
    <key>CFBundleIdentifier</key><string>local.pdfs.PDFs</string>
    <key>CFBundleExecutable</key><string>PDFs</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleDevelopmentRegion</key><string>it</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHumanReadableCopyright</key><string>Copyright © 2026 bennhouse.</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>PDF Document</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

codesign --force --sign - --identifier "local.pdfs.PDFs" "$APP"
codesign --verify --strict "$APP"

if [ "$1" = "install" ]; then
    rm -rf "/Applications/Folio.app" "/Applications/$APP"
    cp -R "$APP" "/Applications/$APP"
    echo "Installata: /Applications/$APP"
fi

echo "Fatto: $(pwd)/$APP"
