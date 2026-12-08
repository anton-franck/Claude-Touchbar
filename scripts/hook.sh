#!/bin/sh
# Claude-Code-Hook für ClaudeTouch: legt pro Sitzung das letzte Event ab.
#   <id>.hook.json  letztes Event (+ ct_pid = Prozess der Sitzung)
#   <id>.tool.json  letzter PreToolUse (Inhalt der nächsten Rückfrage)
#   <id>.submit     Zeitpunkt des letzten abgeschickten Prompts
d="$HOME/.claude/touchbar/sessions"; mkdir -p "$d"
PATH="/usr/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
t="$d/.in.$$"; cat > "$t"

set -- $(jq -r '[(.session_id // "default"), (.hook_event_name // "-")] | @tsv' "$t" 2>/dev/null)
id="${1:-default}"; ev="${2:--}"

# claude-Prozess suchen, damit beendete Sitzungen verschwinden
p=$PPID
for _ in 1 2 3 4; do
  case "$(ps -o comm= -p "$p" 2>/dev/null)" in *claude*) break ;; esac
  p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); [ -n "$p" ] || { p=0; break; }
done

jq -c --argjson pid "${p:-0}" '. + {ct_pid: $pid}' "$t" > "$t.j" 2>/dev/null && mv "$t.j" "$d/$id.hook.json"
case "$ev" in
  PreToolUse) cp "$d/$id.hook.json" "$d/$id.tool.$$" && mv "$d/$id.tool.$$" "$d/$id.tool.json" ;;
  UserPromptSubmit) date +%s > "$d/$id.submit" ;;
esac
rm -f "$t" "$t.j"
exit 0
