# Bash output policy. Input: PostToolUse or PostToolUseFailure hook JSON on stdin.
# $extras: user entries {match, command, when?}. Output: hookSpecificOutput with additionalContext, or nothing.
# Precedence: user entries, then the generic hint rule, then built-in CLI rules.
# With --argjson meta true, the output is {output, event, rule, command, trigger, session_id} for the nudge log.
# output is the hook JSON. rule is "user", "generic", or "builtin:<cli>". trigger is the Bash command, made safe to store.

# A token that names a login step, for example "login", "auth", "sign-in", or "auth:login".
def is_kw: test("^(?:[a-z0-9-]+:)?(?:login|auth|signin|sign-in)$"; "i");

def tokens: [splits("\\s+") | select(. != "")];

# Words that start a sentence, not a command. Stops "failed to run the login flow" and "run something himself" from matching.
def stopword: test("^(?:the|a|an|any|some|all|each|every|your|my|our|his|her|their|its|this|that|these|those|it|them|him|me|us|you|we|they|something|anything|everything|nothing|one|to|again|into|in|out|with|for|and|or|if|then|now|once|first)$"; "i");

def output_text:
  [ .error,
    (.tool_response | if type == "string" then . elif type == "object" then (.stdout, .stderr) else empty end) ]
  | map(strings) | join("\n");

# Rejects text that is not a plain one-line command of a CLI name plus arguments, help commands, and arguments that look like secrets.
def safe_command:
  type == "string"
  and length > 0 and length <= 200
  and (test("[`$;|&<>()\\[\\]{},!*?#\\\\\\n\\r]") | not)
  and (gsub("[^\"]"; "") | length % 2 == 0)
  and (gsub("[^']"; "") | length % 2 == 0)
  and test("^[A-Za-z0-9][A-Za-z0-9._/-]*(?:\\s|$)")
  and (tokens | length >= 2)
  and ((tokens[0] | stopword or is_kw) | not)
  and (tokens | any(test("(?:token|password|passwd|secret|api[-_]?key)="; "i") or test("^[A-Za-z0-9+/=_.-]{32,}$")) | not)
  and (test("(?:^|\\s)(?:-h|--help|help)$") | not);

def strip_punct: sub("[.,;:!?)]+$"; "");

# Unquoted hint: keep tokens up to the first login keyword, then any more keywords, flags, and flag values.
# The first login keyword must be the second or third token, as in "gh auth login" or "aws sso login".
def take_unquoted:
  tokens as $t
  | ([range(0; $t | length) | select($t[.] | strip_punct | is_kw)] | first) as $k
  | if $k == null or $k > 2 then null
    else
      reduce $t[$k + 1:][] as $raw (
        {out: ($t[0:$k + 1] | map(strip_punct)), stop: ($t[$k] | test("[.,;:!?)]$")), prev: false};
        if .stop then .
        else
          ($raw | strip_punct) as $x
          | if ($x | test("^-")) or ($x | is_kw) or (.prev and ($x | test("^[A-Za-z0-9._/:@-]+$")))
            then .out += [$x]
              | .prev = (($x | test("^-")) and ($x | contains("=") | not))
              | .stop = ($raw | test("[.,;:!?)]$"))
            else .stop = true
            end
        end)
      | .out | join(" ")
    end;

# Generic rule: a hint such as "Run: cmd", "please run `cmd`", or "by running cmd", where cmd has a login keyword.
# A quoted cmd can follow any run, try, or execute. An unquoted cmd needs an instruction form:
# a colon after the verb, "please" or "by" before it, or the verb at the start of a sentence or clause.
# "Running" alone counts only with "by" or a colon. Stops prose such as "has to run something himself" from matching.
def generic:
  gsub("(?<v>\\b(?:run|try|running)):[ \\t]*\\n[ \\t\\n]*"; "\(.v): "; "i")
  | split("\n")[]
  | capture("(?:(?<sol>^)\\s*|(?<pre>[.!?:;,]\\s+|[^a-z]))(?<lead>(?:please|by)\\s+)?(?<verb>run(?:ning)?|try(?:\\s+running)?|execute)(?<sep>\\s*:\\s*|\\s+)(?:\\$\\s+)?(?:`(?<bq>[^`]+)`|'(?<sq>[^']+)'|\"(?<dq>[^\"]+)\"|(?<raw>[a-z0-9].*))"; "gi")
  | ((.sep | contains(":")) or .lead != null) as $instr
  | select($instr or (.verb | test("^running$"; "i") | not))
  | if (.bq // .sq // .dq) != null
    then (.bq // .sq // .dq) | sub("^\\s*\\$\\s+"; "") | sub("^\\s+"; "") | sub("\\s+$"; "")
      | select(tokens | any(is_kw))
    elif $instr or .sol != null or (.pre | test("^[.!?:;,]\\s+$"))
    then .raw | take_unquoted
    else empty
    end
  | select(safe_command);

# True when every command in the Bash line only shows or searches files, for example cat, grep, rg, sed, or git show.
# Their output is file text, such as docs or source, not a message from a CLI. The generic rule skips it.
def viewer_only:
  [ splits("&&|\\|\\||[;|\\n]")
    | tokens
    | map(select(test("^[A-Za-z_][A-Za-z0-9_]*=") | not))
    | select(length > 0) ] as $segs
  | ($segs | length > 0)
    and ($segs | all(
      (.[0] | sub("^.*/"; "")) as $c
      | ($c | test("^(?:cat|bat|batcat|head|tail|less|more|nl|sed|awk|grep|egrep|fgrep|rg|ag|ack|find|fd|ls|tree|wc|jq|yq|sort|uniq|cut|tr|column|diff|echo|printf|cd)$"))
        or ($c == "git" and ((.[1] // "") | test("^(?:show|diff|log|grep|blame|cat-file)$")))));

# Built-in rules for public CLIs. Each needs the Bash command to call the CLI and the output to signal missing auth.
def builtins: [
  {cli: "gh", match: "not logged into any GitHub hosts|To get started with GitHub CLI", command: "gh auth login"},
  {cli: "gcloud", match: "do not currently have an active account selected|Reauthentication (?:failed|required)|problem refreshing your current auth tokens", command: "gcloud auth login"},
  {cli: "npm", match: "\\bENEEDAUTH\\b|This command requires you to be logged in", command: "npm login"},
  {cli: "op", match: "not currently signed in|account is not signed in", command: "op signin"},
  {cli: "aws", match: "SSO session associated with this profile has expired|Token has expired and refresh failed|Error loading SSO Token", command: "aws sso login"},
  {cli: "aws", match: "Unable to locate credentials", command: "aws configure"},
  {cli: "docker", match: "unauthorized: authentication required|no basic auth credentials", command: "docker login"}
];

def calls($cli): test("(?:^|[\\s;&|(/])" + $cli + "(?:\\s|$)");

# The Bash command for the nudge log: one line, at most 200 characters.
# If it looks like it holds a secret, keep only its first word.
def safe_trigger:
  gsub("\\s+"; " ") | sub("^\\s+"; "") | sub("\\s+$"; "") as $t
  | if ($t | test("(?:token|password|passwd|secret|api[-_]?key)[a-z_-]*\\s*[=:]|authorization|bearer\\s|--(?:token|password|passwd|secret|api[-_]?key)\\b|\\s-p\\S|://[^/\\s:@]+:[^/\\s@]+@|\\b(?:gh[pousr]_|github_pat_|xox[abpr]-|sk-|AKIA)[-_A-Za-z0-9]{8,}"; "i")
        or ($t | tokens | any(test("^[A-Za-z0-9+/=_.-]{32,}$"))))
    then $t | tokens | (.[0] // "")
    else $t | if length > 200 then .[0:200] else . end
    end;

def message($cmd):
  "runnable-commands: the output above asks the user to run `\($cmd)` themselves. Do not run it yourself. "
  + "Show it to the user in its own fenced bash code block that holds only this one line, with no `$` prompt:\n\n"
  + "```bash\n\($cmd)\n```\n\n"
  + "Do not only mention it inline. After the block, say what to do next, for example: tell me when it is done and I will retry.";

. as $in
| select(.tool_name == "Bash")
| (if .hook_event_name == "PostToolUseFailure" then "PostToolUseFailure" else "PostToolUse" end) as $event
| (.tool_input.command // "" | if type == "string" then . else "" end) as $bash
| output_text as $text
| select($text != "")
| (
    [ $extras[]
      | objects
      | select((.match | type) == "string" and (.command | type) == "string")
      | select(.command | length > 0 and length <= 200 and (test("[\\n\\r]") | not))
      | select(((.when // null) | type) != "string" or (. as $e | $bash | try test($e.when; "i") catch false))
      | select(. as $e | $text | try test($e.match; "i") catch false)
      | {rule: "user", command} ]
    + (if $bash | viewer_only then [] else [ $text | generic | {rule: "generic", command: .} ] end)
    + [ builtins[] | select(. as $b | ($bash | calls($b.cli)) and ($text | test($b.match; "i"))) | {rule: "builtin:\(.cli)", command} ]
  )
| first
| select(. != null)
| {hookSpecificOutput: {hookEventName: $event, additionalContext: message(.command)}} as $out
| if ($ARGS.named.meta // false) == true
  then {output: $out, event: $event, rule, command, trigger: ($bash | safe_trigger), session_id: ($in.session_id | if type == "string" then . else null end)}
  else $out
  end
