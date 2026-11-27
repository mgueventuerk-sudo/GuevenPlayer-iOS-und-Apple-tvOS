# GuevenPlayer UI/UX-Logiktest

**Datum:** 27.11.2026  
**Projekt:** `/Users/devin/repos/guevenplayer-ios`  
**Getestete Builds:** vorhandene Debug-Simulator-Builds vom 26.11.2026, unverändert  
**Geräte:** iPhone 17 iOS 26.5, iPad Air 11-inch iOS 26.5, Apple TV 4K tvOS 26.5  
**Demo-Modus:** `-demoData`  
**Quellcode:** nicht verändert

## Kurzfazit

Die iPhone-Grundnavigation ist weitgehend funktional: Start, Live-TV, Guide, Suche und Einstellungen sind erreichbar; der MP4-Demofilm startet sichtbar bei etwa 20 %. Auf iPad wirken Start und Guide deutlich stabiler als in früheren Ständen.

Es gibt jedoch weiterhin einen kritischen iPhone-Playerdefekt und mehrere schwerwiegende tvOS-UX-/Fokusprobleme. tvOS ist aktuell nicht abnahmereif: Live/Filme starten standardmäßig mit geöffneter Suchtastatur, Menu/Zurück erzeugt zusätzliche Sidebar-Ebenen statt sauber zurückzuführen, Guide-Buttons sind unbeschriftet/leserlich leer und Film-Detailinhalte stehen großteils außerhalb des sichtbaren Bereichs.

## Eindeutige Defekte

### D1 — iPhone: Filmplayer lässt sich nach Ende nicht über X schließen

**Schweregrad:** kritisch  
**Plattform:** iPhone  
**Repro:**
1. Frisch mit `-demoData` starten.
2. Filme → Demo Film → Abspielen.
3. Warten, bis die 10-Sekunden-MP4 am Ende ist.
4. Oben links auf X tippen.

**Erwartet:** Player schließt zurück zur Filmdetailansicht.  
**Ist:** X reagiert auch bei wiederholten präzisen Tippen nicht; der Player bleibt eine Sackgasse. In derselben Situation bleibt zudem das Pause-Symbol sichtbar, obwohl die Wiedergabe bereits am Ende ist. Für weitere Tests musste die App beendet und neu gestartet werden.

![iPhone Filmplayer schließt nicht](https://app.devin.ai/attachments/d35ab086-6b67-496f-8be6-6eaa19d8bf35/logic-iphone-movie-player-close-stuck.png#w=1600&h=1200)

### D2 — iPhone: Filmdetail zeigt „0 Min.“ für die 10-Sekunden-MP4

**Schweregrad:** mittel  
**Plattform:** iPhone  
**Repro:** Filme → Demo Film.  
**Erwartet:** sinnvolle Laufzeit wie „10 Sek.“ oder „0:10“.  
**Ist:** Anzeige „0 Min.“ — technisch vermutlich ganzzahlige Minutenrundung, für kurze Inhalte aber falsch/irreführend.

![Filmdetail mit 0 Minuten](https://app.devin.ai/attachments/6f5624d9-06b1-4c4a-a313-e59be06bd28f/logic-iphone-movie-zero-minutes.png#w=1600&h=1200)

### D3 — tvOS: Live-TV und Filme öffnen sofort mit Suchtastatur und verdecktem Inhalt

**Schweregrad:** hoch  
**Plattform:** Apple TV  
**Repro:**
1. tvOS-App mit `-demoData` starten.
2. In der oberen Leiste Live-TV oder Filme auswählen.

**Erwartet:** Inhalte sind direkt sichtbar und mit der Siri Remote fokussierbar.  
**Ist:** Die Suchtastatur öffnet sofort und dominiert den oberen Bereich. Bei Live-TV konnte die Senderzeile mit wiederholtem Nach-unten nicht fokussiert werden; bei Filmen wurde der Film erst sichtbar, nachdem Menu/Escape mehrfach gedrückt wurde. Das ist für einen TV-Einstieg unerwartet und stark blockierend.

![tvOS Live-Suchtastatur](https://app.devin.ai/attachments/eee4619a-4b32-40d4-91b5-036ff89c1eb0/logic-tvos-live-search-focus.png#w=1600&h=1200)

### D4 — tvOS: Menu/Zurück erzeugt falsche Navigationsebene

**Schweregrad:** hoch  
**Plattform:** Apple TV  
**Repro:** Live-TV öffnen → Escape/Menu drücken.  
**Erwartet:** Suche/Tastatur wird zuerst geschlossen oder die App geht eine logische Ebene zurück.  
**Ist:** Der erste Menu/Escape öffnet bzw. zeigt eine seitliche Filter-/Kategorien-Sidebar über der geöffneten Tastatur; erst ein weiterer Druck entfernt diese Ebene. Die Zurück-Hierarchie ist dadurch unklar und wirkt wie verschachtelte Sackgassen.

### D5 — tvOS: Guide-Tagesbuttons sind visuell leer

**Schweregrad:** mittel  
**Plattform:** Apple TV  
**Repro:** Obere Leiste → Guide.  
**Erwartet:** „Voriger Tag“/„Nächster Tag“ oder gleichwertige Labels sind lesbar.  
**Ist:** Die gelben Pill-Buttons links und rechts vom Datum sind ohne sichtbare Beschriftung. EPG-Zeilen sind außerdem stark abgeschnitten, aber grundsätzlich erkennbar.

![tvOS Guide leere Buttons](https://app.devin.ai/attachments/b21c6140-eb69-4c7a-b1dd-fe35511b8e4b/logic-tvos-guide-blank-buttons.png#w=1600&h=1200)

### D6 — tvOS: Filmmetadaten brechen zeichenweise vertikal um

**Schweregrad:** mittel  
**Plattform:** Apple TV  
**Repro:** Filme öffnen, ggf. zweimal Menu/Escape, bis der Demo Film sichtbar wird.  
**Erwartet:** Titel, Jahr, Rating und Badges stehen in lesbaren Zeilen.  
**Ist:** Die Jahreszahl bzw. Metadaten erscheinen zeichenweise untereinander, dadurch praktisch unleserlich.

![tvOS Filmkarte vertikaler Text](https://app.devin.ai/attachments/cc98e326-a44c-4a98-93c6-9eae2a8db1b9/logic-tvos-movie-card-vertical-text.png#w=1600&h=1200)

### D7 — tvOS: Filmdetail startet mit Inhalt außerhalb des sichtbaren Bereichs

**Schweregrad:** hoch  
**Plattform:** Apple TV  
**Repro:** Filme → Demo Film fokussieren → Auswählen.  
**Erwartet:** Backdrop, Titel, Metadaten und Play-Button sind sichtbar/fokussierbar.  
**Ist:** Großer leerer Platzhalter, Titel erst am unteren Bildschirmrand abgeschnitten; zentrale Detailinhalte liegen initial außerhalb des Viewports.

![tvOS Filmdetail außerhalb des Viewports](https://app.devin.ai/attachments/7031f4a7-3c1b-4892-b806-08f60eba1214/logic-tvos-movie-detail-offscreen.png#w=1600&h=1200)

## Als bestanden geprüft / keine konkreten Defekte beobachtet

- iPhone Start/Home lädt mit Demo-Inhalten, korrekten Zählern und Weiterschauen.
- iPhone Tab-Navigation: Start, Live-TV, Guide, Filme und Mehr erreichbar.
- iPhone Live-Liste und EPG-Zeilen sichtbar; Player-Overlay lässt sich einblenden.
- iPhone Live-Player konnte nach einem HLS-Fehler geschlossen werden.
- iPhone Guide öffnet bei aktueller Zeit; Sender-Spalte bleibt beim horizontalen Scrollen fixiert.
- iPhone MP4-Demofilm startet sichtbar bei etwa 20 %/2–3 Sekunden.
- iPhone Suche findet Film, Sender und Serie; Bereichsfilter sichtbar.
- iPhone Einstellungen sind erreichbar und lesbar.
- iPad Start und Guide öffnen korrekt; Guide zeigt aktuelle Zeit und lesbare Sender/Programme.

## Verbesserungsvorschläge, keine eindeutigen Defekte

- **Intro überspringen bei 10-Sekunden-Demo:** Der Button erscheint bereits bei einem 10-Sekunden-Clip. Für sehr kurze Inhalte sollte er unterdrückt oder sinnvoll begrenzt werden.
- **iPhone Guide:** Das aktuelle Programm ist initial nur teilweise sichtbar. Etwas mehr horizontaler Kontext um die aktuelle Zeit würde die Orientierung verbessern.
- **tvOS Suche:** Suche sollte nicht automatisch beim ersten Betreten von Live/Filme geöffnet werden, sondern erst über eine explizite Suchaktion.
- **tvOS Fokusfeedback:** Fokus ist teilweise sichtbar, aber nicht immer eindeutig; eine stärkere Hervorhebung würde die Remote-Navigation erleichtern.

## Nicht oder nur eingeschränkt testbar

- Erfolgreiche Live-HLS-Wiedergabe: weiterhin Simulator-HLS-Problem; MP4 läuft dagegen im selben iPhone-Simulator.
- tvOS-Player, PiP, Pause/Seek und Menu im Player: wegen der schwerwiegenden tvOS-Navigations-/Detailbefunde nicht sinnvoll vollständig erreichbar.
- Serien-Detail auf tvOS: wegen Zeit- und Fokusproblemen nicht vollständig geprüft.
- Echte Xtream-/M3U-Zugänge, Aufnahmeausführung, Voice Search und physische Siri Remote nicht testbar.

## Priorisierter Umsetzungsplan

1. **P0 — iPhone-Player-Sackgasse beheben:** X/Schließen nach Ende und Ende-Zustand korrekt behandeln; anschließend Film/Live/Episode erneut manuell testen.
2. **P0 — tvOS-Navigationsmodell korrigieren:** Keine automatische Suchtastatur beim Tab-Einstieg; Menu/Zurück muss zuerst Tastatur/Detail schließen und keine unerwartete Sidebar-Ebene erzeugen.
3. **P1 — tvOS-Layout reparieren:** Filmdetail innerhalb des Safe Area/Viewport positionieren, Filmkarten-Metadaten horizontal lesbar machen, Guide-Buttons beschriften/kontrastieren.
4. **P1 — tvOS-Fokus testen:** Live-Sender, Filmkarten, Detail-Buttons und Player-Controls mit ausschließlich Siri-Remote-Tasten vollständig durchlaufen.
5. **P2 — Kurze Inhalte robust formatieren:** Laufzeiten unter einer Minute als Sekunden bzw. `mm:ss` anzeigen; Intro-Skip bei sehr kurzen Assets unterdrücken.
6. **P2 — Abschlussabnahme:** iPhone/iPad/tvOS erneut mit frischem `-demoData` und zusätzlich physischem Apple TV oder Remote-Test prüfen.
