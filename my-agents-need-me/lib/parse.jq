# Reads the claude CLI JSON result. Outputs the validated audit result, or fails.
# Uses structured_output when present. Else parses .result and strips code fences.

def kinds: ["question", "decision", "action_needed", "deviation", "unverified",
  "failure_worked_around", "outward_action", "dropped_promise", "conflict_resolved"];

def strip_fences: sub("^\\s*```[a-zA-Z]*\\s*"; "") | sub("\\s*```\\s*$"; "");

def is_id: type == "number" and . == floor and . > 0;

def valid:
  type == "object"
  and (.new_items | type) == "array"
  and (.resolved | type) == "array"
  and (.dismissed | type) == "array"
  and all(.new_items[];
    type == "object"
    and (.kind as $k | kinds | index([$k]) != null)
    and (.summary | type) == "string" and (.summary | length) > 0
    and (.quote | type) == "string"
    and (.source | type) == "string" and (.source | test("^(orchestrator|subagent:.+)$")))
  and all(.resolved[], .dismissed[]; is_id);

def cut($n): if length > $n then .[0:$n] else . end;

(.structured_output
  // (.result | if type == "string" then (strip_fences | fromjson?) else null end)) as $o
| (if ($o | type) == "object" then $o | .resolved //= [] | .dismissed //= [] else $o end) as $o
| if ($o | valid) then
    {
      new_items: [$o.new_items[] | {kind, summary: (.summary | cut(300)), quote: (.quote | cut(300)), source}],
      resolved: ($o.resolved | unique),
      dismissed: ($o.dismissed | unique)
    }
  else error("model output failed validation") end
