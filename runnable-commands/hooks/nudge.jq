# Bash output policy. Input: PostToolUse or PostToolUseFailure hook JSON on stdin.
# $extras: user entries {match, command, when?}. Output: hookSpecificOutput with additionalContext, or nothing.
# Precedence: user entries, then the generic hint rule, then built-in CLI rules.

# A token that names a login step, for example "login", "auth", "sign-in", or "auth:login".
def is_kw: test("^(?:[a-z0-9-]+:)?(?:login|auth|signin|sign-in)$"; "i");

def tokens: [splits("\\s+") | select(. != "")];

# Words that start a sentence, not a command. Stops "failed to run the login flow" from matching.
def stopword: test("^(?:the|a|an|your|this|that|it|to|again|into|in|out|with|for|and|or|if|then|now)$"; "i");

def output_text:
  [ .error,
    (.tool_response | if type == "string" then . elif type == "object" then (.stdout, .stderr) else empty end) ]
  | map(strings) | join("\n");

# Rejects text that is not a plain one-line command of a CLI name plus arguments, help commands, and arguments that look like secrets.
def safe_command:
  type == "string"
  and length > 0 and length <= 200
  and (test("[`$;|&<>\\\\\\n\\r]") | not)
  and test("^[A-Za-z0-9][A-Za-z0-9._/-]*(?:\\s|$)")
  and (tokens | length >= 2)
  and ((tokens[0] | stopword or is_kw) | not)
  and (tokens | any(test("(?:token|password|passwd|secret|api[-_]?key)="; "i") or test("^[A-Za-z0-9+/=_.-]{32,}$")) | not)
  and (test("(?:^|\\s)(?:-h|--help|help)$") | not);

def strip_punct: sub("[.,;:!?)]+$"; "");

# Unquoted hint: keep tokens up to the first login keyword, then any more keywords, flags, and flag values.
def take_unquoted:
  tokens as $t
  | ([range(0; $t | length) | select($t[.] | strip_punct | is_kw)] | first) as $k
  | if $k == null then null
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

# Generic rule: "Run: cmd", "Try: cmd", "please run `cmd`", "run 'cmd'" where cmd has a login keyword.
def generic:
  gsub("(?<v>\\b(?:run|try)):[ \\t]*\\n[ \\t\\n]*"; "\(.v): "; "i")
  | split("\n")[]
  | capture("(?:^|[^a-z])(?:please\\s+)?(?:run|try(?:\\s+running)?|execute)(?:\\s*:\\s*|\\s+)(?:\\$\\s+)?(?:`(?<bq>[^`]+)`|'(?<sq>[^']+)'|\"(?<dq>[^\"]+)\"|(?<raw>[a-z0-9].*))"; "gi")
  | if (.bq // .sq // .dq) != null
    then (.bq // .sq // .dq) | sub("^\\s*\\$\\s+"; "") | sub("^\\s+"; "") | sub("\\s+$"; "")
      | select(tokens | any(is_kw))
    else .raw | take_unquoted
    end
  | select(safe_command);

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

def message($cmd):
  "runnable-commands: the output above asks the user to run `\($cmd)` themselves. Do not run it yourself. "
  + "Show it to the user in its own fenced bash code block that holds only this one line, with no `$` prompt:\n\n"
  + "```bash\n\($cmd)\n```\n\n"
  + "Do not only mention it inline. After the block, say what to do next, for example: tell me when it is done and I will retry.";

select(.tool_name == "Bash")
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
      | .command ]
    + [ $text | generic ]
    + [ builtins[] | select(. as $b | ($bash | calls($b.cli)) and ($text | test($b.match; "i"))) | .command ]
  )
| first
| select(. != null)
| {hookSpecificOutput: {hookEventName: $event, additionalContext: message(.)}}
