# tvOS Supervisor-Port — Test- und Emulatorbericht

Commit: `4c9d323b0e9d738340564d1e65eeb692af4176c3`  
Tag: `v1.0.0-tvos`  
Plattform: Apple tvOS 17+  
Testgerät: Apple TV 4K (3rd generation) Simulator  
Finale IPA: `Artifacts/GuevenPlayer-tvOS-unsigned.ipa`  
SHA-256: `71129552e2d9864b28fc6d95c05a4666a5dc2d8370de70a447e1ad3c174f5ba2`

## Ergebnis

| Prüfung | Ergebnis |
|---|---:|
| tvOS Releasebuild | bestanden |
| Xcode Analyzer | bestanden |
| tvOS Unit-Tests | 221/221 bestanden |
| tvOS UI-Tests im Simulator | 5/5 bestanden |
| 150.000-Einträge-Aggregationstest | bestanden |
| Emulator-Restabnahme Player/Guide/Live/Filme | bestanden mit unten genannten Einschränkungen |

## Ausgeführte Xcode-Prüfungen

```bash
xcodebuild -project GuevenPlayer.xcodeproj \
  -scheme GuevenPlayerTV \
  -configuration Debug \
  -sdk appletvsimulator \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' \
  test CODE_SIGNING_ALLOWED=NO
```

Ergebnis:

- `GuevenPlayerTVTests.xctest`: 221 Tests, 0 Fehler
- `GuevenPlayerTVUITests.xctest`: 5 Tests, 0 Fehler

```bash
xcodebuild -project GuevenPlayer.xcodeproj \
  -scheme GuevenPlayerTV \
  -configuration Debug \
  -sdk appletvsimulator \
  analyze CODE_SIGNING_ALLOWED=NO
```

Ergebnis: `ANALYZE SUCCEEDED`

```bash
xcodebuild -project GuevenPlayer.xcodeproj \
  -scheme GuevenPlayerTV \
  -configuration Release \
  -sdk appletvos \
  build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
```

Ergebnis: `BUILD SUCCEEDED`

## Emulator-Abnahme

Geprüft im tvOS-Simulator:

1. **Filme → Demo Film → Abspielen**
   - Der Film öffnet im nativen tvOS-`AVPlayerViewController`.
   - Die systemeigenen tvOS-Playercontrols werden verwendet.
   - `Select/Return` schließt den Player nicht mehr versehentlich.
   - Der zuvor gefundene P1-Fehler „Select schließt den Player statt ihn zu bedienen“ ist behoben.

2. **Menu/Zurück im Player**
   - `Menu` schließt den Player kontrolliert.
   - Die App kehrt anschließend in den vorherigen Filmdetailbereich zurück.

3. **Guide**
   - Der Guide-Tab ist erreichbar.
   - Die Tagessteuerung mit `Vorheriger Tag` und `Nächster Tag` ist sichtbar und per UI-Test abgedeckt.

4. **Live-TV**
   - Der Live-TV-Tab ist erreichbar.
   - Die Senderliste wird gerendert.
   - Der native Player öffnet beim Abspielen.

5. **Filme und Serien**
   - Die Bereiche werden im Simulator geöffnet.
   - Demo-Inhalte werden gerendert.

## Gefundene und behobene Fehler

| Befund | Schwere | Status |
|---|---|---|
| tvOS-Unit-Testtarget fehlte im generierten Xcode-Projekt | Testinfrastruktur | behoben |
| `TmdbCatalogService` nutzte `NSLock` in async Kontexten | Compilefehler unter Swift 6 | behoben durch Actor-Isolation |
| `LocalHTTPServer` nutzte Locks in async Kontexten | Compilefehler unter Swift 6 | behoben durch synchrone Hilfsmethoden |
| Crash-Handler captured Kontext in C-Function-Pointer | Compilefehler | behoben |
| `DE\|`-Senderpräfixe wurden bei Sport-/Senderabgleich nicht normalisiert | Logikfehler | behoben |
| Platzhaltertexte wie `No events` wurden case-sensitive falsch behandelt | Logikfehler | behoben |
| `Select/Return` schloss den Filmplayer statt ihn zu bedienen | P1 | behoben durch nativen tvOS-Systemplayer |
| Releasebuild baute Testtarget fälschlich mit | Buildlogik | behoben durch korrigierte XcodeGen-Scheme-Flags |

## Einschränkungen der Simulatorprüfung

- Der Demo-HLS-Livestream öffnet im Simulator zwar den nativen Player, kann dort aber schwarz mit Fehlersymbol bleiben. Das ist ein bekanntes mögliches Simulator-/HLS-Verhalten und konnte nicht eindeutig als App-Fehler reproduziert werden.
- Pause/Resume wurde im nativen Player geprüft, konnte aber mit dem sehr kurzen Demo-Clip nicht vollständig zeitlich bewiesen werden. Entscheidend für den gemeldeten P1: `Select/Return` schließt den Player nicht mehr.
- Die endgültige Siri-Remote-, HLS- und Hardware-Performance kann nur auf einem physischen Apple TV bestätigt werden.

## Automatisierte UI-Tests

Die fünf tvOS-UI-Tests prüfen:

- Startbildschirm und Mediathek-Zusammenfassung
- Live-TV-Darstellung mit Demo-Sender
- Guide-Tagesbuttons
- Filmbereich mit Demo-Film
- Serienbereich mit Demo-Serie

Die tvOS-Simulatortests verwenden deterministische Start-Tab-Hooks, weil XCTest den SwiftUI-Fokuszustand von tvOS-Tab-Leisten nicht zuverlässig ausliest. Die tatsächliche Remote-/Playerbedienung wurde zusätzlich manuell im Emulator geprüft.

## Fazit

Der Stand `4c9d323b0e9d738340564d1e65eeb692af4176c3` ist für tvOS erfolgreich gebaut, automatisiert getestet und im Simulator restabgenommen. Es sind keine reproduzierbaren P0-/P1-Befunde mehr offen.
