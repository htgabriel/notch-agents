#!/bin/zsh
# Simulates Claude Code hooks against a local collector, to try out the notch app.
# Usage: test/simulate.sh [sessions|permission|clear]
U=${NOTCH_URL:-http://127.0.0.1:8787}
T=${NOTCH_TOKEN:-dev}
hook() { curl -s -m "${3:-5}" -H "Authorization: Bearer $T" -H 'Content-Type: application/json' -d "$2" "$U/hook?$1"; echo; }

MAC=aaaa1111-0000-0000-0000-000000000001
VPS=bbbb2222-0000-0000-0000-000000000002
DONE=cccc3333-0000-0000-0000-000000000003

case "${1:-sessions}" in
  sessions)
    hook 'source=mac&host=macbook' "{\"session_id\":\"$MAC\",\"hook_event_name\":\"UserPromptSubmit\",\"cwd\":\"$HOME/shop\",\"prompt\":\"Fix the cart bug\"}"
    hook 'source=mac&host=macbook' "{\"session_id\":\"$MAC\",\"hook_event_name\":\"PreToolUse\",\"cwd\":\"$HOME/shop\",\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"src/screens/Checkout.tsx\"}}"
    hook 'source=vps&host=vps' "{\"session_id\":\"$VPS\",\"hook_event_name\":\"UserPromptSubmit\",\"cwd\":\"/home/agent/api\",\"prompt\":\"Run the nightly migration\"}"
    hook 'source=vps&host=vps' "{\"session_id\":\"$DONE\",\"hook_event_name\":\"Stop\",\"cwd\":\"/home/agent/site\",\"last_assistant_message\":\"Finished the login refactor. 12 tests passing.\"}"
    ;;
  permission)  # a permission request from the local session; waits for your answer in the notch
    hook 'source=mac&host=macbook' "{\"session_id\":\"$MAC\",\"hook_event_name\":\"PermissionRequest\",\"cwd\":\"$HOME/shop\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"npm install zod\"}}" 600
    ;;
  clear)
    for id in $MAC $VPS $DONE; do curl -s -X DELETE -H "Authorization: Bearer $T" "$U/sessions/$id"; echo; done
    ;;
  *) echo "usage: $0 [sessions|permission|clear]"; exit 1 ;;
esac
