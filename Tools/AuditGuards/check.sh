#!/bin/sh
# Quellcode-Wächter für die tvOS-App: bricht ab, sobald sich Attrappen, Absturzrisiken oder Log-Lecks einschleichen.
# Läuft auf Linux (grep) und braucht kein Xcode. Ausnahmen stehen bewusst in dieser Datei, nicht verstreut im Code.
cd "$(dirname "$0")/../.." || exit 2
fail=0
rule() { # Titel, Muster, optionale Ausnahme (grep -v)
  hits=$(grep -rnE --include=*.swift "$2" Sources | grep -vE "${3:-^\$never}" )
  if [ -n "$hits" ]; then echo "VERLETZT: $1"; echo "$hits" | head -10; fail=1; else echo "ok: $1"; fi
}
rule "Keine TODO/FIXME/HACK-Marker"            '\b(TODO|FIXME|HACK)\b'
rule "Kein fatalError/preconditionFailure"     'fatalError\(|preconditionFailure\('
rule "Kein try! (außer Regex-Literal)"         'try!' 'Sources/Matching/TextFold.swift'
rule "Kein print() statt AppLog"               '(^|[^a-zA-Z_.])print\('
rule "Keine leeren catch-Blöcke"               'catch *\{ *\}'
rule "Timer.scheduledTimer nur mit [weak self]" 'scheduledTimer' '\[weak self\]'
rule "Keine Passwörter im Log"                 'AppLog\.shared\.[a-z]+\(.*(password|passwort|apiKey)[A-Za-z]*\)' 'Passwort fehlt'
rule "Kein Force-Cast as!"                     ' as! '
rule "C-Rückrufe von libmpv als freie Funktion (Closure erbt @MainActor → SIGTRAP)" 'mpv_set_wakeup_callback\([^,]+, *\{'
rule "Chip-Schrift nie fest auf Color.primary (weiß auf weißem Fokus-Feld, unlesbar)" 'foregroundStyle\(.*\? .*: *Color\.primary\)' 'program\.isLive \? Color\.white'
# Demo-/Mock-Daten dürfen nur hinter dem Startargument -demoData hängen.
for sym in seedDemoData seedLargeDemoData seedStressDemoData seedMockStreams; do
  calls=$(grep -rn --include=*.swift "$sym(" Sources | grep -v "func $sym")
  gated=$(grep -rn -B6 --include=*.swift "$sym(" Sources | grep -c "demoData")
  if [ -n "$calls" ] && [ "$gated" -eq 0 ]; then echo "VERLETZT: $sym ohne -demoData-Schutz"; echo "$calls"; fail=1; else echo "ok: $sym nur hinter -demoData"; fi
done
exit $fail
