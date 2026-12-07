# Builds the auditor user message. Input: the extractor window. $ledger: the ledger (slurped).
# Run with jq -L <lib>.

include "common";

def open_items: [$ledger[0].items[] | select(.status == "open") | {id, kind, summary, source}];

# Wizard answers about open items, given after the audit raised the item.
def wizard_answers($answers):
  [$ledger[0].items[] | select(.status == "open") | .id as $i | answers_for($answers)[]
   | {item: $i, question, answer}];

def subagent:
  "SUBAGENT " + .id
  + " (" + ([.agent_type, .description] | map(select(. != null)) | join(": ")) + ")"
  + (if .truncated then " [truncated]" else "" end)
  + ":\n" + .text;

"## Open items\n"
+ (open_items | if length == 0 then "none" else map(tojson) | join("\n") end)
+ "\n\n## Earlier user prompt\n"
+ (.context_prompt // "(none)")
+ "\n\n## Wizard answers\n"
+ (wizard_answers(.answers?) | if length == 0 then "none" else map(tojson) | join("\n") end)
+ "\n\n## Transcript window\n"
+ "<transcript>\n"
+ "ORCHESTRATOR" + (if .orchestrator.truncated then " [truncated]" else "" end) + ":\n"
+ .orchestrator.text
+ ([.subagents[] | "\n\n" + subagent] | join(""))
+ "\n</transcript>\n"
