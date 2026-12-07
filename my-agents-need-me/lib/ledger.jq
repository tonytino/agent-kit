# Updates the ledger. Input: the ledger.
# $out: the parsed audit result (slurped, [] or [null] on failure). $cli: the CLI JSON (slurped, may be [null]).
# $window: the extractor window (slurped, may be [null]). $error: "" on success. $now, $model: strings.
# $skipped: "true" when the window was empty and no model ran.
# Run with jq -L <lib>.

include "common";

# Lower case, one space between words, no quote marks or ellipses at the ends.
def norm:
  ascii_downcase | gsub("\\s+"; " ")
  | gsub("^[\\s\"'`.…“”‘’]+|[\\s\"'`.…“”‘’]+$"; "");
def num: if type == "number" then . else null end;

# Quotes match when they are equal, or when one contains the other and the shorter has at least 20 characters.
def same_quote($a; $b):
  ($a | norm) as $x | ($b | norm) as $y
  | $x != "" and $y != ""
    and ($x == $y
      or ([$x, $y] | min_by(length) | length) >= 20 and (($x | contains($y)) or ($y | contains($x))));

# A new item duplicates an open item when the quotes match, whatever the kind or source.
# It also duplicates an open item of the same kind with the same summary.
def is_dup($n):
  any(.items[];
    .status == "open"
    and (same_quote(.quote; $n.quote)
      or (.kind == $n.kind and (.summary | norm) == ($n.summary | norm))));

# The agent type of a subagent source, from the window.
def agent_type($w; $source):
  if $source | startswith("subagent:") then
    ($source | ltrimstr("subagent:")) as $id
    | [$w.subagents[]? | select(.id == $id) | .agent_type | strings] | first
  else null end;

# Only a user prompt or a wizard answer that comes after the audit raised the item can close it.
# The dismiss option closes the item without the model.
def apply($o; $w):
  .items |= map(
    .id as $i
    | answers_for($w.answers?) as $a
    | if .status != "open" then .
      elif any($a[]; is_dismiss) then .status = "dismissed" | .closed_at = $now
      elif (prompted_after($w.prompt_times?) or ($a | length) > 0) | not then .
      elif any($o.dismissed[]; . == $i) then .status = "dismissed" | .closed_at = $now
      elif any($o.resolved[]; . == $i) then .status = "resolved" | .closed_at = $now
      else . end)
  # Each new item is checked against the open items, also the ones that this audit added.
  | reduce $o.new_items[] as $n (.;
      if is_dup($n) then .
      else .items += [{
        id: (([.items[].id] | max // 0) + 1),
        kind: $n.kind, summary: $n.summary, quote: $n.quote, source: $n.source,
        agent_type: agent_type($w; $n.source),
        status: "open", first_seen: $now, closed_at: null,
        audit: (.audits | length),
        raised_at: ($w.window_end? // null)
      }] end);

($out[0] // null) as $o
| ($cli[0] // {}) as $c
| ($window[0] // {}) as $w
| ($skipped == "true") as $skip
| (.items | length) as $before
| (if $error == "" and $o != null and ($skip | not) then apply($o; $w) else . end)
| .audits += [{
    at: $now,
    model: (if $skip then null else ((($c.modelUsage? // {}) | keys | first) // $model) end),
    window_start: ($w.window_start? // null),
    window_end: ($w.window_end? // null),
    truncated: ($w.truncated? | if type == "boolean" then . else null end),
    input_tokens: ($c.usage.input_tokens? | num),
    output_tokens: ($c.usage.output_tokens? | num),
    cache_creation_input_tokens: ($c.usage.cache_creation_input_tokens? | num),
    cache_read_input_tokens: ($c.usage.cache_read_input_tokens? | num),
    cost_usd: ($c.total_cost_usd? | num),
    duration_ms: ($c.duration_ms? | num),
    new_items: ((.items | length) - $before),
    error: (if $error == "" then null else $error end)
  } + (if $skip then {skipped: true} else {} end)]
