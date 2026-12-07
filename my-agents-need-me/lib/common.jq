# Shared definitions: times, the audit cursor, and wizard answers. Load with jq -L <lib> and include "common";.
# A wizard answer: {ts, question, header, answer, ids}. ids are the item ids that the question names.

# A sort key for a time string. Adds ".000" to times without a fraction, so that transcript and ledger times compare as strings.
def ts_key:
  if type == "string" and . != "" then (if test("\\.[0-9]+Z$") then . else sub("Z$"; ".000Z") end) else "" end;

# Input: a ledger. Output: where the next window starts.
# {after: T}: after the last transcript entry that the last successful audit covered.
# {from: T}: from the window start of the last successful audit. Ledgers without window_end use this.
# {}: from the session start.
def cursor:
  [(.audits // [])[] | select(type == "object" and .error == null)] as $ok
  | ([$ok[] | select((.window_end | type) == "string")] | last) as $e
  | ([$ok[] | select((.window_start | type) == "string")] | last) as $s
  | if $e != null then {after: $e.window_end}
    elif $s != null then {from: $s.window_start}
    else {} end;

# When the audit raised the item: the end of its window, else first_seen.
def raised_at:
  (if (.raised_at | type) == "string" then .raised_at
   elif (.first_seen | type) == "string" then .first_seen
   else "" end) | ts_key;

# Input: an item. Output: the wizard answers that name the item and come after the audit raised it.
def answers_for($answers):
  . as $it
  | ($it | raised_at) as $r
  | [($answers // [])[] | select(any(.ids[]?; . == $it.id) and ((.ts | ts_key) > $r))];

# Input: an item. True when a user prompt in the window comes after the audit raised the item.
def prompted_after($prompt_times):
  raised_at as $r | any(($prompt_times // [])[]; ts_key > $r);

# Input: a wizard answer. True when the user chose the dismiss option.
def is_dismiss: (.answer | type) == "string" and (.answer | test("^\\s*dismiss\\b"; "i"));
