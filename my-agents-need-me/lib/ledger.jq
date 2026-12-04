# Updates the ledger. Input: the ledger.
# $out: the parsed audit result (slurped, [] or [null] on failure). $cli: the CLI JSON (slurped, may be [null]).
# $window: the extractor window (slurped, may be [null]). $error: "" on success. $now, $model: strings.
# Run with jq -L <lib>.

include "answers";

def norm: ascii_downcase | gsub("\\s+"; " ") | ltrimstr(" ") | rtrimstr(" ");
def num: if type == "number" then . else null end;

def is_dup($n):
  any(.items[];
    .status == "open" and .kind == $n.kind
    and ((.summary | norm) == ($n.summary | norm)
      or (($n.quote | norm) != "" and (.quote | norm) == ($n.quote | norm) and .source == $n.source)));

# The agent type of a subagent source, from the window.
def agent_type($w; $source):
  if $source | startswith("subagent:") then
    ($source | ltrimstr("subagent:")) as $id
    | [$w.subagents[]? | select(.id == $id) | .agent_type | strings] | first
  else null end;

# A prompt can close only items that an earlier window raised.
def closable($w): (.window | type) != "string" or (($w.window_start? | type) == "string" and $w.window_start > .window);

# A wizard answer can close an item that the audit raised before the answer, also in the same window.
# The dismiss option closes the item without the model.
def apply($o; $w):
  .items |= map(
    .id as $i
    | answers_for($w.answers?) as $a
    | if .status != "open" then .
      elif any($a[]; is_dismiss) then .status = "dismissed" | .closed_at = $now
      elif (closable($w) or ($a | length) > 0) | not then .
      elif any($o.dismissed[]; . == $i) then .status = "dismissed" | .closed_at = $now
      elif any($o.resolved[]; . == $i) then .status = "resolved" | .closed_at = $now
      else . end)
  | reduce $o.new_items[] as $n (.;
      if is_dup($n) then .
      else .items += [{
        id: (([.items[].id] | max // 0) + 1),
        kind: $n.kind, summary: $n.summary, quote: $n.quote, source: $n.source,
        agent_type: agent_type($w; $n.source),
        status: "open", first_seen: $now, closed_at: null,
        audit: (.audits | length),
        window: ($w.window_start? // null)
      }] end);

($out[0] // null) as $o
| ($cli[0] // {}) as $c
| ($window[0] // {}) as $w
| (.items | length) as $before
| (if $error == "" and $o != null then apply($o; $w) else . end)
| .audits += [{
    at: $now,
    model: ((($c.modelUsage? // {}) | keys | first) // $model),
    window_start: ($w.window_start? // null),
    truncated: ($w.truncated? | if type == "boolean" then . else null end),
    input_tokens: ($c.usage.input_tokens? | num),
    output_tokens: ($c.usage.output_tokens? | num),
    cache_creation_input_tokens: ($c.usage.cache_creation_input_tokens? | num),
    cache_read_input_tokens: ($c.usage.cache_read_input_tokens? | num),
    cost_usd: ($c.total_cost_usd? | num),
    duration_ms: ($c.duration_ms? | num),
    new_items: ((.items | length) - $before),
    error: (if $error == "" then null else $error end)
  }]
