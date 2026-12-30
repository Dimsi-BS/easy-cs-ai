#!/usr/bin/env bash
# The conversation through the chat route of LibreChat, shared by the scenarios multi-vm.sh and lifecycle.sh, see
# tests/integration/README.md#the-conversation-through-librechat. Written, not run on a VM.
# This file is meant to be sourced, not executed.

# libre_chat_conversation <port> <endpoint> <model> <email> <password> <command…>: a conversation through the chat route
# of the LibreChat that listens on 127.0.0.1:<port>, as its web page holds one (the routes of LibreChat 0.8.7, the
# version libre-chat.sh pins). <command…> runs, on the machine of LibreChat, the bash script it reads on its standard
# input and prints what that script prints (the `ssh` of vm.sh). The test account <email> logs in, the message is
# posted to the endpoint (POST /api/agents/chat/<endpoint>: the generation starts on the server, the answer is its
# stream and conversation ids), the SSE stream of the generation is followed until its final event (a 404 when it is
# already over), then the conversation is read back (GET /api/messages/<conversation>). Prints `reply` when the
# conversation holds a reply of the model with text and no error, else what went wrong. An error of the engine (a
# refused key or certificate) is no failed request: LibreChat stores it as an error part of the reply. The password
# goes on the standard input of jq here, of the SSH connection, then of curl there: on no command line.
libre_chat_conversation() {
    local port="$1" endpoint="$2" model="$3" email="$4" password="$5"
    shift 5
    {
        printf 'port=%q endpoint=%q model=%q text=%q\n' "$port" "$endpoint" "$model" "${LIBRE_CHAT_MESSAGE:-Say hello in one short sentence.}"
        printf 'login=%q\n' "$(printf '%s' "$password" | jq -Rsc --arg e "$email" '{email: $e, password: .}')"
        cat <<'SH'
api="http://127.0.0.1:$port/api"
# the routes of /api/agents refuse a client that is not a browser (middleware uaParser: 'Illegal request')
ua='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36'
# LibreChat answers 429 after 7 logins in 5 minutes (LOGIN_MAX), and every conversation of a scenario logs in: wait for the window
tok=""
for _ in 1 2 3 4 5 6 7 8; do
    tok="$(printf '%s' "$login" | curl -s -X POST "$api/auth/login" -A "$ua" -H 'Content-Type: application/json' --data-binary @- | jq -r '.token // empty' 2>/dev/null)"
    [[ -z "$tok" ]] || break
    sleep 40
done
[[ -n "$tok" ]] || { echo 'the test account does not log in'; exit 0; }
body="$(jq -nc --arg id "$(cat /proc/sys/kernel/random/uuid)" --arg e "$endpoint" --arg m "$model" --arg t "$text" '{
    text: $t, sender: "User", isCreatedByUser: true, messageId: $id,
    parentMessageId: "00000000-0000-0000-0000-000000000000", conversationId: null,
    endpoint: $e, endpointType: "custom", model: $m }')"
started="$(curl -s -X POST "$api/agents/chat/$endpoint" -A "$ua" -H "Authorization: Bearer $tok" -H 'Content-Type: application/json' -d "$body")"
stream_id="$(jq -r '.streamId // empty' <<<"$started" 2>/dev/null)"
convo="$(jq -r '.conversationId // empty' <<<"$started" 2>/dev/null)"
if [[ -z "$stream_id" || -z "$convo" ]]; then
    echo "the chat route started no generation: $(tr -s '\n' ' ' <<<"$started" | head -c 200)"
    exit 0
fi
stream="$(curl -sN --max-time 300 "$api/agents/chat/stream/$stream_id" -A "$ua" -H "Authorization: Bearer $tok")"
case "$stream" in
*'"final":true'*) how='final event' ;;
*'event: error'*) how="error event: $(grep -m1 '^data:' <<<"$stream" | head -c 200)" ;;
*'Stream not found'*) how='over before the stream was followed' ;;
*) how='no final event within 300 s' ;;
esac
curl -s "$api/messages/$convo" -A "$ua" -H "Authorization: Bearer $tok" | jq -r --arg how "$how" '
    def text_of: ([.content[]? | select(.type == "text") | .text | if type == "object" then .value else . end | strings] | join("")) + ((.text // "") | strings);
    if type != "array" then "the conversation cannot be read (\($how))"
    else [.[] | select(.isCreatedByUser == false)] as $r
        | if ($r | length) == 0 then "no reply in the conversation (\($how))"
          elif any($r[]; .error == true or any(.content[]?; .type == "error")) then
              "an error in the reply (\($how)): " + ([$r[] | .content[]? | select(.type == "error") | .error | tostring] | join(" ") | gsub("\\s+"; " ") | .[0:200])
          elif any($r[]; (text_of | length) > 0) then "reply"
          else "an empty reply (\($how))" end
    end' 2>/dev/null || echo "the conversation cannot be read ($how)"
SH
    } | "$@"
}

# libre_chat_find_message <port> <email> <password> <marker> <command…>: `found` when a message of a conversation of the
# test account holds <marker>, else what went wrong. The messages written before an update are read back after it
# (the conversations are kept in the database of LibreChat): the scenario sends a message with LIBRE_CHAT_MESSAGE set to
# a text that holds the marker (see libre_chat_conversation), then asks for it again after the update. The password
# goes as in libre_chat_conversation.
libre_chat_find_message() {
    local port="$1" email="$2" password="$3" marker="$4"
    shift 4
    {
        printf 'port=%q marker=%q\n' "$port" "$marker"
        printf 'login=%q\n' "$(printf '%s' "$password" | jq -Rsc --arg e "$email" '{email: $e, password: .}')"
        cat <<'SH'
api="http://127.0.0.1:$port/api"
ua='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36'
tok=""
for _ in 1 2 3 4 5 6 7 8; do
    tok="$(printf '%s' "$login" | curl -s -X POST "$api/auth/login" -A "$ua" -H 'Content-Type: application/json' --data-binary @- | jq -r '.token // empty' 2>/dev/null)"
    [[ -n "$tok" ]] || { sleep 40; continue; }
    break
done
[[ -n "$tok" ]] || { echo 'the test account does not log in'; exit 0; }
convos="$(curl -s "$api/convos?limit=100" -A "$ua" -H "Authorization: Bearer $tok" | jq -r '(if type == "array" then . else (.conversations // []) end) | .[].conversationId' 2>/dev/null)"
[[ -n "$convos" ]] || { echo 'the account has no conversation'; exit 0; }
n=0
for c in $convos; do
    n=$((n + 1))
    if curl -s "$api/messages/$c" -A "$ua" -H "Authorization: Bearer $tok" | jq -e --arg m "$marker" 'type == "array" and any(.[]; ((.text // "") | strings | contains($m)) or any(.content[]?; (.text | if type == "object" then .value else . end | strings | contains($m))))' >/dev/null 2>&1; then
        echo found
        exit 0
    fi
done
echo "no message holds the marker in $n conversation(s)"
SH
    } | "$@"
}
