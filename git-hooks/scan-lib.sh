# Gemeinsame Scan-Logik für pre-commit und pre-push (nur Diff-Zeilen, kein Vollscan).

# shellcheck source=cache-lib.sh
. "${HOOK_DIR}/cache-lib.sh"

# Privates Homelab-Doku-Repo: PII-Denylist aus, Secrets/Keys bleiben aktiv.
# Nur wenn Git-Root die Marker-Datei .private-homelab-doku-repo enthält —
# nicht bei Ordnern «doku/»/«Doku/» in anderen Repos (deren Git-Root hat keinen Marker).
# Ergebnis wird pro Hook-Lauf einmal ermittelt (vorher: ein git-Aufruf pro Diff-Zeile,
# unter Windows/Git-Bash ca. 0,2–0,5 s je Zeile → Minuten bei grossen Diffs).
_PRIVATE_DOKU_REPO_CACHE=""
_is_private_doku_repo() {
  if [ -z "$_PRIVATE_DOKU_REPO_CACHE" ]; then
    local root=""
    root="$(git rev-parse --show-toplevel 2>/dev/null)" || root=""
    if [ -n "$root" ] && [ -f "${root}/.private-homelab-doku-repo" ]; then
      _PRIVATE_DOKU_REPO_CACHE="yes"
    else
      _PRIVATE_DOKU_REPO_CACHE="no"
    fi
  fi
  [ "$_PRIVATE_DOKU_REPO_CACHE" = "yes" ]
}

load_scan_patterns() {
  local line
  _sync_list_cache
  DENY_PATTERNS=()
  ALLOW_PATTERNS=()
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -z "$line" ] && continue
    DENY_PATTERNS+=("$line")
  done < "${DENYLIST}"
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -z "$line" ] && continue
    ALLOW_PATTERNS+=("$line")
  done < "${ALLOWLIST}"
}

_line_allowed() {
  local line="$1" allow
  for allow in "${ALLOW_PATTERNS[@]}"; do
    [[ "$line" == *"$allow"* ]] && return 0
  done
  return 1
}

_removed_lines_contain_pattern() {
  local removed="$1"
  local pattern="$2"
  local rline
  while IFS= read -r rline || [ -n "$rline" ]; do
    [[ "$rline" == *"$pattern"* ]] && return 0
  done <<< "$removed"
  return 1
}

# Keys für Secret-Zuweisungen (Groß/Klein egal — siehe nocasematch in pre-commit/pre-push).
# Erweitern: Wort hier + Kurz erläutern in docs/git-hooks.md.
_SECRET_ASSIGNMENT_KEY_RE='(passwort|password|secret|api[-_]?key|client[-_]?secret|auth[-_]?token|access[-_]?token|private[-_]?key)'

# totp_secret=?, password_login= — Treffer nur auf dem Wort «secret»/«password», Spalten/Flag im Identifier.
_secret_match_is_sql_or_json_suffix() {
  local line="$1" keyval="$2"
  local prefix="${line%%"$keyval"*}"
  [[ "${prefix: -1}" == "_" ]] || return 1
  local key="${keyval%%=*}"
  [[ "$key" == secret || "$key" == password ]]
}

# RHS erlaubt (Code, Platzhalter, Bind-?) — sonst Block.
_secret_rhs_allowed() {
  local val="$1"
  local inner lval
  _secret_rhs_is_bind_placeholder "$val" && return 0
  if [[ "$val" == \"*\" ]] || [[ "$val" == \'*\' ]]; then
    inner="${val:1:${#val}-2}"
    [ "${#inner}" -le 80 ] && [[ "$inner" == *: ]] && return 0
  fi
  lval="${val,,}"
  _secret_rhs_is_code_not_literal "$lval" && return 0
  _secret_rhs_is_placeholder "$val" && return 0
  _secret_rhs_is_env_var_reference "$val" && return 0
  return 1
}

# Eine Zeile: Key:value / Key=value prüfen. 0 = ok, 1 = blockiert (Meldung schon ausgegeben).
_check_secret_assignment_in_line() {
  local file="$1" line="$2" lineno="$3"
  local keyval word val shown
  local keys="${_SECRET_ASSIGNMENT_KEY_RE}"

  # Doppelpunkt: Typannotation, JS-Property (password: str, password: field(...)).
  if [[ "$line" =~ ${keys}[[:space:]]*:[[:space:]]*[^[:space:]#]+ ]]; then
    keyval="${BASH_REMATCH[0]}"
    word="${BASH_REMATCH[1]}"
    val="$(_secret_assignment_rhs "$keyval")"
    if _secret_rhs_allowed "$val"; then return 0; fi
    shown="$(_redact_secret_text "$keyval")"
    _report_block "$file" "$lineno" "$word" "Secret-Zuweisung, Wert ist kein Platzhalter (leer, DEIN_*, YOUR_*, changeme)" "$shown"
    return 1
  fi

  # Gleich: kwargs, .env, SQL — kein Leerzeichen vor «=» (Prosa «Passwort = …» ignorieren).
  if [[ "$line" =~ ${keys}=[^[:space:]#]+ ]]; then
    keyval="${BASH_REMATCH[0]}"
    word="${BASH_REMATCH[1]}"
    if _secret_match_is_sql_or_json_suffix "$line" "$keyval"; then return 0; fi
    val="$(_secret_assignment_rhs "$keyval")"
    if _secret_rhs_allowed "$val"; then return 0; fi
    shown="$(_redact_secret_text "$keyval")"
    _report_block "$file" "$lineno" "$word" "Secret-Zuweisung, Wert ist kein Platzhalter (leer, DEIN_*, YOUR_*, changeme)" "$shown"
    return 1
  fi
  return 0
}

# Kürzt RHS nach Regex-Treffer (z. B. password=PW) in langen Aufrufen).
_secret_rhs_normalize() {
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  v="${v%%#*}"
  v="${v%"${v##*[![:space:]]}"}"
  if [[ "$v" =~ ^[a-zA-Z_][a-zA-Z0-9_]* ]]; then
    v="${BASH_REMATCH[0]}"
  elif [[ "$v" =~ ^\{ ]]; then
    :
  elif [[ "$v" =~ ^[a-zA-Z_][a-zA-Z0-9_.]*\( ]]; then
    :
  elif [[ "$v" =~ ^[a-zA-Z_][a-zA-Z0-9_.]*\. ]]; then
    :
  else
    v="${v%%[,;\)\]\}]*}"
  fi
  echo "$v"
}

# SQL/DB-Bind-Platzhalter (kein Klartext im Quelltext).
_secret_rhs_is_bind_placeholder() {
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  case "$v" in
    ?|%s|%d|%i|%f) return 0 ;;
  esac
  [[ "$v" =~ ^:[a-zA-Z_][a-zA-Z0-9_]*$ ]] && return 0
  [[ "$v" =~ ^\$[0-9]+$ ]] && return 0
  return 1
}

# RHS von password=/secret=/token=: kein Klartext-Secret, sondern Code/Typ/leer.
_secret_rhs_is_code_not_literal() {
  local v="$1"
  v="$(_secret_rhs_normalize "$v")"
  [ -z "$v" ] && return 0
  case "$v" in
    str|int|bool|float|bytes|None|Any|Path|Optional*|dict|list|tuple|Mapping|Sequence|Callable*)
      return 0 ;;
  esac
  [[ "$v" =~ ^\{ ]] && return 0
  [[ "$v" =~ ^\[ ]] && return 0
  [[ "$v" =~ ^[a-zA-Z_][a-zA-Z0-9_.]*\(\) ]] && return 0
  [[ "$v" =~ ^[a-zA-Z_][a-zA-Z0-9_.]*\( ]] && return 0
  [[ "$v" =~ ^os\.getenv\( ]] && return 0
  [[ "$v" =~ ^self\.[a-zA-Z_] ]] && return 0
  [[ "$v" =~ ^cfg\.[a-zA-Z_] ]] && return 0
  [[ "$v" =~ ^[a-zA-Z_][a-zA-Z0-9_.]*\.[a-zA-Z0-9_.]+ ]] && return 0
  [[ "$v" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] && return 0
  return 1
}

# Nur diese Werte rechts von secret-ähnlichen Keys — einheitliche Platzhalter (docs/git-hooks.md).
_secret_rhs_is_placeholder() {
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  v="${v%%#*}"
  v="${v%"${v##*[![:space:]]}"}"
  v="${v#\"}"; v="${v%\"}"
  v="${v#\'}"; v="${v%\'}"
  [ -z "$v" ] && return 0
  local lv="${v,,}"
  case "$lv" in
    changeme|placeholder|xxx|redacted|geheim|none|example) return 0 ;;
    dein_*|your_*|sk-dein*) return 0 ;;
    \<password\>|\<secret\>|\<token\>|\<api_key\>|\<app_password\>) return 0 ;;
    …|...|…) return 0 ;;
  esac
  [[ "$lv" =~ @example\.(com|org)$ ]] && return 0
  [[ "$lv" =~ ^[a-z0-9._-]+@example\.(com|org)$ ]] && return 0
  return 1
}

# Docker Compose / YAML: Wert ist ${ENV_NAME}, kein Klartext.
_secret_rhs_is_env_var_reference() {
  local v="$1"
  v="${v#"${v%%[![:space:]]*}"}"
  v="${v%"${v##*[![:space:]]}"}"
  [[ "$v" =~ ^\$\{[A-Za-z_][A-Za-z0-9_]*\}$ ]] && return 0
  return 1
}

_secret_assignment_rhs() {
  local keyval="$1"
  local val=""
  if [[ "$keyval" == *"="* ]]; then
    val="${keyval#*=}"
  else
    val="${keyval#*:}"
  fi
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"
  val="${val#\`}"; val="${val%\`}"
  echo "$val"
}

# Eine Zeile pro Treffer: Hook, Datei, Zeile, Wort. Secret-Werte nie im Klartext.
_report_block() {
  local file="$1" lineno="$2" word="$3" why="$4" text="$5"
  [ -n "$lineno" ] || lineno="?"
  echo -e "${RED:-}BLOCKIERT${NC:-} ${HOOK_LABEL:-hook}" >&2
  echo "  Datei: ${file}" >&2
  echo "  Zeile: ${lineno}" >&2
  echo "  Wort:  ${word}" >&2
  echo "  Grund: ${why}" >&2
  if [ -n "$text" ]; then
    echo "  Text:  ${text}" >&2
  fi
}

_redact_secret_text() {
  local keyval="$1"
  if [[ "$keyval" == *"="* ]]; then
    echo "${keyval%%=*}=***"
  else
    echo "${keyval%%:*}: ***"
  fi
}

_risky_word_for_path() {
  local p="$1"
  case "$p" in
    *.pem) echo ".pem" ;;
    *.key) echo ".key" ;;
    *.p12) echo ".p12" ;;
    *.pfx) echo ".pfx" ;;
    *)
      if [[ "$p" == *".env"* ]]; then echo ".env"
      elif [[ "$p" == */state/* || "$p" == state/* ]]; then echo "state/"
      elif [[ "$p" == *categories.private.txt ]]; then echo "categories.private.txt"
      elif [[ "$p" == *categories.txt ]]; then echo "categories.txt"
      elif [[ "$p" == *id_rsa* ]]; then echo "id_rsa"
      elif [[ "$p" == *secrets.json ]]; then echo "secrets.json"
      elif [[ "$p" == *credentials* ]]; then echo "credentials"
      else echo "sensibler Dateiname"
      fi
      ;;
  esac
}

# Prüft eine hinzugefügte Zeile. Entfernte Zeilen derselben Datei im Diff
# dürfen dieselben Muster enthalten (Cleanup-Commit) — blockiert nur NEUE Einführung.
_check_added_line() {
  local file="$1"
  local line="$2"
  local removed="$3"
  local lineno="${4:-?}"
  local pattern

  # Secret-Zeilen: nie über Allowlist-Substring umgehen (PII-Allowlist gilt nur unten).
  # Markdown-Doku: keine Secret-Regex (Beispiele in Backticks); Keys in Code/.env bleiben geschützt.
  case "$file" in
    *.md|*.mdc) ;;
    *)
      _check_secret_assignment_in_line "$file" "$line" "$lineno" || return 1
    ;;
  esac

  if [[ "$line" == *"BEGIN OPENSSH PRIVATE KEY"* ]]; then
    _report_block "$file" "$lineno" "BEGIN OPENSSH PRIVATE KEY" "Private-Key-Block" ""
    return 1
  fi
  if [[ "$line" == *"BEGIN RSA PRIVATE KEY"* ]]; then
    _report_block "$file" "$lineno" "BEGIN RSA PRIVATE KEY" "Private-Key-Block" ""
    return 1
  fi
  if [[ "$line" == *"BEGIN PRIVATE KEY"* ]]; then
    _report_block "$file" "$lineno" "BEGIN PRIVATE KEY" "Private-Key-Block" ""
    return 1
  fi

  # Homelab-PII (Namen, E-Mails, interne Hosts) ist im privaten doku-Repo erlaubt.
  _is_private_doku_repo && return 0

  for pattern in "${DENY_PATTERNS[@]}"; do
    if [[ "$line" == *"$pattern"* ]]; then
      _line_allowed "$line" && continue
      # Denylist «Basel» vs. baseline / align-baseline (kein Ortsname)
      if [[ "${pattern,,}" == "basel" && ( "$line" == *"baseline"* || "$line" == *"align-baseline"* ) ]]; then
        continue
      fi
      if _removed_lines_contain_pattern "$removed" "$pattern"; then
        continue
      fi
      _report_block "$file" "$lineno" "$pattern" "Denylist, neu in dieser Änderung" "$line"
      return 1
    fi
  done
  return 0
}

# Legacy alias
_check_line() {
  _check_added_line "$1" "$2" ""
}

# Scannt hinzugefügte Zeilen aus Unified-Diff (stdin oder $1). Kein Voll-Diff in RAM.
_scan_unified_diff_loop() {
  local current="" line content blocked=0
  local removed_buf="" new_lineno=0

  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "+++ b/"*)
        current="${line#+++ b/}"
        removed_buf=""
        new_lineno=0
        case "$current" in git-hooks/*|/dev/null) current="" ;; esac
        ;;
      "+++ "*) current="" ; removed_buf="" ; new_lineno=0 ;;
      "@@ "*)
        new_lineno=0
        if [[ "$line" =~ \+([0-9]+) ]]; then
          new_lineno="${BASH_REMATCH[1]}"
        fi
        ;;
      "-"*)
        [ -z "$current" ] && continue
        content="${line#-}"
        removed_buf+="${content}"$'\n'
        ;;
      "+"*)
        [ -z "$current" ] && continue
        content="${line#+}"
        _check_added_line "$current" "$content" "$removed_buf" "$new_lineno" || blocked=1
        new_lineno=$((new_lineno + 1))
        ;;
      " "*)
        [ -z "$current" ] && continue
        new_lineno=$((new_lineno + 1))
        ;;
    esac
  done

  return "$blocked"
}

scan_unified_diff() {
  local diff="${1-}"
  if [ -n "$diff" ]; then
    _scan_unified_diff_loop <<< "$diff"
  else
    _scan_unified_diff_loop
  fi
}

# Alle Dateien eines Commits (Initial-Push / einzelner SHA) — ohne 5MB-$()-Blob.
scan_commit_tree() {
  local sha="$1"
  local blocked=0
  local f content
  while IFS= read -r f || [ -n "$f" ]; do
    [ -z "$f" ] && continue
    case "$f" in git-hooks/*) continue ;; esac
    local n=0
    while IFS= read -r content || [ -n "$content" ]; do
      n=$((n + 1))
      _check_added_line "$f" "$content" "" "$n" || blocked=1
    done < <(git show "$sha:$f" 2>/dev/null || true)
  done < <(git diff-tree --no-commit-id --name-only -r "$sha" 2>/dev/null || true)
  return "$blocked"
}

_check_risky_filenames() {
  local names="$1"
  [ -z "$names" ] && return 0
  local risky
  risky=$(echo "$names" | grep -vE '(^|/)\.env(\.[a-zA-Z0-9_-]+)?\.(example|sample|template)$' \
    | grep -vE '(^|/)userbot\.env\.example$' \
    | grep -vE '(^|/)categories\.example\.txt$' \
    | grep -E '\.env($|\.|/)|(^|/)state/|(^|/)categories\.txt$|(^|/)categories\.private\.txt$|\.pem$|\.key$|(^|/)credentials(\.|$)|id_rsa($|\.|/)|\.p12$|\.pfx$|secrets\.json$' || true)
  if [ -n "$risky" ]; then
    local path word
    while IFS= read -r path || [ -n "$path" ]; do
      [ -z "$path" ] && continue
      word="$(_risky_word_for_path "$path")"
      _report_block "$path" "—" "$word" "Dateiname ist gesperrt (.env, Key, state/, credentials, secrets.json). *.env.example bleibt erlaubt." ""
    done <<< "$risky"
    return 1
  fi
  return 0
}
