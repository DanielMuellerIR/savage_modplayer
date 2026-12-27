# Windows-Pakete für Savage Mod Player

Der Paketbau verwendet die Releaseprogramme von Qt/MSVC und Swift für Windows
11 x64. Die Produktversion kommt aus [VERSION](../VERSION). Setup und Update-ZIP
verwenden dieselben Dateien für `versions/<Version>`.

## Voraussetzungen und Bau

Getestet mit Windows 11 x64, Visual Studio 2022 C++ Build Tools, Windows SDK,
Swift 6.4.4, PowerShell 7, CMake, Ninja und Qt 6.8.3 MSVC 2022 x64. Qt benötigt
Quick, Quick Controls, Widgets, Network, Multimedia und LinguistTools. Der
Windows- und der Linux-Desktop verwenden [dieselbe Oberfläche](../linux/gui).
Der Windows-Bau erzeugt kein zweites QML-Projekt.

Das Abhängigkeitspräfix enthält unter `include`, `lib` und `bin` die passenden
MSVC-x64-Header, Importbibliotheken und DLLs für zlib, libarchive mit 7z/LZMA
und OpenSSL 3 Crypto. Für den geprüften Bau wurden zlib 1.4, xz 5.8.5,
libarchive 3.8.12 und OpenSSL 3.5.10 verwendet. Swift und seine Laufzeit
müssen im Suchpfad liegen.

```powershell
$qt = 'C:\Qt\6.8.3\msvc2022_64'
$deps = 'C:\Build\dependencies'
.\windows\build.ps1 -QtRoot $qt -Dependencies $deps
$swiftProducts = "$PWD\.build\x86_64-unknown-windows-msvc\release"
$guiExe = "$PWD\.build\windows-release\gui\savage-mod-player.exe"
$launchers = "$PWD\.build\windows-release\update"
$qtBin = "$qt\bin"
```

Der Bau ruft die Swift-Paketverwaltung mit dem x64-Ziel und dem nativen
Buildsystem auf, initialisiert die MSVC-Umgebung und prüft Prozessverwaltung
und Updateprotokoll mit CTest. Mit `-Configuration Debug` entstehen
Debugprogramme für die Fehlersuche. Für Ton, Lastmessung und Verteilung
immer Release verwenden.

Die Wiedergabe verwendet WASAPI im gemeinsamen Modus. Medientasten und
Positionsänderungen laufen über die Windows-Mediensteuerung. Explorer und
weitere Programmstarts übergeben Dateien an die laufende Instanz desselben
Profils. Der eigene ZIP-Leser nutzt zlib. Für 7z liest libarchive aus
einem geprüften Dateihandle. Die App legt selbst fest, welche Dateien sie
wohin schreibt. Der Videoexport verwendet `ffmpeg.exe` aus dem Programmordner
mit `libopenh264` und `pcm_f32le`. Die Vorschau benötigt daneben Qt Multimedia.

### Updatekanal

Ab 1.6.74 verwendet die installierte Version den Windows-Kanal auf GitHub
Pages. Das x64-Setup unterstützt auch Windows 11 ARM64 mit Prism.
Eine Installation der Testversion 1.6.73 zuerst deinstallieren. Das ZIP
aktualisiert sich nicht selbst. Lokale Builds ohne Konfiguration rufen
keinen Feed ab. Für den GitHub-Release den Aufruf von `build.ps1` ersetzen.

```powershell
$feed = 'https://danielmuellerir.github.io/savage_modplayer/windows/stable.json'
$publicKey = 'config/sparkle-public-key.txt'
.\windows\build.ps1 -QtRoot $qt -Dependencies $deps -UpdateFeed $feed `
  -UpdatePublicKey (Get-Content $publicKey -Raw).Trim()
```

Der Windows-Helfer verwendet denselben öffentlichen Ed25519-Schlüssel wie
macOS und Linux. Der private Schlüssel gehört weder in das Projekt noch
in den Paketbau. Ein Schlüsselwechsel braucht eine Übergangsversion des
installierten Helfers.

Die Updateprüfung im Hilfemenü und in den Einstellungen ist manuell oder
automatisch möglich. Die Automatik prüft höchstens einmal täglich. Die
installierte Prüfung verifiziert die Ed25519-Signatur über das Manifest,
bevor sie ein Angebot anzeigt. Erst nach Bestätigung lädt sie das ZIP,
prüft Größe und SHA-256 und entpackt es neben der aktiven Version. Ein
Starttest mit leerem Profil prüft Qt, QML, Schreibzugriff und die Verbindung
zur Engine. Das Update greift beim nächsten Start. Ein sofortiger Neustart
erfordert eine weitere Bestätigung und ist während des Exports gesperrt.

Der Starter erwartet beim ersten Start der neuen Version eine Rückmeldung
nach dem ersten sichtbaren Bild und der Antwort der Engine. Bleibt die
Rückmeldung aus, startet er die vorherige Version und vermerkt den
fehlerhaften Stand. CLI-Aufrufe bleiben bis zur Bestätigung auf der
bisherigen Version. Die Signatur des Feeds ersetzt keine Windows-Signatur
für Setup und Programme.

Ab 1.6.75 unterscheiden Starter und Player zwischen bestätigter Weiterleitung
(82), ungültigen Argumenten (83) und belegter Instanz ohne Bestätigung (84).
In diesen Fällen bleibt der Startversuch für das nächste Mal offen. Bei einem
Schreibfehler am Versionszeiger kann der Starter die vorherige Version öffnen.
Für die Änderungen am Starter ist eine Neuinstallation über Setup erforderlich.

Der Updatehelfer hält während der Installation einschließlich Download
`install.lock`. Die Deinstallation erwirbt dieselbe Sperre vor
`update.lock`. Setup prüft beide Sperrdateien. Unter `update.lock` entfernt
der Helfer verwaiste Staging-Ordner mit passendem Namen und eigener Markierung.

## Paket erstellen

Für den Paketbau werden PowerShell 7, Python 3.11 oder neuer und das Qt-MSVC-Kit mit
`windeployqt.exe` benötigt. Für Setup kommt Inno Setup hinzu. Die Verzeichnisse
im Beispiel enthalten die Ausgaben des jeweiligen Release-Baus oder ausdrücklich
zur Anwendungsverteilung freigegebene Laufzeitdateien.

```powershell
.\windows\package.ps1 `
  -GuiExecutable $guiExe `
  -SwiftProductsDirectory $swiftProducts `
  -QtBinDirectory $qtBin `
  -RuntimeDirectory @($swiftRuntime, $vcRuntime, $additionalRuntime) `
  -NoticesDirectory $notices `
  -FfmpegDirectory $ffmpeg `
  -LauncherDirectory $launchers `
  -LauncherRuntimeDirectory $launcherRuntime `
  -InnoCompiler $iscc
```

- `$swiftProducts` enthält `savage-desktop-engine.exe` und `savage-cli.exe`.
  Der Paketbau prüft die eingebettete Version beider Programme und die
  Produktionskennzeichnung beider Starter und des Updatehelfers. Die gemeinsame
  Datei `Tests/windows_package_paths.tsv` belegt erlaubte und abgelehnte
  Archivpfade sowie die engeren Vorgaben des Paketbaus.
  Die Swift-Laufzeit umfasst die zum Bau passenden Swift-, Foundation- und
  gegebenenfalls ICU-DLLs. Die DLL-Verzeichnisse sind flach. `$vcRuntime`
  enthält x64-Dateien aus der ausdrücklich weitergabefähigen MSVC-Laufzeit.
  Das zusätzliche Verzeichnis enthält archive.dll, liblzma.dll und libz.dll.
  Bei einer Swift-Laufzeit mit integrierten MSVC-DLLs diese nur einmal übernehmen. Gleichnamige Dateien führen zu einem
  Fehler. Bei statischer Einbindung entfällt das zusätzliche DLL-Verzeichnis.
- `$notices` enthält `Qt-LICENSE.txt` und `MSVC-REDIST.txt` sowie die
  Lizenz- und Herkunftshinweise für die konkreten Laufzeitdateien und Qt-Plugins
  einschließlich mitgelieferter Codecs. Savage- und Swift-Lizenzdateien kommen
  aus dem Repository. Für den Setup-Bau enthält das Verzeichnis zusätzlich
  `OpenSSL-LICENSE.txt`, `libarchive-LICENSE.txt`, `liblzma-LICENSE.txt` und
  `zlib-LICENSE.txt` für die Programmdateien im Installationsordner. Die jeweiligen Lizenzbedingungen bestimmen, welche
  weiteren Hinweise, Quellen oder Angebote dem konkreten Build beiliegen.
- `$launchers` enthält `savage-launcher.exe`, die CLI-Weiterleitung
  `savage-cli.exe` und `savage-update.exe`. In `$launcherRuntime` liegen die
  weitergabefähigen x64-DLLs für diese drei Programme. Dazu gehören
  `libcrypto-3-x64.dll`, `archive.dll`, `liblzma.dll`, `libz.dll` und die
  benötigten MSVC-Laufzeitdateien. Setup installiert sie neben den drei
  Programmen. Die DLLs für die versionierten Programme liegen in separaten
  Eingabeverzeichnissen. Ohne die drei Setup-Argumente entstehen das
  ausgepackte Bundle und das Update-ZIP.
- Optional übernimmt `-FfmpegDirectory` die x64-Datei `ffmpeg.exe`, benötigte
  DLLs aus demselben Verzeichnis und Hinweise aus dessen Unterverzeichnis
  `licenses`. Der konkrete FFmpeg-Build bestimmt die Weitergabebedingungen und
  die verfügbaren Encoder. Die Multimedia-Plugins für die Qt-Vorschau bleiben
  Teil des Qt-Pakets. 7z-Archive liest die Engine direkt mit libarchive.

Unter `build/windows-release/<Version>/` liegen das Verzeichnis `bundle`,
`savage-mod-player-<Version>-windows-x64.zip` und gegebenenfalls das
gleichnamige `-setup.exe`. `-OutputDirectory` wählt das übergeordnete
Ausgabeverzeichnis. Ein vorhandener Versionsordner wird geschützt. Das Skript
prüft zusätzlich die Architektur der PE-Dateien, die benötigte Grundstruktur des
ZIPs und die ZIP-Prüfsummen der entpackten Dateien.

## Setup und Pakettest

Setup legt im Benutzerkonto einen Startmenüeintrag und unter »Öffnen mit« einen
Eintrag für MOD, S3M, XM und IT an. Es installiert unter
`%LOCALAPPDATA%\Programs\SavageModPlayer`. CLI-Aufrufe sind dort über
`savage-cli.exe` verfügbar. Nutzerdaten liegen getrennt unter
`%LOCALAPPDATA%\SavageModPlayer`.

Vor dem ersten Kopieren prüft Setup die entpackte App samt Engine in
einem [temporären Ordner](https://jrsoftware.org/inno-setup/documentation/topic_isxfunc_extracttemporaryfiles.htm). Der anfängliche Versionszeiger gehört zur
Installation und wird bei einem Installationsfehler mit zurückgenommen. Eine bestehende Installation erhält neue Versionen über
den Update-Helfer. Für einen Austausch des stabilen Launchers per Setup ist
zuerst die vorhandene Installation zu deinstallieren. Die Deinstallation löscht
die von Setup verwalteten Dateien und den aktiven Versionszeiger. Nachgeladene
Versionsverzeichnisse und Benutzerdaten bleiben erhalten. Trifft eine
Neuinstallation auf denselben, vom Updatehelfer markierten Versionsordner,
verschiebt Setup ihn nach `versions/<Version>.previous-1` oder zur nächsten
freien Nummer. Unbekannte Zielordner werden nicht überschrieben.

Auf einem Windows-11-x64-Profil ohne Entwicklerwerkzeuge kann der ausgepackte
Stand ohne Installation geprüft werden.

```powershell
.\Tests\windows_package_smoke.ps1 -BundleDirectory $bundle
```

Der Test startet die CLI-Hilfe und die GUI-Selbstprüfung mit isoliertem Profil
und System-PATH. Der Integrationstest für Setup benötigt ein separates, frisches
Testkonto auf Windows 11 x64. Er verlangt dessen von `whoami` ausgegebenen
Namen als ausdrückliche Bestätigung und läuft ohne Administratorrechte.

```powershell
python Tests/windows_installer_integration.py $installer `
  --confirm-disposable-profile 'TEST-PC\savage-installer-test'
```

Der Test prüft die aktive Version, den Startmenüeintrag, die HKCU-Einträge für
»Öffnen mit«, die CLI-Weiterleitung und den GUI-Start über den installierten
Starter. Die Deinstallation muss eigene Dateien und Registrierungen entfernen.
Der Test prüft außerdem, dass Standardzuordnungen und fremde Dateien im
Installations- und Datenordner erhalten bleiben. Explorer-Bedienung, Audio und
Versionswechsel werden separat geprüft.

## Update-Manifest

Der Generator verwendet ausschließlich das geprüfte Windows-ZIP. Die URL folgt
dem stabilen GitHub-Releasepfad. `--notes` und `--notes-de` lesen kurze
UTF-8-Hinweise mit jeweils höchstens 8192 Bytes. Für die spätere Prüfung müssen ZIP, Version und Hinweise aus
demselben Release stammen.

```powershell
python windows/update-manifest.py $archive $manifest --notes $releaseNotes
python windows/update-manifest.py $archive $manifest --notes $releaseNotes `
  --verify --public-key $publicKey
```

Die Datei `stable.json.sig` liegt neben `stable.json`. Sie enthält die
Base64-kodierte Ed25519-Signatur über die unveränderten Manifestbytes. Der
öffentliche Projektschlüssel ist in Base64 aus den 32 Rohbytes kodiert. Der
Generator signiert und veröffentlicht keine Datei. Die Verifikation benötigt
OpenSSL 3 oder eine neuere kompatible Version auf dem Baurechner.

Für lokale Updateproben erhält der mit `SAVAGE_WINDOWS_UPDATE_TESTING=ON`
gebaute Helfer einen Fixture-Ordner mit `stable.json`, `stable.json.sig` und
dem unveränderten ZIP unter dem Namen `package.zip`. Er verwendet denselben
Manifest- und Paketvertrag wie ein Netzabruf.

```powershell
& $updateHelper --fixtures $fixtures --action check --bundle $installedVersion
```

Für die Installation benötigt `--action install` das erhaltene `offer`-Objekt
als einzelne UTF-8-JSON-Zeile auf stdin. Die Teststeuerung hält diesen Kanal
während des Downloads offen, damit ein Abbruch erkennbar bleibt.

Die automatisierten Format- und Signaturtests laufen mit
`python3 Tests/windows_package_tests.py`. Der [Pages-Workflow](../.github/workflows/publish-appcast.yml)
wählt unabhängig je Plattform das höchste vollständige stabile Release.
Für Windows müssen Setup und ZIP derselben Version vorliegen. Vor der
gemeinsamen Bereitstellung prüft der Workflow die Signatur und rekonstruiert
das Manifest aus dem geprüften ZIP und den Release-Hinweisen. Ein fehlender
Plattformstand stoppt das Deployment. Das bestehende Angebot bleibt erhalten.

## Regressionen unter Windows

In einer x64-Entwicklerkonsole mit den oben gesetzten Pfaden und der Swift-
Laufzeit im Suchpfad ausführen. Die Schnelltests der CLI verwenden
synthetische Eingaben. Die Desktoptests brauchen Python und den gebauten
Worker. Für den MOV-Test zusätzlich `ffprobe` in den Suchpfad aufnehmen.

```powershell
$env:PATH = "$deps/bin;$qt/bin;$env:PATH"
swift test --build-system native -c release --triple x86_64-unknown-windows-msvc `
  -Xcc "-I$deps/include" -Xcxx "-I$deps/include" -Xlinker "-L$deps/lib"
python Tests/cli_stream_tests.py "$swiftProducts/savage-cli.exe"
$env:SAVAGE_DESKTOP_ENGINE = "$swiftProducts/savage-desktop-engine.exe"
$env:QT_QPA_PLATFORM = 'offscreen'
$env:QT_QUICK_BACKEND = 'software'
python Tests/desktop_engine_tests.py
$env:SAVAGE_VIDEO_RENDERER = "$bundle/savage-mod-player.exe"
python Tests/desktop_engine_tests.py DesktopEngineTests.test_video_ends_at_the_exact_audio_sample
$env:SAVAGE_VIDEO_RENDERER = $guiExe
python Tests/desktop_engine_tests.py DesktopEngineTests.test_missing_ffmpeg_reports_the_cause_and_preserves_destination
```

Der Negativtest kopiert den Renderer in einen eigenen Ordner ohne
`ffmpeg.exe`. Die benötigten DLLs bleiben erreichbar.
Die auslieferbare Version sucht den Encoder ausschließlich neben der App.
Nach Swift-Neubauten vor der Paketierung nochmals `build.ps1` ausführen,
damit die Win32-Manifeste eingebettet sind.

Die lokale Updateprüfung braucht einen **separaten** Bau mit öffentlichem
Testschlüssel. Nur das unveränderte ZIP aus dem normalen Bau übergeben.
Die Testprogramme dürfen nicht ins Setup gelangen.

```powershell
$testBuild = '.build/windows-update-tests'
cmake -S windows/update -B $testBuild -G Ninja -DCMAKE_CXX_COMPILER=cl `
  -DCMAKE_BUILD_TYPE=Release "-DCMAKE_PREFIX_PATH=$deps" "-DOPENSSL_ROOT_DIR=$deps" `
  -DBUILD_TESTING=ON -DSAVAGE_WINDOWS_UPDATE_TESTING=ON
cmake --build $testBuild
$env:SAVAGE_TEST_WINDOWS_PACKAGE = (Resolve-Path $archive).Path
ctest --test-dir $testBuild --output-on-failure --timeout 270
```

Der Integrationstest baut lokale Angebote für das Prüfprogramm auf. Er
prüft die Signatur, den Schutz vor älteren Versionen, die Paketprüfung,
Startbestätigung und Rückfall. Ohne `SAVAGE_TEST_WINDOWS_PACKAGE` fehlt
die zusätzliche Prüfung mit der echten App.

## Dateien für GitHub

Für das öffentliche Setup bei `package.ps1` zusätzlich `-GitHubRelease`
angeben. Dabei müssen die Produktionsadresse und der Projektschlüssel im
gebauten Updatehelfer enthalten sein. [Herkunft und Lizenzen](THIRD-PARTY.txt)
als `versions.txt` neben den Lizenzdateien im Eingabeverzeichnis bereitstellen.
Die Qt-Bibliotheken bleiben austauschbar. Das Programm verwendet den
D3D-Compiler von Windows 11. Die Quellarchive der eingesetzten Qt-Module
und beider FFmpeg-Versionen samt Konfiguration und Buildskripten gehören
zum separaten Archiv mit der Endung `-windows-x64-sources.zip`.

Für `publish_github.sh --release` die drei Windows-Dateien nach `build/`
kopieren. Für jede Datei dort eine gleichnamige `.sha256` mit dem Dateinamen
ohne Verzeichnis erzeugen. Setup, ZIP und Quellarchiv immer zusammen
veröffentlichen. Für Änderungen an veröffentlichten Dateien eine neue
Versionsnummer verwenden.

[Prüfstand und offene Geräteabnahme](../docs/testing.md#windows-11)
