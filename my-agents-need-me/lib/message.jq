# Builds the auditor user message. Input: the extractor window. $ledger: the ledger (slurped).

def open_items: [$ledger[0].items[] | select(.status == "open") | {id, kind, summary, source}];

def subagent:
  "SUBAGENT " + .id
  + " (" + ([.agent_type, .description] | map(select(. != null)) | join(": ")) + ")"
  + (if .truncated then " [truncated]" else "" end)
  + ":\n" + .text;

"## Open items\n"
+ (open_items | if length == 0 then "none" else map(tojson) | join("\n") end)
+ "\n\n## Latest user prompt\n"
+ (.prompt // "(none)")
+ "\n\n## Transcript window\n"
+ "<transcript>\n"
+ "ORCHESTRATOR" + (if .orchestrator.truncated then " [truncated]" else "" end) + ":\n"
+ .orchestrator.text
+ ([.subagents[] | "\n\n" + subagent] | join(""))
+ "\n</transcript>\n"
