#!/bin/sh
# Claude-Code-Statuszeile: speichert nur die Daten für ClaudeTouch (pro Sitzung), zeigt im Terminal nichts an.
d="$HOME/.claude/touchbar/sessions"; mkdir -p "$d"
t="$d/.st.$$"; cat > "$t"
id=$(/usr/bin/jq -r '.session_id // "default"' "$t" 2>/dev/null)
mv "$t" "$d/${id:-default}.status.json"
