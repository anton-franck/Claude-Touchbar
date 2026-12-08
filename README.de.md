# ClaudeTouch

[English](README.md) · **Deutsch**

Claude Code von der Touch Bar aus steuern. Eine kleine native macOS-App (Swift, AppKit) für MacBooks mit Touch Bar. Getestet auf einem MacBook Pro 13" M1.

Die App gibt es auf Deutsch und Englisch, sie folgt der Systemsprache.

## Was sie kann

- **Status auf einen Blick:** arbeitet, wartet, fertig, mit Laufzeit. Gelb heißt: Claude braucht dich.
- **Rückfragen beantworten:** Erlauben, Immer, Ablehnen. Der Inhalt der Anfrage (Befehl, Datei) läuft als Lauftext mit.
- **Usage-Ringe** für das 5-Stunden- und das Wochenlimit, dazu Kontext-Auslastung, Kosten und Reset-Countdown.
- **Mehrere Sitzungen:** Punkte links. Einmal tippen wählt die Sitzung, doppelt tippen holt ihr Terminalfenster nach vorn.
- **Diktieren:** Mikrofon gedrückt halten nutzt Claude Codes eigene Spracheingabe (`/voice hold`).
- **Modus, Modell und Effort** umschalten, **Prompt-Verlauf** zum erneuten Senden.
- **Eigene Befehle** global und pro Projekt, bearbeitbar im Einstellungsfenster.
- **Wischen** verkleinert die Leiste auf einen Claude-Knopf neben der normalen Control Strip. Antippen holt sie zurück.

## Download

1. [`ClaudeTouch.zip` vom neuesten Release](https://github.com/anton-franck/Claude-Touchbar/releases/latest) laden, entpacken und `ClaudeTouch.app` nach „Programme“ ziehen.
2. Öffnen. Die App ist nicht von Apple beglaubigt, deshalb blockt macOS den ersten Start. Dann unter Systemeinstellungen → Datenschutz & Sicherheit ganz unten auf „Dennoch öffnen“ klicken.
3. Im Einstellungsfenster auf **Mit Claude Code verbinden** klicken. Das trägt Hooks und Statuszeile in `~/.claude/settings.json` ein (mit Sicherung) und legt die Skripte nach `~/.claude/touchbar/`.
4. **Bedienungshilfen** erlauben, wenn macOS fragt. Die App braucht das, um Tasten ans Terminal zu schicken.
5. Laufende Claude-Code-Sitzungen neu starten.

Läuft ab macOS 14, auf Apple Silicon und Intel. Unter macOS 14 zusätzlich `brew install jq`.

## Selbst bauen

Braucht die Xcode Command Line Tools (`xcode-select --install`) und `jq` (ab macOS 15 dabei, unter macOS 14 `brew install jq`).

```sh
git clone https://github.com/anton-franck/Claude-Touchbar.git
cd Claude-Touchbar
./build.sh
open ~/Applications/ClaudeTouch.app
```

Beim ersten Start öffnen sich die Einstellungen, dort wie oben verbinden. Wer die Hooks lieber von Hand einträgt: Vorlage in [`examples/settings-snippet.json`](examples/settings-snippet.json).

### Release veröffentlichen

Ein Tag pushen, den Rest erledigt GitHub Actions (`.github/workflows/release.yml`): Es baut mit `release.sh` eine Universal-App und hängt `ClaudeTouch.zip` an ein neues Release.

```sh
git tag v0.2 && git push origin v0.2
```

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
