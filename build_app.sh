#!/bin/bash
set -euo pipefail

# Fest ins Projektverzeichnis wechseln, BEVOR irgendetwas gebaut oder geloescht
# wird. Alle Pfade unten sind relativ, insbesondere das Bauziel
# "Savage Mod Player.app", das weiter unten mit `rm -rf` geleert wird. Ohne
# diesen Wechsel waere das Bauverzeichnis schlicht das Arbeitsverzeichnis des
# Aufrufers: `cd /Applications && bash .../build_app.sh` haette dort die
# installierte, notarisierte App als Bauziel gehabt. Projektinvariante: ad-hoc
# signierte Builds entstehen ausschliesslich im Projektordner; nach
# /Applications installiert allein ./install.sh, und nur mit angeheftetem
# Notary-Ticket.
cd "$(dirname "$0")"

APPLE_TEAM_ID="${APPLE_TEAM_ID:-9QSWKSR4NQ}"
SIGN_APP="${SIGN_APP:-auto}"
# Nur das handgebaute App-Bundle lädt Sparkle aus Contents/Frameworks.
SWIFT_BUILD_ARGS=(-c release -Xlinker -rpath -Xlinker @loader_path/../Frameworks)
CLOUDKIT_SETTINGS=""
if [[ -n "${SAVAGE_CLOUDKIT_PROFILE:-}" ]]; then
    [[ "$SIGN_APP" != "0" ]] || { echo "ABBRUCH: CloudKit benötigt eine gültige Signatur." >&2; exit 1; }
    mkdir -p .build/cloudkit-macos
    CLOUDKIT_SETTINGS="$PWD/.build/cloudkit-macos/settings.json"
    python3 tools/prepare-cloudkit.py \
        --profile "$SAVAGE_CLOUDKIT_PROFILE" --platform macos --team "$APPLE_TEAM_ID" \
        --container "${SAVAGE_CLOUDKIT_CONTAINER:-iCloud.com.viben.SavageModPlayer}" \
        --environment "${SAVAGE_CLOUDKIT_ENVIRONMENT:-Development}" \
        --identity "${CODESIGN_IDENTITY:-}" --output-directory .build/cloudkit-macos \
        > "$CLOUDKIT_SETTINGS"
    CODESIGN_IDENTITY="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["identity"])' "$CLOUDKIT_SETTINGS")"
    SIGN_APP=1
    SWIFT_BUILD_ARGS+=(-Xswiftc -DSAVAGE_CLOUDKIT_ENABLED)
fi
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-Developer ID Application: Daniel Mueller ($APPLE_TEAM_ID)}"

echo "=== Building Savage Mod Player App in Release Mode ==="
swift build "${SWIFT_BUILD_ARGS[@]}"
SWIFT_RELEASE_DIR="$(swift build "${SWIFT_BUILD_ARGS[@]}" --show-bin-path)"
APP_VERSION="$(cat VERSION)"
# Build-/Release-Datum (ISO 8601) — wird in die Info.plist geschrieben und im
# Fenstertitel angezeigt ("Datum dieser Version").
BUILD_DATE="$(date +%Y-%m-%d)"

echo "=== Creating macOS App Bundle structure ==="
APP_DIR="Savage Mod Player.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

# Recreate the folders
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"

# Copy release binary
cp "$SWIFT_RELEASE_DIR/SavageModPlayerApp" "$MACOS_DIR/"
# SwiftUI-Menüs und die gemeinsam genutzten Ansichten lesen Localizable aus
# dem Hauptbundle. Beide Sprachen müssen vor dem Signieren eingebettet sein.
for language in de en; do
    ditto "macos/Resources/$language.lproj" "$RESOURCES_DIR/$language.lproj"
done

# SwiftPM linkt Sparkle, bettet es aber nicht in das manuelle App-Bundle ein.
# ditto erhält die Versions-Symlinks und ausführbaren Dateien des Frameworks.
SPARKLE_SOURCE="$(find .build/artifacts/sparkle -type d -name Sparkle.framework -print -quit)"
SPARKLE_LICENSE="$(find .build/artifacts/sparkle -type f -name LICENSE -print -quit)"
[[ -n "$SPARKLE_SOURCE" && -n "$SPARKLE_LICENSE" ]] || {
    echo "ABBRUCH: Sparkle-Framework oder Lizenz fehlt nach dem Build." >&2; exit 1;
}
SPARKLE_FRAMEWORK="$CONTENTS_DIR/Frameworks/Sparkle.framework"
mkdir -p "$CONTENTS_DIR/Frameworks"
ditto "$SPARKLE_SOURCE" "$SPARKLE_FRAMEWORK"
# Nur die Quick-Look-Extension ist sandboxed; die App braucht keine Sparkle-XPC-Dienste.
rm -rf "$SPARKLE_FRAMEWORK/Versions/B/XPCServices" "$SPARKLE_FRAMEWORK/XPCServices"
cp "$SPARKLE_LICENSE" "$RESOURCES_DIR/Sparkle-LICENSE.txt"
install -m 0644 LICENSE "$RESOURCES_DIR/LICENSE"
cmp LICENSE "$RESOURCES_DIR/LICENSE"

# --- Quick-Look-Extension (Appex) bauen -------------------------------------
# SwiftPM kann keine .appex-Bundles erzeugen, deshalb kompiliert swiftc die
# Extension direkt: Core-Quellen + PreviewProvider werden zu EINEM Modul
# gebaut (darum kein "import SavageModPlayerCore" im Provider).
# Der Einstiegspunkt einer NSExtension ist _NSExtensionMain (statt main).
echo "=== Building Quick Look Extension ==="
QL_NAME="SavageModPlayerQuickLook"
QL_APPEX="$CONTENTS_DIR/PlugIns/$QL_NAME.appex"
QL_MACOS_DIR="$QL_APPEX/Contents/MacOS"
mkdir -p "$QL_MACOS_DIR"
for language in de en; do
    ditto "quicklook/Resources/$language.lproj" "$QL_APPEX/Contents/Resources/$language.lproj"
done

ARCH="$(uname -m)"
QL_ATOMICS_OBJECT=".build/CSavageAtomics-quicklook.o"
xcrun clang -O2 -std=c11 \
    -target "$ARCH-apple-macos13.0" \
    -I Sources/CSavageAtomics/include \
    -c Sources/CSavageAtomics/CSavageAtomics.c \
    -o "$QL_ATOMICS_OBJECT"
swiftc -O -parse-as-library \
    -module-name "$QL_NAME" \
    -target "$ARCH-apple-macos13.0" \
    -application-extension \
    -I Sources/CSavageAtomics/include \
    Sources/SavageModPlayerCore/PreviewCacheIdentity.swift \
    Sources/SavageModPlayerCore/PresentationLanguage.swift \
    Sources/SavageModPlayerCore/Parser/*.swift \
    Sources/SavageModPlayerCore/DSP/*.swift \
    quicklook/PreviewProvider.swift \
    "$QL_ATOMICS_OBJECT" \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$QL_MACOS_DIR/$QL_NAME"

cat <<EOF > "$QL_APPEX/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <!-- Standard-Keys, die Xcode fuer Appexes immer setzt — ExtensionFoundation
         reagiert auf fehlende Werte teils mit NSException (nil-Insert). -->
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>Savage Mod Player Quick Look</string>
    <key>CFBundleExecutable</key>
    <string>$QL_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>com.viben.SavageModPlayer.QuickLook</string>
    <key>CFBundleName</key>
    <string>$QL_NAME</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$APP_VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLIsDataBasedPreview</key>
            <true/>
            <key>QLSupportedContentTypes</key>
            <array>
                <string>com.viben.savage-modplayer.mod</string>
                <string>com.viben.savage-modplayer.s3m</string>
                <string>com.viben.savage-modplayer.xm</string>
                <string>com.viben.savage-modplayer.it</string>
                <!-- Ist VLC (o.ae.) installiert, gewinnen dessen EXPORTIERTE
                     UTIs gegen unsere importierten — .mod ist dann
                     org.videolan.mod. Diese UTIs zusaetzlich claimen, damit
                     die Preview auch auf solchen Systemen funktioniert. -->
                <string>org.videolan.mod</string>
                <string>org.videolan.s3m</string>
                <string>org.videolan.xm</string>
                <!-- Auf dem Testsystem per mdls als tatsaechlicher VLC-UTI
                     fuer .it verifiziert (2026-07-11). -->
                <string>org.videolan.it</string>
            </array>
        </dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.quicklook.preview</string>
        <key>NSExtensionPrincipalClass</key>
        <string>$QL_NAME.PreviewProvider</string>
    </dict>
</dict>
</plist>
EOF

# Compile and copy AppIcon.icns if AppIcon.png exists
if [ -f "src/AppIcon.png" ]; then
    echo "=== Compiling AppIcon.icns ==="
    mkdir -p AppIcon.iconset
    sips -s format png -z 16 16     src/AppIcon.png --out AppIcon.iconset/icon_16x16.png
    sips -s format png -z 32 32     src/AppIcon.png --out AppIcon.iconset/icon_16x16@2x.png
    sips -s format png -z 32 32     src/AppIcon.png --out AppIcon.iconset/icon_32x32.png
    sips -s format png -z 64 64     src/AppIcon.png --out AppIcon.iconset/icon_32x32@2x.png
    sips -s format png -z 128 128   src/AppIcon.png --out AppIcon.iconset/icon_128x128.png
    sips -s format png -z 256 256   src/AppIcon.png --out AppIcon.iconset/icon_128x128@2x.png
    sips -s format png -z 256 256   src/AppIcon.png --out AppIcon.iconset/icon_256x256.png
    sips -s format png -z 512 512   src/AppIcon.png --out AppIcon.iconset/icon_256x256@2x.png
    sips -s format png -z 512 512   src/AppIcon.png --out AppIcon.iconset/icon_512x512.png
    sips -s format png -z 1024 1024 src/AppIcon.png --out AppIcon.iconset/icon_512x512@2x.png
    iconutil -c icns AppIcon.iconset
    cp AppIcon.icns "$RESOURCES_DIR/"
    rm -rf AppIcon.iconset AppIcon.icns
fi

# Create Info.plist
cat <<EOF > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>SavageModPlayerApp</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.viben.SavageModPlayer</string>
    <key>CFBundleName</key>
    <string>Savage Mod Player</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$APP_VERSION</string>
    <!-- Eigener Key: Datum dieses Builds; im Fenstertitel angezeigt. -->
    <key>BuildDate</key>
    <string>$BUILD_DATE</string>
    <key>SUFeedURL</key>
    <string>https://danielmuellerir.github.io/savage_modplayer/appcast.xml</string>
    <key>SUPublicEDKey</key>
    <string>pYGH1qrZjUlXWcvLdYfyNgV9d8khfUUgh8JEpSbejO4=</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <key>SUAutomaticallyUpdate</key>
    <false/>
    <key>SUAllowsAutomaticUpdates</key>
    <false/>
    <key>SUEnableSystemProfiling</key>
    <false/>
    <key>SUVerifyUpdateBeforeExtraction</key>
    <true/>
    <key>SURequireSignedFeed</key>
    <true/>
    <!-- Erscheint unten im nativen "Über"-Panel -->
    <key>NSHumanReadableCopyright</key>
    <string>© 2026 Daniel Müller</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Savage Mod Player Collection</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>LSItemContentTypes</key><array><string>com.viben.savage-modplayer.collection</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Tracker Module</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.viben.savage-modplayer.mod</string>
                <string>com.viben.savage-modplayer.s3m</string>
                <string>com.viben.savage-modplayer.xm</string>
                <string>com.viben.savage-modplayer.it</string>
            </array>
        </dict>
    </array>
    <!-- Sammlungsdateien oeffnen die Importvorschau. -->
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>com.viben.savage-modplayer.collection</string>
            <key>UTTypeDescription</key><string>Savage Mod Player Collection</string>
            <key>UTTypeConformsTo</key><array><string>public.json</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>savagecollection</string></array></dict>
        </dict>
    </array>
    <!-- Tracker-UTIs ordnen die Quick-Look-Extension den Dateitypen zu. -->
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.viben.savage-modplayer.mod</string>
            <key>UTTypeDescription</key>
            <string>Amiga Tracker Module</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>mod</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.viben.savage-modplayer.s3m</string>
            <key>UTTypeDescription</key>
            <string>ScreamTracker 3 Module</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>s3m</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.viben.savage-modplayer.xm</string>
            <key>UTTypeDescription</key>
            <string>FastTracker II Module</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>xm</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.viben.savage-modplayer.it</string>
            <key>UTTypeDescription</key>
            <string>Impulse Tracker Module</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>it</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
EOF

QL_ENTITLEMENTS="quicklook/SavageModPlayerQuickLook.entitlements"
APP_SIGN_ARGS=(--force --options runtime --timestamp --sign "$CODESIGN_IDENTITY")
if [[ -n "$CLOUDKIT_SETTINGS" ]]; then
    cp "$SAVAGE_CLOUDKIT_PROFILE" "$CONTENTS_DIR/embedded.provisionprofile"
    python3 - "$CONTENTS_DIR/Info.plist" "$CLOUDKIT_SETTINGS" <<'PY'
import json, plistlib, sys
with open(sys.argv[2]) as handle:
    settings = json.load(handle)
with open(sys.argv[1], 'rb') as handle:
    info = plistlib.load(handle)
info['CollectionSyncContainerIdentifier'] = settings['containerIdentifier']
info['CollectionSyncContainerEnvironment'] = settings['environment']
with open(sys.argv[1], 'wb') as handle:
    plistlib.dump(info, handle)
PY
    CLOUDKIT_ENTITLEMENTS="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["entitlementsPath"])' "$CLOUDKIT_SETTINGS")"
    APP_SIGN_ARGS+=(--entitlements "$CLOUDKIT_ENTITLEMENTS")
fi

# Debug-Symbole entfernen, BEVOR signiert wird (strip macht eine vorhandene
# Signatur ungueltig). `swift build -c release` legt eine Debug-Map in jede
# Binaerdatei: fuer jede uebersetzte Quelldatei einen Eintrag mit dem vollen
# Pfad ihrer .o-Datei auf DIESEM Mac. Die App braucht das nicht, es verraet nur
# Benutzernamen und Projektaufbau (gefunden am 2026-08-04). `strip -S` nimmt
# genau diese Debug-Symbole und laesst die normale Symboltabelle stehen, damit
# Absturzberichte lesbar bleiben. Xcode tut das bei Release-Builds von sich aus
# (STRIP_STYLE=debugging), SwiftPM nicht.
#
# Die Schleife erfasst auch den Quick-Look-Appex unter Contents/PlugIns.
echo "=== Debug-Symbole entfernen ==="
while IFS= read -r macho; do
    case "$(file -b "$macho")" in
        Mach-O*) strip -S "$macho" ;;
    esac
done < <(find "$APP_DIR" -path "$CONTENTS_DIR/Frameworks" -prune -o -type f \( -name '*.dylib' -o -name '*.so' -o -perm +111 \) -print)

sign_sparkle() {
    local target
    # Jede Signaturgrenze von innen nach außen; --deep würde Metadaten verlieren.
    for target in \
        "$SPARKLE_FRAMEWORK/Versions/B/Autoupdate" \
        "$SPARKLE_FRAMEWORK/Versions/B/Updater.app" \
        "$SPARKLE_FRAMEWORK"
    do
        codesign --force "$@" "$target"
    done
}

if [[ "$SIGN_APP" != "0" ]]; then
    echo "=== Checking code signing identity ==="
    if security find-identity -v -p codesigning | grep -Fq "$CODESIGN_IDENTITY"; then
        echo "=== Signing App Bundle ==="
        sign_sparkle --options runtime --timestamp --sign "$CODESIGN_IDENTITY"
        # Reihenfolge wichtig: erst die Extension MIT ihren Sandbox-
        # Entitlements, dann die App OHNE --deep. Ein --deep auf der App
        # wuerde den Appex neu signieren und dabei dessen Entitlements
        # verwerfen — Quick Look laedt unsandboxte Extensions nicht.
        # Hardened Runtime ist Pflicht fuer spaetere Notarisierung.
        codesign --force --options runtime --timestamp \
            --entitlements "$QL_ENTITLEMENTS" \
            --sign "$CODESIGN_IDENTITY" "$APP_DIR/Contents/PlugIns/SavageModPlayerQuickLook.appex"
        codesign "${APP_SIGN_ARGS[@]}" "$APP_DIR"
        codesign --verify --deep --strict --verbose=2 "$APP_DIR"
    elif [[ "$SIGN_APP" == "1" || "${REQUIRE_CODESIGN:-0}" == "1" ]]; then
        echo "ABBRUCH: Codesign-Identity nicht gefunden: $CODESIGN_IDENTITY" >&2
        echo "Tipp: SIGN_APP=0 bash build_app.sh baut lokal ohne Signatur." >&2
        exit 1
    else
        echo "WARNUNG: Codesign-Identity nicht sichtbar. App wird nur ad-hoc signiert."
        echo "Tipp: REQUIRE_CODESIGN=1 bash build_app.sh erzwingt Signatur fuer Releases."
        # Ad-hoc-Signatur reicht lokal, damit Quick Look den sandboxten Appex
        # laedt (ganz unsigniert wird die Extension ignoriert).
        sign_sparkle --sign -
        codesign --force --entitlements "$QL_ENTITLEMENTS" --sign - \
            "$APP_DIR/Contents/PlugIns/SavageModPlayerQuickLook.appex"
        codesign --force --sign - "$APP_DIR"
    fi
fi

echo "=== App Bundle Created Successfully: $APP_DIR ==="
echo "You can now double-click '$APP_DIR' in Finder to launch the player!"
# Maschinenlesbare Schlusszeile: Aufrufer (./build.sh, Agenten, CI) lesen den
# Ergebnispfad aus der letzten Zeile statt aus dem Log.
echo "BUILD OK: $PWD/$APP_DIR"
