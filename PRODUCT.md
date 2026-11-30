# Produkt: GuevenPlayer (tvOS / iOS)

**Was:** IPTV-Player (Live-TV, EPG, Filme, Serien, Aufnahmen) als SwiftUI-Port der Android-App. Hauptziel ist Apple TV.
**Nutzer:** Privatnutzer im Wohnzimmer, Bedienung mit Siri Remote, Lesen aus ca. 3 m. Meist deutschsprachig, oft türkische/arabische Sender.
**Plattform-Regeln (überschreiben die Touch-Annahmen von impeccable `ios.md`):**
- tvOS: Fokus statt Touch. Jedes bedienbare Element ist fokussierbar, der Fokus ist deutlich sichtbar (weißer Ring + Glow).
- Kein 44-pt-Touch-Ziel, kein Edge-Swipe; stattdessen Zurück-Taste (Menü) schließt genau eine Ebene.
- Mindestschrift tvOS: 24 pt (Nebentext), 27 pt (Sekundärtext), Fließtext ab 29 pt. Zweittext mindestens 4,5:1 Kontrast auf der Aurora-Fläche.
- Keine Hover-Affordances, keine winzigen Badges ohne Text.
**Ton:** ruhig, dunkel, modern ("Aurora"), Inhalt (Sender, Sendung, Uhrzeit) hat Vorrang vor Dekoration.
**Nicht-Ziele:** Browser-Look, Karten in Karten, Pixel-Art, aufdringliche Animationen.
**Datenschutz:** Keine Telemetrie, keine Daten nach Deinstallation.
