# Shared definitions for wizard answers. Load with jq -L <lib> and include "answers";.
# A wizard answer: {ts, question, header, answer, ids}. ids are the item ids that the question names.

# Drops the fraction of a second, so that transcript and ledger times compare as strings.
def ts_norm: if type == "string" then sub("\\.[0-9]+Z$"; "Z") else "" end;

# When the audit raised the item: first_seen, else the window start.
def raised_at:
  (if (.first_seen | type) == "string" then .first_seen
   elif (.window | type) == "string" then .window
   else "" end) | ts_norm;

# Input: an item. Output: the wizard answers that name the item and come after the audit raised it.
def answers_for($answers):
  . as $it
  | ($it | raised_at) as $r
  | [($answers // [])[] | select(any(.ids[]?; . == $it.id) and ((.ts | ts_norm) > $r))];

# Input: a wizard answer. True when the user chose the dismiss option.
def is_dismiss: (.answer | type) == "string" and (.answer | test("^\\s*dismiss\\b"; "i"));
