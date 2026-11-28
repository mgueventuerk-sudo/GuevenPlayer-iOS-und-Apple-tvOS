# Finale Verifikation – 28. November 2026

## Ergebnis

Der aktuelle Stand wurde für iOS und tvOS gebaut und einer erweiterten Simulator-Endabnahme unterzogen. Es wurden keine reproduzierbaren P0-/P1-Fehler mehr gefunden.

## Automatisierte Prüfung

- `xcodebuild analyze`: bestanden, ohne Analyzer-Fehler
- Unit-Tests: **43/43 bestanden**
- iPhone-UI-Tests: **7/7 bestanden**
- iOS Release arm64: erfolgreich ohne Codesigning gebaut
- tvOS Release arm64: erfolgreich ohne Codesigning gebaut

## Große Playlists

- Synthetischer Stresstest mit **150.000 Playlist-Einträgen** bestanden:
  - 75.000 Live-TV-Einträge
  - 37.500 Filme
  - 300 Serien
  - 37.500 Episoden
- Import abgeschlossen ohne Absturz.
- Live-TV und Guide ließen sich öffnen.
- Kritischer Footprint nach Guide: ca. **205 MB** statt früher über 1,5 GB.
- Umsetzung: Streaming-Parser, weniger Zwischen-Duplikate, Hintergrundpersistenz, lineare Gruppenaggregation und paginierte Anzeige.

## Hardware-Hotfix tvOS – 28. November

Zusätzlich behoben und im Apple-TV-4K-Simulator zustandsgeprüft:

- Kein schwarzer leerer Startbildschirm mehr bei großer gespeicherter Mediathek; asynchrones Laden zeigt einen klaren Ladezustand.
- tvOS konfiguriert die `AVAudioSession` nicht mehr mit iOS-spezifischen Parametern; der gemeldete `OSStatus -50`-Pfad ist entfernt.
- Live-TV, Filme und Serien nutzen die Bildschirmbreite flexibler; Kopfbereiche in Einstellungen/Zugangsdetails sind kompakter.
- Sichtbare Sender-, Film-, Serien- und Kategorienlisten werden im Hintergrund vorberechnet und gecacht.
- Filterung in Live-TV, Filmen und Serien läuft asynchron statt bei jeder Fokusbewegung erneut auf dem Main-Thread.
- Kategorien-Sidebars verwenden lazy Rendering.
- Plus/Minus-Stepper sind auf tvOS separat fokussierbar; Simulatornachweis: Werte wurden sichtbar erhöht und verringert.
- Länderfilter verwendet große Flaggenkarten; Zustandswechsel `Sichtbar`/`Ausgeblendet` wurde angeklickt und sichtbar bestätigt.
- Mehr-Menü ist ein tvOS-Karten-Dashboard ohne zerrissene Titel.
- Zugangsaktionen sind ohne Fokus lesbar; das Ellipsis-Menü ist sichtbar und öffnet `Aktualisieren`/`Löschen`.
- Zusätzlicher automatisierter 150.000-Einträge-Aggregationstest bestanden.

## Endabnahme Kernbereiche

Bestanden im Simulator:

- Start, Bibliotheksstatistik und Weiterschauen
- Live-TV mit Gruppen links und kompakter Senderliste
- Kleine Live-Vorschau oben rechts
- Vorschau → Vollbild ohne neue HTTP-Anfrage im Testserverlog
- Filmwiedergabe mit lokaler Demo-MP4
- Pause/Resume auf iPhone und tvOS mit korrektem Symbol und stehender/laufender Position
- Guide und Tageswechsel
- Filme, Serien, Suche und Favoriten
- Sport-Empty-State
- Aufnahmen-Empty-State und Rücknavigation
- Kategorienverwaltung
- Guide ausblenden/einblenden mit Persistenz über Neustart
- Länderfilter in Live-TV, Filmen und Serien in der 150k-Testdatenlage

## Dokumentierte Einschränkungen

- Physische Siri-Remote-/Hardware-HLS-Feinabnahme bleibt eine Restprüfung auf echtem Apple TV.
- Die hardwarenahe Play/Pause-Remote-Taste konnte im Simulator nicht vollständig von Select auf der fokussierten Taste isoliert werden.
- Backup ist auf tvOS bewusst ausgeblendet, weil tvOS keine iOS-Datei-/Teilen-Picker bereitstellt; auf iPhone/iPad ist die Sicherung vorhanden und kryptographisch per Unit-Test geprüft.
- Xtream-Import mit echten Zugangsdaten konnte ohne produktive Zugangsdaten nicht live geprüft werden; Parser und Stream-URL-Auflösung sind unit-getestet.
- Die Mediathek wird persistent auf Disk gespeichert, aber aktuell noch als Arbeitsliste im RAM vorgehalten. Die Stabilität bei 150k Einträgen wird durch Streaming-Import und lazy/paginierte Darstellung erreicht; eine vollständige SQLite-/Datenbank-Mediathek ist nicht Teil dieses Stands.

## Build-Artefakte

- `Artifacts/GuevenPlayer-iOS-unsigned.ipa`
  - SHA-256: `609031087d3c8c802efda0229d7355b3af5d523afb30f3a696cad7ff22467c38`
- `Artifacts/GuevenPlayer-tvOS-unsigned.ipa`
  - SHA-256: `a427401ae0a4659514dced26ff941685d973890da7cc5a19b0b8ef4614f25de0`
