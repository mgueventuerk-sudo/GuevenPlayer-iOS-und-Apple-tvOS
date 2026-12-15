# AUDIT_REPORT – GuevenPlayer tvOS

Nur belegte Aussagen. Quelle der Ergebnisse: GitHub-Actions-Lauf, Logs und Artifacts.

## 1. GitHub-Actions-Nachweis
| Feld | Wert |
|---|---|
| Branch | `audit/full-tvos-verification` |
| Commit | `a41c50645cf047ba5b2f31320bc62efd930a26dc` |
| Workflow / Run | „tvOS Full Audit“, Run 49570303116 (github.com/mgueventuerk-sudo/GuevenPlayer-iOS-und-Apple-tvOS/actions/runs/49570303116) |
| Runner / Xcode | `macos-latest`, Xcode 26.6 (Build 17F113) |
| Simulator | „Apple TV“ / „Apple TV 4K (3rd generation)“ (ID zur Laufzeit gewählt); tvOS-Runtime-Version nicht aus dem Log extrahiert |
| Unit/Integration | 538 bestanden, 0 fehlgeschlagen, 0 übersprungen |
| UI-Tests | 20 gelaufen, 19 bestanden, **1 fehlgeschlagen**, 0 übersprungen |
| Full-Sweep | 1 gelaufen, **1 fehlgeschlagen** |
| Coverage (GuevenPlayerTV.app, nur Unit) | 38,43 % (12.159 / 31.642 Zeilen) |
| Compiler-Warnungen | 18 |
| SwiftLint | übersprungen (keine `.swiftlint.yml` im Repo) |
| Quellcode-Wächter | alle „ok“ |

## 2. Funktions-Abdeckung (nach Bereich, aus Testdateinamen und Lauf)
Pro-Funktion-Zuordnung ist nicht belegt; die Tabelle gilt je Bereich.

| Bereich | Modul | Test-Typ | Tests (Datei) | Lauf |
|---|---|---|---|---|
| M3U/Xtream/EPG/XMLTV-Parsing | Services.swift | Unit | AuditCoverageTests, EpgScheduleTests, EpgNameMatchingTests, FallbackEpgTests, RealProviderCasesTests, SetupTests | PASS (538/538) |
| Player-Failover, Wächter, Hardening | Player.swift, Supervisor.swift | Unit | PlayerFailoverTests, SupervisorTests, SupervisorMeterTests, PlaybackHardeningTests, ReviewFixesTests | PASS |
| TS-Umpackung, Stream-Plan | StreamTransport.swift, TSSegmenter.swift, StreamPlan.swift | Unit | TSSegmenterTests (inkl. StreamPlanTests) | PASS |
| Favoriten, Gruppen, Suche, Sortierung, Smart-Groups | Store.swift | Unit | FavoriteRepairTests, CategoryMergeTests, SearchEngineTests, SmartGroupsTests, SortPolicyTests u. a. | PASS |
| Sicherheit | Store.swift, CleanInstall.swift | Unit | SecurityHardeningTests (1 Test), AppLogTests | PASS |
| Zurück-/Menu-Taste | UI | UI | GuevenPlayerTVBackNavigation, GuevenPlayerTVUITests (8 Back-/Screen-Tests) | PASS |
| Fokus (nie verloren, sichtbar, Dauerdruck) | UI | UI | GuevenPlayerTVFocusAudit (4 Tests) | PASS |
| Player-Overlay, Stream-Fehlerfälle | PlayerView.swift | UI | GuevenPlayerTVPlayerOK, GuevenPlayerTVStreamSim | PASS |
| Performance große Bibliothek | UI | UI | GuevenPlayerTVPerformance (2 Tests) | PASS |
| Geführte Abläufe | UI | UI | GuevenPlayerTVFlows.testGuidedFlows | **FAIL** (Layout-Befunde: 53, `GuevenPlayerTVFlows.swift:119`) |
| Voller Durchlauf aller Bereiche | UI | UI | GuevenPlayerTVFullSweep.testSweepAllAreas | **FAIL** (Layout-Befunde: 23, `GuevenPlayerTVFullSweep.swift:108`) |

## 3. Befunde

### HIGH
- **H1 – Layout-Befunde in der Oberfläche.** `testGuidedFlows` meldet 53, `testSweepAllAreas` meldet 23 Layout-Befunde. Tests wurden nicht abgeschwächt. Die Einzelbefunde (Element, Screen, Art) stehen nur in den xcresult-Artifacts `audit-ui` und `audit-sweep`, nicht im Textlog. Nächster Schritt: Artifacts auswerten.

### MEDIUM
- **M1 – ATS offen.** `NSAllowsArbitraryLoads` ist gesetzt (`Support/Info.tvOS.plist:25`, `project.yml:75`). Für HTTP-IPTV-Anbieter zu erwarten; Klartext-Verkehr bleibt das Risiko.
- **M2 – Persistenz im Caches-Ordner (tvOS).** `Store.swift:70` legt die App-Daten unter `cachesDirectory` ab. Das System darf ihn bei Speichermangel leeren [Apple-Verhalten, nicht per Test belegt]. Mildernd: `.corrupt`-Sicherung (`Store.swift:97`).
- **M3 – Aufnahmen: Zielordner [Verdacht, ungetestet].** `RecordingEngine.swift:34` und `Models.swift:357` nutzen `documentDirectory`. Auf tvOS ist Documents nach Apple-Dokumentation nicht beschreibbar. Kein Test im Lauf belegt das; Prüfung auf Gerät nötig.

### LOW
- **L1 – 18 Compiler-Warnungen:** Sendable-/MainActor-Hinweise (`RemoteAnchor.swift:56-57`, `DiscoveryViews.swift:98-99`, `Setup/LocalHTTPServer.swift:1,167`), veraltete AVFoundation-APIs (`Player.swift:638-644,1423`), ungenutzte Werte (`Store.swift:1552,1582`), veraltetes `String(cString:)` (`Setup/HTTPCore.swift:195`).
- **L2 – Coverage 38,43 %** (nur Unit-Lauf, ohne UI-Anteile).
- **L3 – SwiftLint nicht konfiguriert.**

### Kein Befund
- Passwörter liegen in der Keychain (`Store.swift:825`); Wächter-Prüfung „Keine Passwörter im Log“ ok.
- `testBackNeverLeavesAppBeforeStart` (früher wackelig) bestand in diesem Lauf ohne Wiederholung (188 s). Ein einzelner Lauf beweist keine Stabilität.

## 4. Simulator vs. echte Apple-TV-Hardware
Im Simulator belegt: Parsing, Failover-Logik, Navigation, Fokus, Zurück-Taste, Stream-Fehlerfälle gegen den lokalen Simulator.

Nicht belegt, manuell auf einem Apple TV 4K prüfen:
- Wiedergabe echter Anbieter-Streams (AVPlayer, VLC, KSPlayer, mpv), Bild/Ton/A-V-Sync, Zapping-Dauer.
- mpv-Rendering über MoltenVK (nur Build belegt, Lauf 49566686298).
- Siri-Remote-Haptik, echte Fokus-Optik und Layout bei 4K/Overscan.
- Speicherdruck und Thermik bei langer Wiedergabe; Caches-Räumung durch das System.
- Aufnahmen (M3) und Standby/Aufwachen.
- Nicht angegangen: M3U-Stresstest mit 20.000–50.000 Einträgen und weitere Lücken-Tests aus der Aufgabenstellung (Existenz nicht geprüft).
