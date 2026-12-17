#!/usr/bin/env bash
# PreToolUse hook for Bash and EnterWorktree. Every git worktree must live at <main-repo-root>/.worktrees/<name>.
# Denies EnterWorktree. Denies `git worktree add` and `git worktree move` with any other target.
# Fails closed: if the target or the repository cannot be determined, the call is denied.
# A command without a worktree add or move invocation is never denied.
# Bash 3.2 compatible (macOS). Needs git and jq.
# Each deny appends one JSON line to $NESTED_WORKTREES_HOME/log.jsonl (default ~/.claude/nested-worktrees).
# shellcheck disable=SC1003,SC2016,SC2088
set -u
set -f
LC_ALL=C
export LC_ALL

input=$(cat)
# Fast path. Look only at the tool name and the tool input, never at cwd or the transcript path.
# Most Bash calls never mention a worktree. This needs no jq, and it never denies.
scan=${input#*'"tool_input"'}
hit=0
case $scan in *worktree* | *Worktree*) hit=1 ;; esac
case $input in *EnterWorktree*) hit=1 ;; esac
[ "$hit" = 1 ] || exit 0

if ! command -v jq >/dev/null 2>&1; then
  echo "nested-worktrees: jq is not installed, call denied. Install jq." >&2
  exit 2
fi

plain_form='Use a plain form: git -C <absolute repo path> worktree add <absolute repo path>/.worktrees/<name> ...'
decided=0
DENY_TARGET='' DENY_ROOT=''
tool='' cwd='' command=''

emit_deny() {
  jq -cn --arg r "$1" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}' 2>/dev/null \
    || printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"nested-worktrees: internal error, call denied."}}'
}

# log_deny <reason>: best effort. Never changes the decision.
log_deny() {
  local home=${NESTED_WORKTREES_HOME:-} dir file line lines tmp
  if [ -z "$home" ]; then
    [ -n "${HOME:-}" ] || return 0
    home=$HOME/.claude/nested-worktrees
  fi
  dir=$home
  file=$dir/log.jsonl
  umask 077
  mkdir -p "$dir" || return 0
  line=$(jq -cn --arg tool "$tool" --arg cwd "$cwd" --arg command "${command:0:500}" --arg reason "$1" \
    --arg target "$DENY_TARGET" --arg root "$DENY_ROOT" \
    '{ts: (now | strftime("%Y-%m-%dT%H:%M:%SZ")), tool: $tool, cwd: $cwd, command: $command, reason: $reason,
      target: (if $target == "" then null else $target end), root: (if $root == "" then null else $root end)}') || return 0
  [ -n "$line" ] || return 0
  printf '%s\n' "$line" >>"$file" || return 0
  lines=$(wc -l <"$file" | tr -d ' ') || return 0
  if [ "$lines" -gt 1000 ]; then
    tmp=$(mktemp "$dir/log.XXXXXX") || return 0
    if tail -n 500 "$file" >"$tmp"; then
      mv -f "$tmp" "$file" || rm -f "$tmp"
    else
      rm -f "$tmp"
    fi
  fi
  return 0
}

deny_now() {
  decided=1
  (log_deny "$1") >/dev/null 2>&1
  emit_deny "$1"
  exit 0
}

# Any failure after this point denies the call.
trap 'if [ "$decided" != 1 ]; then decided=1; emit_deny "nested-worktrees: internal error, call denied. $plain_form"; exit 0; fi' EXIT

# abspath <path> <base>: prints an absolute, normalised path. The path need not exist.
# Resolves symlinks in every part that exists. Collapses "." and "..".
abspath() {
  local p=$1 cur='' comp cand d
  local IFS=/
  case $p in /*) ;; *) p=$2/$p ;; esac
  for comp in $p; do
    case $comp in
      '' | .) continue ;;
      ..)
        cur=${cur%/*}
        continue
        ;;
    esac
    cand=$cur/$comp
    if d=$(cd -- "$cand" 2>/dev/null && pwd -P); then
      [ "$d" = / ] && d=''
      cur=$d
    else
      cur=$cand
    fi
  done
  printf '%s\n' "${cur:-/}"
}

# ---- Heredocs and substitutions ----

# parse_hd_delim <s> <i>: i is the index just after "<<". Sets HD_DASH, HD_DELIM, HD_QUOTED, HD_NEXT.
parse_hd_delim() {
  local s=$1 i=$2 n=${#1} c
  HD_DASH=0 HD_DELIM='' HD_QUOTED=0
  if [ "${s:$i:1}" = '-' ]; then
    HD_DASH=1
    i=$((i + 1))
  fi
  while [ "${s:$i:1}" = ' ' ] || [ "${s:$i:1}" = $'\t' ]; do i=$((i + 1)); done
  while [ "$i" -lt "$n" ]; do
    c=${s:$i:1}
    case $c in
      ' ' | $'\t' | $'\n' | ';' | '|' | '&' | '(' | ')' | '<' | '>') break ;;
      "'")
        HD_QUOTED=1
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [ "${s:$i:1}" != "'" ]; do
          HD_DELIM=$HD_DELIM${s:$i:1}
          i=$((i + 1))
        done
        ;;
      '"')
        HD_QUOTED=1
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [ "${s:$i:1}" != '"' ]; do
          HD_DELIM=$HD_DELIM${s:$i:1}
          i=$((i + 1))
        done
        ;;
      '\')
        HD_QUOTED=1
        i=$((i + 1))
        HD_DELIM=$HD_DELIM${s:$i:1}
        ;;
      *) HD_DELIM=$HD_DELIM$c ;;
    esac
    i=$((i + 1))
  done
  HD_NEXT=$i
}

# read_hd_body <s> <start> <delim> <dash>: start is the index of the first body line.
# Sets HD_BODY and HD_END, the index after the terminator line.
read_hd_body() {
  local s=$1 i=$2 n=${#1} delim=$3 dash=$4 line rest cmpl
  HD_BODY=''
  while [ "$i" -lt "$n" ]; do
    rest=${s:$i}
    line=${rest%%$'\n'*}
    if [ "$line" = "$rest" ]; then i=$n; else i=$((i + ${#line} + 1)); fi
    cmpl=$line
    if [ "$dash" = 1 ]; then
      while [ "${cmpl#$'\t'}" != "$cmpl" ]; do cmpl=${cmpl#$'\t'}; done
    fi
    if [ "$cmpl" = "$delim" ]; then
      HD_END=$i
      return 0
    fi
    HD_BODY=$HD_BODY$line$'\n'
  done
  HD_END=$n
}

# scan_paren <s> <i>: s[i] is "(". Sets SCAN_END to the index of the matching ")", or to the length of s.
# Skips quotes, nested substitutions, and heredoc bodies.
scan_paren() {
  local s=$1 i=$2 n=${#1} depth=1 c d hdn=0 k pos
  local -a hdd=() hdx=()
  i=$((i + 1))
  while [ "$i" -lt "$n" ]; do
    c=${s:$i:1}
    case $c in
      '\') i=$((i + 1)) ;;
      "'")
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [ "${s:$i:1}" != "'" ]; do i=$((i + 1)); done
        ;;
      '"')
        i=$((i + 1))
        while [ "$i" -lt "$n" ]; do
          d=${s:$i:1}
          case $d in
            '"') break ;;
            '\') i=$((i + 1)) ;;
            '$')
              if [ "${s:$((i + 1)):1}" = '(' ]; then
                scan_paren "$s" $((i + 1))
                i=$SCAN_END
              fi
              ;;
          esac
          i=$((i + 1))
        done
        ;;
      '`')
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [ "${s:$i:1}" != '`' ]; do
          [ "${s:$i:1}" = '\' ] && i=$((i + 1))
          i=$((i + 1))
        done
        ;;
      '(') depth=$((depth + 1)) ;;
      ')')
        depth=$((depth - 1))
        if [ "$depth" = 0 ]; then
          SCAN_END=$i
          return 0
        fi
        ;;
      '<')
        if [ "${s:$((i + 1)):1}" = '<' ] && [ "${s:$((i + 2)):1}" != '<' ]; then
          parse_hd_delim "$s" $((i + 2))
          hdd[hdn]=$HD_DELIM
          hdx[hdn]=$HD_DASH
          hdn=$((hdn + 1))
          i=$((HD_NEXT - 1))
        fi
        ;;
      $'\n')
        if [ "$hdn" -gt 0 ]; then
          pos=$((i + 1))
          k=0
          while [ "$k" -lt "$hdn" ]; do
            read_hd_body "$s" "$pos" "${hdd[$k]}" "${hdx[$k]}"
            pos=$HD_END
            k=$((k + 1))
          done
          hdn=0
          i=$((pos - 1))
        fi
        ;;
    esac
    i=$((i + 1))
  done
  SCAN_END=$n
}

# scan_backtick <s> <i>: s[i] is a backtick. Sets SCAN_END to the index of the closing backtick, or to the length of s.
scan_backtick() {
  local s=$1 i=$(($2 + 1)) n=${#1}
  while [ "$i" -lt "$n" ] && [ "${s:$i:1}" != '`' ]; do
    [ "${s:$i:1}" = '\' ] && i=$((i + 1))
    i=$((i + 1))
  done
  [ "$i" -gt "$n" ] && i=$n
  SCAN_END=$i
}

# ---- Tokenizer ----
# tokenize <string> fills TOK (text), KIND (w word, s separator), DYN (1 when the word holds an expansion),
# and SUBS (the raw text of each $(...) or backtick part in a word).
# Heredoc bodies go to HDBODY. A heredoc is a word "<<" + control-A + index.
tw='' thas=0 tdyn=0 ttilde=0 tsub=''
TOK=() KIND=() DYN=() SUBS=()
HDDELIM=() HDDASH=() HDQ=() HDBODY=()

push_word() {
  [ "$thas" = 1 ] || return 0
  if [ "$ttilde" = 1 ]; then
    case $tw in
      '~' | '~/'*)
        if [ -n "${HOME:-}" ]; then tw=$HOME${tw#'~'}; else tdyn=1; fi
        ;;
      *) tdyn=1 ;;
    esac
  fi
  TOK+=("$tw")
  KIND+=(w)
  DYN+=("$tdyn")
  SUBS+=("$tsub")
  tw='' thas=0 tdyn=0 ttilde=0 tsub=''
}

# push_sep <text>: ends the current word and adds a separator token.
push_sep() {
  push_word
  TOK+=("$1")
  KIND+=(s)
  DYN+=(0)
  SUBS+=('')
}

tokenize() {
  local s=$1 n=${#1} i=0 c d e idx pos hp
  local -a hdpend=()
  TOK=() KIND=() DYN=() SUBS=()
  HDDELIM=() HDDASH=() HDQ=() HDBODY=()
  tw='' thas=0 tdyn=0 ttilde=0 tsub=''
  while [ "$i" -lt "$n" ]; do
    c=${s:$i:1}
    case $c in
      ' ' | $'\t') push_word ;;
      $'\n')
        push_sep $'\n'
        if [ "${#hdpend[@]}" -gt 0 ]; then
          pos=$((i + 1))
          for hp in "${hdpend[@]}"; do
            read_hd_body "$s" "$pos" "${HDDELIM[$hp]}" "${HDDASH[$hp]}"
            HDBODY[hp]=$HD_BODY
            pos=$HD_END
          done
          hdpend=()
          i=$((pos - 1))
        fi
        ;;
      ';') push_sep ';' ;;
      '(' | ')') push_sep "$c" ;;
      '|')
        if [ "${s:$((i + 1)):1}" = '|' ]; then
          push_sep '||'
          i=$((i + 1))
        else
          push_sep '|'
        fi
        ;;
      '&')
        d=${s:$((i + 1)):1}
        case $tw in
          *'>' | *'<')
            tw=$tw$c
            thas=1
            ;;
          *)
            if [ "$d" = '>' ]; then
              tw=$tw$c
              thas=1
            elif [ "$d" = '&' ]; then
              push_sep '&&'
              i=$((i + 1))
            else
              push_sep '&'
            fi
            ;;
        esac
        ;;
      '<' | '>')
        if [ "$c" = '<' ] && [ "${s:$((i + 1)):1}" = '<' ] && [ "${s:$((i + 2)):1}" != '<' ]; then
          # A heredoc. The body starts on the next line.
          case $tw in
            *[!0-9]*) push_word ;;
            *) tw='' thas=0 ;;
          esac
          parse_hd_delim "$s" $((i + 2))
          idx=${#HDDELIM[@]}
          HDDELIM[idx]=$HD_DELIM
          HDDASH[idx]=$HD_DASH
          HDQ[idx]=$HD_QUOTED
          HDBODY[idx]=''
          hdpend+=("$idx")
          tw="<<$ctla$idx"
          thas=1
          push_word
          i=$((HD_NEXT - 1))
        else
          case $tw in *[!0-9\<\>\&]*) push_word ;; esac
          tw=$tw$c
          thas=1
        fi
        ;;
      '`')
        scan_backtick "$s" "$i"
        e=$SCAN_END
        tw=$tw${s:$i:$((e - i + 1))}
        tsub=$tsub${s:$i:$((e - i + 1))}
        thas=1
        tdyn=1
        i=$e
        ;;
      '#')
        if [ "$thas" = 0 ]; then
          while [ "$i" -lt "$n" ] && [ "${s:$i:1}" != $'\n' ]; do i=$((i + 1)); done
          continue
        fi
        tw=$tw$c
        ;;
      '\')
        d=${s:$((i + 1)):1}
        if [ -n "$d" ]; then
          i=$((i + 1))
          if [ "$d" != $'\n' ]; then
            tw=$tw$d
            thas=1
          fi
        fi
        ;;
      "'")
        thas=1
        i=$((i + 1))
        while [ "$i" -lt "$n" ] && [ "${s:$i:1}" != "'" ]; do
          tw=$tw${s:$i:1}
          i=$((i + 1))
        done
        ;;
      '"')
        thas=1
        i=$((i + 1))
        while [ "$i" -lt "$n" ]; do
          d=${s:$i:1}
          case $d in
            '"') break ;;
            '\')
              e=${s:$((i + 1)):1}
              case $e in
                '"' | '\' | '$' | '`')
                  tw=$tw$e
                  i=$((i + 1))
                  ;;
                $'\n') i=$((i + 1)) ;;
                *) tw=$tw$d ;;
              esac
              ;;
            '$')
              tdyn=1
              if [ "${s:$((i + 1)):1}" = '(' ]; then
                scan_paren "$s" $((i + 1))
                e=$SCAN_END
                tw=$tw${s:$i:$((e - i + 1))}
                tsub=$tsub${s:$i:$((e - i + 1))}
                i=$e
              else
                tw=$tw$d
              fi
              ;;
            '`')
              scan_backtick "$s" "$i"
              e=$SCAN_END
              tdyn=1
              tw=$tw${s:$i:$((e - i + 1))}
              tsub=$tsub${s:$i:$((e - i + 1))}
              i=$e
              ;;
            *) tw=$tw$d ;;
          esac
          i=$((i + 1))
        done
        ;;
      '$')
        thas=1
        tdyn=1
        if [ "${s:$((i + 1)):1}" = '(' ]; then
          scan_paren "$s" $((i + 1))
          e=$SCAN_END
          tw=$tw${s:$i:$((e - i + 1))}
          tsub=$tsub${s:$i:$((e - i + 1))}
          i=$e
        else
          tw=$tw$c
        fi
        ;;
      '*' | '?' | '[' | '{')
        tw=$tw$c
        thas=1
        tdyn=1
        ;;
      '~')
        [ "$thas" = 0 ] && ttilde=1
        tw=$tw$c
        thas=1
        ;;
      *)
        tw=$tw$c
        thas=1
        ;;
    esac
    i=$((i + 1))
  done
  push_word
}

# ---- Analysis ----

DENY_KIND='' DENY_WHY='' DENY_BASE=''
EFFDIR='' UNSURE=0
PREVSEP=';' NEXTSEP=';'
PEND=() PENDD=() PENDU=()
STK_D=() STK_U=()
SP=0

undet() {
  DENY_KIND=undet
  DENY_WHY=$1
  return 1
}

# add_pend <script>: queues a script for analysis in the current directory state.
add_pend() {
  PEND+=("$1")
  PENDD+=("$EFFDIR")
  PENDU+=("$UNSURE")
}

# extract_substs <text>: queues the inside of every $(...) and backtick part of the text.
extract_substs() {
  local t=$1 i=0 n=${#1} c e
  while [ "$i" -lt "$n" ]; do
    c=${t:$i:1}
    case $c in
      '\') i=$((i + 1)) ;;
      '$')
        if [ "${t:$((i + 1)):1}" = '(' ]; then
          scan_paren "$t" $((i + 1))
          e=$SCAN_END
          add_pend "${t:$((i + 2)):$((e - i - 2))}"
          i=$e
        fi
        ;;
      '`')
        scan_backtick "$t" "$i"
        e=$SCAN_END
        add_pend "${t:$((i + 1)):$((e - i - 1))}"
        i=$e
        ;;
    esac
    i=$((i + 1))
  done
}

ctla=$'\001'
redir_re='^[0-9]*(>>|>&|>|<<<|<<|<&|<|&>>|&>)(.*)$'
assign_re='^[A-Za-z_][A-Za-z0-9_]*='

# check_target <action> <path> <path-dyn>: uses GC, GCD (git -C values), ENVGIT, EFFDIR, UNSURE.
# Returns 1 and sets DENY_* on deny.
check_target() {
  local path=$2 pdyn=$3 eff=$EFFDIR unsure=$UNSURE i=0 c effp tabs tp out common bare root wt rest
  [ -z "${GITOPT_UNDET:-}" ] || { undet "$GITOPT_UNDET"; return 1; }
  [ "$ENVGIT" = 0 ] || { undet "GIT_DIR, GIT_WORK_TREE, or GIT_COMMON_DIR is set"; return 1; }
  [ "$pdyn" = 0 ] || { undet "the path uses a shell variable, glob, or substitution"; return 1; }
  case $eff in /*) ;; *) { undet "the working directory is unknown"; return 1; } ;; esac
  while [ "$i" -lt "${#GC[@]}" ]; do
    c=${GC[$i]}
    [ "${GCD[$i]}" = 0 ] || { undet "-C uses a shell variable, glob, or substitution"; return 1; }
    case $c in
      /*)
        eff=$c
        unsure=0
        ;;
      *) eff=$eff/$c ;;
    esac
    i=$((i + 1))
  done
  [ "$unsure" = 0 ] || { undet "an earlier cd or pushd could not be resolved"; return 1; }
  effp=$(abspath "$eff" /)
  [ -d "$effp" ] || { undet "$effp is not a directory"; return 1; }
  case $path in
    /*) tabs=$path ;;
    *) tabs=$effp/$path ;;
  esac
  tp=$(abspath "$tabs" /)
  DENY_TARGET=$tp
  out=$(git -C "$effp" rev-parse --path-format=absolute --git-common-dir --is-bare-repository 2>/dev/null) \
    || { undet "$effp is not in a git repository"; return 1; }
  { read -r common; read -r bare; } <<<"$out"
  [ "$bare" = false ] || { undet "$effp is in a bare repository"; return 1; }
  case $common in
    */.git) root=${common%/.git} ;;
    *) { undet "the repository layout at $common is not supported"; return 1; } ;;
  esac
  root=$(abspath "${root:-/}" /)
  DENY_ROOT=$root
  wt=$(abspath "$root/.worktrees" /)
  rest=${tp#"$wt"/}
  if [ "$rest" != "$tp" ] && [ -n "$rest" ]; then
    return 0
  fi
  DENY_KIND=place
  DENY_BASE=${tp##*/}
  case $DENY_BASE in '' | .worktrees) DENY_BASE='<name>' ;; esac
  return 1
}

# parse_git <index of git in FW>: finds worktree add and worktree move. Returns 1 on deny.
parse_git() {
  local j=$(($1 + 1)) n=${#FW[@]} w action dd=0 help=0 idx
  GC=() GCD=() GITOPT_UNDET=''
  P=() PD=()
  while [ "$j" -lt "$n" ]; do
    w=${FW[$j]}
    case $w in
      -C)
        j=$((j + 1))
        [ "$j" -lt "$n" ] || return 0
        GC+=("${FW[$j]}")
        GCD+=("${FD[$j]}")
        ;;
      -c | --namespace | --super-prefix | --config-env) j=$((j + 1)) ;;
      --git-dir | --work-tree)
        j=$((j + 1))
        GITOPT_UNDET="git $w changes the repository"
        ;;
      --git-dir=* | --work-tree=*) GITOPT_UNDET="git ${w%%=*} changes the repository" ;;
      -*) ;;
      *) break ;;
    esac
    j=$((j + 1))
  done
  [ "$j" -lt "$n" ] || return 0
  [ "${FW[$j]}" = worktree ] || return 0
  j=$((j + 1))
  [ "$j" -lt "$n" ] || return 0
  action=${FW[$j]}
  case $action in add | move) ;; *) return 0 ;; esac
  j=$((j + 1))
  while [ "$j" -lt "$n" ]; do
    w=${FW[$j]}
    if [ "$dd" = 0 ]; then
      case $w in
        --) dd=1 ;;
        -h | --help) help=1 ;;
        -b | -B | --reason)
          [ "$action" = add ] && j=$((j + 1))
          ;;
        -*) ;;
        *)
          P+=("$w")
          PD+=("${FD[$j]}")
          ;;
      esac
    else
      P+=("$w")
      PD+=("${FD[$j]}")
    fi
    j=$((j + 1))
  done
  [ "$help" = 0 ] || return 0
  idx=0
  [ "$action" = move ] && idx=1
  if [ "${#P[@]}" -le "$idx" ]; then
    undet "git worktree $action has no path"
    return 1
  fi
  check_target "$action" "${P[$idx]}" "${PD[$idx]}"
}

# handle_cd <cd|pushd|popd>: FW[k] is the command. Tracks a literal target in EFFDIR. Anything else sets UNSURE.
handle_cd() {
  local cmd=$1 j=$((k + 1)) w dir='' ddyn=0 got=0 endopt=0 new
  [ "$cmd" != popd ] || { UNSURE=1; return 0; }
  while [ "$j" -lt "$n" ]; do
    w=${FW[$j]}
    if [ "$endopt" = 0 ]; then
      case $w in
        --)
          endopt=1
          j=$((j + 1))
          continue
          ;;
        -)
          UNSURE=1
          return 0
          ;;
        -*)
          j=$((j + 1))
          continue
          ;;
      esac
    fi
    got=1
    dir=$w
    ddyn=${FD[$j]}
    break
  done
  [ "$got" = 1 ] || { UNSURE=1; return 0; }
  # A cd in a pipeline or in the background runs in a subshell. A cd before || may fail and not apply.
  case $NEXTSEP in '|' | '||' | '&') { UNSURE=1; return 0; } ;; esac
  case $PREVSEP in '|') { UNSURE=1; return 0; } ;; esac
  [ "$ddyn" = 0 ] || { UNSURE=1; return 0; }
  [ "$UNSURE" = 0 ] || return 0
  new=$(abspath "$dir" "$EFFDIR")
  if [ -d "$new" ] && [ -x "$new" ]; then EFFDIR=$new; else UNSURE=1; fi
}

# skip_wrapper <name>: FW[k] is a wrapper command. Moves k to the first word after its options and operands.
# Sets WUNSURE=1 when it cannot tell what the wrapper runs.
skip_wrapper() {
  local name=$1 vals='' dur=0 j=$((k + 1)) w
  case $name in
    sudo) vals=' -u -g -h -p -C -D -R -r -t -T -U ' ;;
    doas) vals=' -u -C ' ;;
    env) vals=' -u -C -S ' ;;
    timeout)
      vals=' -s -k --signal --kill-after '
      dur=1
      ;;
    nice) vals=' -n --adjustment ' ;;
    ionice) vals=' -c -n -t -p -P -u ' ;;
    caffeinate) vals=' -t -w ' ;;
    stdbuf) vals=' -i -o -e ' ;;
    exec) vals=' -a ' ;;
  esac
  while [ "$j" -lt "$n" ]; do
    w=${FW[$j]}
    if [ "$name" = env ]; then
      case $w in -C* | -S* | --chdir* | --split-string*) WUNSURE=1 ;; esac
    fi
    case $w in
      --)
        j=$((j + 1))
        break
        ;;
      -*)
        case $vals in
          *" $w "*) j=$((j + 2)) ;;
          *) j=$((j + 1)) ;;
        esac
        ;;
      *) break ;;
    esac
  done
  if [ "$dur" = 1 ] && [ "$j" -lt "$n" ]; then j=$((j + 1)); fi
  k=$j
}

# hidden_worktree <command word index>: true when the words from there on look like a worktree add or move.
# A command word that is a shell expansion, or an unparsed wrapper, can hide git.
hidden_worktree() {
  local j=$1 sawwt=0 w
  while [ "$j" -lt "$n" ]; do
    w=${FW[$j]}
    if [ "$sawwt" = 1 ]; then
      case $w in add | move) return 0 ;; esac
    elif [ "$w" = worktree ]; then
      sawwt=1
    fi
    j=$((j + 1))
  done
  return 1
}

# analyze_cmd: checks one simple command in CMDW and CMDD. Returns 1 on deny.
analyze_cmd() {
  local n=${#CMDW[@]} m=0 k=0 w base wrap=0 j script first idx foundc=0 isshell=0 wname=''
  local -a hdidx=()
  FW=() FD=()
  ENVGIT=0
  WUNSURE=0
  while [ "$m" -lt "$n" ]; do
    w=${CMDW[$m]}
    case $w in "<<$ctla"*) hdidx+=("${w#*"$ctla"}") ;; esac
    if [[ $w =~ $redir_re ]]; then
      [ -n "${BASH_REMATCH[2]}" ] || m=$((m + 1))
    else
      FW+=("$w")
      FD+=("${CMDD[$m]}")
    fi
    m=$((m + 1))
  done
  n=${#FW[@]}
  while [ "$k" -lt "$n" ]; do
    w=${FW[$k]}
    if [[ $w =~ $assign_re ]]; then
      case $w in GIT_DIR=* | GIT_WORK_TREE=* | GIT_COMMON_DIR=*) ENVGIT=1 ;; esac
      k=$((k + 1))
      continue
    fi
    base=${w##*/}
    case $base in
      if | then | else | elif | do | while | until | '!' | '{' | '}') k=$((k + 1)) ;;
      env | command | builtin | exec | time | nohup | noglob | sudo | doas | timeout | nice | ionice | caffeinate | stdbuf)
        [ "$wrap" = 1 ] || first=$k
        wrap=1
        wname=$base
        skip_wrapper "$base"
        ;;
      *) break ;;
    esac
  done
  [ "$k" -lt "$n" ] || return 0
  if [ "$wrap" = 1 ] && { [ "$WUNSURE" = 1 ] || [ "${FD[$k]}" = 1 ]; } && hidden_worktree "$first"; then
    undet "cannot parse the arguments of $wname"
    return 1
  fi
  if [ "$wrap" = 0 ] && [ "${FD[$k]}" = 1 ] && hidden_worktree "$k"; then
    undet "the command word is a shell expansion"
    return 1
  fi
  base=${FW[$k]##*/}
  case $base in
    cd | pushd | popd) handle_cd "$base" ;;
    bash | sh | zsh | dash | ksh)
      isshell=1
      j=$((k + 1))
      while [ "$j" -lt "$n" ]; do
        w=${FW[$j]}
        case $w in
          -*)
            if [[ $w =~ ^-[A-Za-z]*c[A-Za-z]*$ ]] && [ $((j + 1)) -lt "$n" ]; then
              add_pend "${FW[$((j + 1))]}"
              foundc=1
              break
            fi
            ;;
          *) break ;;
        esac
        j=$((j + 1))
      done
      ;;
    eval)
      script=''
      j=$((k + 1))
      while [ "$j" -lt "$n" ]; do
        script=$script${script:+ }${FW[$j]}
        j=$((j + 1))
      done
      add_pend "$script"
      ;;
    git)
      parse_git "$k" || return 1
      ;;
  esac
  # A heredoc body is text, unless it feeds a shell. An unquoted body can hold $(...).
  for idx in ${hdidx[@]+"${hdidx[@]}"}; do
    if [ "$isshell" = 1 ] && [ "$foundc" = 0 ]; then
      add_pend "${HDBODY[$idx]}"
    elif [ "${HDQ[$idx]}" = 0 ]; then
      case ${HDBODY[$idx]} in *worktree*) extract_substs "${HDBODY[$idx]}" ;; esac
    fi
  done
  return 0
}

# analyze_string <script> <dir> <unsure>: splits a script into simple commands and checks each. Returns 1 on deny.
analyze_string() {
  local s=$1 j=0 n t
  EFFDIR=$2
  UNSURE=$3
  case $EFFDIR in /*) ;; *) UNSURE=1 ;; esac
  STK_D=() STK_U=()
  SP=0
  PREVSEP=';'
  case $s in *worktree*) ;; *) return 0 ;; esac
  tokenize "$s"
  n=${#TOK[@]}
  CMDW=() CMDD=()
  while [ "$j" -lt "$n" ]; do
    if [ "${KIND[$j]}" = s ]; then
      t=${TOK[$j]}
      NEXTSEP=$t
      analyze_cmd || return 1
      CMDW=() CMDD=()
      case $t in
        '(')
          STK_D[SP]=$EFFDIR
          STK_U[SP]=$UNSURE
          SP=$((SP + 1))
          PREVSEP=';'
          ;;
        ')')
          if [ "$SP" -gt 0 ]; then
            SP=$((SP - 1))
            EFFDIR=${STK_D[$SP]}
            UNSURE=${STK_U[$SP]}
          fi
          PREVSEP=';'
          ;;
        *) PREVSEP=$t ;;
      esac
    else
      CMDW+=("${TOK[$j]}")
      CMDD+=("${DYN[$j]}")
      # A command substitution holds a command. Check it in the current directory state.
      case ${SUBS[$j]} in *worktree*) extract_substs "${SUBS[$j]}" ;; esac
    fi
    j=$((j + 1))
  done
  NEXTSEP=';'
  analyze_cmd
}

# One jq call. The last line "." keeps empty fields from collapsing in the command substitution.
out=$(printf '%s' "$input" | jq -r '.tool_name // "", (.cwd // ""), (.tool_input.command // "" | tostring), "."') \
  || deny_now "nested-worktrees: cannot read the hook input, call denied. $plain_form"
out=${out%$'\n.'}
tool=${out%%$'\n'*}
out=${out#*$'\n'}
cwd=${out%%$'\n'*}
command=${out#*$'\n'}

if [ "$tool" = EnterWorktree ]; then
  deny_now "nested-worktrees: EnterWorktree is denied. Worktrees live inside the repository. Run git worktree add .worktrees/<name> from the repository instead."
fi
if [ "$tool" != Bash ]; then
  decided=1
  exit 0
fi
case $command in
  *worktree*) ;;
  *)
    decided=1
    exit 0
    ;;
esac

PEND=("$command")
PENDD=("$cwd")
PENDU=(0)
p=0
while [ "$p" -lt "${#PEND[@]}" ] && [ "$p" -lt 30 ]; do
  if ! analyze_string "${PEND[$p]}" "${PENDD[$p]}" "${PENDU[$p]}"; then
    if [ "$DENY_KIND" = place ]; then
      deny_now "nested-worktrees: worktrees must live inside their repository at <repo>/.worktrees/<name>. Rejected: $DENY_TARGET. Use $DENY_ROOT/.worktrees/$DENY_BASE"
    fi
    deny_now "nested-worktrees: cannot tell where this worktree goes: $DENY_WHY. $plain_form"
  fi
  p=$((p + 1))
done
decided=1
exit 0
