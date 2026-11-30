# Design-System "Aurora" (D3)

- **Hintergrund:** `BrandBackdrop` – tiefes Blauschwarz mit radialen Violett-/Cyan-Verläufen.
- **Flächen:** `Brand.panel` / `Brand.panelLight` (transluzent), Radius `Studio.radius` = 28, `GlassPanel`.
- **Akzent:** `Brand.violet` → `Brand.yellow` (hellcyan) als `accent`-Verlauf; Uhrzeiten und Überschriften-Akzente in Cyan.
- **Fokus:** `GuevenCardButtonStyle` – weißer 4-pt-Ring plus violetter Glow.
- **Schrift:** SF; tvOS-Stufen `Font.tvTiny` (24), `Font.tvSmall` (27); Titel `.title3`/`.headline`.
- **Text:** Primär weiß; Zweittext `Color.dimText` (weiß 82 %), nie `.secondary` auf Aurora-Flächen.
- **Bekannte Abweichung von impeccable:** selbstgebaute Glas-Flächen statt System-Materialien (bewusst, Aurora-Look).
