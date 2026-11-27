# GuevenPlayer iOS/tvOS – vollständiger Code-Review, UI/UX-Logiktest und Fix-Plan

**Datum:** 27.11.2026  
**Projekt:** `/Users/devin/repos/guevenplayer-ios`  
**Umfang:** alle 7.169 Zeilen Swift in `Sources`, Unit-/UI-Teststruktur, iOS- und tvOS-Targets, explorativer UI/UX-Test auf iPhone, iPad und Apple TV Simulator.

## 1. Kurzfazit

Der Code ist kompilierbar und die vorhandenen automatisierten Tests laufen grün. Architektur, Keychain-Nutzung, selektive Persistenz, AVPlayer-Recovery und die gemeinsame iOS/tvOS-Basis sind grundsätzlich brauchbar.

Die App ist aber **noch nicht abnahmereif**. Die schwerwiegendsten Probleme liegen in drei Bereichen:

1. **Player-Logik:** Ende-Zustand ist fehlerhaft; auf iPhone entstand im Test eine Player-Sackgasse.
2. **tvOS UX/Focus:** automatische Suchtastatur, falsche Menu-Hierarchie, unleserliche/verschobene Layouts und unzureichend tvOS-spezifische Detailgestaltung.
3. **Daten-/Importlogik:** EPG ist global statt accountbezogen, Variantengruppierung funktioniert wegen Qualitäts-Tokens oft nicht, M3U-Header gehen bei VOD verloren und die JSON-Vollpersistenz skaliert nicht für große Playlists.

`xcodebuild analyze` war sauber; 27/27 Unit-Tests bestanden. Das zeigt: keine Compiler-/Analyzer-Befunde, aber mehrere reale Logik- und UX-Defekte, die Unit-Tests derzeit nicht abdecken.

## 2. Prüfmethodik

- Statisches Review aller Kernbereiche: Models, Store/Persistenz, Parser, Xtream/M3U/XMLTV, Player, Recording, Setup, Settings, Home, Library, Discovery, Components, Voice Search, iOS/tvOS-Bedingungen.
- UI/UX-Logiktest mit Demo-Daten auf:
  - iPhone 17, iOS 26.5
  - iPad Air 11-inch, iOS 26.5
  - Apple TV 4K, tvOS 26.5
- Prüfung der tvOS-Fokuslogik mit Siri-Remote-Simulation.
- Analyzer: erfolgreich.
- Unit-/Integrationstests: **27/27 bestanden**.
- Einschränkung: echte Xtream-/M3U-Anbieter, physische Siri Remote, echte Aufnahmeausführung und erfolgreiche Simulator-HLS-Wiedergabe konnten nicht vollständig geprüft werden.

## 3. Priorisierte Befunde

### P0 – kritisch oder release-blockierend

| ID | Bereich | Befund | Auswirkung | Konkreter Fix |
|---|---|---|---|---|
| P0-1 | iPhone Player | Nach Ende einer kurzen MP4 blieb der Player im Test eine Sackgasse; X reagierte nicht zuverlässig und das Pause-Symbol blieb sichtbar. | Nutzer kann den Player nicht sicher verlassen; Endzustand falsch. | `AVPlayerItemDidPlayToEndTime` behandeln: `isPlaying=false`, Controls sichtbar lassen oder konsistent ausblenden, Schließen immer mit großer sicherer Hitbox testen. UI-Test „MP4 bis Ende → X“ ergänzen. |
| P0-2 | tvOS Suche/Fokus | Live-TV und Filme öffnen auf tvOS sofort mit dominanter Suchtastatur; Senderliste war per Remote nicht erreichbar. | Erster tvOS-Einstieg blockiert; zentrale Inhalte unerreichbar. | `.searchable` auf tvOS nicht direkt verwenden. Stattdessen explizite Suchansicht/Suchbutton oder benutzerdefiniertes Suchfeld mit steuerbarem Fokus. |
| P0-3 | tvOS Menu/Zurück | Menu öffnet zunächst eine zusätzliche Sidebar/Filterebene statt Tastatur oder Detail sauber zu schließen. | Falsche Zurück-Hierarchie und wahrgenommene Sackgassen. | tvOS-Navigationsmodell vereinfachen: keine verschachtelte SplitView/Sidebar für kompakte TV-Flows; Menu-Verhalten explizit testen. |
| P0-4 | tvOS Detail-Layout | Filmdetail startet großteils außerhalb des sichtbaren Bereichs; Play-Button/Metadaten sind initial nicht sichtbar. | Zentrale Aktionen auf Apple TV schwer erreichbar. | tvOS-spezifisches Detail-Layout: großes Backdrop im sicheren Viewport, Inhalt in vertikaler Scroll-Hierarchie, initialer Fokus auf „Abspielen“, keine überdimensionierten Poster. |
| P0-5 | PlaybackManager | `nextItem` wird beim manuellen Start eines anderen Inhalts nicht immer verworfen (`play()` nutzt `stop(clearItem:false)` und behält alte Queue). | Falsche nächste Episode/Auto-Advance nach manuellem Wechsel. | In `play()` immer `nextItem` neu aus dem aktuellen Item berechnen oder zuerst löschen; Regressionstest für manuellen Serien-/Filmwechsel. |
| P0-6 | Xtream-Auflösung | `xtreamResolve` greift vor der Count-Prüfung auf `parts[0]` zu. | Beschädigte persistierte/externe `xt://`-URLs können einen Crash auslösen. | Erst `guard !parts.isEmpty`, dann Account prüfen; fehlerhafte URLs als `nil` behandeln und Unit-Tests für malformed URLs ergänzen. |
| P0-7 | EPG-Modell | `epgPrograms` ist global; jeder EPG-Import überschreibt Daten aller Zugänge. | Bei mehreren Zugängen verschwinden/vermischen sich EPG-Daten. | EPG accountbezogen speichern (`accountID` im Programm oder eigener Store je Account), Importe mergen statt ersetzen. |
| P0-8 | Sicherheit/HTTP | ATS ist global geöffnet, aber `allowInsecureHTTP` wird im Playback-Pfad nicht konsistent erzwungen. | Ein als HTTPS-only konfigurierter Zugang kann dennoch HTTP-Inhalte/Bilder abspielen/laden. | In `playbackURL` und Image-/EPG-Ladern Account-Policy prüfen; ATS wenn möglich auf Ausnahmen reduzieren; HTTP-Entscheidungen zentral bündeln. |

### P1 – schwerwiegende Funktions-/UX-Mängel

| ID | Bereich | Befund | Auswirkung | Konkreter Fix |
|---|---|---|---|---|
| P1-1 | Sender-Varianten | `groupKey` entfernt keine Qualitäts-Tokens wie HD/UHD/FHD/4K. | Variantengruppierung, automatische Qualitätswahl und Fallback funktionieren bei typischen Sendern oft nicht. | Normalisierten Basisschlüssel erzeugen: Qualitäts-, Länder- und technische Tokens entfernen; Tests mit `ZDF HD`, `ZDF UHD`, `ZDF FHD`. |
| P1-2 | Erinnerungen | „Erinnerung für aktuelle Sendung“ übergibt `now.start`; bei laufender Sendung liegt dieser Zeitpunkt in der Vergangenheit und wird von `scheduleReminder` abgelehnt. | Menüaktion ist praktisch kaputt. | Nur zukünftige Sendungen anbieten oder Erinnerung auf „x Minuten vor Beginn“/nächste Sendung terminieren; sonst Button ausblenden. |
| P1-3 | Guide-Datenfenster | `guideRows(for:)` nutzt die aktuelle Uhrzeit statt des vollen ausgewählten Tages. | 24h-Timeline bleibt großteils leer; Tagesnavigation zeigt unvollständige Daten. | Filter auf `dayStart..dayEnd` beziehen und aktuelle Position nur für initialen Scroll verwenden. |
| P1-4 | M3U VOD/Serien | `#EXTVLCOPT`-Header werden beim Import für Filme/Episoden nicht im Modell gespeichert. | Geschützte VOD-/Serien-Streams aus M3U können trotz korrekter Playlist nicht laufen. | `headers` in `Movie` und `Episode` ergänzen, in `PlaybackItem` übernehmen und Migration/Default ergänzen. |
| P1-5 | Auto-Next | Home/Weiterschauen erzeugt Episoden-`PlaybackItem` ohne `seriesID/season/episode`. | Automatische nächste Folge funktioniert je nach Einstiegspunkt nicht. | Überall zentral `store.playbackItem(for: episode)` verwenden und `startPosition` nur überschreiben. |
| P1-6 | Catch-up-Resolver | `XtreamService.resolveStreamURL` kennt das neue Timeshift-Format nicht; Store und Service sind inkonsistent. | Zukünftige Nutzung des Service-Pfads kann Catch-up brechen; doppelte Logik fehleranfällig. | Eine zentrale Xtream-URL-Auflösung verwenden, die normal und Timeshift unterstützt. |
| P1-7 | Account-Detail EPG | „EPG jetzt laden“ im Account-Detail nutzt indirekt den aktiven Zugang, nicht zwingend den geöffneten Zugang. | Falscher EPG/kein EPG für den bearbeiteten Account. | `importEPG(account:)` implementieren und Aufrufe eindeutig accountbezogen machen. |
| P1-8 | tvOS Metadaten/Grid | Filmkarten nutzen weiterhin iPhone-nahe 120er-Grids; Metadaten brechen auf tvOS zeichenweise. | Schlechte 10-Foot-Lesbarkeit. | tvOS-spezifische Grid-Mindestbreite, Kartenhöhe, Zeilenlayout und `fixedSize`/Line-Limits definieren. |
| P1-9 | tvOS Guide-Buttons | Tagesbuttons wirken als leere gelbe Pills. | Nutzer versteht die Steuerung nicht. | Labels/SF-Symbols explizit mit kontrastierender Farbe, Focus-State und AccessibilityLabel setzen; Snapshot-Test ergänzen. |
| P1-10 | tvOS Reminder | Auf tvOS werden Erinnerungen nur gespeichert; es gibt weder Systemnotification noch In-App-Auslösung. | Feature wirkt eingestellt, ist aber funktional tot. | Entweder auf tvOS ausblenden/dokumentieren oder In-App-Reminder beim App-Start/periodischer Prüfung implementieren. |
| P1-11 | Aufnahmen planen | Aufnahme wird hart auf „in 5 Minuten für 1 Stunde“ geplant. | Kein praktikables Scheduling; entspricht nicht Android-Logik. | Aufnahme-Dialog mit Datum, Start, Ende/Dauer und EPG-Übernahme implementieren. |
| P1-12 | Persistenz | Jede Änderung schreibt komplette JSON-Dateien großer Listen; Inhalte liegen vollständig im RAM. | Große Playlists/EPGs erzeugen I/O-, CPU- und Speicherprobleme. | Mittelfristig SQLite/GRDB/CoreData/SwiftData mit Paging und Index; kurzfristig Dateien shardieren und Progress/Favoriten von Katalogdaten strikt trennen. |
| P1-13 | Audio/Untertitel | `Dictionary(uniqueKeysWithValues:)` mit `language|displayName` kann bei gleichen Spurnamen crashen. | Absturz bei Streams mit mehreren gleichnamigen Tracks. | Stabile eindeutige IDs aus Index, Language, Format/Characteristics erzeugen; Duplikat-Unit-Test. |

### P2 – Performance, Wartbarkeit und kleinere UX-Mängel

| ID | Bereich | Befund | Konkreter Fix |
|---|---|---|---|
| P2-1 | Catch-up/EPG-Performance | `CatchupView.programs` scannt bei jedem Render alle `epgPrograms` linear. | Vorhandenen `epgIndex` nutzen (`epgRows(for:)`) und Ergebnis memoiseren. |
| P2-2 | Suche | Suche läuft pro Debounce synchron über alle Inhalte auf dem MainActor. | Normalisierten Suchindex beim Import aufbauen oder Suche in Hintergrund-Task auslagern. |
| P2-3 | Bilder | `ImageCache` lädt Daten vollständig ohne festes Größenlimit vor dem Decode. | Content-Length/Maximum prüfen, Download-Streaming oder harte Byte-Grenze ergänzen; negative Responses cachen. |
| P2-4 | HLS-Aufnahme | Segmente werden jeweils vollständig als `Data` im RAM geladen; Größen-/Disk-Checks nur vorab. | Segmentweise streamen oder FileHandle-chunked schreiben; während Aufnahme Speicherplatz prüfen. |
| P2-5 | Laufzeit | „0 Min.“ bei Inhalten unter 60 Sekunden. | `mm:ss` oder „10 Sek.“ formatieren; Episoden ebenso behandeln. |
| P2-6 | Intro-Skip | Intro-Button erscheint auch bei sehr kurzen Clips. | Nur bei Laufzeit über sinnvoller Schwelle anzeigen, z. B. > 5 Minuten oder > Introzeit + Puffer. |
| P2-7 | tvOS Player | Zeitleiste ist nur `ProgressView`, nicht fokussierbar/scrubbbar. | Siri-Remote-kompatibles Transport-UI: fokussierbare Timeline oder deutliche Skip-Steuerung mit Focus-Hinweisen. |
| P2-8 | Dokumentation | `DeviationsView` behauptet noch, PiP sei nicht enthalten und tvOS sei nicht optimiert. | Text aktualisieren; sonst verlieren Nutzer/Tester Vertrauen in die Abweichungsdoku. |
| P2-9 | Backup auf tvOS | Backup UI ist iOS-only ohne tvOS-Ersatz. | Entweder dokumentiert ausblenden oder tvOS-tauglichen Export/Import z. B. über Datei-/Netzwerkfreigabe konzipieren. |
| P2-10 | Player-Audio | Audio-Session-Fehler werden ignoriert; keine Interruption-/Route-Change-Behandlung. | Fehler melden/protokollieren und Unterbrechungen/AirPlay/HDMI-Wechsel gezielt behandeln. |
| P2-11 | Kategorie-Sortierung | `groupSort` bietet praktisch kaum unterschiedliches Verhalten; beide Zweige sortieren alphabetisch. | Entweder echte Anbieter-/Positionsreihenfolge implementieren oder Option entfernen. |
| P2-12 | Wartbarkeit | `AppStore` ist mit >1.000 Zeilen ein zentraler God-Object-Kandidat. | In AccountRepository, CatalogStore, EPGStore, PlaybackProgressStore und RecordingScheduler zerlegen; Interfaces testbar machen. |
| P2-13 | Aufnahme-Fehlerzustand | `RecordingEngine.Result.error` wird nicht im `RecordingItem`/UI dargestellt. | Fehlerursache speichern und in Aufnahmenliste anzeigen. |
| P2-14 | UI-Duplikat | `PosterImage` enthält doppeltes `.aspectRatio`. | Entfernen; keine funktionale Auswirkung, aber unnötige Layoutarbeit. |
| P2-15 | Tests | Aktuelle UI-Tests decken die gefundenen Endzustände/tvOS-Fokusfallen nicht ab. | Tests für Player-Ende, tvOS Suche/Fokus, Guide-Labels, Detail-Sichtbarkeit, malformed Xtream URLs, Track-Duplikate und Variantengruppierung ergänzen. |

## 4. UI/UX-Logiktest – konkrete Ergebnisse

### Bestanden
- iPhone: Start, Tabs, Live-Liste, Guide, Suche und Einstellungen grundsätzlich erreichbar.
- iPhone/iPad: Guide öffnet bei aktueller Zeit; Sender-Spalte bleibt fixiert.
- iPhone: MP4-Demo startet sichtbar.
- iPad: Start und Guide wirken stabil und lesbar.
- tvOS: obere Tab-Leiste ist grundsätzlich fokussierbar.

### Reproduzierte Defekte
- iPhone: Player-Ende/X-Sackgasse und falsches Pause-Symbol.
- iPhone: Filmdetail zeigt „0 Min.“ bei 10-Sekunden-Datei.
- tvOS: automatische Suchtastatur in Live/Filme blockiert Inhalte.
- tvOS: Menu erzeugt unerwartete Sidebar-/Navigationsebene.
- tvOS: Guide-Tagesbuttons visuell leer.
- tvOS: Filmmetadaten brechen vertikal/zeichenweise.
- tvOS: Filmdetail liegt initial außerhalb des Viewports.

### Nicht vollständig testbar
- Live-HLS im Simulator wegen bekanntem Simulator-Media-Problem.
- tvOS-Playercontrols wegen vorheriger Fokus-/Layoutblocker.
- physische Siri Remote, echte Anbieterzugänge, echte Aufnahmeausführung und Sprachsuche.

## 5. Konkreter Umsetzungsplan

### Phase A – Release-blockierende Stabilität und Navigation, zuerst umsetzen
1. `PlaybackManager` End-of-Playback sauber implementieren; Schließen nach Ende garantiert testen.
2. `nextItem` bei jedem neuen `play()` invalidieren/neu berechnen.
3. `xtreamResolve` crash-sicher machen.
4. tvOS `.searchable`-Verhalten ersetzen; keine automatische Tastatur beim Betreten von Live/Filme.
5. tvOS Menu/Zurück-Hierarchie neu schneiden und mit Remote-Tests belegen.

**Abnahme:** iPhone-MP4 bis Ende schließbar; tvOS Live/Filme ohne Tastatur direkt nutzbar; Menu führt deterministisch eine Ebene zurück.

### Phase B – tvOS 10-Foot-UI reparieren
1. tvOS Detail-Layout für Film/Serie neu strukturieren; initialer Fokus auf Abspielen.
2. tvOS Grid-/Kartengrößen an `PlatformLayout` koppeln.
3. Guide-Buttons mit lesbaren Labels/Icons und starkem Fokuszustand versehen.
4. Player-Timeline/Springen auf tvOS remote-tauglich machen.
5. Vollständiger Siri-Remote-Fokuspfad: Tabs → Live → Sender → Player → Zurück → Guide → Programm → Detail/Player.

**Abnahme:** Kein Inhalt initial außerhalb des Viewports; alle Kernaktionen ohne Touch erreichbar; 3 bestehende tvOS-Tests plus neue Fokustests grün.

### Phase C – Daten- und Importlogik korrigieren
1. EPG accountbezogen modellieren und Importe mergen.
2. Account-Detail-EPG auf den geöffneten Account beziehen.
3. Qualitäts-Normalisierung für `groupKey` implementieren.
4. M3U-Header für Filme/Episoden speichern und abspielen.
5. Zentrale Xtream-URL-Auflösung inklusive Timeshift verwenden.
6. Home/Weiterschauen-Episoden über zentrales `playbackItem(for:)` erzeugen.

**Abnahme:** Unit-Tests für Multi-Account-EPG, Variants, malformed URLs, Headers und Auto-Next grün.

### Phase D – Nutzerfunktionen vervollständigen
1. Erinnerungslogik korrigieren oder ungültige Aktionen ausblenden.
2. Aufnahme-Dialog mit Start/Ende/Dauer und EPG-Übernahme implementieren.
3. tvOS-Reminder entweder in-app umsetzen oder sauber ausblenden.
4. Aufnahme-Fehlerursachen speichern/anzeigen.
5. Abweichungsdoku aktualisieren.

### Phase E – Performance und Architektur
1. Kurzfristig: EPG-/Catchup-Zugriffe über Index, Bild-Downloadlimits, Duplikat-Track-IDs.
2. Mittelfristig: persistierte Katalogdaten in SQLite/GRDB/SwiftData mit Paging migrieren.
3. `AppStore` schrittweise in kleinere Repositories/Stores zerlegen.
4. Suchindex und Lazy Loading für sehr große Playlists.

### Phase F – Testausbau und Abnahme
1. Unit-Tests für alle neuen Parser-/Store-Kantenfälle.
2. iOS-UI-Tests für Player-Ende, kurze Laufzeiten, Aufnahme-/Reminder-Flow.
3. tvOS-UI-Tests für Tastaturfreiheit, Menu-Hierarchie, Fokusreichweite, Detail-Sichtbarkeit und Playercontrols.
4. Manuelle Abnahme iPhone + iPad + Apple TV Simulator.
5. Finale Abnahme idealerweise auf physischem iPhone/Apple TV mit echtem Xtream-/M3U-Zugang.

## 6. Empfohlene Reihenfolge der konkreten Dateien

1. `Sources/Player.swift` – Endzustand, Queue, Track-IDs, tvOS Controls.
2. `Sources/LiveViews.swift` – tvOS Suche, Guide-Fenster, Reminder, Catch-up-Performance.
3. `Sources/LibraryViews.swift` – tvOS Layout, Laufzeiten, Episoden-Playback.
4. `Sources/HomeViews.swift` – zentrales Episoden-PlaybackItem.
5. `Sources/Store.swift` – EPG-Modell, Varianten, URL-Auflösung, Persistenzstrategie.
6. `Sources/Services.swift` – zentrale Xtream-Auflösung und Header-/Parserergänzungen.
7. `Sources/Models.swift` – Header-Felder, EPG-Accountbezug.
8. `Sources/SettingsViews.swift` – falsche Doku und Feature-Verfügbarkeit.
9. `Sources/RecordingEngine.swift` – Streaming-Schreibweise, Fehlerdetails.
10. `UITests`/`TVUITests` – Regressionen dauerhaft sichern.

## 7. Gesamturteil

**Codequalität:** solide Basis, aber zentrale Store-/Persistenzarchitektur skaliert noch nicht.  
**Stabilität:** Analyzer sauber, aber mehrere reale Logik-Crash-/Sackgassenrisiken.  
**iOS UX:** brauchbar, jedoch Player-Ende und kleinere Funktionslogik müssen behoben werden.  
**tvOS UX:** aktuell nicht abnahmereif; Fokus-/Layoutmodell muss vor einem finalen Release zuerst korrigiert werden.  
**Sicherheit:** Keychain/verschlüsselte Backups positiv; HTTP-/ATS-Policy muss konsistent durchgesetzt werden.
