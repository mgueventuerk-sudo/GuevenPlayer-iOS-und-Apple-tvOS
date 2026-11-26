# GuevenPlayer Apple – Feature-Parity, tvOS-Umsetzung und Abschluss-Review

## Umgesetzte Parität

### Bereits identisch bzw. funktionsgleich
- Xtream-Codes- und M3U-Zugänge mit mehreren Konten, Kategorien, Länderfiltern und Schnellwechsel
- Live-TV, TV-Guide, XMLTV-EPG, Favoriten, Suche, Filme, Serien, Episoden und Weiterschauen
- Aufnahmen, Erinnerungen, Kindersicherung, PIN/App-Sperre und verschlüsselte Backups
- TMDB-Anreicherung, Sport-Übersicht, Themes/Akzente und reduzierte Effekte
- Custom-/System-Player, Untertitel, Sleep-Timer, Fortschritt und automatische nächste Episode

### In dieser Phase ergänzt oder deutlich erweitert
- Eigenes tvOS-Target `GuevenPlayerTV` mit gemeinsamem SwiftUI/AVFoundation-Code
- tvOS-10-Foot-UI, große Karten, deutliche Fokuszustände und Siri-Remote-Navigation
- `#if os(iOS)` / `#if os(tvOS)` für nicht verfügbare APIs wie Speech, Share/Export, Haptics/Orientation und PiP
- Multi-Account-Ansicht „Alle Zugänge gemeinsam anzeigen“
- Kontoverbindungsstatus mit aktiven/maximalen Verbindungen und Ablaufdatum
- Live-Mosaik mit bis zu vier unabhängigen Streams, stummgeschalteten Nebenkacheln und Vollbildübergabe
- Quick-Zap-Panel mit Favoriten und zuletzt gespielten Sendern
- Bild-im-Bild auf iOS über `AVPictureInPictureController`
- Erweiterter Wiedergabe-Wächter: Retry, Freeze-Erkennung, bevorzugte funktionierende Streamvarianten und Eingriffslimits
- Tonspur-/Untertitelwahl über AVFoundation-Media-Selection-Gruppen inklusive Gedächtnis je Inhalt
- Sport-Ligenauswahl, normalisierte Sportgruppen und Sender-Matching für Events
- Catch-up-URL-Erzeugung für Xtream-Timeshift und gängige M3U-Formate (`append`, `shift`, `flussonic`, Template-Platzhalter)
- Catch-up-Playback ist dadurch nicht mehr nur ein generischer Query-Fallback

## Plattformbedingt angepasst bzw. nicht 1:1 möglich
- WireGuard/per-App-VPN benötigt unter iOS/tvOS eine Network-Extension, eigene Entitlements und signierte Distribution; im unsigned IPA nicht vollständig umsetzbar.
- Android-ExoPlayer/Media3-Codecverhalten wird durch native AVFoundation-Pipeline ersetzt.
- Externe Player und freie Dateisystemintegrationen sind auf iOS/tvOS eingeschränkt.
- Dauerhafte Hintergrundaufnahmen entsprechen nicht den iOS/tvOS-Hintergrundregeln; Aufnahmen sind app- und systemkonform implementiert.
- Android-TV-Launcher/WatchNext und Android-spezifische Systemintegrationen haben keine direkte tvOS-Entsprechung im unsigned Build.
- QR-/lokale Netzwerk-Einrichtung, erweiterte OCR-/Sports-Proof-Logik und vollständige FTS-/Paging-Datenbank sind weiterhin nicht vollständig auf Android-Niveau.

## Abschlussprüfung

- iOS Debug Build: erfolgreich, keine projektbezogenen Compilerfehler oder Swift-Warnungen
- tvOS Debug Build: erfolgreich, keine projektbezogenen Compilerfehler oder Swift-Warnungen
- iOS Release Device Build: erfolgreich, unsigned arm64
- tvOS Release Device Build: erfolgreich, unsigned arm64
- `xcodebuild analyze`: erfolgreich
- Unit-/Integrationstests iOS: 27/27 bestanden
- UI-Tests iPhone 17 Simulator: 6/6 bestanden
- UI-Tests iPad Pro 13-inch Simulator: 6/6 bestanden; initialer iPad-Tab-Hierarchie-Befund wurde in den Tests plattformkorrekt behandelt
- UI-/Fokus-Tests tvOS Apple TV 4K 1080p: 3/3 bestanden
- UI-/Fokus-Tests tvOS Apple TV 4K: 3/3 bestanden, inklusive Siri-Remote-Navigation und Guide/Detail-Flows
- Codesignatur geprüft: beide Apps melden `code object is not signed at all`

## Review-Ergebnis

Geänderte und neue Dateien wurden auf Target-Zugehörigkeit, tvOS-Verfügbarkeit, Thread-/MainActor-Nutzung, Player- und Stream-Cleanup, Observer-/Task-Cancellation, optionale Abhängigkeiten und Fokus-Sackgassen geprüft. Die gefundenen Compile-/Kompatibilitätsprobleme wurden behoben. Es sind keine offenen projektbezogenen Analyzer- oder Compilerbefunde bekannt.

## Finale Artefakte

- `Artifacts/GuevenPlayer-iOS-unsigned.ipa`
- `Artifacts/GuevenPlayer-tvOS-unsigned.ipa`

Beide IPA-Dateien sind bewusst unsigniert und müssen vor Installation signiert bzw. per Sideloading-Werkzeug installiert werden.
