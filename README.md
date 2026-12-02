# GuevenPlayer für iOS und Apple tvOS

Native SwiftUI/AVFoundation-Umsetzung von GuevenPlayer für iPhone, iPad und Apple TV.

## Enthaltene Targets

- `GuevenPlayer` – iOS 17+ für iPhone und iPad
- `GuevenPlayerTV` – tvOS 17+ für Apple TV
- Gemeinsame Models, Parser, Networking, Persistenz, Player- und ViewModel-Logik in `Sources/`
- Plattformspezifische Abgrenzung über `#if os(iOS)` / `#if os(tvOS)`

## Kernfunktionen

- Xtream-Codes- und M3U-Zugänge mit mehreren Playlists und Schnellwechsel
- Live-TV, Kategorien, Länderfilter, EPG und TV-Guide
- Catch-up für Xtream- und gängige M3U-Formate (`append`, `shift`, `flussonic`, Template-Platzhalter)
- Filme, Serien, Episoden, Fortschritt, Weiterschauen und automatische nächste Folge
- Intro überspringen, Sleep-Timer, Bild-im-Bild auf iOS, System- oder Custom-Player
- Quick-Zap-Panel und Live-Mosaik mit bis zu vier Streams
- Wiedergabe-Wächter mit Reconnect, Qualitäts-/Quellen-Failover, Freeze-Erkennung und Recovery-Memory
- Tonspur- und Untertitel-Auswahl mit Gedächtnis je Inhalt
- Favoriten, Aufnahmen, Erinnerungen, PIN/Kindersicherung und App-Sperre
- Sport-Übersicht mit Ligenauswahl und Sender-Matching
- TMDB-Anreicherung, verschlüsselte Backups, Keychain für Zugangsdaten/API-Schlüssel
- Multi-Account-Ansicht über „Alle Zugänge gemeinsam anzeigen“

## tvOS

- eigenes tvOS-Target mit gemeinsamem SwiftUI-Code
- 10-Foot-UI mit großen Karten und klaren Fokuszuständen
- Siri-Remote/D-Pad-Navigation, eigene schmale obere Tab-Leiste (Fokus startet auf dem gewählten Tab) und Menu-Behandlung im Player
- keine unverfügbaren iOS-APIs im tvOS-Build; Backup-Sharing und Mikrofon-Sprachsuche sind iOS-spezifisch entkoppelt

## Bauen

Xcode 26+ und XcodeGen werden benötigt.

```bash
xcodegen generate
xcodebuild -project GuevenPlayer.xcodeproj -target GuevenPlayer -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
xcodebuild -project GuevenPlayer.xcodeproj -target GuevenPlayerTV -configuration Release -sdk appletvos CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

Die finalen unsignierten IPA-Dateien liegen nach dem Release-Build im Verzeichnis `Artifacts/`. Sie sind bewusst nicht signiert und müssen vor der Installation mit einem eigenen Zertifikat bzw. Sideloading-Werkzeug signiert werden.

## Plattformbedingte Grenzen

WireGuard/per-App-VPN, externe Player-Engines, dauerhafte Hintergrundaufzeichnung und Android-spezifische Launcher-/Codec-Integrationen sind auf iOS/tvOS nicht 1:1 verfügbar. Die Apple-Version nutzt stattdessen AVFoundation, System-PiP, Keychain, Swift Concurrency und plattformkonforme Aufnahme-/Recovery-Mechanismen.

## Download per QR-Code

Mit dem Handy scannen – lädt immer die neueste IPA (unsigniert, per Sideloading installieren).

| tvOS (AVPlayer) | tvOS (VLC) |
| --- | --- |
| ![tvOS](docs/qr/tvos.png) | ![tvOS VLC](docs/qr/tvos-vlc.png) |

- https://github.com/mgueventuerk-sudo/GuevenPlayer-iOS-und-Apple-tvOS/releases/latest/download/GuevenPlayer-tvOS-unsigned.ipa
- https://github.com/mgueventuerk-sudo/GuevenPlayer-iOS-und-Apple-tvOS/releases/latest/download/GuevenPlayer-tvOS-VLC-unsigned.ipa
