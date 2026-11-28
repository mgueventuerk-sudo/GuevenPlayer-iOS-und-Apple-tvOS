# Android → Apple TV: Stand der Portierung

**Alles hier ist ungebaut und ungetestet** (kein Swift/Xcode in der Entwicklungsumgebung). Prüfstand: XCTest (`Tests/`) und echter Apple TV.

## Umgesetzt (gegen den Kotlin-Code von Hand geprüft)
- Supervisor (Wiedergabe-Überwachung, Fallback-Ketten) – `Supervisor.swift`, `Player.swift`
- Matching: GuardedUnion, Channel-/VodClusterer, iptv-org-Katalog, MatchKeys, NameRules, CategoryTopics – `Matching/`
- „Alle Zugänge“: Kanäle, Filme, Serien zusammengeführt; andere Zugänge als Ausweichquellen im Player
- Sport: Sendeliste, EPG-Abgleich, Senderfamilien-Zuteilung, Senderechte-Tabelle, Herkunftsangabe (`SportMatching`, `SportRights`)
- Einrichtung per Handy (QR, lokaler HTTP-Server, ChaCha20-Poly1305 im Browser, Throttling), tvOS-Sicherung/Wiederherstellung und Sucheingabe per Handy – `Setup/`

## Bereits vorher in iOS vorhanden
Catchup-URLs, `xt://`-Platzhalter, Backup-Kryptografie, Sleep-Timer, Autoplay, Quick-Zap, Erinnerungen, Aufnahme-Engine, TMDB, App-Sperre/Jugendschutz-PIN.

## Nicht umgesetzt (offen, Reihenfolge nach Nutzen)
SourceStats/ProofStore/KickoffCheck/SportChannelFinder/Bzzoiro/Sportmonks · EPG-Reparatur/Fingerprints · Verbindungsanzeige/AccountVerifier · Kanal-Gesundheitscheck · Home-Reihen „Jetzt live“/„Heute Abend“ · TMDB-Kataloge/Trailer/Rematch · CategoryTopics-UI · Favoriten-Reihenfolge · Crash-Report · Top-Shelf-Extension · tvOS-Fokus-/D-Pad-Feinschliff · SQLite/FTS/Paging (hohes Risiko, zuletzt).

## Technisch nicht portierbar
- WireGuard/VPN: Network Extension + Signing-Entitlements.
- LibVLC/ExoPlayer-Codecpfade: auf tvOS nur AVFoundation.
- Android-TV-Launcher/WatchNext: höchstens Top Shelf.
- Hintergrund-Aufnahme auf tvOS: vom System nicht erlaubt.
- Globaler Screenshot-Schutz: keine tvOS-API.
