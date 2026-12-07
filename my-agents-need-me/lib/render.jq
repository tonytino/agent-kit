# Renders the ledger as markdown. Input: the ledger. $view: "list", "cost", or "ask".
# $wizard: the wizard instructions, for the ask view.

def labels: {
  question: "Question",
  decision: "Decision made for you",
  action_needed: "Action needed",
  deviation: "Deviation from the request",
  unverified: "Not verified",
  failure_worked_around: "Failure worked around",
  outward_action: "Visible to others",
  dropped_promise: "Dropped promise",
  conflict_resolved: "Conflict resolved"
};

def oneline: tostring | gsub("\\s+"; " ") | ltrimstr(" ") | rtrimstr(" ");
def n0: if type == "number" then . else 0 end;

# 1234567 -> "1,234,567"
def commas:
  floor
  | if . >= 1000 then ((. / 1000 | floor) | commas) + "," + ("00" + (. % 1000 | tostring))[-3:]
    else tostring end;

# 0.0312 -> "$0.0312"
def usd: (. * 10000 + 0.5 | floor) as $c | "$" + ($c / 10000 | floor | tostring) + "." + ("000" + ($c % 10000 | tostring))[-4:];

# 5230 (ms) -> "5.2"
def secs: (. / 100 + 0.5 | floor) as $d | ($d / 10 | floor | tostring) + "." + ($d % 10 | tostring);

def cache_in: (.cache_creation_input_tokens | n0) + (.cache_read_input_tokens | n0);
def tokens_in: (.input_tokens | n0) + cache_in;

def source_text:
  if .source == "orchestrator" then "orchestrator"
  else "subagent " + (if (.agent_type | type) == "string" then .agent_type + "/" else "" end)
    + (.source | ltrimstr("subagent:")) end;

def item_line:
  "- **\(.id).** " + (labels[.kind] // .kind) + ": " + (.summary | oneline)
  + (if (.quote | oneline) != "" then " \"" + (.quote | oneline) + "\"" else "" end)
  + " (" + source_text + ")";

def section($title; $items):
  if ($items | length) == 0 then [] else ["### " + $title, ""] + [$items[] | item_line] + [""] end;

# Skipped audits had an empty window and made no model call. The footer and the cost view count only real audits.
def footer:
  [.audits[] | select(.skipped != true)] as $a
  | (.audits[-1] // {}) as $z
  | (if ($a | length) == 0 then ["No audits yet."]
     else
       $a[-1] as $l
       | ["Latest audit: " + ($l | tokens_in | commas) + " tokens in (" + ($l | cache_in | commas) + " from cache), "
           + ($l.output_tokens | n0 | commas) + " out, " + ($l.cost_usd | n0 | usd) + ", "
           + ($l.duration_ms | n0 | secs) + " s. Session total: " + ([$a[].cost_usd | n0] | add | usd)
           + " over " + ($a | length | tostring) + " audit" + (if ($a | length) == 1 then "" else "s" end) + "."]
       + (if $z.skipped != true and $l.truncated == true then ["The window was truncated. The audit saw only its start and end."] else [] end)
       + (if $z.skipped != true and $l.error != null then ["The latest audit failed: " + ($l.error | oneline) + ". The list shows earlier results."] else [] end)
     end)
  + (if $z.skipped == true then ["No new activity since the latest audit. No model call ran."] else [] end);

def list:
  ([.items[] | select(.status == "open")]) as $open
  | (.audits | length - 1) as $last
  | (.audits[-1].at // null) as $t
  # An item is new when the latest audit added it. "audit" is the index of the audit that added the item.
  | def is_new: if (.audit | type) == "number" then .audit == $last else $t != null and .first_seen == $t end;
  [$open[] | select(is_new)] as $new
  | [$open[] | select(is_new | not)] as $old
  | ["## My agents need me", ""]
    + (if ($open | length) == 0 then ["Nothing needs you.", ""]
       else section("New"; $new) + section("Still open"; $old) end)
    + footer
    + ["", "Reply normally. To close an item, write \"dismiss N\". The next /manm closes it."]
  | join("\n");

# Instructions for the orchestrator to ask about each open item with AskUserQuestion.
# With no open items, the list.
def ask:
  [.items[] | select(.status == "open")] as $open
  | if ($open | length) == 0 then list
    else
      (["## My agents need me: ask the user", "", ($wizard | rtrimstr("\n")), "", "### Open items", ""]
       + [$open[] | item_line]
       + ["", "### Footer", ""] + footer)
      | join("\n")
    end;

def cell: if . == null then "-" else tostring | oneline | gsub("\\|"; "\\|") end;

def cost:
  [.audits[] | select(.skipped != true)] as $a
  | ["## Audit cost", "",
     "| Time (UTC) | Model | Tokens in | Tokens out | Cost | Seconds | New items | Error |",
     "| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |"]
    + [$a[] | "| " + ([
        (.at | if type == "string" then sub("T"; " ") | sub("Z$"; "") else null end),
        .model,
        (tokens_in | commas),
        (.output_tokens | n0 | commas),
        (.cost_usd | n0 | usd),
        (.duration_ms | n0 | secs),
        .new_items,
        .error
      ] | map(cell) | join(" | ")) + " |"]
    + ["| **Total** | " + ($a | length | tostring) + " audits | "
       + ([$a[] | tokens_in] | add // 0 | commas) + " | "
       + ([$a[].output_tokens | n0] | add // 0 | commas) + " | "
       + ([$a[].cost_usd | n0] | add // 0 | usd) + " | "
       + ([$a[].duration_ms | n0] | add // 0 | secs) + " | "
       + ([$a[].new_items | n0] | add // 0 | tostring) + " | "
       + ([$a[] | select(.error != null)] | length | tostring) + " failed |"]
  | join("\n");

if $view == "cost" then cost elif $view == "ask" then ask else list end
