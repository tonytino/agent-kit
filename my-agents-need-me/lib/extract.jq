# Audit window filter. Input: raw transcript lines (run with jq -nR -L <lib>).
# $mode "main": the main session transcript. $mode "sub": one subagent transcript.
# The window holds the entries after $after, or at or after $from. With neither, it holds the whole transcript.
# $cmdre: a regex. Human prompts that match it are commands of this plugin. The window drops them.

include "common";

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

def in_window:
  ((.timestamp // "") | ts_key) as $t
  | if $after != "" then $t > ($after | ts_key)
    elif $from != "" then $t >= ($from | ts_key)
    else true end;

def is_command: content_text | test($cmdre);

def is_notification:
  .origin.kind == "task-notification"
  or (content_kind == "string" and (.message.content | startswith("<task-notification>")));

# Transcripts with an origin field mark human prompts directly.
def human_strict:
  .type == "user" and .origin.kind == "human" and .isMeta != true
  and (content_kind == "string" or content_kind == "array") and (has_tool_result | not);

# Transcripts without an origin field.
def human_fallback:
  .type == "user" and .isMeta != true and .isSidechain != true
  and .isCompactSummary != true and .isVisibleInTranscriptOnly != true
  and (content_kind == "string" or has_text) and (has_tool_result | not)
  and (client_text | not);

# The list and the cost view that my-agents-need-me makes the orchestrator print. They are not evidence.
def own_output: test("\\A\\s*(## (My agents need me|Audit cost)\n|my-agents-need-me: )");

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

def render_main($aids; $human):
  if $human then (if is_command then empty else "USER_PROMPT: " + (content_text | cap($pcap)) end)
  elif .type == "assistant" then render_assistant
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

def last_ts: [.[] | .timestamp | strings] | max_by(ts_key);

def main:
  . as $all
  | any(.[]; .type == "user" and has("origin")) as $has_origin
  | [.[] | {e: ., human: (if $has_origin then human_strict else human_fallback end)}] as $tagged
  | [$tagged[] | select(.e | in_window)] as $win
  | ([$tagged[] | select(.human and (.e | in_window | not) and (.e | is_command | not)) | .e] | last) as $ctx
  | [$win[] | select(.human and (.e | is_command | not)) | .e] as $prompts
  | ($all | tool_use_ids("AskUserQuestion")) as $aids
  | ([$win[] | .e as $e | .human as $h | $e | render_main($aids; $h)] | join("\n") | budget($budget)) as $orch
  | {
      session_id: $sid,
      window_start: ([$win[].e | .timestamp | strings] | first),
      last_ts: ([$win[].e] | last_ts),
      prompt_times: [$prompts[] | .timestamp | strings],
      context_prompt: (if $ctx == null then null else $ctx | content_text | cap($pcap) end),
      truncated: ($orch.truncated or any($prompts[]; (content_text | length) > $pcap)),
      orchestrator: $orch,
      # Wizard answers in the window. The newest 40.
      answers: ([$win[].e | select(.type == "user") | entry_answers($aids)] | .[-40:])
    };

def sub:
  . as $all
  | ($metaraw | fromjson? // null) as $meta
  | [$all[] | select(.type == "user" or .type == "assistant")] as $msgs
  | [$msgs[] | select(in_window)] as $win
  | ($msgs | tool_use_ids("AskUserQuestion")) as $aids
  | if ($win | length) == 0 then empty
    else
      ([$msgs[] | select(.type == "user" and content_kind == "string")] | first) as $task
      | (if $task != null and ($task | in_window | not)
         then ["TASK: " + ($task | content_text | cap($tcap))] else [] end) as $head
      | ($head + [$win[] | render_sub($aids)] | join("\n") | budget($budget)) as $body
      | {
          id: $id,
          agent_type: ($meta.agentType? // null),
          description: ($meta.description? // null),
          first_ts: ($win[0].timestamp // null),
          last_ts: ($win | last_ts)
        } + $body
    end;

[inputs | fromjson? | select(type == "object")]
| if $mode == "main" then main else sub end
