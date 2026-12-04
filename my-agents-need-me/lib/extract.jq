# Audit window filter. Input: raw transcript lines (run with jq -nR).
# $mode "main": the main session transcript. Output: the window from the last human prompt.
# $mode "sub": one subagent transcript. Output: its entries at or after $start, or nothing.
# $last: the final assistant message, or "". $skip: a regex. Prompts that match it do not start a window.

def cap($n): if length > $n then .[0:$n] + " ...[cut]" else . end;

def parts: .message.content | if type == "array" then . else [] end;
def has_tool_result: any(parts[]; .type == "tool_result");
def has_text: any(parts[]; .type == "text");
def content_kind: .message.content | type;

def content_text:
  .message.content
  | if type == "string" then .
    elif type == "array" then
      [.[] | if .type == "text" then .text elif .type == "image" then "[image]" else empty end] | join("\n")
    else "" end;

def result_text:
  .content
  | if type == "string" then .
    elif type == "array" then [.[] | select(.type == "text") | .text] | join("\n")
    else tostring end;

# Strings that the client writes as user entries, but a person did not type.
def client_text:
  content_kind == "string"
  and (.message.content | test("^<(local-command-|task-notification|bash-stdout|bash-stderr)"));

def skipped: $skip != "" and (content_text | test($skip));

def is_notification:
  .origin.kind == "task-notification"
  or (content_kind == "string" and (.message.content | startswith("<task-notification>")));

# Transcripts with an origin field mark human prompts directly.
def human_strict:
  .type == "user" and .origin.kind == "human" and .isMeta != true
  and (content_kind == "string" or content_kind == "array") and (has_tool_result | not)
  and (skipped | not);

# Transcripts without an origin field.
def human_fallback:
  .type == "user" and .isMeta != true and .isSidechain != true
  and .isCompactSummary != true and .isVisibleInTranscriptOnly != true
  and (content_kind == "string" or has_text) and (has_tool_result | not)
  and (client_text | not) and (skipped | not);

# The list and the cost view that my-agents-need-me makes the orchestrator print. They are not evidence.
def own_output: test("\\A\\s*## (My agents need me|Audit cost)\n");

def tool_use_ids($name): [.[] | select(.type == "assistant") | parts[] | select(.type == "tool_use" and .name == $name) | .id];

def flat: if type == "array" then map(tostring) | join(", ") elif type == "string" then . else tojson end;

# Item ids that an AskUserQuestion question names: header "Item N", or question text that starts with "Item N".
def item_ids($header; $question):
  [(($header // "") | capture("^\\s*Item\\s+(?<n>[0-9]+)\\s*$"; "i")? | .n),
   (($question // "") | capture("^\\s*Item\\s+(?<n>[0-9]+)\\b"; "i")? | .n)]
  | map(tonumber) | unique;

# Input: a user entry. Output: one object per answer in its AskUserQuestion results. $ids: AskUserQuestion tool_use ids.
# Reads toolUseResult.answers. Without it, reads the "question"="answer" pairs in the result text.
def entry_answers($ids):
  . as $e
  | ($e.toolUseResult | if type == "object" then . else {} end) as $u
  | parts[]
  | select(.type == "tool_result" and .is_error != true and (.tool_use_id as $t | any($ids[]; . == $t)))
  | (if ($u.answers | type) == "object" then
       (($u.questions // []) | map(select(type == "object") | {key: (.question // "" | tostring), value: .header}) | from_entries) as $h
       | $u.answers | to_entries[] | {question: .key, header: $h[.key], answer: (.value | flat)}
     else
       result_text | [scan("\"([^\"]*)\"=\"([^\"]*)\"")][] | {question: .[0], header: null, answer: .[1]}
     end)
  | {ts: ($e.timestamp // null), question: (.question | cap(300)), header: .header,
     answer: (.answer | cap($ecap)), ids: item_ids(.header; .question)};

def render_answers($ids): entry_answers($ids) | "ANSWER: " + .question + " => " + .answer;

# The item ids of an AskUserQuestion call when every question names an item, else null.
def wizard_ids:
  [(.input.questions? // [])[]? | item_ids(.header?; .question?)] as $q
  | if ($q | length) > 0 and all($q[]; length > 0) then ($q | add | unique) else null end;

def render_assistant:
  parts[]
  | if .type == "text" then (if .text | own_output then empty else "ASSISTANT: " + .text end)
    elif .type == "tool_use" and .name == "AskUserQuestion" and wizard_ids != null then
      "WIZARD: asked the user about open items " + (wizard_ids | map(tostring) | join(", "))
    elif .type == "tool_use" then "TOOL_USE " + (.name // "unknown") + ": " + ((.input // {}) | tojson | cap($tcap))
    else empty end;

def render_errors:
  parts[] | select(.type == "tool_result" and .is_error == true) | "TOOL_ERROR: " + (result_text | cap($ecap));

def render_main($aids):
  if .type == "assistant" then render_assistant
  elif .type == "user" then
    if has_tool_result then render_errors, render_answers($aids)
    elif is_notification then "NOTIFICATION: " + (content_text | cap($ecap))
    else empty end
  else empty end;

def render_sub($aids):
  if .type == "assistant" then render_assistant
  elif .type == "user" then
    if has_tool_result then render_errors, render_answers($aids)
    elif is_notification then "NOTIFICATION: " + (content_text | cap($ecap))
    elif .isMeta != true then "PROMPT: " + (content_text | cap($tcap))
    else empty end
  else empty end;

# Keeps the start and the end of a long text and cuts the middle.
def budget($n):
  if length > $n then
    (($n / 2) | floor) as $h
    | {text: (.[0:$h] + "\n[... " + ((length - 2 * $h) | tostring) + " chars cut ...]\n" + .[length - $h:]), truncated: true}
  else {text: ., truncated: false} end;

def tool_use_count: [.[] | select(.type == "assistant") | parts[] | select(.type == "tool_use")] | length;

def main:
  . as $all
  | any(.[]; .type == "user" and has("origin")) as $has_origin
  | ([range(0; length) | select($all[.] | if $has_origin then human_strict else human_fallback end)] | last) as $hi
  | (if $hi == null then null else $all[$hi] end) as $human
  | (if $hi == null then $all else $all[$hi + 1:] end) as $win
  | (if $human == null then null else $human | content_text end) as $prompt
  | ($last | sub("\\A\\s+"; "") | sub("\\s+\\z"; "")) as $lm
  | ($all | tool_use_ids("AskUserQuestion")) as $aids
  | ([$win[] | render_main($aids)] | join("\n")) as $text
  | ($lm != "" and ($text | contains($lm) | not)) as $add_last
  | (if $add_last then ([$text, "ASSISTANT: " + $lm] | map(select(. != "")) | join("\n")) else $text end
     | budget($budget)) as $orch
  | {
      session_id: $sid,
      window_start: (if $human == null then ([$all[] | .timestamp // empty] | first) else $human.timestamp end),
      prompt: (if $prompt == null then null else $prompt | cap($pcap) end),
      truncated: ($orch.truncated or ($prompt != null and ($prompt | length) > $pcap)),
      tool_uses: ($win | tool_use_count),
      last_message_added: $add_last,
      orchestrator: $orch,
      # Wizard answers in the whole transcript, not only the window. The newest 40.
      answers: ([$all[] | select(.type == "user") | entry_answers($aids)] | .[-40:])
    };

def sub:
  . as $all
  | ($metaraw | fromjson? // null) as $meta
  | [$all[] | select(.type == "user" or .type == "assistant")] as $msgs
  | [$msgs[] | select($start == "" or ((.timestamp // "") >= $start))] as $win
  | ($msgs | tool_use_ids("AskUserQuestion")) as $aids
  | if ($win | length) == 0 then empty
    else
      ([$msgs[] | select(.type == "user" and content_kind == "string")] | first) as $task
      | (if $task != null and $start != "" and (($task.timestamp // "") < $start)
         then ["TASK: " + ($task | content_text | cap($tcap))] else [] end) as $head
      | ($head + [$win[] | render_sub($aids)] | join("\n") | budget($budget)) as $body
      | {
          id: $id,
          agent_type: ($meta.agentType? // null),
          description: ($meta.description? // null),
          first_ts: ($win[0].timestamp // null)
        } + $body
    end;

[inputs | fromjson? | select(type == "object")]
| if $mode == "main" then main else sub end
