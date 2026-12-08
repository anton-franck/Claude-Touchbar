#!/bin/sh
# Claude-Code-Statuszeile: speichert nur die Daten für ClaudeTouch (pro Sitzung), zeigt im Terminal nichts an.
d="$HOME/.claude/touchbar/sessions"; mkdir -p "$d"
PATH="/usr/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
t="$d/.st.$$"; cat > "$t"
id=$(jq -r '.session_id // "default"' "$t" 2>/dev/null)
mv "$t" "$d/${id:-default}.status.json"
