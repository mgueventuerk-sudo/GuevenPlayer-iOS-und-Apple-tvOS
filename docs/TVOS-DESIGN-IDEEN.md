# tvOS-Design, UX und Logik: Ideenspeicher

Stand 2026-12-12. Das sind Ideen nach Apples tvOS-HIG und noch keine Aufgaben. Die Punkte sind nicht auf einem echten Apple TV geprüft.

## Umsetzungsstand (2026-12-12)
- 1 erledigt: sechs unreferenzierte Icon-Ebenen-Bilder entfernt (Ursache von "unassigned children"). Top-Shelf-Erweiterung offen.
- 8 teilweise: Now Playing (`MPNowPlayingInfoCenter`) eingebaut. Top-Shelf-Erweiterung, Siri-Suche, Profile offen.
- 6 teilweise: Tab-Leiste meldet den gewählten Tab an VoiceOver.
- 5, 3, 4, 7 im Code schon vorhanden (Glass über `glassSurface`, Fokus-Stile, `contextMenu`, `onExitCommand`). Die eigene Tab-Leiste bleibt bewusst, weil die System-Leiste "Mehr" abschnitt.
- 2, 9 offen: ohne Gerät und Layout-Messung nicht sicher änderbar.

## Empfohlene Reihenfolge
1. App-Icon (Ebenen) und Top Shelf. Die CI meldet "unassigned children" in `Assets.xcassets`.
2. Layout-Befunde (Tab "Mehr" × "D", Randband bei langen Namen) und Safe-Area (60 pt oben/unten, 80 pt seitlich).
3. Native Fokus-Effekte (`.buttonStyle(.card)`, Parallax) statt eigener Skalierung; `defaultFocus`, Fokus-Wiederherstellung nach "Zurück".
4. Player prüfen: Siri-Remote-Gesten, Info-Panel, Untertitel- und Audio-Menü, Now Playing.
5. Liquid Glass (tvOS 26) für eigene schwebende Bedienelemente. Eigene Flächen wie `Color.white.opacity(0.06)` durch Systemmaterial ersetzen. Kein Glass auf Karten oder Inhalt.
6. Accessibility-Audit: VoiceOver-Labels, Reduce Motion, Increase Contrast, `performAccessibilityAudit`.

## Design-Sprache
- Systemfarben und semantische Farben, Hell- und Dunkelmodus, Kontrast mindestens 4,5 : 1.
- SF-Textstile statt fester Größen, nichts unter etwa 29 pt.

## Fokus
- `focusSection` für ungleich große Zeilen, kein Fokus-Trap.
- Menü-Taste: von der Wurzel verlässt sie die App, sonst eine Ebene zurück.

## Layout
- Lange Namen kontrolliert kürzen (`lineLimit`, `minimumScaleFactor`).

## Navigation
- System-`TabView` mit `.sidebarAdaptable`, höchstens 7 Tabs.
- `contextMenu` (Lang-Klick) für Favorit, Erinnerung, Aufnahme.

## Player
- `AVPlayerViewController` liefert Systemgesten, Scrubbing, Menüs, Now Playing. Eigene Bedienlogik kann Systemgesten verlieren.
- Live-TV: Hoch/Runter wechselt den Sender, Klick zeigt das EPG-Overlay.

## Systemintegration
- Top-Shelf-Erweiterung ("Weiterschauen", "Läuft jetzt"), `MPNowPlayingInfoCenter`, Siri-Suche.
- tvOS-Profile (`TVUserManager`) und Keychain-Sync.

## Logik und Zustände
- Jede Liste mit Laden, Leer, Fehler, Offline; Skeletons statt Spinner.
- Fokus und Scrollposition nach App-Wechsel wiederherstellen.

## Verifikation
TestFlight auf echtem Apple TV, Screenshots in Hell und Dunkel, Accessibility Inspector.
