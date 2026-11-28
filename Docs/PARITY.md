# Android → Apple TV: Stand der Portierung

**Alles hier ist ungebaut und ungetestet** (kein Swift/Xcode in der Entwicklungsumgebung). Prüfstand: XCTest (`Tests/`) und echter Apple TV.

## Umgesetzt (gegen den Kotlin-Code von Hand geprüft)
- Supervisor (Wiedergabe-Überwachung, Fallback-Ketten) – `Supervisor.swift`, `Player.swift`
- Matching: GuardedUnion, Channel-/VodClusterer, iptv-org-Katalog, MatchKeys, NameRules, CategoryTopics – `Matching/`
- „Alle Zugänge“: Kanäle, Filme, Serien zusammengeführt; andere Zugänge als Ausweichquellen im Player
- Sport: Sendeliste, EPG-Abgleich, Senderfamilien-Zuteilung, Senderechte-Tabelle, Herkunftsangabe (`SportMatching`, `SportRights`)
- Einrichtung per Handy (QR, lokaler HTTP-Server, ChaCha20-Poly1305 im Browser, Throttling), tvOS-Sicherung/Wiederherstellung und Sucheingabe per Handy – `Setup/`
- Home: „Heute Abend für dich“ (`TonightPlan`), „Jetzt live“ nur mit laufender EPG-Sendung (Abweichung: Gewohnheit = zuletzt gesehen, iOS zählt keine Abendhäufigkeit)
- Verbindungsstatus („1/1“), Abo-Hinweis, genauere 401/403-Meldung aus Kontodaten (`ConnectionStatus`)
- EPG: Zeitplan für automatisches Nachladen (`EpgSchedule`), Programmdaten eines anderen Senders wählen (`EpgOverrides`, `Store.useEpg/epgChoices` – Kontextmenü „Programmdaten wählen“ in der Senderliste), Hinweistext statt „Keine Programminfo“
- „Favoriten prüfen“ (`ChannelCheck`, Einstellungen): eine Verbindung, Abbruch bei Ablehnung/Kein-Netz. Abweichung: keine SourceHealth-Strafpunkte („Wackelig“-Symbol), nur Bericht
- Fehlerprotokoll mit Schwärzung (`AppLog`, `LogRedactor`), Hinweis nach Absturz/unerwartetem Ende, Anzeige in Einstellungen. Abweichung: Erkennung per „Sitzung aktiv“-Flag statt Android-ExitReasons; Teilen nur auf iOS (tvOS zeigt nur an)
- Favoriten ordnen (Einstellungen → Länder & Kategorien; Reihenfolge in UserDefaults, nicht in der Sicherung) – „Heute Abend“ nutzt jetzt die Seh-Zähler (`watchCounts`)
- Favoriten reparieren (`FavoriteRepair`: nie automatisch; Name/Gruppe werden ab jetzt beim Markieren gemerkt – ältere Favoriten sind nicht reparierbar); Verbindungsabfrage mit Backoff (`ConnectionBackoff`)
- „Alle Zugänge“: Gruppen themenweise zusammengelegt (`CategoryMerge`, nutzt `CategoryTopics`); Abweichungen: einzelne Gruppen behalten ihren Namen, gesperrte werden nie zusammengelegt (PIN-Sperre bleibt unverändert)
- Info.plist (tvOS): Begründung für Lokales Netzwerk nennt jetzt die Einrichtung per Handy
- TMDB: Treffer werden gegen den Anbieter-Titel geprüft (`TmdbTitleMatcher`, nie blind das erste Ergebnis), Titel per `TitleCleaner`

## Bereits vorher in iOS vorhanden
Catchup-URLs, `xt://`-Platzhalter, Backup-Kryptografie, Sleep-Timer, Autoplay, Quick-Zap, Erinnerungen, Aufnahme-Engine, TMDB, App-Sperre/Jugendschutz-PIN.

## Nicht umgesetzt (offen, Reihenfolge nach Nutzen)
SourceStats/ProofStore/KickoffCheck/SportChannelFinder/Bzzoiro/Sportmonks · EPG-Fallback-Quellen (FallbackEpgGate, öffentliche XMLTV) · TMDB-Kataloge/Trailer/Rematch (nur die Treffer-Prüfung ist portiert) · Top-Shelf-Extension (bewusst nicht: braucht App-Group-Entitlement und Signing, ungetestet nicht vertretbar – die statische Top-Shelf-Grafik ist vorhanden) · tvOS-Fokus-/D-Pad-Feinschliff · SQLite/FTS/Paging (hohes Risiko, zuletzt).

## Technisch nicht portierbar
- WireGuard/VPN: Network Extension + Signing-Entitlements.
- LibVLC/ExoPlayer-Codecpfade: auf tvOS nur AVFoundation.
- Android-TV-Launcher/WatchNext: höchstens Top Shelf.
- Hintergrund-Aufnahme auf tvOS: vom System nicht erlaubt.
- Globaler Screenshot-Schutz: keine tvOS-API.


## Sport-Beweisschicht (teilweise)
- Umgesetzt: `KickoffCheck` (Urteil bestätigt / anderes Spiel / unbekannt, Score 105 bzw. 30, aus dem bereits geladenen EPG), `SourceStats` (Trefferquote je Quelle mit Wilson-Intervall, Erkundung jedes 8. Spiels, Zeitfenster-Gedächtnis 88), Einbindung in `AppStore.scoredChannels`.
- Nicht umgesetzt: ProofStore/ProofHunter/ProofShare (Bild-/Online-Beweise, Datenbank), Bzzoiro/Sportmonks (API-Schlüssel nötig), `get_short_epg`-Nachfrage und Gruppen-Neuabfrage 15 min vor Anstoß (Hintergrunddienst), SportChannelFinder (Sport-Sender-Index; iOS nutzt die vorhandene Kanalliste direkt). Grund: keine Spiel-Datenbank und keine Schlüssel auf iOS; ungetestet ohne echte Anbieterdaten.

## EPG-Ersatzquelle
- Umgesetzt: `FallbackEpg` + `FallbackEpgGate` (öffentliche XMLTV-Liste nach Region, nur bei Abdeckung < 60 %, 24 h bzw. 7 Tage Drosselung, eindeutiger Namensabgleich), `AppStore.importFallbackEPG`.
- Unterschied zu Android: nur exakter Treffer der bereinigten Namen, kein Fuzzy-Matching (Fehlzuordnung wäre schlimmer als eine Lücke). Ungetestet gegen die echte Quelle.

## TMDB-Kataloge / Trailer
- Umgesetzt: Genre-Namen und Genre-Sortierung (`TmdbGenres`), Titelprüfung (`TmdbTitleMatcher`).
- Nicht umgesetzt: TMDB-Kataloglisten („neueste“, „bestbewertet“) und Rematch-Oberfläche – benötigen eine neue Katalog-Oberfläche samt Rückabgleich mit der Bibliothek; nicht ohne Gerät prüfbar.
- Nicht portierbar: Trailer. tvOS hat keine WebView und keinen YouTube-Player; ein Trailer-Link ließe sich nur extern öffnen, was auf tvOS nicht möglich ist.

## Bewusst nicht umgesetzt: SQLite/FTS/Paging-Datenbank
Android nutzt Room mit FTS und Paging. iOS hält die Bibliothek im Speicher (JSON, abgeleitete Caches). Ein Wechsel auf SQLite wäre ein Umbau des gesamten Store ohne Compiler und ohne Gerät – das Risiko, die App zu brechen, ist höher als der Nutzen. Messen zuerst: bei Zugängen mit >100.000 Sendern auf einem echten Apple TV (Speicher, Startzeit) entscheiden.

## Fokus / Fehlermeldungen
Fokus-Standard (`prefersDefaultFocus`/`@FocusState`) steht in Live, Bibliothek und Player; Fehler laufen über `lastError` mit deutschem Text. Ein vollständiger Fokus-Durchgang aller Ansichten ist ohne Gerät nicht möglich und offen.

## Nachtrag: TMDB-Startseite und Bzzoiro
- Umgesetzt: TMDB-Listen (neue/bestbewertete Filme und Serien) auf der Startseite mit Genre-Sortierung nach Favoriten und Abgleich „Im Zugang“ (`TmdbCatalog`); Bzzoiro-Senderliste je Spiel (`Bzzoiro`, Schlüssel in den Einstellungen, im Backup enthalten, nur Fußball, 4 ESPN-Ligen).
- Unterschied: Sender werden ohne Länderpräfix übergeben (das Trennzeichen „|“ würde `channelHint` zerlegen); die Länderwahl trifft `stationChannels`. Rematch-Oberfläche und „ähnliche Titel in der Bibliothek“ fehlen weiter.
- Nicht umgesetzt: Sportmonks (zweiter bezahlter Dienst, derselbe Mechanismus wie Bzzoiro – bei Bedarf nachziehbar), ProofStore/Hunter/Share.

## Nachtrag 2: Sportmonks und TMDB-Handauswahl
- Umgesetzt: Sportmonks (Schlüssel + Liga-Kennungen in den Einstellungen, nur Spiele ohne Senderliste, Schlüssel nur im Kopf, Folgeseiten nur bei gleichem Host, Schlüssel im Backup); „TMDB-Treffer ändern“ in Film- und Serien-Detail (Suche, Auswahl, Übernahme überschreibt Poster/Hintergrund/Handlung/Bewertung/Jahr).
- Unterschied: Die Handauswahl merkt sich nur die übernommenen Felder; ein späterer Anreicherungslauf füllt nur leere Felder und überschreibt sie nicht. Genre/Trailer/Besetzung der Android-TMDB-Detailseite fehlen.
- Weiter nicht umgesetzt: ProofStore/ProofHunter/ProofShare (Bildbeweise und Online-Beweisquellen, benötigen die Android-Spiel-Datenbank und Server).

## Nachtrag 3 — Abspielwege und Performance (nicht auf Gerät geprüft)

- Ursache „kein Live-Stream startet" [wahrscheinlich]: Xtream-Live-URLs (`.ts`) gingen direkt an AVPlayer, der rohes MPEG-TS über HTTP nicht spielt.
- `StreamPlan`: Live-`.ts` → zuerst dieselbe Adresse als `.m3u8` (HLS), danach lokale Umpackung (`LocalHLSProxy` + `TSSegmenter`, Loopback, Reconnect mit Diskontinuität, Idle-Ablauf 90 s). 15-s-Wächter und Fehler wechseln automatisch zum nächsten Weg.
- MKV/AVI/WMV/FLV: AVPlayer kann sie nicht; klare Fehlermeldung statt Hängen. Ein VLCKit-Engine ist nicht portiert (Abhängigkeit unverifiziert) — Android-Parität (ExoPlayer/VLC) hier **nicht** erreichbar ohne diese Engine.
- Performance: Fortschritt (`position/duration/buffered`) in eigenem `PlaybackProgress`; nur `PlayerView` zeichnet 2×/s neu, nicht mehr Live-/Guide-/Home-Ansichten. `nextPlaybackItem` nur noch kurz vor Ende von VOD.
- Offen: UI/UX-Angleichung an Compose-Original (Layout, Fokusführung, Animationen) ist nicht erledigt.
- UI Live-TV (tvOS): Vorschau 16:9, rechte Spalte wie Android-`EpgDetails` (Zeit, Titel, Fortschritt, Beschreibung, „Danach“, Fakten, Favorit/Mosaik), Senderzeile mit Fortschrittsbalken und „Keine Programminfo“. Andere Screens (Home, Filme, Serien, Guide, Einstellungen) noch nicht angeglichen. Namenskonflikt `PlaybackProgress` → `PlaybackClock` behoben.
- UI Home (tvOS/iOS): Hero mit Featured-Titel (Weiterschauen → Bibliothek → Sender; Backdrop, Beschreibung, Abspielen/Mehr Infos/Zur Liste), Zeilenreihenfolge und -titel wie Android (`StreamingHomeScreen`). Hero wechselt noch nicht mit dem Fokus auf Karten.
- UI Film-Detail: Backdrop als Vollbild-Hintergrund, Text im unteren Teil, „Fortsetzen bei mm:ss“ + „Von vorn“ (> 30 s). Serien-Detail, Trailer, Besetzung/Ähnliche, Engine-Auswahl noch nicht angeglichen.
- UI Serien-Detail: Backdrop-Hintergrund, Titel/Meta („N Staffeln“)/Beschreibung links, „Weiterschauen · S1E3 bei mm:ss“, Folgenzeile mit Code, Titel, 2 Zeilen Handlung, Fortschritt und Gesehen-Haken. Offen: Trailer, Besetzung, Ähnliche, Engine-Auswahl, Fokusgedächtnis.

## Nachtrag 5

- **Suche**: Ergebnisse einmal je Suchbegriff berechnet (vorher doppelt je Render), Zugangs-Seiten und Bereichs-Chips, Filme öffnen die Detailseite wie bei Android.
- **Einstellungen**: Seitenleiste mit sieben Bereichen (Zugänge, Wiedergabe, Inhalte, Sport, Sicherheit, Darstellung, System) samt Statuszeile; iOS: Liste mit Unterseiten.
- **Mosaik**: nur die Kachel mit Ton lädt einen Stream (eine Anbieter-Verbindung wie bei Android), über StreamPlan/LocalHLSProxy. Keine Standbild-Abtastung, keine 2×2/3×3-Umschaltung.
- **Offen**: Player-Panels (Quellen, Streaminfo), Trailer/Besetzung, Fokus-Gedächtnis, Rematch-Seitenpanel, MKV/AVI-Engine, weitere Lag-Quellen (Views beobachten den ganzen Store).

## Nachtrag 6

- Player-Seitenpanels „Quellen“ und „Streaminfo“ (wie Android-PanelFrame); Hintergrund bei offenem Panel nicht fokussierbar, Menü schließt zuerst das Panel.
- Besetzung (TMDB-Credits) in Film-/Serien-Detail; **Trailer nicht portierbar**: tvOS hat kein WebKit, TMDB liefert nur YouTube-Schlüssel.
- TMDB-Rematch als Seitenpanel; Fokus-Gedächtnis in den Detailseiten (Aktion wird nach Player/Panel wiederhergestellt).
- Lag: `continueWatching` gecacht/indexiert; Fortschritt während VOD ohne Store-Updates. Offen: Views beobachten weiterhin den ganzen Store (Hot Paths entschärft, kein struktureller Umbau).
- MKV/AVI: optionale VLC-Engine (TVVLCKit) in separater IPA `GuevenPlayer-tvOS-VLC-unsigned.ipa`; Standard-IPA zeigt weiter die Fehlermeldung. Auf Gerät ungetestet.

## Nachtrag 7 (Review-Rest)

- **Trailer**: bleibt auf tvOS nicht portierbar (kein WebKit, TMDB liefert nur YouTube-Schlüssel; AVPlayer spielt YouTube nicht). Die Detailseiten zeigen Besetzung und Handlung, aber keinen Trailer-Button.
- **Store-Beobachtung**: Alle Views beobachten weiterhin den gesamten `AppStore` (ein `ObservableObject`). Abgemildert durch Caches (`continueWatching`, abgeleitete Listen, gebündelte Saves); eine strukturelle Aufteilung in mehrere Stores ist nicht erfolgt, weil sie ohne Profiling auf einem Gerät nicht belegbar besser wäre.
- **PIN-Bremse** gilt jetzt für App-Sperre und gesperrte Kategorien (`PINThrottle`, übersteht Neustarts).
- **Segmentierer**: Zeitsprünge (rückwärts, >30 s vor) beenden das Segment mit begrenzter Dauer und setzen eine Diskontinuität; HLS-Playlist trägt `EXT-X-DISCONTINUITY-SEQUENCE`.
- **Backup-Import** entfernt Inhalte von Zugängen, die nicht im Backup stehen, und setzt Favoriten neu.
- **UI-Tests** laufen als eigener CI-Job (`ui-tests`), Seitentitel der tvOS-Hauptseiten sind ausgeblendet (eigene Überschriften).

## Nachtrag 8 (Trailer ohne WebKit, EPG-Tempo)
- Trailer: Android bettet YouTube per WebView ein; tvOS hat kein WebKit. Neu: TMDB liefert den YouTube-Schlüssel (nur echter Trailer, DE bevorzugt, wie Android), ein vom Nutzer eingetragener Invidious-Server (https) liefert eine MP4-Mischspur, AVPlayer spielt sie. Ohne Server-Eintrag kein Trailer-Knopf. Abhängig von der Verfügbarkeit des Servers; öffentliche Instanzen sind oft instabil. Nicht auf einem Gerät geprüft.
- EPG: Datumsumrechnung ohne DateFormatter und nur für Treffer; 150 000 Sendungen im CI-Simulator 38,4 s → 1,4 s.
- Speicher: 180 000 Sender belegen ca. 64 MB (CI-Simulator).

## Nachtrag 9 (v1.8.0)
- Länderfilter: Eintrag „Sonstige Länder“ (Code `OTHER`) blendet Gruppen/Inhalte ohne erkanntes Land aus (Listen und optional Import).
- tvOS Live: eigener Player statt Apple-Player; Hoch/Runter = Sender (Android `LiveSession.zap`, Umbruch, Reihenfolge = zuletzt geöffnete Liste), Links = Quick Zap, OK/Rechts = Overlay, Sender-Banner mit Jetzt/Danach, 450 ms Entprellung. Filme/Serien bleiben im Apple-Player (Scrubbing, Tonspuren, Untertitel nativ).
- tvOS UI: Standardschrift (Android-TV-Proportionen: 960×540 dp ≈ 1920×1080 pt), moderat breitere Seitenleisten, größere Karten. Ein erzwungenes xxxLarge (v1.8.0) war auf dem Gerät zu groß und wurde zurückgenommen.
