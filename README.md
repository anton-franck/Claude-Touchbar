# ClaudeTouch

Claude Code von der Touch Bar aus steuern. Eine kleine native macOS-App (Swift, AppKit) für MacBooks mit Touch Bar.

## Was sie kann

- **Status auf einen Blick:** arbeitet, wartet, fertig, mit Laufzeit. Gelb heißt: Claude braucht dich.
- **Rückfragen beantworten:** Erlauben, Immer, Ablehnen. Der Inhalt der Anfrage (Befehl, Datei) läuft als Lauftext mit.
- **Usage-Ringe** für das 5-Stunden- und das Wochenlimit, dazu Kontext-Auslastung, Kosten und Reset-Countdown.
- **Mehrere Sitzungen:** Punkte links. Einmal tippen wählt die Sitzung, doppelt tippen holt ihr Terminalfenster nach vorn.
- **Diktieren:** Mikrofon gedrückt halten nutzt Claude Codes eigene Spracheingabe (`/voice hold`).
- **Modus, Modell und Effort** umschalten, **Prompt-Verlauf** zum erneuten Senden.
- **Eigene Befehle** global und pro Projekt, bearbeitbar im Einstellungsfenster.
- **Wischen** verkleinert die Leiste auf einen Claude-Knopf neben der normalen Control Strip. Antippen holt sie zurück.

## Voraussetzungen

- macOS mit Touch Bar (getestet auf MacBook Pro 13" M1)
- Xcode Command Line Tools (`xcode-select --install`)
- `jq` unter `/usr/bin/jq` (ab macOS 15 dabei)
- Claude Code

## Installation

```sh
git clone https://github.com/anton-franck/Claude-Touchbar.git
cd Claude-Touchbar
./build.sh
open ~/Applications/ClaudeTouch.app
```

`build.sh` baut die App nach `~/Applications/ClaudeTouch.app` und kopiert `hook.sh` und `statusline.sh` nach `~/.claude/touchbar/`.

Danach die Hooks und die Statuszeile in `~/.claude/settings.json` eintragen. Die Vorlage liegt in [`examples/settings-snippet.json`](examples/settings-snippet.json). Hast du dort schon eigene Hooks, ergänze die Einträge, statt die Datei zu ersetzen.

Beim ersten Start fragt macOS nach **Bedienungshilfen**. Die Freigabe braucht die App, um Tasten ans Terminal zu schicken.

### Signatur

`build.sh` signiert mit einem Zertifikat namens „ClaudeTouch Local Signing“, falls es im Schlüsselbund liegt, sonst ad hoc. Mit Ad-hoc-Signatur verlangt macOS die Bedienungshilfen-Freigabe nach jedem Neubau erneut. Ein selbst erstelltes Code-Signing-Zertifikat (Schlüsselbundverwaltung → Zertifikatsassistent → Zertifikat erstellen, Typ „Codesignatur“) mit diesem Namen verhindert das.

## Befehle

Globale Befehle liegen in `~/.claude/touchbar/buttons.json`, Projekt-Befehle in `<projekt>/.claude/touchbar.json`. Am einfachsten bearbeitest du sie im Einstellungsfenster (Menüleiste → ✳︎ → Einstellungen…). Beispiele: [`examples/`](examples/).

```json
[{ "title": "Tests", "symbol": "checkmark.seal", "text": "führ die Tests aus\n" }]
```

`text` wird getippt (`\n` schickt ab), alternativ `key` für eine Taste wie `esc` oder `shift-tab`. `symbol` ist ein SF-Symbol-Name.

## Wie es funktioniert

Die Hooks schreiben pro Sitzung das letzte Ereignis nach `~/.claude/touchbar/sessions/`, die Statuszeile die Usage-Daten (sie gibt im Terminal nichts aus). Die App liest diese Dateien und schickt Eingaben als Tastendrücke ans Terminal.

Für die Touch Bar nutzt die App private AppKit-APIs (`presentSystemModalTouchBar`), damit die Leiste in jeder App sichtbar bleibt. Das ist nicht App-Store-tauglich und kann mit einem macOS-Update brechen.
