#!/usr/bin/env bash
# claude-setup.sh — make sure you're logged in to Claude, GitHub and AWS, then
# start a new project or resume an existing one. Every project runs Claude Code
# in a detached tmux session with Remote Control on, named after the project.
#
# Usage: ./claude-setup.sh                     interactive menu
#        ./claude-setup.sh --api <cmd> [args]  non-interactive, prints one JSON object
#
# Per-machine settings live in ~/.config/claude-launcher/config (created on
# first run; see config.example). Nothing personal is written in this file.

set -uo pipefail

# What the phone can rely on: 2 = extra services, 3 = self-update,
# 4 = install-cli, 5 = run, 6 = restart + claude-cmd, 7 = token services +
# more CLIs, 8 = keys, 9 = safe restart (resume + busy check), 10 = MXroute
# and tokens in Claude's settings env, 11 = custom API keys, 12 = Google Play,
# 13 = Android signing keys, 14 = YouTube, 15 = mcp/plugins/disconnect and
# session previews, 16 = in-app chat (PIN), 17 = chat uploads + chat log,
# 18 = MCP sign-in, 19 = repo delete/rename/visibility, 20 = doctor-start, 21 = chat-file, 22 = chat mode, 23 = chat model, 24 = chat questions, 25 = team, 26 = cluster (accounts + usage), 27 = per-chat workers, 32 = cluster-config (per-chat parallel tasks, hand back to main near the 5 h limit), 30 = push (push-config/-register/-session/-test, sessions.push_done), 33 = skills-update, 34 = migrate (migrate-plan/-keygen/-authorize/-send/-passphrase/-status/-restore), 35 = migrate verify/user/signout/reboot (migrate-sudo-check/-create-user/-verify/-signout-old/-reboot), 36 = migrate-clone + a login key and apt tools in migrate-create-user, 37 = worker kinds (worker-add <name> [claude|codex|gemini], kind in worker-list/cluster; Gemini signs in with worker-set-key), 38 = set-secret-file, _FILE/_CREDENTIALS endings, 39 = hosts (host-list/-probe/-add/-test/-remove/-session/-attach), 40 = host-keygen, auth generated, 41 = host-harden, 42 = host-keyimport, 43 = Google Drive backup (drive-login-start/-poll, drive-status/-passphrase/-backup/-backup-status/-list/-delete/-schedule/-logout/-restore)., 44 = host-authorize, 45 = host-key-export, 46 = knowledge-status/-schedule/-refresh, 47 = General chat (general-list/-new/-open/-rename/-stop/-delete, sessions general/chat_id), 50 = grok worker kind, 51 = grok account sign-in (device code; worker-login-cancel), 52 = gemini account sign-in, fail-fast quota errors, 53 = starred-chat queue (queue-status/-on/-off/-star/-log, sessions.starred), 54 = worker-rename, 55 = inbox (inbox, inbox-dismiss), 56 = no chat PIN, 58 = copy between servers (copy-list/-keygen/-authorize/-probe/-send/-status/-apply/-cancel), 59 = activity view (tool details, todos, chat-changes), 60 = push categories + notify-once (push-categories/-category/-notify-once), 61 = chat-fork + session-worktree, 62 = project files + chat search (files-list/-read/-write/-search, chats-search), briefing (briefing/-schedule), live progress (progress-push), web preview (preview-ports, preview-connect)
# Bump when the app starts needing a new server feature.
SCRIPT_API=63
CLAUDERC_REPO="${CLAUDERC_REPO:-myGIGlife-claude/Claude-RC}"
CLAUDERC_RAW="${CLAUDERC_RAW:-https://raw.githubusercontent.com}"
CLAUDERC_API="${CLAUDERC_API:-https://api.github.com}"
SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"

STATE_DIR="$HOME/.config/claude-setup"
RC_MARKER="$STATE_DIR/remote-control-confirmed"
LAUNCHER_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/claude-launcher"
CONFIG_FILE="$LAUNCHER_CONFIG_DIR/config"
API_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/claude-launcher"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/claude-launcher"
# Tokens for services whose CLIs only read an environment variable.
SERVICES_ENV="$LAUNCHER_CONFIG_DIR/env"
SERVICES_ENV_HOOK="[ -f \"$SERVICES_ENV\" ] && . \"$SERVICES_ENV\"  # cLaudeRC"
LOCK_FILE="$API_STATE_DIR/api.lock"
INSTALLED_COMMIT_FILE="$LAUNCHER_CONFIG_DIR/installed-commit"   # written by install.sh
SERVICES_INFO="$LAUNCHER_CONFIG_DIR/services.json"   # who each token service is logged in as
CUSTOM_NAMES="$LAUNCHER_CONFIG_DIR/custom-names"   # names added with set-secret
SECRET_FILES_DIR="$LAUNCHER_CONFIG_DIR/secret-files"   # files saved with set-secret-file
# A custom key's name: upper case, a credential-like suffix, never something
# that changes how programs run (PATH, LD_*, CLAUDE_*, …).
CUSTOM_NAME_RE='^[A-Z][A-Z0-9_]{0,55}_(KEY|TOKEN|SECRET|PASSWORD|USERNAME|USER|SERVER|HOST|URL|ID|EMAIL|REGION|PROJECT|ENDPOINT|ORG|ACCOUNT|AUTHKEY|APIKEY|FILE|CREDENTIALS)$'
TOKEN_SERVICES="cloudflare vercel netlify fly railway supabase neon npm stripe huggingface b2 gcp firebase mxroute ovh googleplay youtube"

# A question on Claude's screen: a confirm footer, a y/n, a numbered menu with the cursor on it, or the auto-mode opt-in.
WAIT_RE='[Ee]nter to confirm|\(y/n\)|^ *❯ [0-9]+\. |Auto mode lets Claude'
CLAUDE_LOGIN_SESSION="claude-login"
AWS_LOGIN_SESSION="aws-sso-login"
ATTACH_DIR="$LAUNCHER_CONFIG_DIR/attach"     # which workers each project's chat may hand work to (read by clauderc-team)
PUSH_DIR="$LAUNCHER_CONFIG_DIR/push-done"       # a file per session whose "finished" alerts are on (read by claude-push)
PUSH_OFF_DIR="$LAUNCHER_CONFIG_DIR/push-off"     # a file per switched-off category (action|done); none = both on (read by claude-push)
PUSH_ONCE_DIR="$LAUNCHER_CONFIG_DIR/push-once"   # a file per session with a one-shot "notify me when done" (claude-push removes it)
PUSH_TOKENS="$LAUNCHER_CONFIG_DIR/push-tokens"  # one phone (FCM token) per line
PUSH_CONFIG="$LAUNCHER_CONFIG_DIR/push.json"    # public Firebase ids; fcm-key.json next to it is the service-account key
WORKERS_DIR="$LAUNCHER_CONFIG_DIR/workers"   # Team: one folder per extra Claude account
WORKER_RE='^[A-Za-z][A-Za-z0-9_-]{0,29}$'
WORKER_MODES=" acceptEdits plan bypassPermissions "

# Names never start with '-', so they can't be read as options by git, gh,
# tmux or claude.
PROJECT_RE='^[A-Za-z0-9._][A-Za-z0-9._-]{0,99}$'
REPO_RE='^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._][A-Za-z0-9._-]*$'
OWNER_RE='^[A-Za-z0-9][A-Za-z0-9-]{0,38}$'
AUTOSTART_LIST="$HOME/.config/claude-setup/sessions.tsv"
# General chats: plain conversations, each in its own folder <chat dir>/<id>, run by the tmux session chat-<id>.
GENERAL_ID_RE='^[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$'
GENERAL_SESS_RE='^chat-[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$'
REQUIRED_SCOPES=(repo read:org workflow)

EMITTED=0

green()  { printf "\033[32m%s\033[0m\n" "$*"; }
yellow() { printf "\033[33m%s\033[0m\n" "$*"; }
red()    { printf "\033[31m%s\033[0m\n" "$*"; }
step()   { printf "\n\033[1;36m==> %s\033[0m\n" "$*"; }

# ======================================================================
# Config
# ======================================================================
load_config() {
  PROJECTS_DIR="$HOME/projects"
  CHAT_DIR="${CLAUDERC_CHAT_DIR:-$HOME/Chat}"   # General chats (the config may set CHAT_DIR too)
  DEFAULT_OWNER=""
  AWS_PROFILE_NAME=""
  AWS_DEFAULT_REGION_NAME="us-east-1"
  EXTRA_PATH=""
  REPOS_CACHE_TTL=600
  ALLOW_RUN=0

  if [[ ! -f "$CONFIG_FILE" ]]; then
    mkdir -p "$LAUNCHER_CONFIG_DIR"
    cat >"$CONFIG_FILE" <<'EOF'
# claude-setup.sh / cLaudeRC config — see config.example in the repo.
PROJECTS_DIR="$HOME/projects"
EOF
    chmod 600 "$CONFIG_FILE"
  fi
  # shellcheck source=/dev/null
  . "$CONFIG_FILE"

  # ~/.local/bin first, as the menu always had it (that's where claude lives);
  # the system dirs are appended for forced-command SSH sessions, which get a
  # bare PATH. EXTRA_PATH wins over everything.
  PATH="$HOME/.local/bin:$PATH:/usr/local/bin:/usr/bin:/bin"
  [[ -n "$EXTRA_PATH" ]] && PATH="$EXTRA_PATH:$PATH"
  export PATH

  PROJECTS_DIR="${PROJECTS_DIR%/}"
  [[ "$PROJECTS_DIR" == /?* ]] || PROJECTS_DIR="$HOME/projects"   # must be absolute
  CHAT_DIR="${CHAT_DIR%/}"
  [[ "$CHAT_DIR" == /?* ]] || CHAT_DIR="$HOME/Chat"
  mkdir -p "$STATE_DIR" "$API_STATE_DIR" "$CACHE_DIR"
  AWS_ARGS=()
  [[ -n "$AWS_PROFILE_NAME" ]] && AWS_ARGS=(--profile "$AWS_PROFILE_NAME")
}

# ======================================================================
# Shared helpers (menu and --api use the same logic)
# ======================================================================

# The first tmux call forks the tmux server, which would inherit and hold open
# the SSH channel (fd 3) and the api lock (fd 9). Never let it.
tmux() { command tmux "$@" 3>&- 6>&- 9>&-; }   # 6: the state lock (with_state_lock)

# with_state_lock <command> [args…]: run it holding $LAUNCHER_CONFIG_DIR/.state.lock, so two overlapping requests that
# read-modify-write the same state file (env, custom-names, services.json, attach/, cluster.json) don't lose a write.
# fd 6: 3 is the SSH channel, 7 and 8 the drive/job/PIN locks, 9 the api lock. A nested call reuses the held lock (a
# second flock on a new open of the same file would wait on ourselves).
with_state_lock() {
  if [[ -n "${STATE_LOCK_HELD:-}" ]]; then "$@"; return; fi
  mkdir -p "$LAUNCHER_CONFIG_DIR"
  local STATE_LOCK_HELD=1 rc=0
  {
    flock -w 20 6 || api_err busy "Another change is still being saved. Try again in a moment."
    "$@" || rc=$?
  } 6>>"$LAUNCHER_CONFIG_DIR/.state.lock"
  return "$rc"
}

t() { local s="$1"; shift; timeout --kill-after=5 "$s" "$@"; }

session_name() { local n="$1"; echo "${n//[.:]/-}"; }   # tmux can't use . or :

# The folder Claude keeps a project's conversations in: every character that isn't a letter or digit becomes "-".
claude_proj_slug() { printf '%s' "${1//[^A-Za-z0-9]/-}"; }

# general_dir_of <session>: the folder of a running General chat session (named chat-<id> AND started in
# <chat dir>/<id>), else nothing. A project literally named chat-<id> lives elsewhere, so it never counts.
general_dir_of() {
  local id="${1#chat-}" sp
  [[ "$1" == chat-* && "$id" =~ $GENERAL_ID_RE ]] || return 1
  sp="$(tmux display-message -p -t "=$1:" '#{session_path}' 2>/dev/null)" || return 1
  [[ "$sp" == "$CHAT_DIR/$id" || "$sp" == "$(realpath -m -- "$CHAT_DIR")/$id" ]] || return 1
  realpath -m -- "$CHAT_DIR/$id"   # the real path: Claude names its conversation folder after it
}

# A session's project folder: a General chat's own folder, claude-autostart's list, else where the pane is.
session_dir() {
  local d
  general_dir_of "$1" && return 0
  d="$(awk -F'\t' -v s="$1" '$1 == s {print $2; exit}' "$AUTOSTART_LIST" 2>/dev/null)"
  [[ -n "$d" ]] || d="$(tmux display-message -p -t "=$1:" '#{pane_current_path}' 2>/dev/null)"
  printf '%s' "$d"
}

# A credentials file that has a token (a logged-out Claude leaves `{"claudeAiOauth":{}}` behind, which must not count as signed in).
creds_ok() { jq -e '(.claudeAiOauth.accessToken // empty) | strings | length > 0' "$1" >/dev/null 2>&1; }

# Workers can be other CLIs: kind is claude (default), codex (ChatGPT), gemini or grok. Each is signed in under its own home folder.
WORKER_KINDS=" claude codex gemini grok "
GROK_AUTH_FILE=".grok/auth.json"   # unverified: the name comes from xAI's installer notes; `grok login` keeps its login under $HOME/.grok
GEMINI_AUTH_FILE=".gemini/oauth_creds.json"   # the Gemini CLI's cached Google login, under $GEMINI_CLI_HOME
GEMINI_SIGNIN_DIR=".gemini-signin"   # the sign-in runs here, inside the worker's home, so a login in use stays until a new one has really arrived
worker_kind() { jq -r '.kind // "claude"' "$1/meta.json" 2>/dev/null || echo claude; }
# worker_signed <worker dir>: its login file has something in it.
worker_signed() {
  case "$(worker_kind "$1")" in
    codex) jq -e 'length > 0' "$1/home/auth.json" >/dev/null 2>&1 ;;
    gemini) [[ -s "$1/home/gemini-api-key" || -s "$1/home/$GEMINI_AUTH_FILE" ]] ;;   # an API key or a Google account login
    grok) [[ -s "$1/home/xai-api-key" || -s "$1/home/$GROK_AUTH_FILE" ]] ;;   # an API key or a Grok account login
    *) creds_ok "$1/home/.credentials.json" ;;
  esac
}

# worker_auth <worker dir>: which login a Gemini or Grok worker's runs use. The account wins when both exist (same rule as at run time). Empty for the other kinds.
worker_auth() {
  local account key
  case "$(worker_kind "$1")" in
    gemini) account="$1/home/$GEMINI_AUTH_FILE"; key="$1/home/gemini-api-key" ;;
    grok) account="$1/home/$GROK_AUTH_FILE"; key="$1/home/xai-api-key" ;;
    *) return 0 ;;
  esac
  if [[ -s "$account" ]]; then echo account; elif [[ -s "$key" ]]; then echo key; fi
}

claude_logged_in() { [[ -s "${LOGIN_CONFIG_DIR:-$HOME/.claude}/.credentials.json" ]]; }

# github_me: GitHub's answer about the logged-in user, headers (with the token's scopes) and JSON.
github_me() { t 20 gh api -i user 2>/dev/null </dev/null | tr -d '\r'; }

# missing_scopes [github_me answer]: prints missing scopes, space separated. admin:org / write:org cover read:org.
missing_scopes() {
  local have
  have="$(printf '%s\n' "${1:-$(github_me)}" | grep -i '^x-oauth-scopes:' | cut -d: -f2- | tr -d ' ')"
  for sc in "${REQUIRED_SCOPES[@]}"; do
    if [[ "$sc" == "read:org" ]]; then
      [[ ",$have," == *",read:org,"* || ",$have," == *",write:org,"* || ",$have," == *",admin:org,"* ]] || printf "%s " "$sc"
    else
      [[ ",$have," == *",$sc,"* ]] || printf "%s " "$sc"
    fi
  done
}

github_logged_in() { t 20 gh auth status --hostname github.com >/dev/null 2>&1 </dev/null; }

load_github() {
  GH_USER="$(t 20 gh api user --jq .login </dev/null)"
  mapfile -t GH_ORGS < <(t 30 gh api user/orgs --paginate --jq '.[].login' 2>/dev/null </dev/null || true)
}

git_identity() {
  if [[ -z "$(git config --global user.name || true)" ]]; then
    git config --global user.name "$(t 20 gh api user --jq '.name // .login' </dev/null)"
  fi
  if [[ -z "$(git config --global user.email || true)" ]]; then
    git config --global user.email "$(t 20 gh api user --jq '.id' </dev/null)+${GH_USER}@users.noreply.github.com"
  fi
  git config --global init.defaultBranch main
}

aws_sso_configured() { grep -q "sso_" "$HOME/.aws/config" 2>/dev/null; }

# Pre-accept Claude's "trust this folder?" prompt so detached sessions don't hang on it
trust_folder() {
  local dir="$1" cfg="$HOME/.claude.json" tmp
  # Already trusted (most starts): don't rewrite a file every running Claude also writes.
  jq -e --arg d "$dir" '.projects[$d].hasTrustDialogAccepted == true' "$cfg" >/dev/null 2>&1 && return 0
  [[ -s "$cfg" ]] || echo '{}' >"$cfg"
  tmp="$(mktemp "$cfg.XXXXXX")"   # same filesystem, so the mv is atomic
  if jq --arg d "$dir" '.projects[$d].hasTrustDialogAccepted = true' "$cfg" >"$tmp"; then
    mv "$tmp" "$cfg"
  else
    rm -f "$tmp"
  fi
}

# Tell claude-autostart about the change now instead of at its next 2-minute save.
# General chats (chat-<id> in <chat dir>/<id>) are never restored at boot: they resume when opened.
# claude-autostart skips them itself; this also cleans a list saved by an older copy of it.
autostart_save() {
  local bin tmp
  bin="$(command -v claude-autostart 2>/dev/null || true)"
  [[ -n "$bin" ]] && "$bin" save >/dev/null 2>&1 </dev/null || true
  [[ -f "$AUTOSTART_LIST" ]] || return 0
  tmp="$(mktemp "$AUTOSTART_LIST.XXXXXX")" || return 0
  awk -F'\t' '!($1 ~ /^chat-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]$/ && $2 ~ ("/" substr($1, 6) "$"))' \
    "$AUTOSTART_LIST" >"$tmp" && sync "$tmp" && mv "$tmp" "$AUTOSTART_LIST" || rm -f "$tmp"
}

# Drop a session from claude-autostart's list. Needed when it can't see the
# change itself: after the last session stops, tmux exits and its save keeps
# the old list; and login sessions (which run claude) must never be restored.
autostart_forget() {
  local sess="$1" tmp
  [[ -f "$AUTOSTART_LIST" ]] || return 0
  tmp="$(mktemp "$AUTOSTART_LIST.XXXXXX")" || return 0
  awk -F'\t' -v s="$sess" '$1 != s' "$AUTOSTART_LIST" >"$tmp" && sync "$tmp" && mv "$tmp" "$AUTOSTART_LIST" || rm -f "$tmp"
}

# tmux 3.6 reports a new pane's folder as the server's own until its process has started, so a save right after
# new-session would record the wrong folder. Wait (up to ~2 s) for the real one.
settle_pane() {
  local sess="$1" want i
  want="$(cd "$2" 2>/dev/null && pwd -P)" || return 0
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [[ "$(tmux display-message -p -t "=$sess:" '#{pane_current_path}' 2>/dev/null)" == "$want" ]] && return 0
    sleep 0.2
  done
}

# session_in <session> <dir>: was it started in that folder, or is it there now? my.app and my-app share one session name.
session_in() {
  local want paths p
  want="$(realpath -m -- "$2")"
  paths="$(tmux display-message -p -t "=$1:" '#{session_path}@@#{pane_current_path}' 2>/dev/null)"
  for p in "${paths%%@@*}" "${paths##*@@}"; do
    [[ -n "$p" ]] || continue
    p="$(realpath -m -- "$p")"
    [[ "$p" == "$want" || "$p" == "$want"/* ]] && return 0
  done
  return 1
}

# Starts the session exactly as the menu always has, so claude-autostart picks
# it up. Returns 0 if started, 2 if already running, 3 if another folder's session has the name.
launch_session() {
  local name="$1" dir="$2" sess
  sess="$(session_name "$name")"
  if tmux has-session -t "=$sess" 2>/dev/null; then
    session_in "$sess" "$dir" && return 2
    return 3
  fi
  trust_folder "$dir"
  tmux new-session -d -s "$sess" -c "$dir" \
    "env -u ANTHROPIC_API_KEY claude --remote-control $(printf %q "$name"); exec bash" || return 1
  settle_pane "$sess" "$dir"
  autostart_save
  return 0
}

# ======================================================================
# Interactive menu (unchanged behaviour)
# ======================================================================
start_session() {
  local name="$1" dir="$2" sess rc=0
  sess="$(session_name "$name")"
  launch_session "$name" "$dir" || rc=$?
  if ((rc == 2)); then
    yellow "  $name: already running"
    return
  elif ((rc == 3)); then
    red "  $name: a session named '$sess' is already running for another folder"
    return
  elif ((rc != 0)); then
    red "  $name: tmux couldn't start the session"
    return
  fi
  green "  $name: started (detached, Remote Control on)"

  # Very first time on this machine, Remote Control asks for a one-time "y"
  if [[ ! -f "$RC_MARKER" ]]; then
    echo
    yellow "One-time step: Claude will ask 'Enable Remote Control? (y/n)'."
    yellow "Answer y, then detach with Ctrl-b then d."
    if [[ -n "${TMUX:-}" ]]; then
      yellow "You're inside tmux already, so run this after the script: tmux attach -t $sess"
    else
      read -rp "Press Enter to open it…" _
      tmux attach -t "=$sess" || true
    fi
    touch "$RC_MARKER"
  fi
}

quit_script() {
  trap - INT
  step "Exiting"
  echo "Running sessions on the Pi:"
  tmux ls 2>/dev/null | sed 's/^/  /' || echo "  (none)"
  echo
  echo "Open the Claude app → Code. Each project shows up by name with a green dot."
  echo "Peek at one on the Pi:  tmux attach -t <project>   (detach: Ctrl-b then d)"
  exit 0
}

# ask VAR "prompt"  → returns 1 on b (back), exits on q
ask() {
  local __var="$1" __prompt="$2" __in=""
  read -rp "$__prompt" __in || __in="q"
  __in="${__in#"${__in%%[![:space:]]*}"}"
  __in="${__in%"${__in##*[![:space:]]}"}"
  case "$__in" in
    q | Q) quit_script ;;
    b | B) return 1 ;;
  esac
  printf -v "$__var" '%s' "$__in"
}

hint() { printf "\033[2m  (b = back, q = exit)\033[0m\n"; }

token_login() {
  echo
  yellow "Paste your GitHub personal access token (classic)."
  yellow "It needs these scopes: ${REQUIRED_SCOPES[*]}"
  local token=""
  while [[ -z "$token" ]]; do
    read -rsp "Token (hidden): " token
    echo
  done
  if printf "%s\n" "$token" | gh auth login --hostname github.com --git-protocol https --with-token; then
    return 0
  fi
  red "GitHub didn't accept that token."
  return 1
}

# ---------------- New project ----------------
new_project() {
  local stage="owner" owner="$GH_USER" name="" vis="private" raw c i
  while true; do
    case "$stage" in
      owner)
        if ((${#GH_ORGS[@]} == 0)); then owner="$GH_USER"; stage="name"; continue; fi
        step "New project — where should the repo live?"
        echo "  1) $GH_USER (personal)"
        for ((i = 0; i < ${#GH_ORGS[@]}; i++)); do echo "  $((i + 2))) ${GH_ORGS[$i]}"; done
        hint
        ask c "> [1] " || return 1
        if [[ -z "$c" || "$c" == "1" ]]; then
          owner="$GH_USER"
        elif [[ "$c" =~ ^[0-9]+$ ]] && ((c >= 2 && c <= ${#GH_ORGS[@]} + 1)); then
          owner="${GH_ORGS[$((c - 2))]}"
        else
          red "Pick a number from the list."; continue
        fi
        stage="name"
        ;;
      name)
        step "New project — name (under $owner)"
        hint
        if ! ask raw "Project name: "; then
          if ((${#GH_ORGS[@]})); then stage="owner"; else return 1; fi
          continue
        fi
        name="$(tr -s ' ' '-' <<<"$raw")"
        if [[ ! "$name" =~ ^[A-Za-z0-9._-]+$ ]]; then
          red "Use letters, numbers, dashes, dots or underscores."
        elif [[ -e "$PROJECTS_DIR/$name" ]]; then
          red "$PROJECTS_DIR/$name already exists — pick another name, or go back and choose Existing."
        elif gh repo view "$owner/$name" >/dev/null 2>&1; then
          red "$owner/$name already exists on GitHub — pick another name, or go back and choose Existing."
        else
          stage="vis"
        fi
        ;;
      vis)
        step "New project — visibility"
        echo "  1) Private"
        echo "  2) Public"
        hint
        ask c "> [1] " || { stage="name"; continue; }
        case "$c" in
          "" | 1) vis="private" ;;
          2) vis="public" ;;
          *) red "Pick 1 or 2."; continue ;;
        esac
        stage="confirm"
        ;;
      confirm)
        echo
        echo "About to create a $vis repo: $owner/$name"
        echo "Folder: $PROJECTS_DIR/$name"
        hint
        ask c "Create it? (Y/n) " || { stage="vis"; continue; }
        if [[ "$c" =~ ^[Nn] ]]; then stage="vis"; continue; fi

        step "Creating $vis repo $owner/$name"
        if ! (cd "$PROJECTS_DIR" && gh repo create "$owner/$name" "--$vis" --add-readme --clone); then
          red "GitHub couldn't create the repo. Going back."
          stage="name"; continue
        fi
        [[ -d "$PROJECTS_DIR/$name/.git" ]] || gh repo clone "$owner/$name" "$PROJECTS_DIR/$name" || true
        if [[ ! -d "$PROJECTS_DIR/$name/.git" ]]; then
          red "Repo was created but couldn't be cloned. Try it from Existing."
          return 0
        fi
        rm -f "$CACHE_DIR/repos.json"
        green "Repo ready at $PROJECTS_DIR/$name"
        step "Starting Claude"
        start_session "$name" "$PROJECTS_DIR/$name"
        return 0
        ;;
    esac
  done
}

# ---------------- Existing project ----------------
existing_project() {
  local repos count i name full shown visib pushed flag picks n dir started
  step "Loading your repos"
  repos="$(list_repos_raw || echo '[]')"
  count="$(jq length <<<"$repos")"
  if ((count == 0)); then
    yellow "No GitHub repos found. Going back."
    return 1
  fi

  while true; do
    step "Existing project"
    printf "%-4s %-42s %-9s %-11s %s\n" "#" "PROJECT" "TYPE" "LAST PUSH" ""
    for ((i = 0; i < count; i++)); do
      name="$(jq -r ".[$i].name" <<<"$repos")"
      full="$(jq -r ".[$i].nameWithOwner" <<<"$repos")"
      shown="$name"; [[ "${full%%/*}" != "$GH_USER" ]] && shown="$full"
      visib="$(jq -r ".[$i].visibility" <<<"$repos" | tr 'A-Z' 'a-z')"
      pushed="$(jq -r ".[$i].pushedAt" <<<"$repos")"
      flag=""
      [[ -d "$PROJECTS_DIR/$name/.git" ]] && flag="[on Pi]"
      tmux has-session -t "=$(session_name "$name")" 2>/dev/null && flag="$flag [running]"
      printf "%-4s %-42s %-9s %-11s %s\n" "$((i + 1))" "$shown" "$visib" "${pushed:0:10}" "$flag"
    done
    echo
    echo "Don't see it? Press b to go back (it may need to be created as New)."
    hint
    ask picks "Project number(s), e.g. 2 or 1 3: " || return 1
    [[ -z "$picks" ]] && continue

    started=0
    for n in $picks; do
      if ! [[ "$n" =~ ^[0-9]+$ ]] || ((n < 1 || n > count)); then
        yellow "Skipping invalid choice: $n"
        continue
      fi
      full="$(jq -r ".[$((n - 1))].nameWithOwner" <<<"$repos")"
      name="${full#*/}"
      dir="$PROJECTS_DIR/$name"

      step "$name"
      if [[ -d "$dir/.git" ]]; then
        if [[ -n "$(git -C "$dir" status --porcelain)" ]]; then
          yellow "  Uncommitted changes — not pulling"
        elif git -C "$dir" pull --ff-only --quiet 2>/dev/null; then
          green "  Updated from GitHub"
        else
          yellow "  Couldn't fast-forward — check it manually"
        fi
      elif [[ -e "$dir" ]]; then
        red "  $dir exists but isn't a git repo — skipping"
        continue
      else
        if ! gh repo clone "$full" "$dir" -- --quiet; then
          red "  Clone failed — skipping"
          continue
        fi
        green "  Cloned to $dir"
      fi
      start_session "$name" "$dir"
      started=1
    done
    ((started)) && return 0
    yellow "Nothing started — pick again, or b to go back."
  done
}

menu_main() {
  set -e

  # ====================================================================
  # 1. Tools
  # ====================================================================
  step "Checking tools"
  missing=()
  for p in git curl jq tmux unzip; do
    command -v "$p" >/dev/null 2>&1 || missing+=("$p")
  done
  if ((${#missing[@]})); then
    yellow "Installing: ${missing[*]}"
    sudo apt-get update -y
    sudo apt-get install -y "${missing[@]}"
  fi

  if ! command -v gh >/dev/null 2>&1; then
    yellow "Installing GitHub CLI"
    sudo mkdir -p -m 755 /etc/apt/keyrings
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg |
      sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
    sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" |
      sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
    sudo apt-get update -y
    sudo apt-get install -y gh
  fi

  if ! command -v claude >/dev/null 2>&1; then
    yellow "Installing Claude Code"
    curl -fsSL https://claude.ai/install.sh | bash
    # shellcheck disable=SC2016  # written literally into .bashrc
    grep -q '.local/bin' "$HOME/.bashrc" 2>/dev/null ||
      echo 'export PATH="$HOME/.local/bin:$PATH"' >>"$HOME/.bashrc"
  fi

  if ! command -v aws >/dev/null 2>&1; then
    yellow "Installing AWS CLI"
    case "$(uname -m)" in
      aarch64 | arm64) aws_arch="aarch64" ;;
      x86_64) aws_arch="x86_64" ;;
      *) red "Unsupported CPU for AWS CLI: $(uname -m)"; exit 1 ;;
    esac
    tmp="$(mktemp -d)"
    curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${aws_arch}.zip" -o "$tmp/aws.zip"
    unzip -q "$tmp/aws.zip" -d "$tmp"
    sudo "$tmp/aws/install"
    rm -rf "$tmp"
  fi
  green "Tools OK"

  # ====================================================================
  # 2. Logins
  # ====================================================================
  step "Claude login"
  # Remote Control needs a claude.ai subscription login, not an API key
  if [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
    yellow "ANTHROPIC_API_KEY is set — ignoring it (Remote Control needs your claude.ai login)."
    unset ANTHROPIC_API_KEY
  fi
  if ! claude_logged_in; then
    yellow "Choose the claude.ai (subscription) option, open the link on your phone,"
    yellow "and paste the code back here."
    claude auth login || true
  fi
  if claude_logged_in; then
    green "Claude: logged in"
  else
    red "Claude login failed. Run 'claude auth login' and try again."
    exit 1
  fi

  step "GitHub login"
  # Logs in with a personal access token (classic) — no browser code needed.
  # Create one at github.com → Settings → Developer settings → Personal access tokens
  # → Tokens (classic), with scopes: repo, read:org, workflow
  if [[ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]]; then
    yellow "GH_TOKEN/GITHUB_TOKEN is set in your environment — ignoring it for this script."
    unset GH_TOKEN GITHUB_TOKEN
  fi

  while true; do
    if ! github_logged_in; then
      token_login || continue
    fi
    need="$(missing_scopes)"
    if [[ -z "$need" ]]; then
      break
    fi
    red "Your GitHub token is missing scopes: $need"
    yellow "Edit the token on GitHub to add them (or make a new one), then paste it here."
    token_login || true
  done
  gh auth setup-git >/dev/null 2>&1 || true
  load_github
  git_identity
  green "GitHub: logged in as $GH_USER"
  if ((${#GH_ORGS[@]})); then
    green "GitHub orgs: ${GH_ORGS[*]}"
    yellow "(If an org's private repos are missing, click 'Configure SSO' next to your token"
    yellow " on GitHub and authorize that org, or have an org owner allow personal access tokens.)"
  fi

  step "AWS login"
  if ! aws sts get-caller-identity >/dev/null 2>&1; then
    if aws_sso_configured; then
      yellow "Your AWS SSO session has expired — refreshing (enter the code on your phone)."
      aws sso login --use-device-code || true
    else
      echo "How do you sign in to AWS?"
      echo "  1) SSO / IAM Identity Center"
      echo "  2) Access keys"
      echo "  3) Skip for now"
      read -rp "> " aws_choice
      case "$aws_choice" in
        1) aws configure sso --use-device-code || true ;;
        2) aws configure || true ;;
        *) yellow "Skipping AWS" ;;
      esac
    fi
  fi
  if aws_id="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)"; then
    green "AWS: logged in (account $aws_id)"
  else
    yellow "AWS: not logged in — projects will still start, but AWS commands won't work."
  fi

  # ====================================================================
  # 3. Projects folder
  # ====================================================================
  step "Projects folder"
  if [[ -d "$PROJECTS_DIR" ]]; then
    green "$PROJECTS_DIR exists"
  else
    mkdir -p "$PROJECTS_DIR"
    green "Created $PROJECTS_DIR"
  fi

  # ====================================================================
  # 4. Menus — every prompt accepts  b = back   q = exit
  # ====================================================================
  trap 'echo; yellow "Cancelled."; quit_script' INT

  mode=""
  while true; do
    step "What are you working on?"
    echo "  1) New project"
    echo "  2) Existing project"
    printf "\033[2m  (q = exit)\033[0m\n"
    ask mode "> " || continue
    case "$mode" in
      1) new_project && green "All set. Start another, or q to exit." || true ;;
      2) existing_project && green "All set. Start another, or q to exit." || true ;;
      *) red "Pick 1, 2 or q." ;;
    esac
  done
}

# Your repos plus every org's, newest push first (gh repo list JSON).
# Fails if your own list can't be fetched; an org that fails is skipped.
# Archived repos only with --with-archived (the phone's Archived filter);
# the menu keeps its original list.
list_repos_raw() {
  local owner out lists=() arch=(--no-archived)
  [[ "${1:-}" == --with-archived ]] && arch=()
  for owner in "$GH_USER" "${GH_ORGS[@]}"; do
    if out="$(t 30 gh repo list "$owner" --limit 200 "${arch[@]}" \
      --json nameWithOwner,name,pushedAt,visibility,isArchived 2>/dev/null </dev/null)"; then
      lists+=("$out")
    elif [[ "$owner" == "$GH_USER" ]]; then
      return 1
    fi
  done
  printf '%s\n' "${lists[@]}" | jq -s 'add | unique_by(.nameWithOwner) | sort_by(.pushedAt) | reverse'
}

# ======================================================================
# --api mode: one JSON object on stdout, nothing ever waits for input
# ======================================================================

api_ok() {
  # A failed jq builder leaves nothing; never report that as success.
  if [[ -z "${1:-}" ]] || ! jq -e . >/dev/null 2>&1 <<<"$1"; then
    api_err internal "The server couldn't build its answer."
  fi
  # Through stdin: an argument tops out at 128 KB, which a screenshot or a long repo list exceeds.
  printf '%s' "$1" | jq -c '{ok:true,data:.}' >&3
  EMITTED=1
  exit 0
}

# api_ok_file <file>: like api_ok, for answers too big for an argument.
api_ok_file() {
  jq -e . "$1" >/dev/null 2>&1 || { rm -f "$1"; api_err internal "The server couldn't build its answer."; }
  jq -c '{ok:true,data:.}' "$1" >&3
  rm -f "$1"
  EMITTED=1
  exit 0
}

# api_err <code> <message> [extra-json-object] [exit-code]
api_err() {
  jq -cn --arg c "$1" --arg m "$2" --argjson x "${3:-"{}"}" \
    '{ok:false,error:({code:$c,message:$m} + $x)}' >&3
  EMITTED=1
  exit "${4:-1}"
}

bad_args() { api_err bad_args "$1" '{}' 2; }

on_exit() {
  local rc=$?
  if ((EMITTED == 0)); then
    jq -cn --arg m "unexpected exit ($rc)" '{ok:false,error:{code:"internal",message:$m}}' >&3
  fi
}

need() { command -v "$1" >/dev/null 2>&1 || api_err internal "'$1' is not installed on the server"; }

valid_project() { [[ "$1" =~ $PROJECT_RE && "$1" != "." && "$1" != ".." ]]; }

take_lock() {
  exec 9>>"$LOCK_FILE"
  flock -n 9 || api_err busy "Another create/open is still running. Try again in a moment."
}

require_github() {
  need gh
  github_logged_in || api_err not_logged_in_github "GitHub is not logged in on the server."
  load_github
  [[ -n "$GH_USER" ]] || api_err not_logged_in_github "GitHub is not logged in on the server."
}

# The very first Remote Control start asks "Enable Remote Control? (y/n)".
# The menu has you answer it by hand; from the phone, answer y here.
api_confirm_remote_control() {
  local sess="$1" i text
  [[ -f "$RC_MARKER" ]] && return 0
  for ((i = 0; i < 30; i++)); do
    sleep 0.5
    text="$(tmux capture-pane -p -J -t "=$sess:" 2>/dev/null)"
    if grep -qiE 'enable remote control.*\(y/n\)|remote control\?.*\(y/n\)' <<<"$text"; then
      tmux send-keys -t "=$sess:" y Enter
      touch "$RC_MARKER"
      return 0
    fi
  done
}

# api_start_session <project> — sets STARTED_SESSION / ALREADY_RUNNING
api_start_session() {
  local name="$1" dir rc=0
  dir="$PROJECTS_DIR/$name"
  need tmux
  command -v claude >/dev/null 2>&1 || api_err internal "'claude' is not installed on the server."
  [[ -d "$dir" ]] || api_err invalid_name "No project folder named '$name' on the server."
  STARTED_SESSION="$(session_name "$name")"
  ALREADY_RUNNING=false
  launch_session "$name" "$dir" || rc=$?
  if ((rc == 2)); then
    ALREADY_RUNNING=true
  elif ((rc == 3)); then
    api_err invalid_name "Another project's session is already named '$STARTED_SESSION'. Stop it first, then start '$name'."
  elif ((rc != 0)); then
    api_err internal "tmux could not start the session."
  else
    api_confirm_remote_control "$STARTED_SESSION"
  fi
}

do_status() {
  ensure_env_hook   # keeps Claude's settings in step with the saved tokens
  copy_prune        # an expired copy key and day-old copy leftovers go
  ensure_push_hook
  local claude_ok=false gh_ok=false gh_user="" scopes="[]" aws_ok=false aws_json="null" ident me tmp pids=()
  claude_logged_in && claude_ok=true
  # The network checks take seconds each: run them side by side.
  tmp="$(mktemp -d)" || api_err internal "Couldn't make a temporary folder."
  services_json >"$tmp/services" & pids+=($!)
  if command -v gh >/dev/null 2>&1; then github_me >"$tmp/gh" & pids+=($!); fi
  if command -v aws >/dev/null 2>&1; then
    t 20 aws sts get-caller-identity "${AWS_ARGS[@]}" --output json >"$tmp/aws" 2>/dev/null </dev/null & pids+=($!)
  fi
  wait "${pids[@]}"
  local services; services="$(<"$tmp/services")"
  me="$(cat "$tmp/gh" 2>/dev/null)"
  ident="$(cat "$tmp/aws" 2>/dev/null)"
  rm -rf -- "$tmp"
  if [[ -n "$me" ]]; then
    gh_user="$(sed '1,/^$/d' <<<"$me" | jq -r '.login // empty' 2>/dev/null)"
    if [[ -n "$gh_user" ]]; then
      gh_ok=true
      scopes="$(missing_scopes "$me" | tr ' ' '\n' | grep -v '^$' | jq -R . | jq -sc .)"
    fi
  fi
  if [[ -n "$ident" ]]; then
    aws_ok=true
    aws_json="$(jq -c '{account:.Account, arn:.Arn}' <<<"$ident")"
  fi
  local commit
  commit="$(grep -oE '^[0-9a-f]{40}$' "$INSTALLED_COMMIT_FILE" 2>/dev/null | head -n 1)"
  api_ok "$(jq -cn --argjson services "$services" --arg commit "$commit" --argjson api "$SCRIPT_API" \
    --argjson apple "$([[ -f "$APPLE_DIR/AuthKey.p8" ]] && echo true || echo false)" \
    --argjson keystores "$(ls "$KEYSTORE_DIR" 2>/dev/null | sed -n 's/\.jks$//p' | jq -Rsc 'split("\n") | map(select(. != ""))')" \
    --argjson custom "$(if [[ -f "$CUSTOM_NAMES" ]]; then jq -Rsc 'split("\n") | map(select(. != ""))' "$CUSTOM_NAMES"; else echo '[]'; fi)" \
    --argjson run "$([[ "$ALLOW_RUN" == 1 ]] && echo true || echo false)" \
    --argjson c "$claude_ok" --argjson g "$gh_ok" --arg gu "$gh_user" --argjson gm "$scopes" \
    --argjson a "$aws_ok" --argjson ai "$aws_json" --arg ap "${AWS_PROFILE_NAME:-default}" \
    --argjson sso "$(aws_sso_configured && echo true || echo false)" \
    --argjson knowledge "$(kd="$LAUNCHER_CONFIG_DIR/knowledge"
      if [[ -f "$kd/VERSION" ]]; then jq -cn --arg v "$(head -n 1 "$kd/VERSION")" --argjson n "$(find "$kd/skills" -maxdepth 1 -name 'rc-*' 2>/dev/null | wc -l)" '{version:$v, skills:$n}'; else echo null; fi)" \
    --arg host "$(hostname -s 2>/dev/null || hostname)" '{
      claude:{logged_in:$c},
      github:{logged_in:$g, user:(if $gu=="" then null else $gu end), missing_scopes:$gm},
      aws:{logged_in:$a, identity:$ai, profile:$ap, sso_configured:$sso},
      hostname:$host, services:$services, custom:$custom, keystores:$keystores, apple:$apple,
      commit:(if $commit=="" then null else $commit end), script_api:$api, run_enabled:$run, knowledge:$knowledge}')"
}

# Extra services the phone can log in to. Each: installed, logged_in, detail.
services_json() {
  local gl_i=false gl_ok=false gl_user="" dk_i=false dk_regs=""
  if command -v glab >/dev/null 2>&1; then
    gl_i=true
    gl_user="$(t 15 glab api user 2>/dev/null </dev/null | jq -r '.username // empty' 2>/dev/null)"
    [[ -n "$gl_user" ]] && gl_ok=true
  fi
  if command -v docker >/dev/null 2>&1; then
    dk_i=true
    dk_regs="$(jq -r '(.auths // {}) | keys | join(", ")' "$HOME/.docker/config.json" 2>/dev/null)"
  fi
  jq -cn --argjson gi "$gl_i" --argjson go "$gl_ok" --arg gu "$gl_user" \
    --argjson di "$dk_i" --arg dr "$dk_regs" '{
      gitlab:{installed:$gi, logged_in:$go, detail:(if $gu=="" then null else $gu end)},
      docker:{installed:$di, logged_in:($dr!=""), detail:(if $dr=="" then null else $dr end)}}' |
    jq -c --argjson t "$(token_services_json)" '. + $t'
}

# installed / logged_in / detail for every token service (no network calls).
token_services_json() {
  local id v ok inst
  for id in $TOKEN_SERVICES; do
    svc_def "$id"
    ok=true
    grep -q "^export ${SVC_VARS[0]}=" "$SERVICES_ENV" 2>/dev/null || ok=false   # the first var is the required one
    inst=true
    [[ -z "$SVC_CLI" ]] || command -v "$SVC_CLI" >/dev/null 2>&1 || inst=false
    jq -cn --arg id "$id" --argjson i "$inst" --argjson o "$ok" \
      --arg d "$(jq -r --arg id "$id" '.[$id] // empty' "$SERVICES_INFO" 2>/dev/null)" \
      '{($id):{installed:$i, logged_in:$o, detail:(if $d=="" then null else $d end)}}'
  done | jq -sc 'add // {}'
}

do_owners() {
  require_github
  api_ok "$(printf '%s\n' "${GH_ORGS[@]}" | grep -v '^$' | jq -R '{login:.}' | jq -sc \
    --arg u "$GH_USER" --arg d "$DEFAULT_OWNER" '{user:$u, orgs:., default_owner:(if $d=="" then $u else $d end)}')"
}

# "owner/name" of a folder's origin remote, lower-cased; empty if none.
origin_slug() {
  git -C "$1" remote get-url origin 2>/dev/null </dev/null |
    sed -E 's#^(https?://[^/]+/|[^@]+@[^:]+:|ssh://[^/]+/)##; s#\.git$##' | tr 'A-Z' 'a-z'
}

# Clone status files of clones still running in the background.
clone_status_file() { printf '%s/clone-%s.json' "$API_STATE_DIR" "${1//\//__}"; }
clone_running() {
  local f="$1" pid
  [[ "$(jq -r '.state // ""' "$f" 2>/dev/null)" == running ]] || return 1
  pid="$(jq -r '.pid // ""' "$f" 2>/dev/null)"
  # No pid yet = the worker is just starting.
  [[ -z "$pid" ]] || kill -0 "$pid" 2>/dev/null
}

do_repos() {
  local refresh=0 cache="$CACHE_DIR/repos.json" raw=""
  [[ "${1:-}" == "--refresh" ]] && refresh=1
  require_github
  if ((refresh == 0)) && [[ -s "$cache" ]] && (($(date +%s) - $(stat -c %Y "$cache") < REPOS_CACHE_TTL)); then
    raw="$(cat "$cache")"
    jq -e 'type == "array"' >/dev/null 2>&1 <<<"$raw" || { rm -f "$cache"; raw=""; }
  fi
  if [[ -z "$raw" ]]; then
    raw="$(list_repos_raw --with-archived)" || api_err internal "Could not list your GitHub repos."
    printf '%s' "$raw" >"$cache.$$" && mv "$cache.$$" "$cache"
  fi

  # A folder counts as this repo only if its origin is this repo, so
  # user/foo and org/foo don't both show up as "On server".
  local folders running cloning d f
  folders="$(
    for d in "$PROJECTS_DIR"/*/; do
      [[ -d "$d.git" ]] || continue
      d="${d%/}"
      printf '%s\t%s\n' "${d##*/}" "$(origin_slug "$d")"
    done | jq -Rsc 'split("\n") | map(select(. != "") | split("\t") | {key:.[0], value:(.[1] // "")}) | from_entries'
  )"
  running="$({ tmux list-sessions -F '#{session_name}' 2>/dev/null || true; } | jq -R . | jq -sc .)"
  cloning="$(
    for f in "$API_STATE_DIR"/clone-*.json; do
      [[ -f "$f" ]] && clone_running "$f" && jq -r '.repo // empty' "$f"
    done | jq -R . | jq -sc .
  )"
  api_ok "$(jq -c --argjson fo "${folders:-{\}}" --argjson r "$running" --argjson cl "${cloning:-[]}" --arg gu "$GH_USER" '
    {user:$gu, repos: map(
      .nameWithOwner as $full
      | ($full | ascii_downcase) as $slug
      | ($cl | index($full) != null) as $cloning
      | ($fo[.name]) as $origin
      | (($origin != null) and ($origin == $slug or $origin == "") and ($cloning | not)) as $local
      | {
          full_name:.nameWithOwner, name, owner:(.nameWithOwner | split("/")[0]),
          owner_type:(if (.nameWithOwner | split("/")[0]) == $gu then "User" else "Organization" end),
          private:((.visibility // "" | ascii_downcase) != "public"), pushed_at:.pushedAt,
          local:$local, cloning:$cloning, archived:(.isArchived // false),
          running:($local and ((.name | gsub("[.:]"; "-")) as $s | $r | index($s) != null))
        })}' <<<"$raw")"
}

# claude_panes: one line per Claude session, fields joined by @@: name, pane folder, start command, current command,
# created, attached, session_path. Same detection as claude-autostart: any session whose pane started claude (login
# and sign-in helpers left out).
claude_panes() {
  { tmux list-panes -a -F '#{session_name}@@#{pane_current_path}@@#{pane_start_command}@@#{pane_current_command}@@#{session_created}@@#{session_attached}@@#{session_path}' 2>/dev/null || true; } |
    awk -F'@@' -v l1="$CLAUDE_LOGIN_SESSION" -v l2="$AWS_LOGIN_SESSION" \
      '($3 ~ /claude/ || $4 == "claude") && $1 != l1 && $1 != l2 && $1 != "mcp-auth" && $1 !~ /^worker-login-/ && !seen[$1]++'
}

# The running Claude sessions as a JSON array (what `sessions` and `migrate-plan` report).
# One jq for the whole list: the app polls this, and a few per session took seconds.
sessions_list_json() {
  local line name done_push
  # A General chat is a session named chat-<id> started in <chat dir>/<id> (session_path, which doesn't move with cd).
  while IFS= read -r line; do
    name="${line%%@@*}"
    session_state "$name"
    done_push=false; [[ -e "$PUSH_DIR/$name" ]] && done_push=true
    printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\x1e' "$line" "$ST_WAITING" "$ST_BUSY" "$done_push" "$ST_PREVIEW"
  done < <(claude_panes) |
    jq -Rsc --arg cd "$CHAT_DIR" --arg cr "$(realpath -m -- "$CHAT_DIR")" --arg re "$GENERAL_SESS_RE" \
      --argjson now "$(date +%s)" --argjson c "$(queue_conf)" 'split("\u001e") | map(select(. != "") | split("\u001f") as $s | ($s[0] | split("@@"))
      | ((.[0] | select(test($re)) | ltrimstr("chat-")) // null) as $id
      | ($id != null and (.[6] == ($cd + "/" + $id) or .[6] == ($cr + "/" + $id))) as $g
      | .[0] as $n | (.[4] | tonumber) as $at
      | {name:$n, dir:.[1], project:(.[1] | split("/") | last), started_at:$at, attached:((.[5] | tonumber) > 0), general:$g}
        + (if $g then {chat_id:$id} else {} end)
        + {uptime_seconds:($now - $at), preview:$s[4], waiting:($s[1] == "true"), busy:($s[2] == "true"), push_done:($s[3] == "true"),
           starred:($c.stars | index($n) != null)}) | sort_by(.started_at)'
}

# session_state <session>: sets ST_PREVIEW (its last lines), ST_WAITING (on a question) and ST_BUSY (working).
session_state() {
  local screen
  ST_WAITING=false ST_BUSY=false
  screen="$(tmux capture-pane -p -J -t "=$1:" 2>/dev/null </dev/null | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | tail -n 15)"
  # Drop Claude's input box and status bar: separators, the empty ❯ prompt, mode/shortcut hints, the cost status line and the token spinner.
  ST_PREVIEW="$(grep -v '^[[:space:]]*$' <<<"$screen" | grep -vE '^[─━╭╰│ ]+$|^ *❯|⏵⏵|shift\+tab|for shortcuts|← for agents|esc to interrupt|^ *⎿? *Tip:|/clear to save|Restart to update|full +\$[0-9]|last +\$[0-9]|tokens\)$' |
    sed -e 's/[[:space:]]*$//' -e 's/^[[:space:]]\{8,\}//' | tail -n 3 | cut -c1-120)"
  grep -qE "$WAIT_RE" <<<"$screen" && ST_WAITING=true
  grep -q "esc to interrupt" <<<"$screen" && ST_BUSY=true
}

do_sessions() {
  api_ok "$(jq -cn --argjson s "$(sessions_list_json)" --argjson now "$(date +%s)" '{now:$now, sessions:$s}')"
}

# General chats: plain Claude conversations, not tied to a repo. Each is a folder <chat dir>/<id> (so it has its own
# conversation history) run by the tmux session chat-<id>. A stopped chat stays listed and resumes when opened; chats
# are never restored at boot.

# The rules every General chat loads: <chat dir>/CLAUDE.md, written once and never overwritten (the owner may edit it).
general_rules() {
  cat <<'EOF'
# General chat

This folder is a conversation workspace, not a code repository. These rules apply to every chat in
its subfolders and override the global coding-workflow instructions for these chats:

- Do not read PLAN.md. Do not follow the global "session start" task picking, git commit or planning
  rules in this folder.
- Do not write code or create repositories unless the owner asks for it.
- For writing, load the rc-american-english-writing skill. For legal questions, load rc-us-legal-core
  first. For code or tech questions, use the matching rc-* skill.
- Save any file you create for the owner (documents, drafts, exports) under Documents/ inside the
  current chat folder, and tell the owner the file name so the app can fetch it.
- Keep replies short and plain.
- Never invent facts, laws or citations. Say what you could not verify.
EOF
}

# general_arg <id>: an existing chat, checked before any path is built (else the call ends). Sets GEN_ID, GEN_DIR,
# GEN_SESS. Not echoed: api_err inside $(…) would only end a subshell.
general_arg() {
  [[ "$1" =~ $GENERAL_ID_RE ]] || api_err invalid_name "Invalid chat id."
  GEN_ID="$1" GEN_DIR="$CHAT_DIR/$1" GEN_SESS="chat-$1"
  [[ -d "$GEN_DIR" && ! -L "$GEN_DIR" ]] || api_err invalid_name "No chat with that id."
}

# The chat's own session is up (not a project that happens to be named chat-<id>).
general_running() { general_dir_of "$GEN_SESS" >/dev/null; }

# general_transcript <dir>: the chat's live conversation file, or nothing.
general_transcript() {
  ls -t "$HOME/.claude/projects/$(claude_proj_slug "$(realpath -m -- "$1")")/"*.jsonl 2>/dev/null | head -n 1
}

# general_title <dir> <transcript>: its .title, else the first thing you said (one line, 60 characters), else "New chat".
general_title() {
  local t=""
  [[ -f "$1/.title" ]] && t="$(head -c 400 "$1/.title" | tr -d '\000-\037\177')"
  if [[ -z "$t" && -n "$2" ]]; then
    t="$(head -n 400 "$2" 2>/dev/null | jq -Rrn 'first(inputs | fromjson? | select(.type == "user") | .message.content
      | if type == "string" then . else ([.[]? | select(.type == "text") | .text] | .[0] // "") end
      | select(length > 0 and (startswith("<") | not))) // ""
      | gsub("\\s+"; " ") | sub("^ "; "") | .[0:60] | sub(" $"; "")' 2>/dev/null)"
  fi
  printf '%s' "${t:-New chat}"
}

# The app polls general-list every 15 s: only the newest folders (and running chats) get the full look, which forks a few
# processes each; older ones are listed from their folder alone (cached .title, folder time, not running).
GENERAL_LIST_FULL=100
do_general_list() {
  [[ $# -eq 0 ]] || bad_args "general-list takes no arguments"
  local d id f t tt sess state created updated tmp mt n=0 running=" "
  tmp="$(mktemp)"
  running+="$(tmux list-sessions -F '#{session_name}' 2>/dev/null | grep '^chat-' | tr '\n' ' ')"
  while IFS=' ' read -r mt d; do
    d="${d%/}"; id="${d##*/}"
    [[ "$id" =~ $GENERAL_ID_RE && ! -L "$d" ]] || continue
    if ((n >= GENERAL_LIST_FULL)) && [[ "$running" != *" chat-$id "* ]]; then
      t=""
      [[ -f "$d/.title" ]] && IFS= read -r -n 400 t <"$d/.title"
      printf '%s\t%s\t%s\t%s\n' "$id" "${t//[[:cntrl:]]/}" "$d" "$mt" >>"$tmp.old"
      continue
    fi
    n=$((n + 1))
    f="$(general_transcript "$d")"
    created="$(date -u -d "${id:0:4}-${id:4:2}-${id:6:2} ${id:9:2}:${id:11:2}:${id:13:2}" +%s 2>/dev/null)" || created=0
    updated="$(stat -c %Y -- "${f:-$d}" 2>/dev/null)" || updated=0
    sess="" state='{"preview":"","waiting":false,"busy":false}'
    if [[ "$running" == *" chat-$id "* ]] && general_dir_of "chat-$id" >/dev/null; then sess="chat-$id"; session_state "$sess"; state="$(jq -cn --arg p "$ST_PREVIEW" --argjson w "$ST_WAITING" --argjson b "$ST_BUSY" '{preview:$p, waiting:$w, busy:$b}')"; fi
    t="$(general_title "$d" "$f")"
    # The first message never changes: keep the title it gave, so the cheap listing above has it once this chat is old.
    if [[ -n "$f" && "$t" != "New chat" && ! -e "$d/.title" ]]; then
      tt="$(mktemp "$d/.title.XXXXXX" 2>/dev/null)" && { printf '%s\n' "$t" >"$tt" && mv -n -- "$tt" "$d/.title"; rm -f -- "$tt"; }
    fi
    jq -cn --arg id "$id" --arg t "$t" --arg d "$d" --arg s "$sess" \
      --argjson c "${created:-0}" --argjson u "${updated:-0}" --argjson st "$state" \
      '{id:$id, title:$t, dir:$d, running:($s != ""), session:$s, created_at:$c, updated_at:$u} + $st' >>"$tmp"
  done < <(stat -c '%Y %n' -- "$CHAT_DIR"/*/ 2>/dev/null | sort -rn)
  if [[ -s "$tmp.old" ]]; then
    jq -Rc 'split("\t") | {id:.[0], title:.[1], dir:.[2], running:false, session:"",
      created_at:(try (.[0][0:15] | strptime("%Y%m%d-%H%M%S") | mktime) catch 0), updated_at:(.[3] | tonumber? // 0),
      preview:"", waiting:false, busy:false}' "$tmp.old" >>"$tmp"
  fi
  jq -sc '{chats:sort_by(-.updated_at, -.created_at)}' "$tmp" >"$tmp.out"
  rm -f "$tmp" "$tmp.old"
  api_ok_file "$tmp.out"
}

do_general_new() {
  [[ $# -eq 0 ]] || bad_args "general-new takes no arguments"
  need tmux
  command -v claude >/dev/null 2>&1 || api_err internal "'claude' is not installed on the server."
  local id="" c i rc=0
  [[ -d "$CHAT_DIR" ]] || { mkdir -p -- "$(dirname -- "$CHAT_DIR")" && mkdir -m 700 -- "$CHAT_DIR"; } || api_err internal "Couldn't create the chat folder."
  # noclobber: never overwrite the owner's copy, even when two chats start at once.
  [[ -e "$CHAT_DIR/CLAUDE.md" ]] || (set -C; general_rules >"$CHAT_DIR/CLAUDE.md") 2>/dev/null
  for i in 1 2 3 4 5 6 7 8; do
    c="$(date -u +%Y%m%d-%H%M%S)-$(od -An -N2 -tx1 /dev/urandom | tr -d ' \n')"
    # mkdir is atomic, so two calls never share a folder; a project session named chat-<id> rules that id out.
    if [[ "$c" =~ $GENERAL_ID_RE ]] && ! tmux has-session -t "=chat-$c" 2>/dev/null && mkdir -m 700 -- "$CHAT_DIR/$c" 2>/dev/null; then
      id="$c"; break
    fi
  done
  [[ -n "$id" ]] || api_err internal "Couldn't create a new chat folder (tried $i times)."
  mkdir -p -- "$CHAT_DIR/$id/Documents"
  launch_session "chat-$id" "$CHAT_DIR/$id" || rc=$?
  if ((rc != 0)); then
    rmdir -- "$CHAT_DIR/$id/Documents" "$CHAT_DIR/$id" 2>/dev/null
    api_err internal "tmux could not start the chat."
  fi
  api_confirm_remote_control "chat-$id"
  api_ok "$(jq -cn --arg id "$id" --arg d "$CHAT_DIR/$id" '{id:$id, session:("chat-" + $id), dir:$d}')"
}

# general-open <id>: start the chat if it isn't running, resuming its conversation (fresh if it has none yet).
do_general_open() {
  [[ $# -eq 1 ]] || bad_args "usage: general-open <id>"
  general_arg "$1"
  need tmux
  command -v claude >/dev/null 2>&1 || api_err internal "'claude' is not installed on the server."
  local sid rc=0 already=false
  # One open per chat at a time: two phones/taps racing on a stopped chat could kill each other's new tmux session. fd 9 is closed for tmux (see the tmux wrapper).
  exec 9>>"$CHAT_DIR/.open-$GEN_ID.lock"
  flock -w 20 9 || api_err busy "This chat is still opening. Try again in a moment."
  if general_running; then
    already=true
  else
    tmux has-session -t "=$GEN_SESS" 2>/dev/null && api_err internal "Another session is already named '$GEN_SESS'."
    sid="$(conversation_id "$(realpath -m -- "$GEN_DIR")")"
    if [[ -z "$sid" ]] || ! resume_session "$GEN_SESS" "$GEN_DIR" "$sid"; then
      launch_session "$GEN_SESS" "$GEN_DIR" || rc=$?
      ((rc == 0)) || api_err internal "tmux could not start the chat."
    fi
    api_confirm_remote_control "$GEN_SESS"
  fi
  api_ok "$(jq -cn --arg id "$GEN_ID" --arg s "$GEN_SESS" --argjson a "$already" '{id:$id, session:$s, already_running:$a}')"
}

# general-rename <id>: stdin = the new title (one line, 1-80 characters).
do_general_rename() {
  [[ $# -eq 1 ]] || bad_args "usage: general-rename <id>"
  local raw t n tmp
  raw="$(head -c 200 | tr -d '\000')"
  exec 0</dev/null
  general_arg "$1"
  # Line breaks become spaces, other control characters (and a character cut in half at 200 bytes) go.
  t="$(jq -rn --arg t "$raw" '$t | gsub("[\\t\\n\\r]"; " ") | gsub("[[:cntrl:]�]"; "") | sub("^\\s+"; "") | sub("\\s+$"; "")')"
  n="$(jq -rn --arg t "$t" '$t | length')"
  [[ "$n" =~ ^[0-9]+$ ]] && ((n >= 1 && n <= 80)) || api_err invalid_name "The title must be 1 to 80 characters."
  tmp="$(mktemp "$GEN_DIR/.title.XXXXXX")" || api_err internal "Couldn't save the title."
  printf '%s\n' "$t" >"$tmp" && mv -f -- "$tmp" "$GEN_DIR/.title" || { rm -f "$tmp"; api_err internal "Couldn't save the title."; }
  api_ok "$(jq -cn --arg id "$GEN_ID" --arg t "$t" '{id:$id, title:$t}')"
}

# general-stop <id>: ends the session only; the chat stays listed.
do_general_stop() {
  [[ $# -eq 1 ]] || bad_args "usage: general-stop <id>"
  general_arg "$1"
  local stopped=false
  if general_running && tmux kill-session -t "=$GEN_SESS" 2>/dev/null; then
    stopped=true
    autostart_forget "$GEN_SESS"
  fi
  api_ok "$(jq -cn --arg id "$GEN_ID" --arg s "$GEN_SESS" --argjson st "$stopped" '{id:$id, session:$s, stopped:$st}')"
}

# general-delete <id>: stops it and moves its folder to <chat dir>/.deleted (never removed; Claude's transcript stays too).
do_general_delete() {
  [[ $# -eq 1 ]] || bad_args "usage: general-delete <id>"
  general_arg "$1"
  local dest
  if general_running; then tmux kill-session -t "=$GEN_SESS" 2>/dev/null; autostart_forget "$GEN_SESS"; fi
  [[ -d "$CHAT_DIR/.deleted" ]] || mkdir -m 700 -- "$CHAT_DIR/.deleted" || api_err internal "Couldn't create $CHAT_DIR/.deleted."
  dest="$CHAT_DIR/.deleted/$GEN_ID-$(date +%s)"
  [[ ! -e "$dest" ]] || dest="$dest-$$"
  mv -T -- "$GEN_DIR" "$dest" || api_err internal "Couldn't move the chat to $CHAT_DIR/.deleted."
  rm -f -- "$PUSH_DIR/$GEN_SESS"
  api_ok '{"deleted":true}'
}

# Push alerts (Firebase Cloud Messaging; claude-push sends them from Claude's hooks).
# push-config: what the phone needs to join the project (public ids only).
do_push_config() {
  local c=false
  [[ -s "$PUSH_CONFIG" && -s "$LAUNCHER_CONFIG_DIR/fcm-key.json" ]] && jq -e '.project_id and .app_id and .api_key and .sender_id' "$PUSH_CONFIG" >/dev/null 2>&1 && c=true
  if $c; then
    api_ok "$(jq -c '{configured:true, project_id, app_id, api_key, sender_id}' "$PUSH_CONFIG")"
  else
    api_ok '{"configured":false}'
  fi
}

# push-setup: stdin = the Firebase service-account JSON key. Saves it (mode 600),
# registers the Android app in that project and saves its public ids.
do_push_setup() {
  local key bin="$HOME/.local/bin/claude-push" r tmp
  key="$(head -c 20000)"
  exec 0</dev/null
  jq -e 'select(.type == "service_account" and .project_id and .client_email and .private_key)' >/dev/null 2>&1 <<<"$key" ||
    api_err invalid_name "That isn't a service-account JSON key. In Firebase: Project settings › Service accounts › Generate new private key."
  [[ -x "$bin" ]] || api_err not_configured "The push helper isn't installed on the server: run Update now."
  mkdir -p "$LAUNCHER_CONFIG_DIR"
  tmp="$(mktemp "$LAUNCHER_CONFIG_DIR/fcm-key.json.XXXXXX")"
  chmod 600 "$tmp"
  printf '%s\n' "$key" >"$tmp"
  mv "$tmp" "$LAUNCHER_CONFIG_DIR/fcm-key.json"
  unset key
  r="$(timeout 60 "$bin" --setup 2>/dev/null)"
  jq -e '.app_id' >/dev/null 2>&1 <<<"$r" || { rm -f "$LAUNCHER_CONFIG_DIR/fcm-key.json" "$PUSH_CONFIG"; api_err invalid_name "$(jq -r '.error // "Firebase didn'"'"'t accept that key."' <<<"$r" 2>/dev/null)"; }
  ensure_push_hook
  do_push_config
}

# push-register <fcm token>: remember a phone (newest five kept).
do_push_register() {
  [[ $# -eq 1 && "$1" =~ ^[A-Za-z0-9:_-]{20,200}$ ]] || bad_args "usage: push-register <token>"
  local tmp n
  mkdir -p "$LAUNCHER_CONFIG_DIR"
  tmp="$(mktemp "$PUSH_TOKENS.XXXXXX")"
  chmod 600 "$tmp"
  { grep -vxF "$1" "$PUSH_TOKENS" 2>/dev/null || true; echo "$1"; } | tail -n 5 >"$tmp"
  mv "$tmp" "$PUSH_TOKENS"
  n="$(wc -l <"$PUSH_TOKENS")"
  api_ok "$(jq -cn --argjson n "$n" '{registered:true, devices:$n}')"
}

# push-session <session> on|off: "finished" alerts for one session (questions always alert).
do_push_session() {
  [[ $# -eq 2 && ( "$2" == on || "$2" == off ) ]] && valid_project "$1" || bad_args "usage: push-session <session> on|off"
  mkdir -p "$PUSH_DIR"
  if [[ "$2" == on ]]; then : >"$PUSH_DIR/$1"; else rm -f "$PUSH_DIR/$1"; fi
  api_ok "$(jq -cn --arg s "$1" --argjson on "$([[ "$2" == on ]] && echo true || echo false)" '{session:$s, push_done:$on}')"
}

# push-categories: the two alert switches (action = Claude waits for you, done = a turn finished).
do_push_categories() {
  api_ok "$(jq -cn --argjson a "$([[ -e "$PUSH_OFF_DIR/action" ]] && echo false || echo true)" --argjson d "$([[ -e "$PUSH_OFF_DIR/done" ]] && echo false || echo true)" '{action:$a, done:$d}')"
}

# push-category <action|done> on|off
do_push_category() {
  [[ $# -eq 2 && ( "$1" == action || "$1" == "done" ) && ( "$2" == on || "$2" == off ) ]] || bad_args "usage: push-category <action|done> on|off"
  mkdir -p "$PUSH_OFF_DIR"
  if [[ "$2" == on ]]; then rm -f "$PUSH_OFF_DIR/$1"; else : >"$PUSH_OFF_DIR/$1"; fi
  do_push_categories
}

# push-notify-once <session>: one "finished" push for that session's next Stop, whatever the switches say.
do_push_notify_once() {
  [[ $# -eq 1 ]] && valid_project "$1" || bad_args "usage: push-notify-once <session>"
  mkdir -p "$PUSH_ONCE_DIR"
  : >"$PUSH_ONCE_DIR/$1"
  api_ok "$(jq -cn --arg s "$1" '{session:$s, notify_once:true}')"
}

# push-test: send a push to every registered phone now.
do_push_test() {
  local bin="$HOME/.local/bin/claude-push" r
  [[ -x "$bin" && -s "$PUSH_CONFIG" ]] || api_err not_configured "Push alerts aren't set up on this server yet."
  r="$(timeout 40 "$bin" --test 2>/dev/null)"
  jq -e '.sent != null' >/dev/null 2>&1 <<<"$r" || r='{"sent":0}'
  api_ok "$r"
}

do_start() {
  [[ $# -eq 1 ]] || bad_args "usage: start <project>"
  valid_project "$1" || api_err invalid_name "Invalid project name."
  api_start_session "$1"
  api_ok "$(jq -cn --arg s "$STARTED_SESSION" --arg p "$PROJECTS_DIR/$1" --argjson a "$ALREADY_RUNNING" \
    '{session:$s, path:$p, already_running:$a}')"
}

# stop/tail take a project name or a tmux session name (the Sessions list
# sends session names, which may differ from the folder name).
resolve_session() {
  if tmux has-session -t "=$1" 2>/dev/null; then echo "$1"; else session_name "$1"; fi
}

do_stop() {
  [[ $# -eq 1 ]] || bad_args "usage: stop <project>"
  valid_project "$1" || api_err invalid_name "Invalid project name."
  local sess stopped=false
  sess="$(resolve_session "$1")"
  if tmux has-session -t "=$sess" 2>/dev/null && tmux kill-session -t "=$sess" 2>/dev/null; then
    stopped=true
    autostart_forget "$sess"
    autostart_save
  fi
  api_ok "$(jq -cn --arg s "$sess" --argjson st "$stopped" '{session:$s, stopped:$st}')"
}

# conversation_id <dir>: the folder's live conversation (the newest transcript in Claude's folder for it), or nothing.
conversation_id() {
  local sid
  sid="$(ls -t "$HOME/.claude/projects/$(claude_proj_slug "$1")/"*.jsonl 2>/dev/null | head -n 1 | xargs -r basename | sed 's/\.jsonl$//')"
  [[ "$sid" =~ ^[0-9a-f-]{36}$ ]] && printf '%s' "$sid"
}

# live_conversation <session>: the conversation its running Claude reports in ~/.claude/sessions/<pid>.json, or nothing.
# Needed since a fork shares its folder: "newest transcript in the folder" can belong to the other session.
live_conversation() {
  local pp c sid
  pp="$(tmux display-message -p -t "=$1:" '#{pane_pid}' 2>/dev/null)" || return 0
  [[ "$pp" =~ ^[0-9]+$ ]] || return 0
  for c in "$pp" $(pgrep -P "$pp" 2>/dev/null); do
    sid="$(jq -r '.sessionId // empty' "$HOME/.claude/sessions/$c.json" 2>/dev/null)"
    [[ "$sid" =~ ^[0-9a-f-]{36}$ ]] && { printf '%s' "$sid"; return 0; }
  done
  return 0
}

# session_conversation <session> <dir>: the session's own conversation id if its transcript exists, else the folder's newest.
session_conversation() {
  local sid
  sid="$(live_conversation "$1")"
  [[ -n "$sid" && -f "$HOME/.claude/projects/$(claude_proj_slug "$2")/$sid.jsonl" ]] && { printf '%s' "$sid"; return 0; }
  conversation_id "$2"
}

# resume_session <name> <dir> <conversation id>: start <name>'s session in <dir> resuming that conversation.
# Fails, leaving nothing running under that name, if Claude didn't stay up (the caller then starts fresh).
resume_session() {
  local name="$1" dir="$2" sid="$3" extra="${4:-}" sess pp=""   # extra: fixed flags only (--fork-session)
  sess="$(session_name "$name")"
  trust_folder "$dir"
  if tmux new-session -d -s "$sess" -c "$dir" \
    "env -u ANTHROPIC_API_KEY claude --remote-control $(printf %q "$name") --resume $sid${extra:+ $extra}; exec bash"; then
    settle_pane "$sess" "$dir"
    autostart_save
    sleep 4
    pp="$(tmux display-message -p -t "=$sess:" '#{pane_pid}' 2>/dev/null)"
  fi   # (a name already taken leaves pp empty: never judge another session's Claude)
  # Claude runs as a child of the pane's shell; once it exits the shell becomes bash with no child.
  [[ -n "$pp" ]] && pgrep -P "$pp" >/dev/null 2>&1 && return 0
  tmux kill-session -t "=$sess" 2>/dev/null   # resuming didn't stick: start fresh rather than leave nothing running
  return 1
}

# Safe restart: stop a session and start it again in the same folder,
# resuming the exact conversation it had (claude --resume <session id>), so
# Claude picks up new plugins, skills and MCP servers without losing context.
# Refuses while Claude is still working unless --force.
do_restart() {
  [[ $# -eq 1 || ($# -eq 2 && "$2" == --force) ]] || bad_args "usage: restart <project or session> [--force]"
  valid_project "$1" || api_err invalid_name "Invalid project name."
  local sess dir name sid="" resumed=false
  sess="$(resolve_session "$1")"
  tmux has-session -t "=$sess" 2>/dev/null || api_err invalid_name "No running session named '$1'."
  if [[ "${2:-}" != --force ]] && tmux capture-pane -p -t "=$sess:" 2>/dev/null |
    sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | tail -n 8 | grep -q "esc to interrupt"; then
    api_err session_busy "Claude is still working in '$sess'. Wait for it to finish, or restart anyway."
  fi
  # The folder: claude-autostart's list first, else where the pane is.
  dir="$(session_dir "$sess")"
  [[ -d "$dir" ]] || api_err internal "Couldn't find the folder of session '$sess'."
  name="$(basename "$dir")"
  valid_project "$name" || api_err invalid_name "The folder name '$name' can't be used as a session name."
  # A General chat keeps its chat-<id> name (its folder is just <id>).
  general_dir_of "$sess" >/dev/null && name="$sess"
  [[ "$sess" =~ -fork-[0-9]+$ ]] && name="$sess"   # a fork shares its folder: keep its own name
  sid="$(session_conversation "$sess" "$dir")"
  tmux kill-session -t "=$sess" 2>/dev/null
  STARTED_SESSION="$(session_name "$name")"
  [[ -n "$sid" ]] && resume_session "$name" "$dir" "$sid" && resumed=true
  if ! $resumed; then
    launch_session "$name" "$dir" || api_err internal "tmux could not start the session again."
  fi
  api_confirm_remote_control "$STARTED_SESSION"
  # A question on screen (e.g. "New MCP server found… Enter to confirm") means the
  # session is waiting for you; the app then opens it with the answer keys.
  local screen waiting=false
  sleep 2
  screen="$(tmux capture-pane -p -J -t "=$STARTED_SESSION:" 2>/dev/null | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | tail -n 120)"
  grep -qE "$WAIT_RE" <<<"$(tail -n 15 <<<"$screen")" && waiting=true
  api_ok "$(jq -cn --arg s "$STARTED_SESSION" --arg p "$dir" --argjson r "$resumed" --arg id "$sid" \
    --argjson w "$waiting" --arg t "$screen" \
    '{session:$s, path:$p, restarted:true, resumed:$r, conversation:(if $r then $id else null end),
      waiting:$w, text:(if $w then $t else null end)}')"
}

# chat-fork <session>: a new session <session>-fork-<n> in the same folder that continues this conversation
# (claude --resume <id> --fork-session); the original keeps going untouched. Answers the new session's name.
do_chat_fork() {
  [[ $# -eq 1 ]] || bad_args "usage: chat-fork <session>"
  chat_session "$1"
  local sess="$CHAT_SESS" dir sid base name n
  general_dir_of "$sess" >/dev/null && api_err invalid_name "General chats can't be forked yet."
  dir="$(session_dir "$sess")"
  [[ -d "$dir" ]] || api_err internal "Couldn't find the folder of session '$sess'."
  sid="$(session_conversation "$sess" "$dir")"
  [[ -n "$sid" ]] || api_err no_conversation "This chat has no conversation to fork yet. Send a message first."
  base="$sess"; [[ "$sess" =~ ^(.+)-fork-[0-9]+$ ]] && base="${BASH_REMATCH[1]}"   # a fork of a fork: <base>-fork-<next>
  for ((n = 1; n < 100; n++)); do tmux has-session -t "=$base-fork-$n" 2>/dev/null || break; done
  name="$base-fork-$n"
  ((n < 100)) && valid_project "$name" || api_err invalid_name "No free fork name for '$sess'."
  resume_session "$name" "$dir" "$sid" --fork-session || api_err internal "Claude couldn't fork the conversation."
  api_confirm_remote_control "$name"
  api_ok "$(jq -cn --arg s "$name" --arg p "$dir" --arg id "$sid" '{session:$s, path:$p, forked_from:$id}')"
}

# session-worktree <project>: `git worktree add <projects>/<project>-wt-<id> -b wt/<id>` from the project's current
# commit, then a session there. Plain git, not `claude --worktree`: the folder must be the session's own (transcripts,
# autostart and restart all find a session by its folder). Never removes anything.
do_session_worktree() {
  [[ $# -eq 1 ]] || bad_args "usage: session-worktree <project>"
  valid_project "$1" || api_err invalid_name "Invalid project name."
  local repo="$PROJECTS_DIR/$1" id name dir err
  [[ -e "$repo/.git" ]] || api_err invalid_name "No git project named '$1' on the server."
  need git
  id="$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
  [[ "$id" =~ ^[0-9a-f]{6}$ ]] || api_err internal "Couldn't make a worktree name."
  name="$1-wt-$id"; dir="$PROJECTS_DIR/$name"
  valid_project "$name" || api_err invalid_name "The project name is too long for a worktree."
  [[ ! -e "$dir" ]] || api_err repo_exists "$dir already exists. Try again."
  git -C "$repo" show-ref --verify --quiet "refs/heads/wt/$id" && api_err repo_exists "Branch wt/$id already exists. Try again."
  err="$(t 60 git -C "$repo" worktree add "$dir" -b "wt/$id" 2>&1 </dev/null 3>&- 9>&-)" ||
    api_err internal "git couldn't add the worktree: $(tail -n 2 <<<"$err")"
  api_start_session "$name"
  api_ok "$(jq -cn --arg s "$STARTED_SESSION" --arg p "$dir" --arg b "wt/$id" '{session:$s, path:$p, branch:$b}')"
}

do_tail() {
  local project="" lines=40
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --lines) [[ "${2:-}" =~ ^[0-9]{1,4}$ ]] || bad_args "--lines needs a number"; lines="$2"; shift 2 ;;
      -*) bad_args "unknown option $1" ;;
      *) [[ -z "$project" ]] || bad_args "usage: tail <project> [--lines N]"; project="$1"; shift ;;
    esac
  done
  [[ -n "$project" ]] || bad_args "usage: tail <project> [--lines N]"
  valid_project "$project" || api_err invalid_name "Invalid project name."
  ((lines < 1)) && lines=1
  ((lines > 200)) && lines=200
  local sess text
  sess="$(resolve_session "$project")"
  tmux has-session -t "=$sess" 2>/dev/null || api_err invalid_name "No running session for '$project'."
  text="$(tmux capture-pane -p -J -t "=$sess:" -S -500 2>/dev/null | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | tail -n "$lines")"
  api_ok "$(jq -cn --arg s "$sess" --arg t "$text" --argjson n "$lines" '{session:$s, lines:$n, text:$t}')"
}

# keys <session> <key>…: answer a prompt in a session (e.g. Claude asking to
# approve a new MCP server after a restart). Only these keys, never text.
KEYS_ALLOWED="1 2 3 4 5 6 7 8 9 Enter Escape Up Down Tab BTab Space y n"
do_keys() {
  (($# >= 2 && $# <= 6)) || bad_args "usage: keys <session> <key>… (up to 5)"
  valid_project "$1" || api_err invalid_name "Invalid project name."
  local sess k text
  sess="$(resolve_session "$1")"; shift
  for k in "$@"; do [[ " $KEYS_ALLOWED " == *" $k "* ]] || api_err invalid_name "Key '$k' isn't allowed."; done
  tmux has-session -t "=$sess" 2>/dev/null || api_err invalid_name "No running session named '$sess'."
  for k in "$@"; do tmux send-keys -t "=$sess:" "$k"; sleep 0.2; done
  chat_log "$sess" keys   # the owner is in this chat (the queue backs off)
  sleep 1   # let the screen redraw before reading it back
  text="$(tmux capture-pane -p -J -t "=$sess:" -S -500 2>/dev/null | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | tail -n 120)"
  api_ok "$(jq -cn --arg s "$sess" --arg t "$text" '{session:$s, lines:120, text:$t}')"
}

do_new() {
  local name="" owner="" vis="private" start=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --owner) owner="${2:-}"; shift 2 || bad_args "--owner needs a value" ;;
      --visibility) vis="${2:-}"; shift 2 || bad_args "--visibility needs a value" ;;
      --start) start=1; shift ;;
      -*) bad_args "unknown option $1" ;;
      *) [[ -z "$name" ]] || bad_args "usage: new <name> --owner <owner> --visibility private|public [--start]"; name="$1"; shift ;;
    esac
  done
  [[ -n "$name" ]] || bad_args "usage: new <name> --owner <owner> --visibility private|public [--start]"
  valid_project "$name" || api_err invalid_name "Use letters, numbers, dashes, dots or underscores (max 100)."
  [[ "$vis" == private || "$vis" == public ]] || bad_args "--visibility must be private or public"

  take_lock
  require_github
  [[ -z "$owner" ]] && owner="${DEFAULT_OWNER:-$GH_USER}"
  [[ "$owner" =~ $OWNER_RE ]] || api_err invalid_name "Invalid owner."
  local dir="$PROJECTS_DIR/$name" repo="$owner/$name" err
  [[ -e "$dir" ]] && api_err repo_exists "$dir already exists — pick another name, or open it from Projects."
  t 20 gh repo view "$repo" >/dev/null 2>&1 </dev/null &&
    api_err repo_exists "$repo already exists on GitHub — pick another name, or open it from Projects."

  git_identity >/dev/null 2>&1 || true
  mkdir -p "$PROJECTS_DIR"
  if ! err="$(cd "$PROJECTS_DIR" && t 50 gh repo create "$repo" "--$vis" --add-readme --clone 2>&1 </dev/null)"; then
    api_err internal "GitHub couldn't create the repo: $(tail -n 2 <<<"$err")"
  fi
  [[ -d "$dir/.git" ]] || t 40 gh repo clone "$repo" "$dir" >/dev/null 2>&1 </dev/null || true
  [[ -d "$dir/.git" ]] || api_err internal "Repo was created but couldn't be cloned. Try it from Projects."
  rm -f "$CACHE_DIR/repos.json"

  local sess=""
  if ((start)); then
    api_start_session "$name"
    sess="$STARTED_SESSION"
  fi
  api_ok "$(jq -cn --arg r "$repo" --arg u "https://github.com/$repo" --arg p "$dir" --arg s "$sess" --arg v "$vis" \
    '{repo:$r, url:$u, path:$p, visibility:$v, session:(if $s=="" then null else $s end)}')"
}

# Background clone worker (internal; not reachable through the runner).
clone_worker() {
  local repo="$1" dir="$2" start="$3" status="$4" err sess=""
  jq -cn --arg r "$repo" --argjson p "$$" '{state:"running", repo:$r, pid:$p}' >"$status"
  if err="$(t 1800 gh repo clone "$repo" "$dir" -- --quiet 2>&1 </dev/null)"; then
    if [[ "$start" == 1 ]]; then
      launch_session "${repo#*/}" "$dir"
      if (($? != 3)); then   # 3 = the name belongs to another project's session
        sess="$(session_name "${repo#*/}")"
        api_confirm_remote_control "$sess"
      fi
    fi
    jq -cn --arg r "$repo" --arg s "$sess" '{state:"done", repo:$r, session:(if $s=="" then null else $s end)}' >"$status"
  else
    # do_open only starts a worker when the folder didn't exist, so it's ours to remove.
    [[ "$dir" == /*/* && -d "$dir" ]] && rm -rf -- "$dir"
    jq -cn --arg r "$repo" --arg m "$(tail -n 3 <<<"$err")" '{state:"failed", repo:$r, message:$m}' >"$status"
  fi
  rm -f "$CACHE_DIR/repos.json"
}

do_clone_status() {
  [[ $# -eq 1 && "$1" =~ $REPO_RE ]] || bad_args "usage: clone-status <owner/repo>"
  local f
  f="$(clone_status_file "$1")"
  if [[ ! -f "$f" ]]; then
    api_ok '{"state":"none"}'
  elif clone_running "$f"; then
    api_ok '{"state":"running"}'
  elif [[ "$(jq -r '.state // ""' "$f" 2>/dev/null)" == running ]]; then
    rm -f "$f"
    api_ok '{"state":"failed","message":"The clone stopped unexpectedly."}'
  else
    local d
    d="$(jq -c '{state, message, session}' "$f" 2>/dev/null)"
    rm -f "$f"   # reported once, then forgotten
    api_ok "$d"
  fi
}

do_open() {
  local repo="" start=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --start) start=1; shift ;;
      -*) bad_args "unknown option $1" ;;
      *) [[ -z "$repo" ]] || bad_args "usage: open <owner/repo> [--start]"; repo="$1"; shift ;;
    esac
  done
  [[ -n "$repo" ]] || bad_args "usage: open <owner/repo> [--start]"
  [[ "$repo" =~ $REPO_RE ]] || api_err invalid_name "Invalid repo name."
  local name="${repo#*/}"
  valid_project "$name" || api_err invalid_name "Invalid repo name."

  take_lock
  require_github
  local dir="$PROJECTS_DIR/$name" action sess="" pending=false note="" origin
  if [[ -d "$dir/.git" ]]; then
    origin="$(origin_slug "$dir")"
    if [[ -n "$origin" && "$origin" != "$(tr 'A-Z' 'a-z' <<<"$repo")" ]]; then
      api_err repo_exists "The folder $dir holds $origin, not $repo, so it was left alone." \
        "$(jq -cn --arg p "$dir" '{path:$p}')"
    fi
    if [[ -n "$(git -C "$dir" status --porcelain 2>/dev/null)" ]]; then
      api_err folder_dirty "The folder has uncommitted changes, so it wasn't updated. Start anyway?" \
        "$(jq -cn --arg p "$dir" '{path:$p}')"
    fi
    # fds 3/9 closed: a detached `git gc --auto` must not hold the SSH channel or lock.
    if t 50 git -C "$dir" pull --ff-only --quiet >/dev/null 2>&1 </dev/null 3>&- 9>&-; then
      action="pulled"
    else
      action="not_updated"
      note="Couldn't fast-forward — check it manually."
    fi
    if ((start)); then api_start_session "$name"; sess="$STARTED_SESSION"; fi
  elif [[ -e "$dir" ]]; then
    api_err internal "$dir exists but isn't a git repo — skipping."
  else
    mkdir -p "$PROJECTS_DIR"
    local status
    status="$(clone_status_file "$repo")"
    jq -cn --arg r "$repo" '{state:"running", repo:$r}' >"$status"
    # Detach fully (fd 3 is the SSH channel) but keep the lock (fd 9) held
    # until the clone finishes.
    setsid "$SCRIPT_PATH" --clone-worker "$repo" "$dir" "$start" "$status" \
      </dev/null >/dev/null 2>&1 3>&- &
    local waited=0
    while [[ "$(jq -r '.state // ""' "$status" 2>/dev/null)" == running ]] && ((waited < 45)); do
      sleep 1; ((waited++))
    done
    local state
    state="$(jq -r '.state // ""' "$status" 2>/dev/null)"
    if [[ "$state" == failed ]]; then
      local msg
      msg="$(jq -r '.message // ""' "$status")"
      rm -f "$status"
      api_err internal "Clone failed: $msg"
    elif [[ "$state" == "done" ]]; then
      action="cloned"
      sess="$(jq -r '.session // ""' "$status")"
      rm -f "$status"
    else
      action="cloning"
      pending=true
    fi
  fi
  api_ok "$(jq -cn --arg p "$dir" --arg a "$action" --arg s "$sess" --argjson pe "$pending" --arg r "$repo" --arg n "$note" \
    '{repo:$r, path:$p, action:$a, pending:$pe, note:(if $n=="" then null else $n end), session:(if $s=="" then null else $s end)}')"
}

# repo-edit delete|rename|visibility <owner/repo> [<new name> | private | public]
# Changes the repo on GitHub only: a folder on the server keeps its name.
do_repo_edit() {
  local what="${1:-}" repo="${2:-}" arg="${3:-}" err rc
  [[ "$repo" =~ $REPO_RE ]] || api_err invalid_name "Invalid repo name."
  case "$what" in
    delete) (($# == 2)) || bad_args "usage: repo-edit delete <owner/repo>" ;;
    rename) (($# == 3)) || bad_args "usage: repo-edit rename <owner/repo> <new name>"
      valid_project "$arg" || api_err invalid_name "Names may use letters, digits, '.', '_' and '-' (not first), up to 100." ;;
    visibility) (($# == 3)) && [[ "$arg" == private || "$arg" == public ]] || bad_args "usage: repo-edit visibility <owner/repo> private|public" ;;
    *) bad_args "usage: repo-edit delete|rename|visibility <owner/repo> [arg]" ;;
  esac
  require_github
  case "$what" in
    delete) err="$(t 60 gh repo delete "$repo" --yes 2>&1 </dev/null)" ;;
    rename) err="$(t 60 gh repo rename "$arg" -R "$repo" --yes 2>&1 </dev/null)" ;;
    visibility) err="$(t 60 gh repo edit "$repo" --visibility "$arg" --accept-visibility-change-consequences 2>&1 </dev/null)" ;;
  esac
  rc=$?
  if ((rc != 0)); then
    [[ "$what" == delete ]] && grep -qiE 'delete_repo|HTTP 403' <<<"$err" &&
      api_err missing_scopes "Deleting repos needs the delete_repo scope on your GitHub token." '{"missing":["delete_repo"]}'
    api_err internal "GitHub refused: $(tail -n 2 <<<"$err")"
  fi
  rm -f "$CACHE_DIR/repos.json"
  api_ok "$(jq -cn --arg w "$what" --arg r "$repo" --arg a "$arg" '{done:$w, repo:$r, value:(if $a=="" then null else $a end)}')"
}

# ---------------- Login flows (secrets arrive on stdin only) ----------------

pane_text() { tmux capture-pane -p -J -t "=$1:" -S -200 2>/dev/null; }

# start_login_session <session> <binary> [args...]
# The binary goes in via the environment so the pane's start command doesn't
# say "claude"; claude-autostart saves any such pane and would bring a login
# back after a reboot. end_login also takes it off that list.
start_login_session() {
  local name="$1" bin="$2"; shift 2
  end_login "$name"
  local envs=(-e "LOGIN_BIN=$bin")
  # Team: sign a worker account in to its own config dir.
  [[ -n "${LOGIN_CONFIG_DIR:-}" ]] && envs+=(-e "CLAUDE_CONFIG_DIR=$LOGIN_CONFIG_DIR" -e "CODEX_HOME=$LOGIN_CONFIG_DIR" -e "GEMINI_CLI_HOME=$LOGIN_CONFIG_DIR" -e NO_BROWSER=true)
  # Grok has no variable for its folder: it keeps its login under $HOME/.grok. The pane starts there too: a Gemini CLI started in the
  # owner's home would read the owner's ~/.gemini and .env as its workspace settings.
  [[ -n "${LOGIN_HOME:-}" ]] && envs+=(-e "HOME=$LOGIN_HOME" -c "$LOGIN_HOME")
  tmux new-session -d -s "$name" -x 1000 -y 60 "${envs[@]}" \
    bash -c 'env -u ANTHROPIC_API_KEY -u GEMINI_API_KEY -u GOOGLE_API_KEY "$LOGIN_BIN" "$@"; echo "[exit $?]"; sleep 900' login "$@" >/dev/null 2>&1
}

end_login() {
  tmux kill-session -t "=$1" 2>/dev/null
  autostart_forget "$1"
}

# Secrets come on stdin; never wait for them forever.
read_secret_line() { local v=""; IFS= read -r -t 15 v || true; v="${v//$'\r'/}"; printf '%s' "$v"; }

# Changes whenever claude writes new credentials.
claude_creds_sig() { stat -c '%Y:%s' "${LOGIN_CONFIG_DIR:-$HOME/.claude}/.credentials.json" 2>/dev/null || echo none; }

do_login_claude_start() {
  need tmux
  command -v claude >/dev/null 2>&1 || api_err internal "'claude' is not installed on the server."
  start_login_session "$CLAUDE_LOGIN_SESSION" "$(command -v claude)" auth login ||
    api_err internal "Could not start the login session."
  local i text="" url="" enters=0 line
  for ((i = 0; i < 60; i++)); do
    sleep 0.5
    text="$(pane_text "$CLAUDE_LOGIN_SESSION")"
    url="$(grep -oE 'https://[^[:space:]]*(oauth|authorize|login)[^[:space:]]*' <<<"$text" | tail -n 1)"
    [[ -n "$url" ]] && break
    grep -q '\[exit ' <<<"$text" && break
    # A method picker: choose the claude.ai subscription entry by its label.
    if ((enters < 3)) && grep -qiE 'subscription|claude\.ai|select login method|choose' <<<"$text"; then
      line="$(grep -iE '^\s*(❯|>)?\s*[0-9]+\..*(subscription|claude\.ai|Claude account)' <<<"$text" | head -n 1)"
      if [[ "$line" =~ ([0-9]+)\. ]]; then
        tmux send-keys -t "=$CLAUDE_LOGIN_SESSION:" "${BASH_REMATCH[1]}"
        sleep 0.3
      fi
      tmux send-keys -t "=$CLAUDE_LOGIN_SESSION:" Enter
      ((enters++))
      sleep 1
    elif ((enters < 3)) && grep -qiE 'press enter|enter to continue' <<<"$text"; then
      tmux send-keys -t "=$CLAUDE_LOGIN_SESSION:" Enter
      ((enters++))
    fi
  done
  if [[ -z "$url" ]]; then
    end_login "$CLAUDE_LOGIN_SESSION"
    api_err internal "No login URL appeared within 30 s." "$(jq -cn --arg t "$(tail -n 15 <<<"$text")" '{pane:$t}')"
  fi
  api_ok "$(jq -cn --arg u "$url" --arg s "$CLAUDE_LOGIN_SESSION" '{url:$u, session:$s}')"
}

do_login_claude_code() {
  local code i text=""
  code="$(read_secret_line)"
  exec 0</dev/null
  code="${code//[[:space:]]/}"
  [[ "$code" =~ ^[A-Za-z0-9#_.~=+/-]{4,1024}$ ]] || api_err invalid_name "That doesn't look like a login code."
  tmux has-session -t "=$CLAUDE_LOGIN_SESSION" 2>/dev/null ||
    api_err not_logged_in_claude "The login session expired. Start the Claude login again."
  # Success means claude wrote *new* credentials: an old file doesn't count.
  local before
  before="$(claude_creds_sig)"
  tmux clear-history -t "=$CLAUDE_LOGIN_SESSION:" 2>/dev/null
  tmux send-keys -t "=$CLAUDE_LOGIN_SESSION:" -l -- "$code"
  tmux send-keys -t "=$CLAUDE_LOGIN_SESSION:" Enter
  for ((i = 0; i < 45; i++)); do
    sleep 1
    if claude_logged_in && [[ "$(claude_creds_sig)" != "$before" ]]; then
      end_login "$CLAUDE_LOGIN_SESSION"
      api_ok '{"logged_in":true}'
    fi
    text="$(pane_text "$CLAUDE_LOGIN_SESSION")"
    grep -qiE 'invalid|error|failed|expired|\[exit [0-9]' <<<"$text" && break
  done
  sleep 1
  if claude_logged_in && [[ "$(claude_creds_sig)" != "$before" ]]; then
    end_login "$CLAUDE_LOGIN_SESSION"
    api_ok '{"logged_in":true}'
  fi
  # If claude gave up, the login has to start over.
  grep -q '\[exit ' <<<"$text" && end_login "$CLAUDE_LOGIN_SESSION"
  api_err not_logged_in_claude "Login did not complete. Start the Claude login again." \
    "$(jq -cn --arg t "$(tail -n 15 <<<"$text")" '{pane:$t}')"
}

do_login_claude_cancel() {
  end_login "$CLAUDE_LOGIN_SESSION"
  api_ok '{"cancelled":true}'
}

# ---------------- Team: extra Claude accounts the main Claude can delegate to ----------------

worker_check() { [[ "$1" =~ $WORKER_RE ]] || api_err invalid_name "Worker names are letters, digits, - and _ (start with a letter)."; }
worker_exists() { worker_check "$1"; [[ -f "$WORKERS_DIR/$1/meta.json" ]] || api_err invalid_name "No worker named '$1'."; }

do_worker_list() {
  local d n signed out=""
  for d in "$WORKERS_DIR"/*/; do
    [[ -f "$d/meta.json" ]] || continue
    n="$(basename "$d")"; signed=false
    worker_signed "${d%/}" && signed=true
    out+="$(jq -c --arg n "$n" --argjson s "$signed" --arg au "$(worker_auth "${d%/}")" '{name:$n, kind:(.kind // "claude"), role:(.role // ""), mode:(.mode // "acceptEdits"), signed_in:$s} + (if $au == "" then {} else {auth:$au} end)' "$d/meta.json")"$'\n'
  done
  api_ok "$(printf '%s' "$out" | jq -sc '{workers:.}')"
}

# Tokens this account used on THIS server in the last 5 h / 7 days, from Claude's own session logs ($1 = config dir).
# (in = input + cache writes; cached = cache reads.) Rolling windows, so only an estimate of the plan's own windows.
token_usage() {
  local dir="$1/projects" c5 c7 cache
  [[ -d "$dir" ]] || { echo null; return; }
  # A refresh reads every recent session log: reuse the answer for a minute.
  cache="$HOME/.cache/claude-launcher/tokens-$(printf '%s' "$dir" | cksum | cut -d' ' -f1)"
  if [[ -n "$(find "$cache" -mmin -1 2>/dev/null)" ]]; then cat "$cache"; return; fi
  c5="$(date -u -d '5 hours ago' +%Y-%m-%dT%H:%M:%S)"; c7="$(date -u -d '7 days ago' +%Y-%m-%dT%H:%M:%S)"
  local out
  out="$({ find "$dir" -name '*.jsonl' -mtime -8 -print0 | xargs -0 -r grep -h '"output_tokens"' 2>/dev/null || true; } |
    jq -rR 'fromjson? | select(.type == "assistant" and .message.usage != null) | [(.message.id // .uuid), .timestamp, (.message.usage.input_tokens // 0), (.message.usage.output_tokens // 0), (.message.usage.cache_creation_input_tokens // 0), (.message.usage.cache_read_input_tokens // 0)] | @tsv' 2>/dev/null |
    awk -F'\t' -v c5="$c5" -v c7="$c7" '
      { ts[$1] = $2; i[$1] = $3 + $5; o[$1] = $4; r[$1] = $6 }   # one row per message: the last chunk has the final counts
      END {
        for (k in ts) {
          if (ts[k] >= c7) { ai += i[k]; ao += o[k]; ar += r[k] }
          if (ts[k] >= c5) { bi += i[k]; bo += o[k]; br += r[k] }
        }
        printf "{\"five_hour\":{\"in\":%.0f,\"out\":%.0f,\"cached\":%.0f},\"seven_day\":{\"in\":%.0f,\"out\":%.0f,\"cached\":%.0f}}\n", bi, bo, br, ai, ao, ar
      }' || echo null)"
  { mkdir -p "${cache%/*}" && chmod 700 "${cache%/*}" && printf '%s\n' "$out" >"$cache"; } 2>/dev/null || true
  printf '%s\n' "$out"
}

# usage_fetch_raw <token>: the usage endpoint's JSON (empty on any failure). The token goes through curl's config on
# stdin so it never shows in `ps`.
usage_fetch_raw() {
  printf 'header = "Authorization: Bearer %s"\nheader = "anthropic-beta: oauth-2025-04-20"\n' "$1" |
    curl -sf --max-time 8 --config - https://api.anthropic.com/api/oauth/usage 2>/dev/null || true
}

# One account for the cluster view as a JSON line: who it is and how much usage is left.
# $1 name, $2 config dir (holds .credentials.json), $3 .claude.json, $4 role, $5 mode
cluster_account() {
  local name="$1" dir="$2" cj="$3" role="$4" mode="$5" cred="$2/.credentials.json"
  local email="" plan="" exp=0 tok="" raw="" usage=null uerr=null signed=false
  if creds_ok "$cred"; then
    signed=true
    plan="$(jq -r '.claudeAiOauth.subscriptionType // empty' "$cred" 2>/dev/null || true)"
    exp="$(jq -r '.claudeAiOauth.expiresAt // 0' "$cred" 2>/dev/null || echo 0)"
    tok="$(jq -r '.claudeAiOauth.accessToken // empty' "$cred" 2>/dev/null || true)"
  fi
  [[ -s "$cj" ]] && email="$(jq -r '.oauthAccount.emailAddress // empty' "$cj" 2>/dev/null || true)"
  if [[ -z "$tok" ]]; then
    [[ "$signed" == true ]] && uerr='"unavailable"'
  elif [[ "$exp" =~ ^[0-9]+$ ]] && ((exp > 0 && exp / 1000 < $(date +%s))); then
    # Claude refreshes its own token when it next runs; refreshing here would rotate it under a running session.
    uerr='"expired"'
  else
    # ponytail: undocumented endpoint (what Claude Code's /usage reads); if it changes the tile just says "unavailable".
    # The token goes through curl's config on stdin so it never shows in `ps`.
    raw="$(usage_fetch_raw "$tok")"
    usage="$(jq -c '{five_hour:{pct:(.five_hour.utilization // null), resets_at:(.five_hour.resets_at // null)}, seven_day:{pct:(.seven_day.utilization // null), resets_at:(.seven_day.resets_at // null)}}' <<<"$raw" 2>/dev/null || true)"
    [[ -n "$usage" ]] || { usage=null; uerr='"unavailable"'; }
  fi
  local tokens; tokens="$(token_usage "$dir")"
  jq -nc --arg n "$name" --arg e "$email" --arg p "$plan" --arg r "$role" --arg m "$mode" \
    --argjson s "$signed" --argjson u "$usage" --argjson ue "$uerr" --argjson tk "${tokens:-null}" \
    '{name:$n, email:(if $e=="" then null else $e end), plan:(if $p=="" then null else $p end), signed_in:$s, role:$r, mode:$m, usage:$u, usage_error:$ue, tokens:$tk}'
}

# The main account and every worker, looked up in parallel (one slow request doesn't hold up the rest).
do_cluster() {
  local tmp d n i=0 f
  tmp="$(mktemp -d)"
  cluster_account main "$HOME/.claude" "$HOME/.claude.json" "" "" >"$tmp/00" &
  for d in "$WORKERS_DIR"/*/; do
    [[ -f "$d/meta.json" ]] || continue
    n="$(basename "$d")"; i=$((i + 1))
    if [[ "$(worker_kind "${d%/}")" == claude ]]; then
      cluster_account "$n" "$d/home" "$d/home/.claude.json" "$(jq -r '.role // ""' "$d/meta.json")" "$(jq -r '.mode // "acceptEdits"' "$d/meta.json")" >"$tmp/$(printf %02d "$i")" &
    else   # no usage numbers or token counts for these
      jq -c --arg n "$n" --argjson s "$({ worker_signed "${d%/}" && echo true; } || echo false)" --arg au "$(worker_auth "${d%/}")" \
        '{name:$n, kind:.kind, email:null, plan:null, signed_in:$s, role:(.role // ""), mode:(.mode // "acceptEdits"), usage:null, usage_error:"unavailable", tokens:null} + (if $au == "" then {} else {auth:$au} end)' "$d/meta.json" >"$tmp/$(printf %02d "$i")"
    fi
  done
  wait
  f="$(cat "$tmp"/* | jq -sc '{accounts:.}')"
  rm -rf "$tmp"
  api_ok "$f"
}

CLUSTER_CONFIG="$LAUNCHER_CONFIG_DIR/cluster.json"
cluster_config_json() {
  local d='{"max_parallel":3,"handback":true,"handback_pct":95,"sandbox":"auto"}'
  jq -c --argjson d "$d" '($d + (if type == "object" then . else {} end)) |
    {max_parallel: ((.max_parallel | numbers | floor) // 3 | if . < 1 then 1 elif . > 10 then 10 else . end),
     handback: (if (.handback | type) == "boolean" then .handback else true end),
     handback_pct: ((.handback_pct | numbers | floor) // 95 | if . < 50 then 50 elif . > 100 then 100 else . end),
     sandbox: (if (.sandbox | IN("auto", "on", "off")) then .sandbox else "auto" end)}' \
    "$CLUSTER_CONFIG" 2>/dev/null || echo "$d"
}

do_cluster_config() {
  [[ $# -eq 0 ]] || bad_args "cluster-config takes no arguments"
  api_ok "$(cluster_config_json)"
}

# cluster-config-set max_parallel 1-10 | handback true|false | handback_pct 50-100
do_cluster_config_set() {
  [[ $# -eq 2 ]] || bad_args "usage: cluster-config-set max_parallel|handback|handback_pct|sandbox <value>"
  with_state_lock cluster_config_set_locked "$@"
}
cluster_config_set_locked() {
  local cur new tmp
  cur="$(cluster_config_json)"
  case "$1" in
    max_parallel) [[ "$2" =~ ^([1-9]|10)$ ]] || api_err invalid_name "Parallel tasks must be 1 to 10."
      new="$(jq -c --argjson v "$2" '.max_parallel = $v' <<<"$cur")" ;;
    handback) [[ "$2" == true || "$2" == false ]] || api_err invalid_name "Hand back must be true or false."
      new="$(jq -c --argjson v "$2" '.handback = $v' <<<"$cur")" ;;
    handback_pct) [[ "$2" =~ ^([5-9][0-9]|100)$ ]] || api_err invalid_name "The limit must be 50 to 100 percent."
      new="$(jq -c --argjson v "$2" '.handback_pct = $v' <<<"$cur")" ;;
    sandbox) [[ "$2" == auto || "$2" == on || "$2" == off ]] || api_err invalid_name "Sandbox must be auto, on or off."
      new="$(jq -c --arg v "$2" '.sandbox = $v' <<<"$cur")" ;;
    *) bad_args "usage: cluster-config-set max_parallel|handback|handback_pct|sandbox <value>" ;;
  esac
  mkdir -p "$LAUNCHER_CONFIG_DIR"
  tmp="$(mktemp "$LAUNCHER_CONFIG_DIR/cluster.json.XXXXXX")"
  printf '%s\n' "$new" >"$tmp" && mv -f "$tmp" "$CLUSTER_CONFIG" || { rm -f "$tmp"; api_err internal "Couldn't save the cluster settings."; }
  api_ok "$new"
}

do_worker_add() {
  local name="${1:-}" kind="${2:-claude}" role
  role="$(read_secret_line)"
  exec 0</dev/null
  worker_check "$name"
  [[ "$WORKER_KINDS" == *" $kind "* && $# -le 2 ]] || api_err invalid_name "Kind must be claude, codex, gemini or grok."
  [[ ! -f "$WORKERS_DIR/$name/meta.json" ]] || api_err invalid_name "A worker named '$name' already exists."
  mkdir -p "$WORKERS_DIR/$name/home" "$WORKERS_DIR/$name/tasks"
  chmod 700 "$WORKERS_DIR" "$WORKERS_DIR/$name" "$WORKERS_DIR/$name/home" "$WORKERS_DIR/$name/tasks"
  jq -cn --arg r "${role:0:200}" --arg k "$kind" '{role:$r, mode:"acceptEdits", kind:$k}' >"$WORKERS_DIR/$name/meta.json"
  api_ok "$(jq -cn --arg n "$name" '{added:$n}')"
}

do_worker_set() {
  local name="${1:-}" field="${2:-}" val tmp
  val="$(read_secret_line)"
  exec 0</dev/null
  worker_exists "$name"
  case "$field" in
    role) ;;
    mode) [[ "$WORKER_MODES" == *" $val "* ]] || api_err invalid_name "Mode must be acceptEdits, plan or bypassPermissions." ;;
    model) [[ -z "$val" || "$val" =~ ^[A-Za-z0-9._-]{1,60}$ ]] || api_err invalid_name "That doesn't look like a model name (e.g. claude-sonnet-5-5)." ;;
    effort) [[ -z "$val" || "$val" =~ ^(low|medium|high|xhigh|max)$ ]] || api_err invalid_name "Effort must be low, medium, high, xhigh or max." ;;
    *) bad_args "usage: worker-set <name> role|mode|model|effort" ;;
  esac
  tmp="$(mktemp "$WORKERS_DIR/$name/meta.XXXXXX")"
  jq -c --arg f "$field" --arg v "${val:0:200}" '.[$f] = $v' "$WORKERS_DIR/$name/meta.json" >"$tmp" &&
    mv -f "$tmp" "$WORKERS_DIR/$name/meta.json" || { rm -f "$tmp"; api_err internal "Couldn't save the worker."; }
  api_ok "$(jq -cn --arg n "$name" '{saved:$n}')"
}

# worker-rename <old> <new>: moves the folder, then rewrites every stored mention of the old name (task records and the
# worker's own .claude.json hold absolute workers/<old>/ paths; attach/*.json are keyed by worker). Names are [A-Za-z0-9_-]: safe in sed.
# Branches already made (cluster/<old>/<id>) keep their names: the task records still point at them.
worker_rewrite() {  # $1 = from, $2 = to, $3 = worker folder
  local f t
  for f in "$3"/tasks/*.json "$3"/home/.claude.json; do
    [[ -f "$f" ]] || continue
    t="$(mktemp "$3/rw.XXXXXX")" && sed "s#/workers/$1/#/workers/$2/#g" "$f" >"$t" && cat "$t" >"$f" || { rm -f "$t"; return 1; }
    rm -f "$t"
  done
}
worker_rename_locked() {  # $1 = old, $2 = new
  local old="$1" new="$2" f t
  mv -T -- "$WORKERS_DIR/$old" "$WORKERS_DIR/$new" || api_err internal "Couldn't rename the worker's folder."
  if ! worker_rewrite "$old" "$new" "$WORKERS_DIR/$new"; then
    worker_rewrite "$new" "$old" "$WORKERS_DIR/$new"; mv -T -- "$WORKERS_DIR/$new" "$WORKERS_DIR/$old"
    api_err internal "Couldn't update the worker's saved tasks, so nothing was renamed."
  fi
  for f in "$ATTACH_DIR"/*.json; do
    [[ -f "$f" ]] || continue
    jq -e --arg o "$old" 'type == "object" and has($o)' "$f" >/dev/null 2>&1 || continue
    t="$(mktemp "$ATTACH_DIR/a.XXXXXX")" &&
      jq -c --arg o "$old" --arg n "$new" '.[$n] = .[$o] | del(.[$o])' "$f" >"$t" && mv -f "$t" "$f" || { rm -f "$t"; api_err internal "Renamed the worker, but couldn't update a project's attached list; rename it back and try again."; }
  done
}
do_worker_rename() {
  [[ $# -eq 2 ]] || bad_args "usage: worker-rename <old> <new>"
  worker_exists "$1"; worker_check "$2"
  [[ "$1" != "$2" ]] || api_err invalid_name "That is already its name."
  [[ ! -e "$WORKERS_DIR/$2" ]] || api_err invalid_name "A worker named '$2' already exists."
  tmux has-session -t "=worker-login-$1" 2>/dev/null && api_err busy "Finish or cancel the sign-in first."
  local f st
  for f in "$WORKERS_DIR/$1"/tasks/*.json; do
    [[ -f "$f" ]] || continue
    st="$(jq -r '.status // ""' "$f" 2>/dev/null)"
    [[ "$st" != running ]] || api_err busy "It has a task running. Wait for it to finish, then rename."
  done
  with_state_lock worker_rename_locked "$1" "$2"
  api_ok "$(jq -cn --arg o "$1" --arg n "$2" '{renamed:$n, from:$o}')"
}

do_worker_remove() {
  worker_exists "${1:-}"
  end_login "worker-login-$1"
  rm -rf -- "${WORKERS_DIR:?}/$1"
  api_ok "$(jq -cn --arg n "$1" '{removed:$n}')"
}

do_worker_runs() {
  worker_exists "${1:-}"
  local f
  api_ok "$( { for f in "$WORKERS_DIR/$1"/tasks/*.json; do [[ -f "$f" ]] && cat "$f" && echo; done; } 2>/dev/null |
    jq -sc '{runs: (map({id, task:(.task // "" | .[0:300]), status, reply:(.reply // null | if . then .[0:4000] else . end), error:(.error // null), started:(.started // 0)}) | sort_by(-.started) | .[0:20])}')"
}

# Which workers a chat's project hands work to. clauderc-team reads <attach>/<project folder slug>.json:
# {"<worker>": {"role": "…", "mode": "…"}}  (present = attached; role/mode override the worker's own).
# attach_session <project>: sets ATTACH_FILE (not echoed: api_err must not run inside $(…)).
attach_session() {
  chat_session "$1"
  local d; d="$(session_dir "$CHAT_SESS")"
  [[ -n "$d" ]] || api_err invalid_name "Couldn't find that session's folder."
  d="$(readlink -f -- "$d" 2>/dev/null || printf '%s' "$d")"   # clauderc-team uses the physical path
  ATTACH_DIR_OF="$d"
  ATTACH_FILE="$ATTACH_DIR/$(claude_proj_slug "$d").json"
}
attach_read() { { [[ -s "$ATTACH_FILE" ]] && jq -c 'if type == "object" then . else {} end' "$ATTACH_FILE" 2>/dev/null; } || echo '{}'; }
attach_write() { with_state_lock attach_write_locked "$@"; }
attach_write_locked() {  # $1 = jq filter, rest = jq args
  local f="$1" tmp; shift
  mkdir -p "$ATTACH_DIR" && chmod 700 "$ATTACH_DIR"
  tmp="$(mktemp "$ATTACH_DIR/a.XXXXXX")"
  attach_read | jq -c "$@" "$f" >"$tmp" && mv -f "$tmp" "$ATTACH_FILE" || { rm -f "$tmp"; api_err internal "Couldn't save."; }
}

do_cluster_session() {
  [[ $# -eq 1 ]] || bad_args "usage: cluster-session <project>"
  attach_session "$1"
  local att d n signed out=""
  att="$(attach_read)"
  for d in "$WORKERS_DIR"/*/; do
    [[ -f "$d/meta.json" ]] || continue
    n="$(basename "$d")"; signed=false
    worker_signed "${d%/}" && signed=true
    out+="$(jq -c --arg n "$n" --argjson s "$signed" --argjson a "$att" \
      '{name:$n, kind:(.kind // "claude"), signed_in:$s, attached:($a | has($n)), role:((try $a[$n].role catch null) // .role // ""), mode:((try $a[$n].mode catch null) // .mode // "acceptEdits")}' "$d/meta.json")"$'\n'
  done
  # Open work for this project: running tasks and branches waiting for the main Claude to merge or discard.
  local tasks f
  tasks="$({ for f in "$WORKERS_DIR"/*/tasks/*.json; do [[ -f "$f" ]] && cat "$f" && echo; done; } 2>/dev/null |
    jq -sc --arg d "$ATTACH_DIR_OF" '[.[] | select(.project == $d and (.status == "running" or (.branch and (.closed | not))))
      | {id, worker, task:(.task // "" | .[0:120]), status, branch:(.branch // null), started:(.started // 0)}] | sort_by(-.started) | .[0:12]' 2>/dev/null || true)"
  api_ok "$(printf '%s' "$out" | jq -sc --argjson t "${tasks:-[]}" '{workers:., tasks:$t}')"
}

do_cluster_attach() {
  [[ $# -eq 3 ]] || bad_args "usage: cluster-attach <project> <worker> on|off"
  worker_exists "$2"
  attach_session "$1"
  case "$3" in
    on) attach_write '.[$n] //= {}' --arg n "$2" ;;
    off) attach_write 'del(.[$n])' --arg n "$2" ;;
    *) bad_args "usage: cluster-attach <project> <worker> on|off" ;;
  esac
  api_ok "$(jq -cn --arg n "$2" --arg v "$3" '{worker:$n, state:$v}')"
}

# cluster-assign <project> <worker> role|mode, stdin = value (empty = back to the worker's own).
do_cluster_assign() {
  local val
  val="$(read_secret_line)"
  exec 0</dev/null
  [[ $# -eq 3 ]] || bad_args "usage: cluster-assign <project> <worker> role|mode"
  worker_exists "$2"
  case "$3" in
    role) ;;
    mode) [[ -z "$val" || "$WORKER_MODES" == *" $val "* ]] || api_err invalid_name "Mode must be acceptEdits, plan or bypassPermissions." ;;
    *) bad_args "usage: cluster-assign <project> <worker> role|mode" ;;
  esac
  attach_session "$1"
  if [[ -z "$val" ]]; then attach_write 'if has($n) then .[$n] |= del(.[$f]) else . end' --arg n "$2" --arg f "$3"
  else attach_write 'if has($n) then .[$n] = ((.[$n] // {}) + {($f): $v}) else . end' --arg n "$2" --arg f "$3" --arg v "${val:0:200}"; fi
  api_ok "$(jq -cn --arg n "$2" '{saved:$n}')"
}

# ---- Hosts: servers sessions work on over ssh (web servers), not for running Claude (docs/hosts-design.md) ----
# hosts/<name>/{meta.json,key,known_hosts}; a chat's project uses the ones in attach/<slug>.hosts.json (read by clauderc-team).
HOSTS_DIR="$LAUNCHER_CONFIG_DIR/hosts"
HOST_NAME_RE='^[a-z][a-z0-9-]{0,29}$'
HOST_ADDR_RE='^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$'
HOST_USER_RE='^[a-z_][a-z0-9_-]{0,31}$'
HOST_FP_RE='^SHA256:[A-Za-z0-9+/]{43}$'

host_check() { [[ "${1:-}" =~ $HOST_NAME_RE ]] || api_err invalid_name "A host name is up to 30 lower-case letters, digits and -, starting with a letter."; }
host_exists() { host_check "${1:-}"; [[ -f "$HOSTS_DIR/$1/meta.json" ]] || api_err invalid_name "No host named '$1'."; }
host_addr_ok() { [[ "$1" =~ $HOST_ADDR_RE || ( "$1" =~ ^[0-9A-Fa-f:.]{2,45}$ && "$1" == *:*:* ) ]]; }   # name, IPv4 or IPv6 literal
# host_target <address> <port> <user>: validates them and sets HOST_ADDR, HOST_PORT, HOST_USER.
host_target() {
  host_addr_ok "$1" || api_err invalid_name "That isn't a host name or IP address."
  [[ "$2" =~ ^[0-9]{1,5}$ ]] && ((10#$2 >= 1 && 10#$2 <= 65535)) || api_err invalid_name "The port must be 1-65535."
  [[ -z "${3+x}" || "$3" =~ $HOST_USER_RE ]] || api_err invalid_name "That isn't a valid user name (lower case, e.g. deploy)."
  HOST_ADDR="${1,,}" HOST_PORT=$((10#$2)) HOST_USER="${3:-}"
}
# host_scan <out-file>: the host's public keys as known_hosts lines, best type first. No login.
host_scan() {
  local raw
  raw="$(timeout 25 ssh-keyscan -T 10 -p "$HOST_PORT" -t ed25519,ecdsa,rsa "$HOST_ADDR" 2>/dev/null | grep -v '^#' || true)"
  { grep ' ssh-ed25519 ' <<<"$raw"; grep ' ecdsa-' <<<"$raw"; grep ' ssh-rsa ' <<<"$raw"; } >"$1" || true
}
# host_fp <one known_hosts line>: "SHA256:… TYPE"
host_fp() { ssh-keygen -lf /dev/stdin <<<"$1" 2>/dev/null | awk 'NR == 1 {t = $NF; gsub(/[()]/, "", t); print $2, t}'; }
# host_ssh_opts <key> <known_hosts>: HOST_SSH = the only way this server talks to a host (key login, pinned host key).
host_ssh_opts() {
  HOST_SSH=(-F /dev/null -i "$1" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -o PasswordAuthentication=no
    -o KbdInteractiveAuthentication=no -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$2" -o GlobalKnownHostsFile=/dev/null
    -o UpdateHostKeys=no -o ConnectTimeout=10 -o ForwardAgent=no -o LogLevel=ERROR -T -p "$HOST_PORT" -l "$HOST_USER")
}
host_meta_target() {  # <name>: HOST_ADDR/PORT/USER from its meta.json
  local m; m="$(jq -r '[.address, (.port | tostring), .user] | @tsv' "$HOSTS_DIR/$1/meta.json" 2>/dev/null)"
  local a p u; IFS=$'\t' read -r a p u <<<"$m"
  host_target "$a" "$p" "$u"
}
host_last_line() { grep -v '^[[:space:]]*$' "$1" 2>/dev/null | tail -n 1 | cut -c1-300; }

do_host_list() {
  local f out=""
  for f in "$HOSTS_DIR"/*/meta.json; do
    [[ -f "$f" ]] || continue
    out+="$(jq -c --arg n "$(basename "$(dirname "$f")")" '{name:$n, address, port, user, auth, fingerprint, added, setup:(.setup // null)}' "$f" 2>/dev/null)"$'\n'
  done
  api_ok "$(printf '%s' "$out" | jq -sc '{hosts: .}')"
}

# host-probe: stdin = address, port. The host key's fingerprint for the owner to confirm; nothing is saved.
do_host_probe() {
  local addr port d line fp
  addr="$(read_secret_line)"; port="$(read_secret_line)"
  exec 0</dev/null
  host_target "$addr" "$port"
  need ssh-keyscan
  d="$(mktemp -d)"
  host_scan "$d/scan"
  line="$(head -n 1 "$d/scan")"; rm -rf "$d"
  [[ -n "$line" ]] || api_err unreachable "Couldn't reach $HOST_ADDR on port $HOST_PORT (no ssh server answered)."
  fp="$(host_fp "$line")"
  [[ "${fp%% *}" =~ $HOST_FP_RE ]] || api_err internal "Couldn't read the host key."
  api_ok "$(jq -cn --arg f "${fp%% *}" --arg t "${fp#* }" '{fingerprint:$f, keytype:$t}')"
}

host_keygen_cleanup() { find "$HOSTS_DIR" -maxdepth 1 -name '.keygen-*' -mmin +1440 -exec rm -rf -- {} + 2>/dev/null || true; }

# host-keygen <name>: a key pair for a host not added yet, in hosts/.keygen-<name>/ (the same one again if it is there).
# Returns only the public half: the owner gives it to the provider or puts it in authorized_keys, then host-add ... generated.
do_host_keygen() {
  [[ $# -eq 1 ]] || bad_args "usage: host-keygen <name>"
  local name="$1" d pub fp
  host_check "$name"
  need ssh-keygen
  umask 077
  mkdir -p "$HOSTS_DIR" && chmod 700 "$HOSTS_DIR" || api_err internal "Couldn't create the hosts folder."
  [[ ! -e "$HOSTS_DIR/$name" ]] || api_err invalid_name "A host named $name already exists. Remove it first, or pick another name."
  host_keygen_cleanup
  d="$HOSTS_DIR/.keygen-$name"
  if [[ -f "$d/key" && ! -e "$d/imported" ]] && pub="$(ssh-keygen -y -P '' -f "$d/key" 2>/dev/null)" && [[ -n "$pub" ]]; then
    touch "$d"   # still in use: not cleaned up for another 24 h
  else
    rm -rf -- "$d"
    mkdir -m 700 "$d" || api_err internal "Couldn't create a folder for the key."
    ssh-keygen -q -t ed25519 -N '' -C "clauderc-host-$name" -f "$d/key" </dev/null >/dev/null 2>&1 || { rm -rf -- "$d"; api_err internal "Couldn't create a key."; }
    chmod 600 "$d/key"; rm -f "$d/key.pub"
    pub="$(ssh-keygen -y -P '' -f "$d/key" 2>/dev/null)" || api_err internal "Couldn't read the new key."
  fi
  pub="$(awk 'NR == 1 {print $1, $2}' <<<"$pub") clauderc-host-$name"
  fp="$(ssh-keygen -lf /dev/stdin <<<"$pub" 2>/dev/null | awk 'NR == 1 {print $2}')"
  [[ "$pub" =~ ^ssh-ed25519[[:space:]][A-Za-z0-9+/=]+[[:space:]]clauderc-host- && "$fp" =~ $HOST_FP_RE ]] || api_err internal "Couldn't read the new key."
  api_ok "$(jq -cn --arg k "$pub" --arg f "$fp" '{public_key:$k, fingerprint:$f}')"
}

# host-keyimport <name>: stdin = the owner's own private key (base64, one line). Stored as the pending key, like host-keygen's
# (marked imported, so host-keygen makes a new one instead of returning it); host-add ... generated uses it. Returns only the public half.
do_host_keyimport() {
  local name="${1:-}" secret tmp d pub fp
  secret="$(read_secret_line)"
  exec 0</dev/null
  [[ $# -eq 1 ]] || bad_args "usage: host-keyimport <name>"
  host_check "$name"
  need ssh-keygen
  umask 077
  mkdir -p "$HOSTS_DIR" && chmod 700 "$HOSTS_DIR" || api_err internal "Couldn't create the hosts folder."
  [[ ! -e "$HOSTS_DIR/$name" ]] || api_err invalid_name "A host named $name already exists. Remove it first, or pick another name."
  host_keygen_cleanup
  secret="${secret//[[:space:]]/}"
  [[ -n "$secret" ]] || api_err invalid_key "The key is missing."
  [[ ${#secret} -ge 20 && ${#secret} -le 30000 && "$secret" =~ ^[A-Za-z0-9+/=]+$ ]] || api_err invalid_key "The key must be sent as base64."
  HOST_TMP="$(mktemp -d "$HOSTS_DIR/.new-$name.XXXXXX")" || api_err internal "Couldn't create a temporary folder."
  tmp="$HOST_TMP"
  trap 'rc=$?; [[ -n "${HOST_TMP:-}" ]] && rm -rf -- "$HOST_TMP"; (exit $rc); on_exit' EXIT
  trap 'exit 1' HUP INT TERM
  printf '%s' "$secret" | base64 -d >"$tmp/key" 2>/dev/null || host_fail invalid_key "The key isn't valid base64."
  unset secret
  [[ -z "$(tail -c 1 "$tmp/key")" ]] || echo >>"$tmp/key"
  chmod 600 "$tmp/key"
  if ! pub="$(ssh-keygen -y -P '' -f "$tmp/key" 2>"$tmp/err")"; then
    grep -qi passphrase "$tmp/err" &&
      host_fail invalid_key "That key is protected with a passphrase. Use a key without one (or remove it: ssh-keygen -p)."
    host_fail invalid_key "That isn't a private key ssh can read."
  fi
  pub="$(awk 'NR == 1 {print $1, $2}' <<<"$pub")"
  fp="$(ssh-keygen -lf /dev/stdin <<<"$pub" 2>/dev/null | awk 'NR == 1 {print $2}')"
  [[ "$pub" =~ ^[a-z0-9@.-]+[[:space:]][A-Za-z0-9+/=]+$ && "$fp" =~ $HOST_FP_RE ]] || host_fail invalid_key "That isn't a private key ssh can read."
  rm -f "$tmp/err"
  : >"$tmp/imported"
  d="$HOSTS_DIR/.keygen-$name"
  rm -rf -- "$d"
  mv -T "$tmp" "$d" || host_fail internal "Couldn't save the key."
  HOST_TMP=""
  chmod 700 "$d"; chmod 600 "$d/key"
  api_ok "$(jq -cn --arg k "$pub" --arg f "$fp" '{public_key:$k, fingerprint:$f}')"
}

# host-add <name>: stdin = address, port, user, fingerprint, auth (key|password|generated), secret (base64 private key, the
# password, or any placeholder for generated: the key from host-keygen or host-keyimport). A password is only used to install a key this server
# makes; nothing stores it. Nothing is saved unless key login works; a generated key stays pending until it does.
do_host_add() {
  local name="${1:-}" addr port user fp auth secret tmp line l
  addr="$(read_secret_line)"; port="$(read_secret_line)"; user="$(read_secret_line)"
  fp="$(read_secret_line)"; auth="$(read_secret_line)"; secret="$(read_secret_line)"
  exec 0</dev/null
  [[ $# -eq 1 ]] || bad_args "usage: host-add <name>"
  host_check "$name"
  host_target "$addr" "$port" "$user"
  fp="${fp//[[:space:]]/}"
  [[ "$fp" =~ $HOST_FP_RE ]] || api_err invalid_name "That isn't a host key fingerprint (SHA256:…)."
  [[ "$auth" == key || "$auth" == password || "$auth" == generated ]] || api_err invalid_name "Sign-in must be key, password or generated."
  [[ -n "$secret" ]] || api_err invalid_name "The $auth is missing."
  need ssh; need ssh-keyscan; need ssh-keygen
  umask 077
  mkdir -p "$HOSTS_DIR" && chmod 700 "$HOSTS_DIR" || api_err internal "Couldn't create the hosts folder."
  [[ ! -e "$HOSTS_DIR/$name" ]] || api_err invalid_name "A host named $name already exists. Remove it first (projects attached to it would otherwise get a different server)."
  find "$HOSTS_DIR" -maxdepth 1 -name '.new-*' -mmin +10 -exec rm -rf -- {} + 2>/dev/null || true   # left by an interrupted add (may hold a password)
  host_keygen_cleanup
  [[ "$auth" != generated || -f "$HOSTS_DIR/.keygen-$name/key" ]] || api_err invalid_name "Generate or import the key first."
  HOST_TMP="$(mktemp -d "$HOSTS_DIR/.new-$name.XXXXXX")" || api_err internal "Couldn't create a temporary folder."
  tmp="$HOST_TMP"
  trap 'rc=$?; [[ -n "${HOST_TMP:-}" ]] && rm -rf -- "$HOST_TMP"; (exit $rc); on_exit' EXIT
  trap 'exit 1' HUP INT TERM

  # The host key the owner confirmed, and only that one.
  host_scan "$tmp/scan"
  [[ -s "$tmp/scan" ]] || host_fail unreachable "Couldn't reach $HOST_ADDR on port $HOST_PORT (no ssh server answered)."
  line=""
  while IFS= read -r l; do
    [[ "$(host_fp "$l")" == "$fp "* ]] && { line="$l"; break; }
  done <"$tmp/scan"
  [[ -n "$line" ]] || host_fail fingerprint_mismatch "The server's host key changed since you checked it (it isn't $fp). Check the server, then try again."
  printf '%s\n' "$line" >"$tmp/known_hosts"; rm -f "$tmp/scan"

  if [[ "$auth" == generated ]]; then
    unset secret
    cp "$HOSTS_DIR/.keygen-$name/key" "$tmp/key" && chmod 600 "$tmp/key" || host_fail internal "Couldn't read the pending key."
  elif [[ "$auth" == key ]]; then
    secret="${secret//[[:space:]]/}"
    [[ ${#secret} -ge 20 && ${#secret} -le 30000 && "$secret" =~ ^[A-Za-z0-9+/=]+$ ]] || host_fail invalid_key "The key must be sent as base64."
    printf '%s' "$secret" | base64 -d >"$tmp/key" 2>/dev/null || host_fail invalid_key "The key isn't valid base64."
    unset secret
    [[ -z "$(tail -c 1 "$tmp/key")" ]] || echo >>"$tmp/key"
    chmod 600 "$tmp/key"
    if ! ssh-keygen -y -P '' -f "$tmp/key" >/dev/null 2>"$tmp/err"; then
      grep -qi passphrase "$tmp/err" &&
        host_fail invalid_key "That key is protected with a passphrase. Use a key without one (or remove it: ssh-keygen -p)."
      host_fail invalid_key "That isn't a private key ssh can read."
    fi
  else
    ssh-keygen -q -t ed25519 -N '' -C "clauderc-host-$name" -f "$tmp/key" </dev/null >/dev/null 2>&1 || host_fail internal "Couldn't create a key."
    # The password reaches ssh only through a 600 askpass file, never argv or the environment.
    printf '#!/bin/sh\ncat "%s"\n' "$tmp/pw" >"$tmp/askpass"
    printf '%s\n' "$secret" >"$tmp/pw"; unset secret
    chmod 600 "$tmp/pw"; chmod 700 "$tmp/askpass"
    { printf '\n'; cat "$tmp/key.pub"; } | SSH_ASKPASS="$tmp/askpass" SSH_ASKPASS_REQUIRE=force DISPLAY="${DISPLAY:-:0}" \
      timeout 40 ssh -F /dev/null -o IdentitiesOnly=yes -o IdentityAgent=none -o PubkeyAuthentication=no \
      -o PreferredAuthentications=password,keyboard-interactive -o NumberOfPasswordPrompts=1 \
      -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$tmp/known_hosts" -o GlobalKnownHostsFile=/dev/null \
      -o UpdateHostKeys=no -o ConnectTimeout=10 -o ForwardAgent=no -o LogLevel=ERROR -T -p "$HOST_PORT" -l "$HOST_USER" "$HOST_ADDR" \
      'umask 077 && mkdir -p .ssh && cat >>.ssh/authorized_keys' >/dev/null 2>"$tmp/err"
    local rc=$?
    rm -f "$tmp/pw" "$tmp/askpass"
    ((rc == 0)) || host_fail auth_failed "Couldn't sign in with that password: $(host_last_line "$tmp/err")"
  fi
  rm -f "$tmp/key.pub"

  host_ssh_opts "$tmp/key" "$tmp/known_hosts"
  if ! timeout 30 ssh "${HOST_SSH[@]}" "$HOST_ADDR" true </dev/null >/dev/null 2>"$tmp/err"; then
    [[ "$auth" == generated ]] &&
      host_fail auth_failed "Key login didn't work: $(host_last_line "$tmp/err"). Add the public key to ~/.ssh/authorized_keys of $HOST_USER on the server (or in your provider's panel), then Save again."
    host_fail auth_failed "Key login didn't work: $(host_last_line "$tmp/err")"
  fi
  rm -f "$tmp/err"

  jq -cn --arg a "$HOST_ADDR" --argjson p "$HOST_PORT" --arg u "$HOST_USER" --arg f "$fp" --arg au "$auth" \
    '{address:$a, port:$p, user:$u, fingerprint:$f, auth:$au, added:(now | floor)}' >"$tmp/meta.json" || host_fail internal "Couldn't save the host."
  chmod 600 "$tmp/key" "$tmp/known_hosts" "$tmp/meta.json"
  mv -T "$tmp" "$HOSTS_DIR/$name" || host_fail internal "Couldn't save the host."
  chmod 700 "$HOSTS_DIR/$name"
  rm -rf -- "${HOSTS_DIR:?}/.keygen-$name"
  api_ok "$(jq -cn --arg n "$name" '{saved:$n}')"
}
# host_fail <code> <message>: host-add's error exit; nothing of the half-made host stays.
host_fail() { [[ -n "${HOST_TMP:-}" ]] && rm -rf -- "$HOST_TMP"; api_err "$@"; }

do_host_test() {
  [[ $# -eq 1 ]] || bad_args "usage: host-test <name>"
  host_exists "$1"
  host_meta_target "$1"
  need ssh
  local err; err="$(mktemp)"
  host_ssh_opts "$HOSTS_DIR/$1/key" "$HOSTS_DIR/$1/known_hosts"
  if ! timeout 30 ssh "${HOST_SSH[@]}" "$HOST_ADDR" true </dev/null >/dev/null 2>"$err"; then
    local m; m="$(host_last_line "$err")"; rm -f "$err"
    api_err host_failed "Couldn't sign in to $1: ${m:-no answer}"
  fi
  rm -f "$err"
  api_ok '{"ok":true}'
}

# host-harden <name>: stdin = ports to open (e.g. 80,443,8080/tcp,51820/udp; may be empty), steps (harden,optimize,web; may
# be empty). Runs host_harden_script on the host as root (sudo -n), then proves a NEW key login still works before it cancels
# the automatic undo the script scheduled (docs/hosts-design.md "Set up and harden").
HOST_HARDEN_WAIT="${CLAUDERC_HARDEN_WAIT:-130}"   # seconds to wait for the undo after a failed check (it fires 120 s after it was set)
do_host_harden() {
  local name="${1:-}" pline sline p n proto ports="" steps="" s count=0 tmp rc cmd pre root_or_sudo
  pline="$(read_secret_line)"; sline="$(read_secret_line)"
  exec 0</dev/null
  [[ $# -eq 1 ]] || bad_args "usage: host-harden <name>"
  host_exists "$name"
  host_meta_target "$name"
  pline="${pline//[[:space:]]/}" sline="${sline//[[:space:]]/}"
  local -A pseen=()
  local -a plist=() slist=()
  if [[ -n "$pline" ]]; then
    IFS=, read -ra plist <<<"$pline"
    for p in "${plist[@]}"; do
      [[ -n "$p" ]] || continue
      [[ "$p" =~ ^([0-9]{1,5})(/(tcp|udp))?$ ]] && n=$((10#${BASH_REMATCH[1]})) && ((n >= 1 && n <= 65535)) ||
        api_err invalid_name "'${p:0:20}' isn't a port: use a number 1-65535, optionally /tcp or /udp (e.g. 8080 or 51820/udp)."
      proto="${BASH_REMATCH[3]:-tcp}"
      [[ -n "${pseen[$n/$proto]:-}" ]] && continue
      pseen[$n/$proto]=1; ports+="${ports:+,}$n/$proto"; count=$((count + 1))
      ((count <= 20)) || api_err invalid_name "At most 20 ports at a time."
    done
  fi
  if [[ -n "$sline" ]]; then
    IFS=, read -ra slist <<<"$sline"
    for s in "${slist[@]}"; do
      [[ -n "$s" ]] || continue
      [[ "$s" == harden || "$s" == optimize || "$s" == web ]] || api_err invalid_name "Unknown step '${s:0:20}' (use harden, optimize, web)."
      [[ ",$steps," == *",$s,"* ]] || steps+="${steps:+,}$s"
    done
  fi
  need ssh
  tmp="$(mktemp -d)" || api_err internal "Couldn't create a temporary folder."
  HOST_TMP="$tmp"
  trap 'rc=$?; [[ -n "${HOST_TMP:-}" ]] && rm -rf -- "$HOST_TMP"; (exit $rc); on_exit' EXIT
  trap 'exit 1' HUP INT TERM
  host_ssh_opts "$HOSTS_DIR/$name/key" "$HOSTS_DIR/$name/known_hosts"
  # As root no sudo is needed (and may not be installed).
  root_or_sudo='if [ "$(id -u)" = 0 ]; then S=; else S="sudo -n"; fi;'

  timeout 30 ssh "${HOST_SSH[@]}" "$HOST_ADDR" "$root_or_sudo \$S true" </dev/null >/dev/null 2>"$tmp/err"
  rc=$?
  ((rc == 255 || rc == 124)) && host_fail host_failed "Couldn't sign in to $name: $(host_last_line "$tmp/err")"
  ((rc == 0)) || host_fail needs_sudo "This user needs passwordless sudo, or use root."

  # Only validated values reach the remote command line: numbers, ports, step names, the user name from meta.json.
  pre="CLAUDERC_SSH_PORT=$HOST_PORT CLAUDERC_PORTS=$ports CLAUDERC_STEPS=$steps CLAUDERC_USER=$HOST_USER"
  cmd="$root_or_sudo exec \$S env $pre CLAUDERC_CONN=\"\${SSH_CONNECTION:-}\" bash -s"
  host_harden_script | timeout 540 ssh "${HOST_SSH[@]}" "$HOST_ADDR" "$cmd" >"$tmp/out" 2>"$tmp/err"
  rc=$?
  local steps_json docker=false extra='[]'
  steps_json="$(jq -Rn '[inputs | select(test("^STEP [a-z0-9-]{1,30} (ok|skipped|failed)( |$)"))
    | capture("^STEP (?<name>[^ ]+) (?<status>[^ ]+) ?(?<detail>.*)$") | .detail |= .[0:300]]' "$tmp/out" 2>/dev/null)" || steps_json='[]'
  grep -qx 'DOCKER yes' "$tmp/out" && docker=true
  if ! grep -qx 'REVERT scheduled' "$tmp/out"; then
    # The firewall and sshd were not touched: nothing to check or undo.
    if [[ "$steps_json" == '[]' ]]; then
      ((rc == 124)) && host_fail host_failed "The set-up on $name timed out."
      host_fail host_failed "The set-up on $name didn't run: $(host_last_line "$tmp/err")"
    fi
    ((rc == 124)) && extra='[{"name":"finish","status":"failed","detail":"timed out after 540 s"}]'
  else
    ((rc == 124)) && extra='[{"name":"finish","status":"failed","detail":"timed out after 540 s (the firewall and SSH changes were checked anyway)"}]'
    # A fresh login with the host's key (not the session the script ran in) must still work; only then is the undo cancelled.
    local check out2
    # An undo that is running right now is never stopped halfway: wait for it (up to 20 s) and report it as undone.
    check="$root_or_sudo if [ -e /run/clauderc-reverted ]; then echo REVERTED; exit 0; fi; \
if systemctl is-active --quiet clauderc-revert.service; then i=0; while [ \$i -lt 20 ] && systemctl is-active --quiet clauderc-revert.service; do sleep 1; i=\$((i+1)); done; echo RUNNING; exit 0; fi; \
\$S systemctl stop clauderc-revert.timer clauderc-revert.service; ! systemctl is-active --quiet clauderc-revert.timer && echo CANCELLED"
    out2="$(timeout 30 ssh "${HOST_SSH[@]}" "$HOST_ADDR" "$check" </dev/null 2>"$tmp/err")"
    rc=$?
    if ((rc == 255 || rc == 124)); then
      sleep "$HOST_HARDEN_WAIT"
      if timeout 30 ssh "${HOST_SSH[@]}" "$HOST_ADDR" true </dev/null >/dev/null 2>"$tmp/err"; then
        host_fail locked_out_reverted "After the changes a new SSH login to $name didn't work, so the server undid them by itself after 2 minutes (firewall back as it was, the SSH settings file removed). Nothing was left locked: check the ports and try again."
      fi
      host_fail host_failed "After the changes a new SSH login to $name didn't work, and it still doesn't after the automatic undo should have run ($(host_last_line "$tmp/err")). Use your provider's console to check the firewall (ufw disable) and /etc/ssh/sshd_config.d/00-clauderc.conf."
    fi
    if [[ "$out2" == *RUNNING* ]] && ! timeout 30 ssh "${HOST_SSH[@]}" "$HOST_ADDR" true </dev/null >/dev/null 2>"$tmp/err"; then
      host_fail locked_out_reverted "The automatic undo on $name ran before the check could cancel it (firewall back as before, the SSH settings file removed), and a new SSH login doesn't work right now ($(host_last_line "$tmp/err")). Wait a minute and try again; if it still fails, use your provider's console."
    fi
    if [[ "$out2" == *REVERTED* || "$out2" == *RUNNING* ]]; then
      extra="$(jq -c '. + [{name:"safety", status:"failed", detail:"the automatic undo ran before the check (the set-up took too long): the firewall is back as it was and the SSH settings were removed; run Set up again"}]' <<<"$extra")"
    elif [[ "$out2" != *CANCELLED* ]]; then
      extra="$(jq -c '. + [{name:"safety", status:"failed", detail:"couldn'"'"'t cancel the automatic undo: the firewall and SSH changes will be undone in 2 minutes"}]' <<<"$extra")"
    fi
  fi
  local all; all="$(jq -c --argjson s "$steps_json" --argjson x "$extra" -n '$s + $x')"
  # Remember what was run (and whether it all went through) in the host's meta, so the app doesn't offer it again.
  if [[ -n "$steps" ]]; then
    local mt; mt="$(mktemp "$HOSTS_DIR/$name/meta.XXXXXX")" &&
      jq -c --arg st "$steps" --argjson a "$all" '.setup = {at:(now | floor), steps:($st | split(",")), ok:(all($a[]; .status != "failed"))}' "$HOSTS_DIR/$name/meta.json" >"$mt" 2>/dev/null &&
      chmod 600 "$mt" && mv -f "$mt" "$HOSTS_DIR/$name/meta.json" || rm -f "${mt:-}"
  fi
  api_ok "$(jq -cn --argjson p "$HOST_PORT" --argjson d "$docker" --argjson s "$all" '{ssh_port:$p, docker:$d, steps:$s}')"
}

# host_harden_script: the script host-harden runs on the host as root (bash -s, settings in CLAUDERC_* from the command
# line). Prints "STEP <name> <ok|skipped|failed> <detail>", "DOCKER yes" and "REVERT scheduled" lines; safe to run again.
host_harden_script() {
  cat <<'REMOTE'
set -u
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
step() { printf 'STEP %s %s %s\n' "$1" "$2" "$(printf '%s' "${3:-}" | tr '\n\t' '  ' | cut -c1-300)"; }
fail_exit() { step "$1" failed "$2"; exit 0; }
port_ok() { [[ "$1" =~ ^[0-9]{1,5}$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535)); }

# The values were checked by the server; check again, nothing unchecked reaches a command.
SSH_PORT="${CLAUDERC_SSH_PORT:-}" PORTS="${CLAUDERC_PORTS:-}" STEPS="${CLAUDERC_STEPS:-}" LOGIN_USER="${CLAUDERC_USER:-}"
port_ok "$SSH_PORT" || fail_exit input "bad ssh port"
SSH_PORT=$((10#$SSH_PORT))
[[ "$PORTS" =~ ^([0-9]{1,5}/(tcp|udp))?(,[0-9]{1,5}/(tcp|udp)){0,19}$ ]] || fail_exit input "bad port list"
[[ "$STEPS" =~ ^((harden|optimize|web)(,(harden|optimize|web)){0,2})?$ ]] || fail_exit input "bad step list"
[[ "$LOGIN_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || fail_exit input "bad user name"
[[ "$(id -u)" == 0 ]] || fail_exit input "not running as root"
# The port sshd itself answered on (differs from the app's port behind a port forward): both stay open.
# Every other port sshd listens on stays open too.
SSHD_PORTS=("$SSH_PORT")
add_sshd_port() { port_ok "$1" || return 0; local q; for q in "${SSHD_PORTS[@]}"; do ((q == 10#$1)) && return 0; done; SSHD_PORTS+=("$((10#$1))"); }
conn_port="${CLAUDERC_CONN:-}"; conn_port="${conn_port##* }"
add_sshd_port "$conn_port"
while read -r p; do add_sshd_port "$p"; done < <(sshd -T 2>/dev/null | awk '/^port /{print $2}')
# This server's address (first field of SSH_CONNECTION) is never banned by fail2ban; used only when it is a plain IP.
# Tailscale addresses (100.64.0.0/10, fd7a:115c:a1e0::/48) are never banned either: retries from your own devices on the tailnet.
client_ip="${CLAUDERC_CONN:-}"; client_ip="${client_ip%% *}"
if ! [[ "$client_ip" =~ ^(25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])){3}$ ||
  ("$client_ip" == *:* && "$client_ip" =~ ^[0-9A-Fa-f:.]{2,45}$) ]]; then client_ip=""; fi
has() { [[ ",$STEPS," == *",$1,"* ]]; }

exec 9>/run/clauderc-harden.lock
flock -n 9 || fail_exit lock "another set-up is running on this server"
rm -f /run/clauderc-reverted
LOG="$(mktemp)"
trap 'rm -f "$LOG" "$LOG.key"' EXIT
last() { grep -v '^[[:space:]]*$' "$LOG" | tail -n 1 | cut -c1-200; }

APT_OPTS=(-y -q -o DPkg::Lock::Timeout=180 -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef)
apt_fresh=0
apt_install() {
  command -v apt-get >/dev/null || { echo "apt-get not found (needs Debian or Ubuntu)" >"$LOG"; return 1; }
  if ((apt_fresh == 0)); then apt-get -q -o DPkg::Lock::Timeout=180 update >"$LOG" 2>&1 || return 1; apt_fresh=1; fi
  apt-get "${APT_OPTS[@]}" install "$@" >"$LOG" 2>&1
}
write_file() {  # <path> <mode>: stdin → path, only rewritten when it changed
  local t; t="$(mktemp)"; cat >"$t"
  if [[ -f "$1" ]] && cmp -s "$t" "$1"; then rm -f "$t"; return 0; fi
  install -D -m "$2" "$t" "$1"; local rc=$?; rm -f "$t"; return $rc
}

docker_on=0
if command -v docker >/dev/null 2>&1 || [[ -S /var/run/docker.sock ]]; then docker_on=1; echo "DOCKER yes"; fi

# ---- Slow parts first: nothing here can lock anyone out, and the undo timer below only has 2 minutes ----
pkgs_ok=1
if has harden; then
  if apt_install ufw fail2ban python3-systemd unattended-upgrades; then step packages ok "ufw, fail2ban, unattended-upgrades installed"
  else pkgs_ok=0; step packages failed "apt: $(last)"; fi
elif ! command -v ufw >/dev/null; then
  if apt_install ufw; then step packages ok "ufw installed"; else pkgs_ok=0; step packages failed "apt: $(last)"; fi
fi

if has harden && ((pkgs_ok)); then
  f2b_ports="$(IFS=,; echo "${SSHD_PORTS[*]}")"
  write_file /etc/fail2ban/jail.d/clauderc.local 644 <<EOF
[sshd]
enabled = true
backend = systemd
port = $f2b_ports
ignoreip = 127.0.0.1/8 ::1 100.64.0.0/10 fd7a:115c:a1e0::/48${client_ip:+ $client_ip}
maxretry = 4
findtime = 10m
bantime = 1h
bantime.increment = true
EOF
  if { systemctl enable fail2ban && systemctl restart fail2ban; } >"$LOG" 2>&1; then step fail2ban ok "sshd jail: 4 tries in 10 min, banned 1 h (longer for repeat offenders)"
  else step fail2ban failed "$(last)"; fi

  if write_file /etc/apt/apt.conf.d/20auto-upgrades 644 <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
  then
    write_file /etc/apt/apt.conf.d/52clauderc-unattended 644 <<<'Unattended-Upgrade::Automatic-Reboot "false";'
    step updates ok "security updates install automatically (no automatic reboot)"
  else step updates failed "couldn't write /etc/apt/apt.conf.d/20auto-upgrades"; fi
elif has harden; then
  step fail2ban skipped "its package didn't install"
  step updates skipped "its package didn't install"
fi

if has harden; then
  # Docker/Caddy-safe values only: net.ipv4.ip_forward is never touched.
  write_file /etc/sysctl.d/99-clauderc.conf 644 <<'EOF'
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
kernel.dmesg_restrict = 1
kernel.kptr_restrict = 2
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
EOF
  if sysctl --system >"$LOG" 2>&1; then step sysctl ok "kernel network settings hardened"; else step sysctl failed "$(last)"; fi
fi

if has optimize; then
  if [[ "$(timedatectl show -p NTP --value 2>/dev/null)" == yes ]]; then step timesync ok "already on"
  elif timedatectl set-ntp true >"$LOG" 2>&1; then step timesync ok "on"
  elif ! command -v chronyd >/dev/null && ! command -v ntpd >/dev/null && apt_install systemd-timesyncd && timedatectl set-ntp true >"$LOG" 2>&1; then
    step timesync ok "systemd-timesyncd installed and on"
  else step timesync failed "$(last)"; fi

  if write_file /etc/systemd/journald.conf.d/clauderc.conf 644 <<<$'[Journal]\nSystemMaxUse=200M' &&
    systemctl restart systemd-journald >"$LOG" 2>&1; then step journald ok "logs capped at 200 MB"
  else step journald failed "$(last)"; fi

  mem_kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
  if [[ -n "$(swapon --show --noheadings 2>/dev/null)" ]]; then step swap skipped "already has swap"
  elif ((${mem_kb:-0} > 2097152)); then step swap skipped "more than 2 GB of memory"
  elif [[ -e /swapfile ]]; then step swap skipped "/swapfile exists but isn't in use; left alone"
  elif { fallocate -l 1G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=1024; } >"$LOG" 2>&1 &&
    chmod 600 /swapfile && mkswap /swapfile >"$LOG" 2>&1 && swapon /swapfile >"$LOG" 2>&1; then
    grep -qE '^/swapfile[[:space:]]' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
    write_file /etc/sysctl.d/99-clauderc-swap.conf 644 <<<'vm.swappiness = 10'
    sysctl -q -w vm.swappiness=10 >/dev/null 2>&1
    step swap ok "1 GB /swapfile, swappiness 10"
  else
    step swap failed "$(last)"; swapoff /swapfile >/dev/null 2>&1; rm -f /swapfile
  fi
fi

if has web; then
  kr=/usr/share/keyrings/caddy-stable-archive-keyring.gpg
  if command -v caddy >/dev/null; then step caddy ok "already installed"
  elif apt_install ca-certificates curl gnupg &&
    curl -1sSLf --max-time 60 -o "$LOG.key" https://dl.cloudsmith.io/public/caddy/stable/gpg.key >"$LOG" 2>&1 &&
    gpg --batch --yes --dearmor -o "$kr" "$LOG.key" >"$LOG" 2>&1 && chmod 644 "$kr" &&
    write_file /etc/apt/sources.list.d/caddy-stable.list 644 <<<"deb [signed-by=$kr] https://dl.cloudsmith.io/public/caddy/stable/deb/debian any-version main" &&
    { apt_fresh=0; apt_install caddy; }; then step caddy ok "installed from Caddy's apt repository"
  else step caddy failed "$(last)"; fi
  if apt_install git curl unzip build-essential; then step web-tools ok "git, curl, unzip, build-essential"; else step web-tools failed "apt: $(last)"; fi
fi

# ---- Firewall and sshd: undone automatically in 2 minutes unless the server's fresh login check cancels it ----
command -v ufw >/dev/null || fail_exit firewall "ufw isn't installed; the firewall and SSH were not changed"
systemctl stop clauderc-revert.timer clauderc-revert.service >/dev/null 2>&1
systemctl reset-failed clauderc-revert.timer clauderc-revert.service >/dev/null 2>&1
# The undo turns ufw off only when it was off before this run.
ufw_was=inactive
ufw status 2>/dev/null | grep -q '^Status: active' && ufw_was=active
revert='rm -f /etc/ssh/sshd_config.d/00-clauderc.conf; systemctl reload ssh || systemctl reload sshd;'
[[ "$ufw_was" == inactive ]] && revert+=' ufw disable;'
revert+=' touch /run/clauderc-reverted'
systemd-run --quiet --on-active=120 --unit=clauderc-revert /bin/sh -c "$revert" >"$LOG" 2>&1 ||
  fail_exit safety "couldn't schedule the automatic undo ($(last)); the firewall and SSH were not changed"
echo "REVERT scheduled"

fw_ok=1 opened=()
ufw_do() { ufw "$@" >>"$LOG" 2>&1 || fw_ok=0; }
: >"$LOG"
if has harden; then
  if grep -q '^IPV6=' /etc/default/ufw 2>/dev/null; then sed -i 's/^IPV6=.*/IPV6=yes/' /etc/default/ufw; else echo 'IPV6=yes' >>/etc/default/ufw; fi
fi
# The port the app connects on goes in FIRST.
for p in "${SSHD_PORTS[@]}"; do ufw_do allow "$p/tcp"; opened+=("$p/tcp (ssh)"); done
if has harden; then
  ufw_do default deny incoming
  ufw_do default allow outgoing
fi
if [[ -n "$PORTS" ]]; then
  IFS=, read -ra plist <<<"$PORTS"
  for p in "${plist[@]}"; do ufw_do allow "$p"; opened+=("$p"); done
fi
ufw_do --force enable
has harden && ufw_do reload
detail="$(printf '%s, ' "${opened[@]}")"; detail="open: ${detail%, }"
((docker_on)) && detail+=". Docker is installed: ports it publishes bypass this firewall, so publish containers on 127.0.0.1 and put Caddy in front; 'deny incoming' can also block containers reaching services on this server through the docker0 bridge"
if ((fw_ok)) && ufw status 2>/dev/null | grep -q '^Status: active'; then step firewall ok "$detail"; else step firewall failed "$(last)"; fi

if has harden; then
  dropin=/etc/ssh/sshd_config.d/00-clauderc.conf root_login=no
  [[ "$LOGIN_USER" == root ]] && root_login=prohibit-password
  if ! grep -qiE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config 2>/dev/null; then
    step ssh failed "/etc/ssh/sshd_config doesn't read sshd_config.d (an old system?); not changed"
  else
    write_file "$dropin" 644 <<EOF
# Written by cLaudeRC (host set-up). Sorts first: the first value sshd reads wins.
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PermitRootLogin $root_login
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
AllowAgentForwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
    if ! sshd -t >"$LOG" 2>&1; then
      rm -f "$dropin"; step ssh failed "sshd rejected the settings ($(last)); removed them"
    else
      # sshd -T shows what sshd really uses: an earlier value in sshd_config wins over ours.
      eff="$(sshd -T 2>/dev/null)" wrong=""
      for want in 'passwordauthentication no' 'kbdinteractiveauthentication no' "permitrootlogin $root_login" 'pubkeyauthentication yes'; do
        grep -qx "$want" <<<"$eff" || wrong+="${wrong:+, }${want%% *}"
      done
      ok_detail="key login only, root login $root_login, 3 tries, idle sessions closed after 10 min"
      if [[ -n "$wrong" ]]; then
        step ssh failed "not in effect: $wrong (an earlier value in /etc/ssh/sshd_config or sshd_config.d wins)"
      elif systemctl reload ssh >"$LOG" 2>&1 || systemctl reload sshd >"$LOG" 2>&1; then step ssh ok "$ok_detail"
      elif systemctl is-active --quiet ssh.socket; then step ssh ok "$ok_detail; saved, sshd will read it on the next connection"
      else step ssh failed "couldn't reload sshd: $(last)"; fi
    fi
  fi
fi
exit 0
REMOTE
}

# host-authorize <name>: stdin = a public key (e.g. from the owner's phone terminal app or PC). Appended to that host account's
# ~/.ssh/authorized_keys over the pinned ssh login, once (nothing changes if it is already there).
do_host_authorize() {
  [[ $# -eq 1 ]] || bad_args "usage: host-authorize <name>"
  migrate_need_run   # it lets another key into that account, like migrate-authorize
  local key type blob comment
  key="$(read_secret_line)"
  exec 0</dev/null
  host_exists "$1"
  key="${key//$'\r'/}"
  [[ ${#key} -ge 40 && ${#key} -le 1000 ]] || api_err invalid_key "That doesn't look like a public key (ssh-ed25519 AAAA… or ssh-rsa AAAA…)."
  [[ "$key" =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521)[[:space:]]+([A-Za-z0-9+/]+=*)([[:space:]]+(.*))?$ ]] ||
    api_err invalid_key "That isn't a public key line. Paste the .pub file's one line (it starts with ssh-ed25519 or ssh-rsa), not the private key."
  type="${BASH_REMATCH[1]}" blob="${BASH_REMATCH[2]}" comment="${BASH_REMATCH[4]:-}"
  need ssh-keygen; need ssh
  ssh-keygen -lf /dev/stdin <<<"$type $blob" >/dev/null 2>&1 || api_err invalid_key "That public key isn't valid."
  comment="$(tr -c 'A-Za-z0-9@._ -' ' ' <<<"$comment" | tr -s ' ' | cut -c1-60)"; comment="${comment%% }"; comment="${comment## }"
  key="$type $blob${comment:+ $comment}"
  host_meta_target "$1"
  local err out; err="$(mktemp)"
  host_ssh_opts "$HOSTS_DIR/$1/key" "$HOSTS_DIR/$1/known_hosts"
  # The key line arrives on the remote command's stdin; nothing of it is in argv.
  if ! out="$(printf '%s\n' "$key" | timeout 30 ssh "${HOST_SSH[@]}" "$HOST_ADDR" \
    'umask 077; mkdir -p .ssh && touch .ssh/authorized_keys && chmod 600 .ssh/authorized_keys && IFS= read -r k && { grep -qxF -- "$k" .ssh/authorized_keys && echo EXISTS || { [ -z "$(tail -c1 .ssh/authorized_keys)" ] || echo >>.ssh/authorized_keys; printf "%s\n" "$k" >>.ssh/authorized_keys && echo ADDED; }; }' 2>"$err")"; then
    local m; m="$(host_last_line "$err")"; rm -f "$err"
    api_err host_failed "Couldn't add the key on $1: ${m:-no answer}"
  fi
  rm -f "$err"
  case "$out" in
    *ADDED*) api_ok "$(jq -cn --arg n "$1" '{host:$n, added:true}')" ;;
    *EXISTS*) api_ok "$(jq -cn --arg n "$1" '{host:$n, added:false}')" ;;
    *) api_err host_failed "The server didn't confirm the key was added." ;;
  esac
}

# host-key-export <name>: the private key this server uses for that host, to use it from another SSH program. It is a secret leaving
# the server (to the phone), so like the other such actions it needs ALLOW_RUN=1; the app also asks for a fresh unlock.
do_host_key_export() {
  [[ $# -eq 1 ]] || bad_args "usage: host-key-export <name>"
  host_exists "$1"
  migrate_need_run
  local f="$HOSTS_DIR/$1/key" pub
  [[ -f "$f" && ! -L "$f" ]] || api_err internal "That host has no key file."
  need ssh-keygen
  pub="$(ssh-keygen -y -P '' -f "$f" 2>/dev/null | awk 'NR == 1 {print $1, $2}')"
  api_ok "$(jq -cn --arg n "$1" --arg k "$(base64 -w0 <"$f")" --arg p "$pub" '{name:$n, private_key:$k, public_key:$p}')"
}

# Removes the key and every project's attachment. The key stays authorized on the host until removed there.
do_host_remove() {
  [[ $# -eq 1 ]] || bad_args "usage: host-remove <name>"
  host_exists "$1"
  rm -rf -- "${HOSTS_DIR:?}/$1"
  local f tmp
  for f in "$ATTACH_DIR"/*.hosts.json; do
    [[ -f "$f" ]] || continue
    tmp="$(mktemp "$ATTACH_DIR/a.XXXXXX")"
    jq -c --arg n "$1" 'if type == "object" then del(.[$n]) else {} end' "$f" >"$tmp" 2>/dev/null && mv -f "$tmp" "$f" || rm -f "$tmp"
  done
  api_ok "$(jq -cn --arg n "$1" '{removed:$n}')"
}

host_attach_session() { attach_session "$1"; ATTACH_FILE="${ATTACH_FILE%.json}.hosts.json"; }

do_host_session() {
  [[ $# -eq 1 ]] || bad_args "usage: host-session <project>"
  host_attach_session "$1"
  local att f out=""
  att="$(attach_read)"
  for f in "$HOSTS_DIR"/*/meta.json; do
    [[ -f "$f" ]] || continue
    out+="$(jq -c --arg n "$(basename "$(dirname "$f")")" --argjson a "$att" '{name:$n, address, user, attached:($a | has($n))}' "$f" 2>/dev/null)"$'\n'
  done
  api_ok "$(printf '%s' "$out" | jq -sc '{hosts: .}')"
}

do_host_attach() {
  [[ $# -eq 3 ]] || bad_args "usage: host-attach <project> <host> on|off"
  host_exists "$2"
  host_attach_session "$1"
  case "$3" in
    on) attach_write '.[$n] //= {}' --arg n "$2" ;;
    off) attach_write 'del(.[$n])' --arg n "$2" ;;
    *) bad_args "usage: host-attach <project> <host> on|off" ;;
  esac
  api_ok "$(jq -cn --arg n "$2" --arg v "$3" '{host:$n, state:$v}')"
}

# Worker sign-in = the main account's login flow, aimed at the worker's folder and its own tmux session.
worker_login_target() {
  worker_exists "${1:-}"
  CLAUDE_LOGIN_SESSION="worker-login-$1"
  LOGIN_CONFIG_DIR="$WORKERS_DIR/$1/home"
}
do_worker_login_start() {
  worker_login_target "${1:-}"
  case "$(worker_kind "$WORKERS_DIR/$1")" in
    codex) do_login_codex_start ;;
    gemini) do_login_gemini_start ;;
    grok) do_login_grok_start ;;
    *) do_login_claude_start ;;
  esac
}
do_worker_login_code() {
  worker_login_target "${1:-}"
  case "$(worker_kind "$WORKERS_DIR/$1")" in
    codex) do_login_codex_code ;;
    gemini) do_login_gemini_code ;;
    grok) do_login_grok_wait ;;
    *) do_login_claude_code ;;
  esac
}
do_worker_login_cancel() {
  worker_login_target "${1:-}"
  end_login "$CLAUDE_LOGIN_SESSION"
  [[ "$(worker_kind "$WORKERS_DIR/$1")" == gemini ]] && rm -rf -- "${LOGIN_CONFIG_DIR:?}/$GEMINI_SIGNIN_DIR"
  api_ok '{"cancelled":true}'
}

# The Codex and Gemini CLIs install on first use (npm into ~/.local, on the sessions' PATH); Grok through xAI's official installer.
ensure_cli() {  # <binary> <npm package> (grok: no package)
  if [[ "$1" == grok ]]; then
    if ! command -v grok >/dev/null 2>&1; then
      timeout 300 env -u ANTHROPIC_API_KEY -u GROK_DEPLOYMENT_KEY GROK_BIN_DIR="$HOME/.local/bin" \
        bash -c 'curl -fsSL https://x.ai/cli/install.sh | bash' >/dev/null 2>&1 || true
      hash -r
    fi
    command -v grok >/dev/null 2>&1 && timeout 30 grok --version >/dev/null 2>&1 ||
      api_err internal "Couldn't install the Grok CLI on the server. Check that the server can reach x.ai, then try again."
    return 0
  fi
  command -v "$1" >/dev/null 2>&1 && return 0
  command -v npm >/dev/null 2>&1 || api_err internal "Installing $1 needs npm, which isn't on the server."
  timeout 300 npm install -g --prefix "$HOME/.local" "$2" >/dev/null 2>&1 || true
  command -v "$1" >/dev/null 2>&1 || api_err internal "Couldn't install $1 ($2) on the server."
}

# Waits for the first URL in a login pane. Returns it in LOGIN_URL.
login_wait_url() {  # <session> <seconds> [enter-on-pattern]
  local i text="" k
  LOGIN_URL=""
  for ((i = 0; i < $2 * 2; i++)); do
    sleep 0.5
    text="$(pane_text "$1")"
    LOGIN_URL="$(grep -oE 'https://[^[:space:]]+' <<<"$text" | grep -vE 'docs|github\.com|gemini\.google\.com/?$' | head -n 1 | tr -d '\r')"
    [[ -n "$LOGIN_URL" ]] && break
    grep -q '\[exit ' <<<"$text" && break
    # first-run prompts (trust this folder, pick the Google sign-in): the default answer is the right one
    [[ -n "${3:-}" ]] && grep -qiE "$3" <<<"$text" && { tmux send-keys -t "=$1:" Enter; sleep 1; }
  done
  LOGIN_PANE="$(tail -n 15 <<<"$text")"
}

# ChatGPT (Codex): plain `codex login` listens on 127.0.0.1:1455 and prints an OpenAI link. After sign-in the phone's browser is sent to
# http://127.0.0.1:1455/auth/callback?... which only exists on the server, so the user pastes that address back and we fetch it here.
# (Device codes are an account setting OpenAI refuses on some accounts, so they are not used.)
do_login_codex_start() {
  need tmux; ensure_cli codex @openai/codex
  start_login_session "$CLAUDE_LOGIN_SESSION" "$(command -v codex)" login || api_err internal "Could not start the login session."
  login_wait_url "$CLAUDE_LOGIN_SESSION" 30
  if [[ -z "$LOGIN_URL" ]]; then
    end_login "$CLAUDE_LOGIN_SESSION"
    api_err internal "No login URL appeared within 30 s." "$(jq -cn --arg t "$LOGIN_PANE" '{pane:$t}')"
  fi
  api_ok "$(jq -cn --arg u "$LOGIN_URL" --arg s "$CLAUDE_LOGIN_SESSION" '{url:$u, paste_url:true, session:$s}')"
}

do_login_codex_code() {
  local url
  url="$(read_secret_line)"
  exec 0</dev/null
  url="${url//[[:space:]]/}"
  [[ "$url" =~ ^https?://(localhost|127\.0\.0\.1):1455(/auth/callback\?[A-Za-z0-9%\&=._~+/-]{1,3000})$ ]] ||
    api_err invalid_name "Paste the whole address of the page that failed to load (it starts with http://localhost:1455/auth/callback)."
  tmux has-session -t "=$CLAUDE_LOGIN_SESSION" 2>/dev/null || api_err not_logged_in_claude "The login session expired. Start the sign-in again."
  curl -s --max-time 20 -o /dev/null "http://127.0.0.1:1455${BASH_REMATCH[2]}" || true
  do_login_device_wait codex
}

# Success = the CLI wrote its login file under the worker's home.
do_login_device_wait() {  # <codex>
  local w="${CLAUDE_LOGIN_SESSION#worker-login-}" i text=""
  exec 0</dev/null
  for ((i = 0; i < 45; i++)); do
    worker_signed "$WORKERS_DIR/$w" && { end_login "$CLAUDE_LOGIN_SESSION"; api_ok '{"logged_in":true}'; }
    tmux has-session -t "=$CLAUDE_LOGIN_SESSION" 2>/dev/null || break
    sleep 1
  done
  text="$(pane_text "$CLAUDE_LOGIN_SESSION")"
  api_err not_logged_in_claude "Login did not complete. Start the sign-in again." "$(jq -cn --arg t "$(tail -n 15 <<<"$text")" '{pane:$t}')"
}

# Grok account (the user's subscription): `grok login --device-code` prints a link and a code, then waits until the page is approved and exits.
do_login_grok_start() {
  need tmux; ensure_cli grok
  LOGIN_HOME="$LOGIN_CONFIG_DIR"
  start_login_session "$CLAUDE_LOGIN_SESSION" "$(command -v grok)" login --device-code || api_err internal "Could not start the login session."
  login_wait_url "$CLAUDE_LOGIN_SESSION" 30
  local i code=""
  if [[ -n "$LOGIN_URL" ]]; then
    for ((i = 0; i < 20; i++)); do   # the code is printed a moment after the link
      code="$(pane_text "$CLAUDE_LOGIN_SESSION" | sed -n '/Confirm this code/,$p' | grep -oE '\b[A-Z0-9]{4}-[A-Z0-9]{4}\b' | head -n 1 || true)"
      [[ -n "$code" ]] && break
      sleep 0.5
    done
    LOGIN_PANE="$(pane_text "$CLAUDE_LOGIN_SESSION" | tail -n 15 || true)"
  fi
  if [[ -z "$LOGIN_URL" || -z "$code" ]]; then
    end_login "$CLAUDE_LOGIN_SESSION"
    api_err internal "Grok didn't show a sign-in link and code." "$(jq -cn --arg t "$LOGIN_PANE" '{pane:$t}')"
  fi
  api_ok "$(jq -cn --arg u "$LOGIN_URL" --arg c "$code" --arg s "$CLAUDE_LOGIN_SESSION" '{url:$u, code:$c, session:$s}')"
}

# Success = `grok login` itself exited 0. worker_signed can't be the test: a worker that has an API key or an older login would count
# as finished before the user approved anything. login_pending = not approved yet, ask again (the session stays up).
# The answer can be asked for again: the phone often loses its connection while the browser is in front, and an orphaned wait must not
# end the session under the app's retry. So the session stays after the exit; the app ends it (worker-login-cancel) or it goes by itself in 15 min.
do_login_grok_wait() {
  local i text secs=120
  [[ "${CLAUDERC_GROK_LOGIN_WAIT:-}" =~ ^[0-9]+$ ]] && secs="$CLAUDERC_GROK_LOGIN_WAIT"   # the tests' short wait
  exec 0</dev/null
  for ((i = 0; i < secs; i++)); do
    tmux has-session -t "=$CLAUDE_LOGIN_SESSION" 2>/dev/null || api_err login_failed "This sign-in has ended. Start the sign-in again."
    text="$(pane_text "$CLAUDE_LOGIN_SESSION")"
    if grep -q '\[exit 0\]' <<<"$text"; then
      if [[ -s "$LOGIN_CONFIG_DIR/$GROK_AUTH_FILE" ]]; then
        chmod 600 -- "$LOGIN_CONFIG_DIR/$GROK_AUTH_FILE"
        api_ok '{"logged_in":true}'
      fi
      api_err login_failed "Grok finished signing in, but its login file isn't where this server looks for it ($GROK_AUTH_FILE)." "$(jq -cn --arg t "$(tail -n 15 <<<"$text")" '{pane:$t}')"
    fi
    if grep -q '\[exit ' <<<"$text"; then
      api_err login_failed "Grok didn't finish signing in (the code may have expired). Start the sign-in again." "$(jq -cn --arg t "$(tail -n 15 <<<"$text")" '{pane:$t}')"
    fi
    sleep 1
  done
  api_err login_pending "Still waiting for you to approve the sign-in in your browser."
}

# gemini_select_auth <home> <oauth-personal|gemini-api-key>: tell the CLI which login to use, keeping its other settings. Runs outside
# the sandbox while a worker can write this folder, so a link it planted there is removed, never followed.
gemini_select_auth() {
  local g="$1/.gemini" f new
  [[ -L "$g" ]] && rm -f -- "$g"
  mkdir -p -- "$g"
  f="$g/settings.json"; new="$g/.settings.$$.new"
  rm -f -- "$new"
  if [[ -f "$f" && ! -L "$f" ]]; then
    jq -c --arg t "$2" 'if type == "object" then . else {} end | .security.auth.selectedType = $t' "$f" >"$new" 2>/dev/null || : >"$new"
  fi
  [[ -s "$new" ]] || jq -cn --arg t "$2" '{security:{auth:{selectedType:$t}}}' >"$new"
  mv -fT -- "$new" "$f"
}

# Gemini with a Google account: the interactive CLI in a tmux pane prints a link and "Enter the authorization code:"; Google's page shows a
# code the user pastes back. (A headless run can't do this: it stops with "Manual authorization is required".) It runs in a folder of its own:
# a CLI that finds a cached login shows no link at all, and a re-sign-in must not cost the worker its current login until the new one exists.
# `timeout`: this pane would otherwise wait for a code for ever.
do_login_gemini_start() {
  need tmux; ensure_cli gemini @google/gemini-cli
  local signin="$LOGIN_CONFIG_DIR/$GEMINI_SIGNIN_DIR" i text="" url=""
  end_login "$CLAUDE_LOGIN_SESSION"
  rm -rf -- "$signin"
  (umask 077; mkdir -p -- "$signin") || api_err internal "Couldn't prepare the sign-in."
  gemini_select_auth "$signin" oauth-personal
  LOGIN_CONFIG_DIR="$signin" LOGIN_HOME="$signin"
  start_login_session "$CLAUDE_LOGIN_SESSION" "$(command -v timeout)" --foreground 900 "$(command -v gemini)" --skip-trust || api_err internal "Could not start the login session."
  for ((i = 0; i < 90; i++)); do
    sleep 0.5
    text="$(pane_text "$CLAUDE_LOGIN_SESSION")"
    url="$(grep -oE 'https://accounts\.google\.com/[^[:space:]]+' <<<"$text" | tail -n 1 | tr -d '\r' || true)"
    [[ -n "$url" ]] && break
    grep -q '\[exit ' <<<"$text" && break
  done
  if [[ -z "$url" ]]; then
    end_login "$CLAUDE_LOGIN_SESSION"
    rm -rf -- "$signin"
    api_err login_failed "Gemini didn't show a Google sign-in link." "$(jq -cn --arg t "$(tail -n 15 <<<"$text")" '{pane:$t}')"
  fi
  api_ok "$(jq -cn --arg u "$url" --arg s "$CLAUDE_LOGIN_SESSION" '{url:$u, session:$s, paste_code:true}')"
}

# The CLI wrote its login into the sign-in folder: it becomes the worker's login. unverified: the file name after a real sign-in, and that headless runs reuse it.
gemini_login_finish() {  # <worker home>
  local signin="$1/$GEMINI_SIGNIN_DIR"
  sleep 0.5   # the CLI may still be writing it
  end_login "$CLAUDE_LOGIN_SESSION"
  gemini_select_auth "$1" oauth-personal
  mv -fT -- "$signin/$GEMINI_AUTH_FILE" "$1/$GEMINI_AUTH_FILE" || api_err internal "Couldn't save the Google sign-in."
  chmod 600 -- "$1/$GEMINI_AUTH_FILE"
  [[ -f "$signin/.gemini/google_accounts.json" && ! -L "$signin/.gemini/google_accounts.json" ]] && mv -fT -- "$signin/.gemini/google_accounts.json" "$1/.gemini/google_accounts.json"
  rm -rf -- "$signin"
  api_ok '{"logged_in":true}'
}

# Lines that mean the CLI refused the code. The URL line is left out: its random parts could spell one of these words.
gemini_login_refusals() { grep -v 'https://' <<<"$1" | grep -ciE 'invalid|error|failed|expired' || true; }

do_login_gemini_code() {
  local code i text="" before now home="$LOGIN_CONFIG_DIR"
  local creds="$home/$GEMINI_SIGNIN_DIR/$GEMINI_AUTH_FILE"
  code="$(read_secret_line)"
  exec 0</dev/null
  code="${code//[[:space:]]/}"
  [[ "$code" =~ ^[A-Za-z0-9/_.~=+#-]{8,512}$ ]] || api_err invalid_name "That doesn't look like the code from Google. Check you copied all of it."
  tmux has-session -t "=$CLAUDE_LOGIN_SESSION" 2>/dev/null || api_err login_failed "This sign-in has ended. Start the sign-in again."
  # The folder started empty, so any login in it is new. Already there = an earlier code was accepted after its answer gave up.
  [[ -s "$creds" && ! -L "$creds" ]] && gemini_login_finish "$home"
  text="$(pane_text "$CLAUDE_LOGIN_SESSION")"
  before="$(gemini_login_refusals "$text")"
  tmux send-keys -t "=$CLAUDE_LOGIN_SESSION:" -l -- "$code"
  tmux send-keys -t "=$CLAUDE_LOGIN_SESSION:" Enter
  for ((i = 0; i < 45; i++)); do
    sleep 1
    [[ -s "$creds" && ! -L "$creds" ]] && gemini_login_finish "$home"
    text="$(pane_text "$CLAUDE_LOGIN_SESSION")"
    grep -q '\[exit ' <<<"$text" && break
    now="$(gemini_login_refusals "$text")"
    ((now > before)) && break
  done
  sleep 2
  [[ -s "$creds" && ! -L "$creds" ]] && gemini_login_finish "$home"
  text="$(pane_text "$CLAUDE_LOGIN_SESSION")"
  if grep -q '\[exit ' <<<"$text" || ! tmux has-session -t "=$CLAUDE_LOGIN_SESSION" 2>/dev/null; then   # it gave up: only a new sign-in can work now
    end_login "$CLAUDE_LOGIN_SESSION"
    rm -rf -- "${home:?}/$GEMINI_SIGNIN_DIR"
  fi
  text="${text//"$code"/[code]}"
  api_err login_failed "That code didn't work. Check you copied all of it, or start the sign-in again." "$(jq -cn --arg t "$(tail -n 15 <<<"$text")" '{pane:$t}')"
}

# Gemini and Grok: the key (from Google AI Studio / console.x.ai) comes on stdin and is kept in the worker's home, mode 600; clauderc-team hands it to the CLI.
do_worker_set_key() {
  local name="${1:-}" key dir kind
  key="$(read_secret_line)"
  exec 0</dev/null
  worker_exists "$name"
  kind="$(worker_kind "$WORKERS_DIR/$name")"
  [[ "$kind" == gemini || "$kind" == grok ]] || api_err invalid_name "Only Gemini and Grok workers use an API key."
  key="${key//[[:space:]]/}"
  if [[ "$kind" == grok ]]; then
    [[ "$key" =~ ^xai-[A-Za-z0-9_.-]{16,200}$ ]] || api_err invalid_name "That isn't an xAI API key: they start with xai-. Create one at console.x.ai (API Keys)."
    ensure_cli grok
    dir="$WORKERS_DIR/$name/home"
    (umask 077; printf '%s\n' "$key" >"$dir/xai-api-key.new" && mv -f "$dir/xai-api-key.new" "$dir/xai-api-key") || api_err internal "Couldn't save the key."
    api_ok "$(jq -cn --arg n "$name" '{saved:$n}')"
  fi
  [[ "$key" =~ ^[A-Za-z0-9._-]{20,200}$ ]] || api_err invalid_name "That doesn't look like a Gemini API key."
  ensure_cli gemini @google/gemini-cli
  dir="$WORKERS_DIR/$name/home"
  (umask 077; printf '%s\n' "$key" >"$dir/gemini-api-key.new" && mv -f "$dir/gemini-api-key.new" "$dir/gemini-api-key")
  # A Google account login stays and wins over the key (same rule as Grok): clauderc-team picks again before each run.
  [[ -s "$dir/$GEMINI_AUTH_FILE" ]] || gemini_select_auth "$dir" gemini-api-key
  api_ok "$(jq -cn --arg n "$name" '{saved:$n}')"
}

do_login_github() {
  local token err user need_scopes
  token="$(read_secret_line)"
  exec 0</dev/null
  token="${token//[[:space:]]/}"
  [[ "$token" =~ ^[A-Za-z0-9_]{20,255}$ ]] || api_err invalid_name "That doesn't look like a GitHub token."
  need gh
  if ! err="$(printf '%s\n' "$token" | t 30 gh auth login --hostname github.com --git-protocol https --with-token 2>&1)"; then
    api_err not_logged_in_github "GitHub didn't accept that token: $(tail -n 2 <<<"$err")"
  fi
  unset token
  gh auth setup-git >/dev/null 2>&1 </dev/null || true
  user="$(gh api user --jq .login 2>/dev/null </dev/null)"
  [[ -n "$user" ]] || api_err not_logged_in_github "Token saved, but GitHub login still fails."
  GH_USER="$user"
  git_identity >/dev/null 2>&1 || true
  rm -f "$CACHE_DIR/repos.json"
  need_scopes="$(missing_scopes)"
  if [[ -n "$need_scopes" ]]; then
    api_err missing_scopes "Your GitHub token is missing scopes: $need_scopes" \
      "$(tr ' ' '\n' <<<"$need_scopes" | grep -v '^$' | jq -R . | jq -sc --arg u "$user" '{missing:., user:$u}')"
  fi
  api_ok "$(jq -cn --arg u "$user" '{logged_in:true, user:$u}')"
}

do_login_aws_keys() {
  local key_id secret region profile csv err ident
  key_id="$(read_secret_line)"; secret="$(read_secret_line)"; region="$(read_secret_line)"
  exec 0</dev/null
  key_id="${key_id//[[:space:]]/}" secret="${secret//[[:space:]]/}" region="${region//[[:space:]]/}"
  [[ -z "$region" ]] && region="$AWS_DEFAULT_REGION_NAME"
  [[ "$key_id" =~ ^[A-Z0-9]{16,128}$ ]] || api_err invalid_name "That access key ID doesn't look right."
  [[ "$secret" =~ ^[A-Za-z0-9/+=]{16,128}$ ]] || api_err invalid_name "That secret key doesn't look right."
  [[ "$region" =~ ^[a-z0-9-]{2,32}$ ]] || api_err invalid_name "That region doesn't look right."
  need aws
  # `aws configure import` reads the secret from a file, so it never shows up
  # in the process list the way `aws configure set <secret>` would.
  profile="${AWS_PROFILE_NAME:-default}"
  csv="$(mktemp "$API_STATE_DIR/awskeys.XXXXXX")"
  trap 'rc=$?; rm -f "$csv"; (exit $rc); on_exit' EXIT
  chmod 600 "$csv"
  printf 'User Name,Access key ID,Secret access key\n%s,%s,%s\n' "$profile" "$key_id" "$secret" >"$csv"
  unset secret
  err="$(t 30 aws configure import --csv "file://$csv" --skip-invalid 2>&1 </dev/null)"
  local rc=$?
  rm -f "$csv"
  ((rc == 0)) || api_err internal "Saving keys failed (AWS CLI v2 is required): $(tail -n 2 <<<"$err")"
  aws configure set region "$region" --profile "$profile" </dev/null >/dev/null 2>&1
  aws configure set output json --profile "$profile" </dev/null >/dev/null 2>&1
  ident="$(t 20 aws sts get-caller-identity "${AWS_ARGS[@]}" --output json 2>/dev/null </dev/null)"
  [[ -n "$ident" ]] || api_err not_logged_in_aws "Keys saved, but AWS rejected them."
  api_ok "$(jq -c --arg r "$region" '{logged_in:true, account:.Account, arn:.Arn, region:$r}' <<<"$ident")"
}

do_login_aws_sso_start() {
  need aws
  need tmux
  aws_sso_configured ||
    api_err not_logged_in_aws "AWS SSO isn't configured on the server yet. Use access keys, or run 'aws configure sso --use-device-code' there once." '{"sso_configured":false}'
  start_login_session "$AWS_LOGIN_SESSION" "$(command -v aws)" sso login --use-device-code --no-browser "${AWS_ARGS[@]}" ||
    api_err internal "Could not start the SSO login."
  local i text="" url="" code=""
  for ((i = 0; i < 60; i++)); do
    sleep 0.5
    text="$(pane_text "$AWS_LOGIN_SESSION")"
    url="$(grep -oE 'https://[^[:space:]]+' <<<"$text" | tail -n 1)"
    code="$(grep -oE '\b[A-Z0-9]{4}-[A-Z0-9]{4}\b' <<<"$text" | tail -n 1)"
    [[ -n "$url" && -n "$code" ]] && break
    grep -q '\[exit ' <<<"$text" && break
  done
  if [[ -z "$url" ]]; then
    end_login "$AWS_LOGIN_SESSION"
    api_err internal "No SSO URL appeared within 30 s." "$(jq -cn --arg t "$(tail -n 15 <<<"$text")" '{pane:$t}')"
  fi
  api_ok "$(jq -cn --arg u "$url" --arg c "$code" '{url:$u, code:(if $c=="" then null else $c end)}')"
}

do_login_gitlab() {
  local token host err user
  token="$(read_secret_line)"; host="$(read_secret_line)"
  exec 0</dev/null
  token="${token//[[:space:]]/}" host="${host//[[:space:]]/}"
  [[ -z "$host" ]] && host="gitlab.com"
  [[ "$token" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{19,254}$ ]] || api_err invalid_name "That doesn't look like a GitLab token."
  [[ "$host" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,252}(:[0-9]{1,5})?$ ]] || api_err invalid_name "That GitLab host doesn't look right."
  need glab
  if ! err="$(printf '%s\n' "$token" | t 30 glab auth login --hostname "$host" --stdin 2>&1)"; then
    api_err not_logged_in "GitLab didn't accept that token: $(tail -n 2 <<<"$err")"
  fi
  unset token
  user="$(t 15 glab api user --hostname "$host" 2>/dev/null </dev/null | jq -r '.username // empty' 2>/dev/null)"
  [[ -n "$user" ]] || api_err not_logged_in "Token saved, but GitLab login still fails."
  api_ok "$(jq -cn --arg u "$user" '{logged_in:true, user:$u}')"
}

do_login_docker() {
  local reg user token err
  reg="$(read_secret_line)"; user="$(read_secret_line)"; token="$(read_secret_line)"
  exec 0</dev/null
  reg="${reg//[[:space:]]/}" user="${user//[[:space:]]/}" token="${token//[[:space:]]/}"
  [[ -z "$reg" ]] && reg="docker.io"
  [[ "$reg" =~ ^[a-z0-9][a-z0-9.-]{0,252}(:[0-9]{1,5})?$ ]] || api_err invalid_name "That registry doesn't look right."
  [[ "$user" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]{0,99}$ ]] || api_err invalid_name "That username doesn't look right."
  [[ "$token" =~ ^[^[:space:]]{8,512}$ ]] || api_err invalid_name "That token or password doesn't look right."
  need docker
  if ! err="$(printf '%s\n' "$token" | t 30 docker login "$reg" -u "$user" --password-stdin 2>&1)"; then
    api_err not_logged_in "The registry didn't accept that login: $(tail -n 2 <<<"$err")"
  fi
  unset token
  api_ok "$(jq -cn --arg r "$reg" --arg u "$user" '{logged_in:true, user:$u, registry:$r}')"
}

# ---- Token services ----------------------------------------------------------
# CLIs that read a token from the environment. The token is checked against
# the provider's API, then kept in a mode-600 env file that ~/.bashrc loads
# (Claude Code picks up the shell's environment from it).

# svc_def <id>: SVC_VARS (env var names, in stdin order), SVC_RES (a regex per
# var), SVC_CLI (binary to look for; empty = none needed), SVC_KEYFILE (the
# credential is a service-account JSON file instead of a token).
svc_def() {
  SVC_CLI="" SVC_KEYFILE="" SVC_VARS=() SVC_RES=()
  local tok='^[A-Za-z0-9_-]{20,300}$'
  case "$1" in
    # User tokens, or account tokens (cfat_…) with their account ID (optional var).
    cloudflare) SVC_VARS=(CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID) SVC_RES=('^[A-Za-z0-9_-]{30,100}$' '^([0-9a-f]{32})?$') ;;
    vercel) SVC_VARS=(VERCEL_TOKEN) SVC_RES=("$tok") SVC_CLI=vercel ;;
    netlify) SVC_VARS=(NETLIFY_AUTH_TOKEN) SVC_RES=("$tok") SVC_CLI=netlify ;;
    fly) SVC_VARS=(FLY_API_TOKEN) SVC_RES=('^FlyV1 [A-Za-z0-9_+/=,-]{20,8000}$') SVC_CLI=flyctl ;;
    railway) SVC_VARS=(RAILWAY_API_TOKEN) SVC_RES=("$tok") SVC_CLI=railway ;;
    supabase) SVC_VARS=(SUPABASE_ACCESS_TOKEN) SVC_RES=("$tok") SVC_CLI=supabase ;;
    neon) SVC_VARS=(NEON_API_KEY) SVC_RES=("$tok") SVC_CLI=neon ;;
    npm) SVC_VARS=(NPM_TOKEN) SVC_RES=('^npm_[A-Za-z0-9]{20,100}$') SVC_CLI=npm ;;
    stripe) SVC_VARS=(STRIPE_API_KEY) SVC_RES=('^(sk|rk)_(test|live)_[A-Za-z0-9]{10,250}$') SVC_CLI=stripe ;;
    huggingface) SVC_VARS=(HF_TOKEN) SVC_RES=('^hf_[A-Za-z0-9]{20,100}$') SVC_CLI=hf ;;
    b2) SVC_VARS=(B2_APPLICATION_KEY_ID B2_APPLICATION_KEY) SVC_RES=('^[A-Za-z0-9]{12,40}$' '^[A-Za-z0-9/+]{20,80}$') SVC_CLI=b2 ;;
    gcp) SVC_VARS=(CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE CLOUDSDK_CORE_PROJECT) SVC_KEYFILE=gcp-key.json SVC_CLI=gcloud ;;
    firebase) SVC_VARS=(GOOGLE_APPLICATION_CREDENTIALS) SVC_KEYFILE=firebase-key.json SVC_CLI=firebase ;;
    # Google Play Developer API: one service-account key, handed to the common
    # tools: a path for fastlane (SUPPLY_JSON_KEY) and others, the contents for
    # Gradle Play Publisher (ANDROID_PUBLISHER_CREDENTIALS).
    googleplay) SVC_VARS=(GOOGLE_PLAY_JSON_KEY SUPPLY_JSON_KEY ANDROID_PUBLISHER_CREDENTIALS) SVC_KEYFILE=googleplay-key.json ;;
    # Signed in with youtube-login-start / -poll (Google's device flow), not login-token.
    youtube) SVC_VARS=(YOUTUBE_REFRESH_TOKEN YOUTUBE_CLIENT_ID YOUTUBE_CLIENT_SECRET) SVC_CLI=youtube-upload ;;
    mxroute) SVC_VARS=(MXROUTE_API_KEY MXROUTE_SERVER MXROUTE_USERNAME)
      SVC_RES=('^[A-Za-z0-9]{16,64}$' '^[a-z0-9][a-z0-9.-]{2,252}$' '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') ;;
    # OVHcloud API: the region (ovh-eu, ovh-ca or ovh-us) and the three values of a token made at api.ovh.com/createToken.
    ovh) SVC_VARS=(OVH_ENDPOINT OVH_APPLICATION_KEY OVH_APPLICATION_SECRET OVH_CONSUMER_KEY)
      SVC_RES=('^ovh-(eu|ca|us)$' '^[A-Za-z0-9]{8,64}$' '^[A-Za-z0-9]{16,64}$' '^[A-Za-z0-9]{16,64}$') ;;
    *) return 1 ;;
  esac
}

# curl_auth <header> [curl args…] <url>: the header travels in curl's config on
# stdin, so the secret never shows up in the process list.
curl_auth() {
  local hdr="$1"; shift
  printf 'header = "%s"\n' "$hdr" | curl -fsS --max-time 15 -K - "$@" 2>/dev/null
}

# svc_verify <id> <values…>: prints who the credential belongs to; fails if the
# provider rejects it.
svc_verify() {
  local id="$1" r; shift
  case "$id" in
    cloudflare)  # account tokens verify under their account, user tokens under /user
      if [[ -n "${2:-}" ]]; then r="accounts/$2"; else r="user"; fi
      curl_auth "Authorization: Bearer $1" "https://api.cloudflare.com/client/v4/$r/tokens/verify" |
        jq -er --arg k "${r%%/*}" 'select(.success == true) | if $k == "user" then "user token" else "account token" end' ;;
    vercel) curl_auth "Authorization: Bearer $1" https://api.vercel.com/v2/user | jq -er '.user.username' ;;
    netlify) curl_auth "Authorization: Bearer $1" -A "cLaudeRC" https://api.netlify.com/api/v1/user | jq -er '.email' ;;
    fly) echo "token saved (Fly checks it on first use)" ;;
    railway) curl_auth "Authorization: Bearer $1" -H 'Content-Type: application/json' \
      -d '{"query":"query { me { email } }"}' https://backboard.railway.com/graphql/v2 | jq -er '.data.me.email' ;;
    supabase) curl_auth "Authorization: Bearer $1" https://api.supabase.com/v1/profile |
      jq -er '.username // .primary_email' ;;
    neon) r="$(curl_auth "Authorization: Bearer $1" -H 'Accept: application/json' https://console.neon.tech/api/v2/users/me)" &&
      jq -er '.email' <<<"$r" ||
      { curl_auth "Authorization: Bearer $1" -H 'Accept: application/json' https://console.neon.tech/api/v2/projects >/dev/null &&
        echo "API key OK"; } ;;
    npm) curl_auth "Authorization: Bearer $1" https://registry.npmjs.org/-/whoami | jq -er '.username' ;;
    stripe) curl_auth "Authorization: Bearer $1" https://api.stripe.com/v1/balance |
      jq -er 'select(.object == "balance") | if .livemode then "live mode" else "test mode" end' ;;
    huggingface) curl_auth "Authorization: Bearer $1" https://huggingface.co/api/whoami-v2 | jq -er '.name' ;;
    b2) printf 'user = "%s:%s"\n' "$1" "$2" |
      curl -fsS --max-time 15 -K - https://api.backblazeb2.com/b2api/v4/b2_authorize_account 2>/dev/null |
      jq -er '"account " + .accountId' ;;
    mxroute) printf 'header = "X-API-Key: %s"\nheader = "X-Server: %s"\nheader = "X-Username: %s"\n' "$1" "$2" "$3" |
      curl -fsS --max-time 15 -K - https://api.mxroute.com/domains >/dev/null 2>&1 && echo "$3@$2" ;;
    # A signed GET of /auth/currentCredential, which any validated consumer key may read (no access rule needed).
    ovh) local base ts
      case "$1" in ovh-eu) base=https://eu.api.ovh.com/1.0 ;; ovh-ca) base=https://ca.api.ovh.com/1.0 ;; ovh-us) base=https://api.us.ovhcloud.com/1.0 ;; *) return 1 ;; esac
      ts="$(curl -fsS --max-time 10 "$base/auth/time" 2>/dev/null)" && [[ "$ts" =~ ^[0-9]+$ ]] || return 1
      printf 'header = "X-Ovh-Application: %s"\nheader = "X-Ovh-Consumer: %s"\nheader = "X-Ovh-Timestamp: %s"\nheader = "X-Ovh-Signature: $1$%s"\n' \
        "$2" "$4" "$ts" "$(printf '%s+%s+GET+%s/auth/currentCredential++%s' "$3" "$4" "$base" "$ts" | sha1sum | cut -d' ' -f1)" |
        curl -fsS --max-time 15 -K - "$base/auth/currentCredential" 2>/dev/null | jq -er 'select(.status == "validated") | "OVH key valid until " + (.expiration // "it is revoked")' ;;
    googleplay) jq -e 'select(.type == "service_account" and .client_email and .private_key)' <<<"$1" >/dev/null &&
      sa_token_ok "$1" https://www.googleapis.com/auth/androidpublisher && jq -r '.client_email' <<<"$1" ;;
    gcp | firebase) jq -er 'select(.type == "service_account" and .project_id and .client_email) | .client_email' <<<"$1" ;;
  esac
}

# ensure_env_hook: make the saved tokens reach Claude sessions.
# Claude sessions don't read ~/.bashrc (tmux starts claude directly, and its
# shell snapshot keeps only functions, aliases and PATH). Claude Code's own
# settings do reach everything: the "env" block of ~/.claude/settings.json is
# set on the claude process itself, so commands Claude runs AND MCP servers
# (including ${VAR} in .mcp.json) see it. So the env file is mirrored there,
# the file is kept mode 600, and names we added before but no longer have are
# removed. The .bashrc line is kept for your own terminal. Applies when a
# session (re)starts.
ensure_env_hook() { with_state_lock ensure_env_hook_locked; }   # locked: an overlapping set_env must not be mirrored stale
ensure_env_hook_locked() {
  [[ -f "$SERVICES_ENV" ]] || return 0
  grep -qF "$SERVICES_ENV_HOOK" "$HOME/.bashrc" 2>/dev/null || printf '\n%s\n' "$SERVICES_ENV_HOOK" >>"$HOME/.bashrc"
  local f="$HOME/.claude/settings.json" managed="$LAUNCHER_CONFIG_DIR/settings-env-names" tmp vars line old
  vars="$(while IFS= read -r line; do
      [[ "$line" =~ ^export\ ([A-Z_][A-Z0-9_]*)=\'(.*)\'$ ]] && jq -cn --arg k "${BASH_REMATCH[1]}" --arg v "${BASH_REMATCH[2]}" '{($k):$v}'
    done <"$SERVICES_ENV" | jq -sc 'add // {}')"
  mkdir -p "$HOME/.claude"
  [[ -s "$f" ]] || echo '{}' >"$f"
  jq -e . "$f" >/dev/null 2>&1 || return 0   # never overwrite a settings file we can't parse
  tmp="$(mktemp "$f.XXXXXX")" || return 0
  old='[]'
  [[ -f "$managed" ]] && old="$(jq -Rsc 'split("\n") | map(select(. != ""))' "$managed")"
  jq --argjson v "$vars" --argjson old "$old" '
    .env = (((.env // {}) | with_entries(select((.key as $k | $old | index($k)) | not))) + $v)' "$f" >"$tmp" &&
    { cmp -s "$tmp" "$f" || { chmod 600 "$tmp"; mv "$tmp" "$f"; }; jq -r 'keys[]' <<<"$vars" >"$managed"; }   # rewrite (atomically) only on change
  rm -f "$tmp"
}

# ensure_push_hook: run claude-push when a session asks something (Notification)
# or finishes (Stop), and for live progress (UserPromptSubmit, TodoWrite). Added once, found again by the command; never touches a
# settings file we can't parse. Applies when a session (re)starts.
ensure_push_hook() {
  local f="$HOME/.claude/settings.json" bin="$HOME/.local/bin/claude-push" tmp
  [[ -x "$bin" && -f "$PUSH_CONFIG" && -s "$f" ]] || return 0
  jq -e . "$f" >/dev/null 2>&1 || return 0
  tmp="$(mktemp "$f.XXXXXX")" || return 0
  jq --arg c "$bin" '
    reduce ("Notification", "Stop", "UserPromptSubmit", "PostToolUse") as $e (.;
      if ([.hooks[$e][]?.hooks[]?.command] | index($c)) then .
      else .hooks[$e] = ((.hooks[$e] // []) + [(if $e == "PostToolUse" then {matcher:"TodoWrite"} else {} end) + {hooks:[{type:"command", command:$c}]}]) end)' "$f" >"$tmp" &&
    { cmp -s "$tmp" "$f" || { chmod 600 "$tmp"; mv "$tmp" "$f"; }; }
  rm -f "$tmp"
}

# sa_token_ok <service-account JSON> <scope>: sign a JWT with the key and ask
# Google for an access token, which proves the key exists and isn't revoked.
# (It can't prove Play Console access; that needs a package name.)
sa_token_ok() {
  local d email now hdr claims sig tok
  command -v openssl >/dev/null 2>&1 || return 0   # can't check here: accept the well-formed key
  d="$(mktemp -d)" && chmod 700 "$d"
  jq -r '.private_key' <<<"$1" >"$d/k.pem"; chmod 600 "$d/k.pem"
  email="$(jq -r '.client_email' <<<"$1")"; now="$(date +%s)"
  b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
  hdr="$(printf '{"alg":"RS256","typ":"JWT"}' | b64)"
  claims="$(jq -cn --arg e "$email" --arg s "$2" --argjson n "$now" \
    '{iss:$e, scope:$s, aud:"https://oauth2.googleapis.com/token", iat:$n, exp:($n + 600)}' | b64)"
  sig="$(printf '%s.%s' "$hdr" "$claims" | openssl dgst -sha256 -sign "$d/k.pem" 2>/dev/null | b64)"
  rm -rf "$d"
  [[ -n "$sig" ]] || return 1
  tok="$(printf 'data-urlencode = "grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer"\ndata-urlencode = "assertion=%s.%s.%s"\n' "$hdr" "$claims" "$sig" |
    curl -fsS --max-time 15 -K - https://oauth2.googleapis.com/token 2>/dev/null |
    jq -r '.access_token // empty' 2>/dev/null)"
  [[ -n "$tok" ]]
}

# set_env <VAR> <value>: replace VAR's line in the env file (values are
# regex-checked, so they never contain a quote). An empty value removes it.
set_env() { with_state_lock set_env_locked "$@"; }
set_env_locked() {
  local tmp
  tmp="$(mktemp "$SERVICES_ENV.XXXXXX")"
  chmod 600 "$tmp"
  { grep -v "^export $1=" "$SERVICES_ENV" 2>/dev/null; [[ -z "$2" ]] || printf "export %s='%s'\n" "$1" "$2"; } >"$tmp"
  mv "$tmp" "$SERVICES_ENV"
}

# services_info_set <jq filter> [jq args…]: rewrite services.json (who each token service is logged in as).
services_info_set() { with_state_lock services_info_set_locked "$@"; }
services_info_set_locked() {
  local f="$1" tmp; shift
  tmp="$(mktemp "$SERVICES_INFO.XXXXXX")" || return 1
  { jq -c . "$SERVICES_INFO" 2>/dev/null || echo '{}'; } | jq -c "$@" "$f" >"$tmp" && mv -f "$tmp" "$SERVICES_INFO" || { rm -f "$tmp"; return 1; }
}

# custom_names_edit add|remove <NAME>: the list of names added with set-secret.
custom_names_edit() { with_state_lock custom_names_edit_locked "$@"; }
custom_names_edit_locked() {
  local tmp
  tmp="$(mktemp "$CUSTOM_NAMES.XXXXXX")" || return 1
  { grep -vx -- "$2" "$CUSTOM_NAMES" 2>/dev/null; [[ "$1" != add ]] || echo "$2"; } | sort -u >"$tmp" && mv -f "$tmp" "$CUSTOM_NAMES" || { rm -f "$tmp"; return 1; }
}

# login-token <service>: stdin = one value per SVC_VARS line, or the whole
# service-account JSON for key-file services.
do_login_token() {
  [[ $# -eq 1 && "$1" != youtube ]] && svc_def "$1" || bad_args "usage: login-token <service>"
  local id="$1" who v i vals=() key tmp
  if [[ -n "$SVC_KEYFILE" ]]; then
    key="$(head -c 20000)"
    exec 0</dev/null
    who="$(svc_verify "$id" "$key")" ||
      api_err invalid_name "That isn't a working Google service-account JSON key (Google didn't accept it, or it's not a service-account key)."
    mkdir -p "$LAUNCHER_CONFIG_DIR"
    tmp="$(mktemp "$LAUNCHER_CONFIG_DIR/$SVC_KEYFILE.XXXXXX")"
    chmod 600 "$tmp"
    printf '%s\n' "$key" >"$tmp"
    mv "$tmp" "$LAUNCHER_CONFIG_DIR/$SVC_KEYFILE"
    set_env "${SVC_VARS[0]}" "$LAUNCHER_CONFIG_DIR/$SVC_KEYFILE"
    [[ "$id" == gcp ]] && set_env CLOUDSDK_CORE_PROJECT "$(jq -r '.project_id' <<<"$key" | tr -cd 'a-z0-9-')"
    if [[ "$id" == googleplay ]]; then
      set_env SUPPLY_JSON_KEY "$LAUNCHER_CONFIG_DIR/$SVC_KEYFILE"
      # One line of JSON; a key never contains a single quote, but refuse it if it does.
      key="$(jq -c . <<<"$key")"
      [[ "$key" != *"'"* ]] && set_env ANDROID_PUBLISHER_CREDENTIALS "$key"
    fi
    unset key
  else
    for ((i = 0; i < ${#SVC_VARS[@]}; i++)); do
      v="$(read_secret_line)"
      v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"   # trim
      [[ "$v" =~ ${SVC_RES[$i]} ]] || api_err invalid_name "That ${SVC_VARS[$i]} doesn't look right."
      vals+=("$v")
    done
    exec 0</dev/null
    [[ "$id" == supabase && "${vals[0]}" != sbp_* ]] &&
      api_err invalid_name "That's a project API key. Supabase needs a personal access token (starts with sbp_): Account › Access Tokens."
    [[ "$id" == cloudflare && "${vals[0]}" == cfat_* && -z "${vals[1]}" ]] &&
      api_err invalid_name "That's an account token (cfat_…): add its Account ID too (shown when you created it)."
    need curl
    who="$(svc_verify "$id" "${vals[@]}")" || api_err not_logged_in "The provider didn't accept that. Check it and try again."
    for ((i = 0; i < ${#SVC_VARS[@]}; i++)); do set_env "${SVC_VARS[$i]}" "${vals[$i]}"; done
    unset vals
    # npm reads the token through ~/.npmrc, which expands ${NPM_TOKEN} itself.
    if [[ "$id" == npm ]] && ! grep -qF '//registry.npmjs.org/:_authToken=${NPM_TOKEN}' "$HOME/.npmrc" 2>/dev/null; then
      printf '%s\n' '//registry.npmjs.org/:_authToken=${NPM_TOKEN}' >>"$HOME/.npmrc"
    fi
  fi
  ensure_env_hook
  services_info_set '.[$id] = $w' --arg id "$id" --arg w "$who"
  api_ok "$(jq -cn --arg w "$who" '{logged_in:true, user:$w}')"
}

# Older apps call this name.

# Names that redirect package installs, API traffic or TLS trust for every session are refused (an attacker with the phone key could
# otherwise point pip/npm/the AWS CLI at their own server, or swap the CA bundle).
CUSTOM_NAME_DENY='^(PIP_INDEX_URL|PIP_EXTRA_INDEX_URL|PIP_TRUSTED_HOST|PIP_FIND_LINKS|HF_ENDPOINT|UV_INDEX_URL|UV_DEFAULT_INDEX|UV_EXTRA_INDEX_URL|NPM_CONFIG_REGISTRY|OPENAI_BASE_URL|OPENAI_API_BASE|AWS_ENDPOINT_URL(_[A-Z0-9_]+)?|SSL_CERT_FILE|CURL_CA_BUNDLE|REQUESTS_CA_BUNDLE|NODE_EXTRA_CA_CERTS|DOCKER_HOST|GH_HOST|GITHUB_API_URL|GIT_SSH_COMMAND|HTTP_PROXY|HTTPS_PROXY|ALL_PROXY|NO_PROXY)$'
custom_name_ok() { [[ "$1" =~ $CUSTOM_NAME_RE && "$1" != CLAUDE_* && "$1" != ANTHROPIC_* && ! "$1" =~ $CUSTOM_NAME_DENY ]]; }
# 0 when <NAME> belongs to a built-in service: set-/remove-secret would overwrite or wipe that service's login.
service_var_name() {
  local s v
  [[ "$1" == OVH_* || "$1" == YOUTUBE_* || "$1" == CLOUDSDK_CORE_PROJECT ]] && return 0
  for s in $TOKEN_SERVICES; do
    svc_def "$s" || continue
    for v in "${SVC_VARS[@]}"; do [[ "$v" == "$1" ]] && return 0; done
  done
  return 1
}
# custom_name_check <NAME> <usage>: a name set-/remove-secret may touch, else the call ends.
custom_name_check() {
  custom_name_ok "$1" || bad_args "$2"
  ! service_var_name "$1" || api_err invalid_name "$1 belongs to a built-in service: sign in to that service under Keys instead."
}

# set-secret <NAME>: stdin = the value. For APIs without a built-in service:
# saved like the others, so every Claude session and MCP server sees it.
do_set_secret() {
  [[ $# -eq 1 ]] || bad_args "usage: set-secret <NAME ending in _KEY, _TOKEN, _SECRET, …>"
  custom_name_check "$1" "usage: set-secret <NAME ending in _KEY, _TOKEN, _SECRET, …>"
  local v
  v="$(read_secret_line)"
  exec 0</dev/null
  v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
  [[ -n "$v" && ${#v} -le 4000 && "$v" != *"'"* ]] || api_err invalid_name "The value is empty, too long, or contains a single quote."
  set_env "$1" "$v"
  unset v
  custom_names_edit add "$1"
  ensure_env_hook
  api_ok "$(jq -cn --arg n "$1" '{saved:$n}')"
}

# set-secret-file <NAME>: stdin = a JSON file (e.g. a service-account key),
# base64-encoded. Saved as secret-files/<NAME>.json (mode 600); NAME holds its path.
do_set_secret_file() {
  [[ $# -eq 1 ]] || bad_args "usage: set-secret-file <NAME ending in _KEY, _FILE, _CREDENTIALS, …>"
  custom_name_check "$1" "usage: set-secret-file <NAME ending in _KEY, _FILE, _CREDENTIALS, …>"
  local n="$1" dir f
  dir="$(mktemp -d)" && chmod 700 "$dir"
  trap 'rc=$?; rm -rf "$dir"; (exit $rc); on_exit' EXIT
  head -c 200000 | tr -d '[:space:]' | base64 -d >"$dir/f" 2>/dev/null || api_err invalid_name "The file didn't come through."
  exec 0</dev/null
  [[ -s "$dir/f" && $(stat -c %s "$dir/f") -le 100000 ]] || api_err invalid_name "The file is empty or too big (100 KB at most)."
  jq -e . "$dir/f" >/dev/null 2>&1 || api_err invalid_name "That file isn't valid JSON."
  mkdir -p "$SECRET_FILES_DIR" && chmod 700 "$SECRET_FILES_DIR"
  f="$SECRET_FILES_DIR/$n.json"
  install -m 600 "$dir/f" "$f.new" && mv -f "$f.new" "$f"
  set_env "$n" "$f"
  custom_names_edit add "$n"
  ensure_env_hook
  api_ok "$(jq -cn --arg n "$n" '{saved:$n, file:true}')"
}

KEYSTORE_DIR="$LAUNCHER_CONFIG_DIR/keystores"

find_keytool() {
  command -v keytool 2>/dev/null && return
  ls "$HOME"/.jdks/*/bin/keytool /usr/lib/jvm/*/bin/keytool 2>/dev/null | head -n 1
}

# login-keystore <NAME>: an Android signing (upload) key. stdin: alias, keystore
# password, key password, then the keystore file base64-encoded. Saved as
# keystores/<NAME>.jks (mode 600); every session gets <NAME>_KEYSTORE_FILE,
# <NAME>_KEYSTORE_PASSWORD, <NAME>_KEY_ALIAS and <NAME>_KEY_PASSWORD.
do_login_keystore() {
  [[ $# -eq 1 && "$1" =~ ^[A-Z][A-Z0-9_]{0,30}$ && "$1" != CLAUDE* && "$1" != ANTHROPIC* ]] ||
    bad_args "usage: login-keystore <NAME, e.g. GTG>"
  local n="$1" alias sp kp dir kt f out
  alias="$(read_secret_line)"; sp="$(read_secret_line)"; kp="$(read_secret_line)"
  dir="$(mktemp -d)" && chmod 700 "$dir"
  trap 'rc=$?; rm -rf "$dir"; (exit $rc); on_exit' EXIT
  head -c 200000 | tr -d '[:space:]' | base64 -d >"$dir/ks" 2>/dev/null || api_err invalid_name "The keystore file didn't come through."
  exec 0</dev/null
  [[ -s "$dir/ks" ]] || api_err invalid_name "The keystore file is empty."
  [[ "$alias" =~ ^[A-Za-z0-9._-]{1,100}$ ]] || api_err invalid_name "That key alias doesn't look right."
  [[ -n "$sp" && "$sp" != *"'"* && "$kp" != *"'"* ]] ||
    api_err invalid_name "Passwords can't be empty or contain a single quote (')."
  [[ -n "$kp" ]] || kp="$sp"
  # The passwords must open the key: keytool if a JDK is here, else openssl (PKCS12 keystores).
  printf '%s' "$sp" >"$dir/sp"; printf '%s' "$kp" >"$dir/kp"; chmod 600 "$dir/sp" "$dir/kp"
  kt="$(find_keytool)"
  if [[ -n "$kt" ]]; then
    out="$("$kt" -list -keystore "$dir/ks" -storepass:file "$dir/sp" -alias "$alias" 2>&1)" ||
      api_err not_logged_in "keytool couldn't open it: $(tail -n 1 <<<"$out")"
  elif ! openssl pkcs12 -in "$dir/ks" -passin "file:$dir/sp" -noout 2>/dev/null; then
    api_err not_logged_in "The keystore password doesn't open this file (or it's an old JKS keystore and no JDK is installed to check it)."
  fi
  mkdir -p "$KEYSTORE_DIR" && chmod 700 "$KEYSTORE_DIR"
  f="$KEYSTORE_DIR/$n.jks"
  install -m 600 "$dir/ks" "$f.new" && mv -f "$f.new" "$f"
  set_env "${n}_KEYSTORE_FILE" "$f"
  set_env "${n}_KEYSTORE_PASSWORD" "$sp"
  set_env "${n}_KEY_ALIAS" "$alias"
  set_env "${n}_KEY_PASSWORD" "$kp"
  unset sp kp
  ensure_env_hook
  api_ok "$(jq -cn --arg n "$n" --arg a "$alias" '{saved:$n, alias:$a}')"
}

# remove-keystore <NAME>
do_remove_keystore() {
  [[ $# -eq 1 && "$1" =~ ^[A-Z][A-Z0-9_]{0,30}$ ]] || bad_args "usage: remove-keystore <NAME>"
  [[ -f "$KEYSTORE_DIR/$1.jks" ]] || api_err invalid_name "No signing key named $1."
  rm -f "$KEYSTORE_DIR/$1.jks"
  local v
  for v in KEYSTORE_FILE KEYSTORE_PASSWORD KEY_ALIAS KEY_PASSWORD; do set_env "${1}_$v" ""; done
  ensure_env_hook
  api_ok "$(jq -cn --arg n "$1" '{removed:$n}')"
}

APPLE_DIR="$LAUNCHER_CONFIG_DIR/apple"

# login-apple: an App Store Connect API key (signs and uploads iOS builds). stdin:
# key ID, issuer ID, team ID (may be empty), then the .p8 file base64-encoded.
# Saved as apple/AuthKey.p8 (mode 600); every session gets APPLE_API_KEY_ID,
# APPLE_API_ISSUER_ID, APPLE_API_KEY_FILE and (if given) APPLE_TEAM_ID.
do_login_apple() {
  [[ $# -eq 0 ]] || bad_args "login-apple takes no arguments"
  local kid iss team dir f
  kid="$(read_secret_line)"; iss="$(read_secret_line)"; team="$(read_secret_line)"
  dir="$(mktemp -d)" && chmod 700 "$dir"
  trap 'rc=$?; rm -rf "$dir"; (exit $rc); on_exit' EXIT
  head -c 20000 | tr -d '[:space:]' | base64 -d >"$dir/key" 2>/dev/null || api_err invalid_name "The key file didn't come through."
  exec 0</dev/null
  [[ "$kid" =~ ^[A-Z0-9]{10}$ ]] || api_err invalid_name "The Key ID is 10 letters/digits (App Store Connect › Integrations)."
  [[ "$iss" =~ ^[0-9a-fA-F-]{36}$ ]] || api_err invalid_name "The Issuer ID is a UUID like 69a6de70-…"
  [[ -z "$team" || "$team" =~ ^[A-Z0-9]{10}$ ]] || api_err invalid_name "The Team ID is 10 letters/digits."
  grep -q -- '-----BEGIN PRIVATE KEY-----' "$dir/key" || api_err invalid_name "That isn't an App Store Connect .p8 key file."
  mkdir -p "$APPLE_DIR" && chmod 700 "$APPLE_DIR"
  f="$APPLE_DIR/AuthKey.p8"
  install -m 600 "$dir/key" "$f.new" && mv -f "$f.new" "$f"
  set_env APPLE_API_KEY_ID "$kid"
  set_env APPLE_API_ISSUER_ID "$iss"
  set_env APPLE_API_KEY_FILE "$f"
  set_env APPLE_TEAM_ID "$team"
  ensure_env_hook
  api_ok "$(jq -cn --arg k "$kid" '{saved:true, key_id:$k}')"
}

do_remove_apple() {
  [[ $# -eq 0 ]] || bad_args "remove-apple takes no arguments"
  [[ -f "$APPLE_DIR/AuthKey.p8" ]] || api_err invalid_name "No Apple developer key saved."
  rm -f "$APPLE_DIR/AuthKey.p8"
  local v
  for v in APPLE_API_KEY_ID APPLE_API_ISSUER_ID APPLE_API_KEY_FILE APPLE_TEAM_ID; do set_env "$v" ""; done
  ensure_env_hook
  api_ok '{"removed":true}'
}

# ---- YouTube: Google's device flow ("TVs and Limited Input devices" client).
# youtube-upload.upload isn't allowed in that flow, the broader youtube scope is.
YT_PENDING="$API_STATE_DIR/youtube-login.json"
YT_SCOPE="https://www.googleapis.com/auth/youtube"

# youtube-login-start: stdin = client ID, client secret. Returns the code to
# enter at the verification URL; the app then polls youtube-login-poll.
do_youtube_login_start() {
  [[ $# -eq 0 ]] || bad_args "youtube-login-start takes no arguments"
  local id secret resp
  id="$(read_secret_line)"; secret="$(read_secret_line)"
  exec 0</dev/null
  id="${id//[[:space:]]/}" secret="${secret//[[:space:]]/}"
  [[ "$id" =~ ^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$ ]] || api_err invalid_name "That doesn't look like a Google OAuth client ID (…apps.googleusercontent.com)."
  [[ "$secret" =~ ^[A-Za-z0-9_-]{10,100}$ ]] || api_err invalid_name "That client secret doesn't look right."
  need curl
  resp="$(curl -sS --max-time 20 https://oauth2.googleapis.com/device/code \
    --data-urlencode "client_id=$id" --data-urlencode "scope=$YT_SCOPE" 2>/dev/null)"
  jq -e '.device_code' <<<"$resp" >/dev/null 2>&1 ||
    api_err not_logged_in "Google didn't start the sign-in: $(jq -r '.error_description // .error // "no answer"' <<<"$resp" 2>/dev/null). The client must be type 'TVs and Limited Input devices'."
  ( umask 077; jq -c --arg i "$id" --arg s "$secret" '{client_id:$i, client_secret:$s, device_code, interval}' <<<"$resp" >"$YT_PENDING" )
  api_ok "$(jq -c '{url:(.verification_url // .verification_uri), code:.user_code, interval:(.interval // 5), expires_in}' <<<"$resp")"
}

# youtube-login-poll: {pending:true} until you approve, then saves the login.
do_youtube_login_poll() {
  [[ $# -eq 0 ]] || bad_args "youtube-login-poll takes no arguments"
  [[ -f "$YT_PENDING" ]] || api_err not_logged_in "No YouTube sign-in in progress. Start it again."
  local id secret dc resp err rt at chan
  id="$(jq -r .client_id "$YT_PENDING")"; secret="$(jq -r .client_secret "$YT_PENDING")"; dc="$(jq -r .device_code "$YT_PENDING")"
  # (id, secret and device code are read from the saved file as jq strings; quotes/backslashes would break a curl config line: refuse them)
  [[ "$id$secret$dc" != *[\"\\]* && "$id$secret$dc" != *$'\n'* ]] || { rm -f "$YT_PENDING"; api_err not_logged_in "The saved sign-in is damaged. Start again."; }
  resp="$(printf 'data-urlencode = "client_id=%s"\ndata-urlencode = "client_secret=%s"\ndata-urlencode = "device_code=%s"\ndata-urlencode = "grant_type=urn:ietf:params:oauth:grant-type:device_code"\n' "$id" "$secret" "$dc" |
    curl -sS --max-time 20 -K - https://oauth2.googleapis.com/token 2>/dev/null)"
  err="$(jq -r '.error // empty' <<<"$resp" 2>/dev/null)"
  case "$err" in
    authorization_pending | slow_down) api_ok '{"pending":true}' ;;
    "") ;;
    *) rm -f "$YT_PENDING"; api_err not_logged_in "Google says: $(jq -r '.error_description // .error' <<<"$resp"). Start the sign-in again." ;;
  esac
  rt="$(jq -r '.refresh_token // empty' <<<"$resp")"; at="$(jq -r '.access_token // empty' <<<"$resp")"
  [[ -n "$rt" && -n "$at" ]] || { rm -f "$YT_PENDING"; api_err not_logged_in "Google didn't return a lasting login. Start again."; }
  # (no -f: on an error we want Google's reason, not silence)
  resp="$(printf 'header = "Authorization: Bearer %s"\n' "$at" | curl -sS --max-time 15 -K - "https://www.googleapis.com/youtube/v3/channels?part=snippet&mine=true" 2>/dev/null)"
  chan="$(jq -r '.items[0].snippet.title // empty' <<<"$resp" 2>/dev/null)"
  if [[ -z "$chan" ]]; then
    rm -f "$YT_PENDING"
    err="$(jq -r '.error.message // empty' <<<"$resp" 2>/dev/null | cut -c1-160)"
    [[ -n "$err" ]] && api_err not_logged_in "Signed in, but YouTube refused the channel lookup: $err If it says the YouTube Data API isn't enabled, enable 'YouTube Data API v3' in the Google Cloud project that owns this OAuth client, then try again."
    api_err not_logged_in "Signed in, but that Google identity has no YouTube channel. If your channel belongs to a Brand Account, start again and pick the channel's own account (not your personal one) when Google asks which account to use."
  fi
  set_env YOUTUBE_CLIENT_ID "$id"; set_env YOUTUBE_CLIENT_SECRET "$secret"; set_env YOUTUBE_REFRESH_TOKEN "$rt"
  rm -f "$YT_PENDING"
  services_info_set '.youtube = $w' --arg w "$chan"
  ensure_env_hook
  api_ok "$(jq -cn --arg c "$chan" '{logged_in:true, user:$c}')"
}

# ---- Google Drive backup (docs/drive-backup-design.md): the same device flow, scope drive.appdata only (the hidden
# per-app folder). The OAuth client is two custom keys; the refresh token lives in drive-token.json (600) and access
# tokens only in a variable. Every secret reaches curl through its config (stdin or a 600 file), never argv.
DRIVE_SCOPE="https://www.googleapis.com/auth/drive.appdata"
DRIVE_TOKEN="$LAUNCHER_CONFIG_DIR/drive-token.json"
DRIVE_PASS="$LAUNCHER_CONFIG_DIR/drive-backup-pass"
DRIVE_PENDING="$API_STATE_DIR/drive-login.json"
DRIVE_WORK="$API_STATE_DIR/drive"                 # 700: the backup's temp file, its lock, the upload's curl config
DRIVE_LOCK="$DRIVE_WORK/backup.lock"
DRIVE_STATUS="$STATE_DIR/drive-backup.json"
DRIVE_LAST="$STATE_DIR/drive-last.json"
DRIVE_FILES="https://www.googleapis.com/drive/v3/files"
DRIVE_UPLOAD="https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable"
DRIVE_LOC_RE='^https://www\.googleapis\.com/upload/drive/v3/files\?[A-Za-z0-9=&._%~-]+$'
DRIVE_CRON_MARK="# clauderc-drive-backup"
DRIVE_KEEP=3

# drive_safe <value>: fits between the quotes of a curl config line (tokens, codes, secrets).
drive_safe() { [[ -n "$1" && ${#1} -le 4000 && "$1" =~ ^[A-Za-z0-9._~+/=:-]+$ ]]; }
# drive_id_ok <id>: a Drive file id.
drive_id_ok() { [[ ${#1} -ge 10 && ${#1} -le 80 && "$1" =~ ^[A-Za-z0-9_-]+$ ]]; }

# drive_env_value <NAME>: the value from the environment, else from the env file (SSH and cron don't get it).
drive_env_value() {
  local line v="${!1:-}"
  if [[ -z "$v" && -f "$SERVICES_ENV" ]]; then
    while IFS= read -r line; do
      [[ "$line" =~ ^export\ ([A-Z_][A-Z0-9_]*)=\'(.*)\'$ && "${BASH_REMATCH[1]}" == "$1" ]] && v="${BASH_REMATCH[2]}"
    done <"$SERVICES_ENV"
  fi
  printf '%s' "$v"
}

# drive_client: DRIVE_CID / DRIVE_CSECRET; fails when either is missing or malformed.
drive_client() {
  DRIVE_CID="$(drive_env_value GOOGLE_DRIVE_CLIENT_ID)"; DRIVE_CSECRET="$(drive_env_value GOOGLE_DRIVE_CLIENT_SECRET)"
  [[ "$DRIVE_CID" =~ ^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$ && ${#DRIVE_CSECRET} -ge 10 && ${#DRIVE_CSECRET} -le 100 &&
    "$DRIVE_CSECRET" =~ ^[A-Za-z0-9_-]+$ ]]
}

drive_need_client() {
  drive_client && return 0
  local vars='{"variables":["GOOGLE_DRIVE_CLIENT_ID","GOOGLE_DRIVE_CLIENT_SECRET"]}'
  [[ -z "$DRIVE_CID" || -z "$DRIVE_CSECRET" ]] &&
    api_err not_configured "Google Drive backup isn't set up: add GOOGLE_DRIVE_CLIENT_ID and GOOGLE_DRIVE_CLIENT_SECRET (a Google OAuth client of type 'TVs and Limited Input devices') under + › Custom API key." "$vars"
  api_err not_configured "GOOGLE_DRIVE_CLIENT_ID or GOOGLE_DRIVE_CLIENT_SECRET doesn't look right (the ID ends in .apps.googleusercontent.com)." "$vars"
}

drive_connected() { jq -e '(.refresh_token // empty) | strings | length > 0' "$DRIVE_TOKEN" >/dev/null 2>&1; }

# drive_access_token: a fresh access token in DRIVE_AT (never written anywhere); DRIVE_ERR says why not.
drive_access_token() {
  local rt resp err
  DRIVE_AT="" DRIVE_ERR=""
  drive_client || { DRIVE_ERR="Google Drive backup isn't set up (GOOGLE_DRIVE_CLIENT_ID, GOOGLE_DRIVE_CLIENT_SECRET)."; return 1; }
  rt="$(jq -r '.refresh_token // empty' "$DRIVE_TOKEN" 2>/dev/null)"
  drive_safe "$rt" || { DRIVE_ERR="Google Drive isn't connected."; return 1; }
  resp="$(printf 'data-urlencode = "client_id=%s"\ndata-urlencode = "client_secret=%s"\ndata-urlencode = "refresh_token=%s"\ndata-urlencode = "grant_type=refresh_token"\n' \
    "$DRIVE_CID" "$DRIVE_CSECRET" "$rt" | curl -sS --max-time 20 -K - https://oauth2.googleapis.com/token 2>/dev/null)"
  unset rt
  DRIVE_AT="$(jq -r '.access_token // empty' <<<"$resp" 2>/dev/null)"
  drive_safe "$DRIVE_AT" && return 0
  DRIVE_AT=""
  err="$(jq -r '.error // empty' <<<"$resp" 2>/dev/null)"
  case "$err" in
    invalid_grant) DRIVE_ERR="Google no longer accepts this login (revoked or expired): connect Google Drive again." ;;
    "") DRIVE_ERR="Google didn't answer. Try again later." ;;
    *) DRIVE_ERR="Google says: $(jq -r '.error_description // .error' <<<"$resp" 2>/dev/null)" ;;
  esac
  return 1
}

# The API's checks: set up, connected, and a working access token.
drive_need_token() {
  drive_need_client
  drive_connected || api_err not_logged_in "Google Drive isn't connected."
  drive_access_token || api_err not_logged_in "$DRIVE_ERR"
}

# drive_bearer [curl args…]: a Drive call with DRIVE_AT in curl's config on stdin; fails on an HTTP error.
drive_bearer() { printf 'header = "Authorization: Bearer %s"\n' "$DRIVE_AT" | curl -fsS -K - "$@" 2>/dev/null; }

# drive_list_json: our backups in appDataFolder as [{id,name,size,time}], newest first. Anything else is never listed
# (and so can never be deleted or downloaded).
drive_list_json() {
  local resp
  resp="$(drive_bearer --max-time 30 -G --data-urlencode spaces=appDataFolder \
    --data-urlencode "q=name contains 'clauderc-' and trashed = false" \
    --data-urlencode 'fields=files(id,name,size,createdTime)' --data-urlencode 'orderBy=createdTime desc' \
    --data-urlencode pageSize=100 "$DRIVE_FILES")" || return 1
  jq -ce '.files | map(select((.name | type) == "string" and (.name | startswith("clauderc-"))
      and (.id | type) == "string" and (.id | test("^[A-Za-z0-9_-]+$")) and (.id | length) >= 10 and (.id | length) <= 80)
    | {id, name, size:((.size // "0") | tonumber? // 0), time:.createdTime}) | sort_by(.time) | reverse' <<<"$resp" 2>/dev/null
}

drive_delete_file() { drive_bearer --max-time 30 -X DELETE -o /dev/null "$DRIVE_FILES/$1"; }

drive_schedule_state() {
  if command -v crontab >/dev/null 2>&1 && crontab -l 2>/dev/null | grep -qF -- "$DRIVE_CRON_MARK"; then echo daily; else echo off; fi
}

# cron_line_set <mark> on|off <line>: exactly one marked line in the user's crontab (the given line for "on"), or none. Leaves every other line alone.
cron_line_set() {
  local mark="$1" want="$2" line="${3:-}" cur rest n
  if ! cur="$(crontab -l 2>&1)"; then
    # Only "no crontab" means empty; any other failure must not end with our line replacing the owner's crontab.
    grep -qi 'no crontab' <<<"$cur" && cur="" || api_err internal "Couldn't read your crontab, so the schedule was not changed: ${cur:0:150}"
  fi
  n="$(grep -cF -- "$mark" <<<"$cur" || true)"
  if [[ "$want" == off ]]; then
    ((n == 0)) && return 0
  else
    ((n == 1)) && return 0
  fi
  rest="$(grep -vF -- "$mark" <<<"$cur" || true)"
  if [[ "$want" == on ]]; then
    if [[ -n "$rest" ]]; then rest+=$'\n'"$line"; else rest="$line"; fi
  fi
  printf '%s\n' "$rest" | crontab -
}

# drive_cron_set on|off: the daily backup line (a quiet hour; the minute spreads servers out).
drive_cron_set() {
  cron_line_set "$DRIVE_CRON_MARK" "$1" "$((RANDOM % 60)) 3 * * * '$SCRIPT_PATH' --drive-backup-run >/dev/null 2>&1 $DRIVE_CRON_MARK"
}

# drive_status_write <state> <phase> <percent|null> <message>: the run's progress for drive-backup-status.
drive_status_write() {
  local tmp fin=null
  [[ "$1" == running ]] || fin="$(date +%s)"
  tmp="$(mktemp "$DRIVE_STATUS.XXXXXX")" || return 1
  if jq -cn --arg s "$1" --arg p "$2" --argjson pct "$3" --arg m "$4" --argjson st "${DRIVE_STARTED:-null}" --argjson fin "$fin" \
    --arg n "${DRIVE_NAME:-}" --argjson sz "${DRIVE_SIZE:-null}" \
    '{state:$s, phase:$p, percent:$pct, message:$m, started:$st, finished:$fin, name:(if $n == "" then null else $n end), size:$sz}' >"$tmp"; then
    mv -f "$tmp" "$DRIVE_STATUS"
  else
    rm -f "$tmp"; return 1
  fi
}

# 0 while a backup run holds the lock.
drive_backup_busy() {
  local r=1
  [[ -e "$DRIVE_LOCK" ]] || return 1
  exec 7>>"$DRIVE_LOCK"
  flock -n 7 || r=0
  exec 7>&-
  return "$r"
}

drive_fail() { DRIVE_FAILMSG="$1"; exit 1; }

drive_backup_exit() {
  local rc=$?
  [[ -n "${DRIVE_CHILD:-}" ]] && kill "$DRIVE_CHILD" 2>/dev/null
  [[ -n "${DRIVE_TMP:-}" ]] && rm -f -- "$DRIVE_TMP"
  rm -f -- "$DRIVE_WORK/headers" "$DRIVE_WORK/resp" "$DRIVE_WORK/code" "$DRIVE_WORK/err"
  [[ "${DRIVE_DONE:-0}" == 1 ]] || drive_status_write failed "${DRIVE_PHASE:-export}" null "${DRIVE_FAILMSG:-The backup stopped unexpectedly ($rc).}"
}

# drive_upload <file> <name> <size>: one resumable upload into appDataFolder (initiate, then PUT the file, streamed from
# disk). Sets DRIVE_FILE_ID, or DRIVE_ERR.
drive_upload() {
  local f="$1" name="$2" size="$3" meta code loc fd pos pct hdrs
  meta="$(jq -cn --arg n "$name" '{name:$n, parents:["appDataFolder"]}')"
  # Headers (with the session URL) come back on stdout, ahead of the status code: nothing is written to disk.
  hdrs="$(printf 'header = "Authorization: Bearer %s"\n' "$DRIVE_AT" | curl -sS --max-time 60 -K - -X POST -D - \
    -o /dev/null -w '\n%{http_code}' -H 'Content-Type: application/json; charset=UTF-8' \
    -H 'X-Upload-Content-Type: application/octet-stream' -H "X-Upload-Content-Length: $size" \
    --data-binary "$meta" "$DRIVE_UPLOAD" 2>/dev/null)"
  code="$(tail -n 1 <<<"$hdrs")"
  loc="$(tr -d '\r' <<<"$hdrs" | awk 'tolower($1) == "location:" {print $2}' | tail -n 1)"
  unset hdrs
  [[ "$code" == 200 && "$loc" =~ $DRIVE_LOC_RE ]] || { DRIVE_ERR="Google Drive didn't start the upload (HTTP ${code:-none})."; return 1; }
  # The session URL is as good as a token while it lasts: curl's config on stdin, like the token (nothing on disk or in argv).
  printf 'url = "%s"\nheader = "Authorization: Bearer %s"\n' "$loc" "$DRIVE_AT" |
    curl -sS --max-time 86400 -K - -H 'Content-Type: application/octet-stream' --upload-file "$f" \
      -o "$DRIVE_WORK/resp" -w '%{http_code}' >"$DRIVE_WORK/code" 2>/dev/null &
  DRIVE_CHILD=$!
  while kill -0 "$DRIVE_CHILD" 2>/dev/null; do
    # How far curl has read the file: its fd's offset.
    pos=""
    for fd in /proc/"$DRIVE_CHILD"/fd/*; do
      [[ "$(readlink "$fd" 2>/dev/null)" == "$f" ]] || continue
      pos="$(awk '/^pos:/ {print $2}' "/proc/$DRIVE_CHILD/fdinfo/${fd##*/}" 2>/dev/null)"; break
    done
    if [[ "$pos" =~ ^[0-9]+$ ]] && ((size > 0)); then
      ((pos > size)) && pos="$size"
      pct=$((45 + 50 * pos / size))
      drive_status_write running upload "$pct" "Uploading to Google Drive: $((pos / 1048576)) of $((size / 1048576)) MB"
    fi
    sleep 1
  done
  wait "$DRIVE_CHILD"
  DRIVE_CHILD=""
  code="$(cat "$DRIVE_WORK/code" 2>/dev/null)"
  DRIVE_FILE_ID="$(jq -r '.id // empty' "$DRIVE_WORK/resp" 2>/dev/null)"
  rm -f "$DRIVE_WORK/code" "$DRIVE_WORK/resp"
  [[ ( "$code" == 200 || "$code" == 201 ) ]] && drive_id_ok "$DRIVE_FILE_ID" && return 0
  DRIVE_ERR="The upload to Google Drive failed (HTTP ${code:-none})."
  return 1
}

# --drive-backup-run [started]: the backup itself. drive-backup starts it with the lock already held (fd 8); the daily
# cron line runs it directly and quietly gives way to a run in progress.
drive_backup_run() {
  umask 077
  mkdir -p "$DRIVE_WORK" && chmod 700 "$DRIVE_WORK" || exit 1
  [[ -e /dev/fd/8 ]] || exec 8>>"$DRIVE_LOCK"
  flock -n 8 || exit 0
  DRIVE_STARTED="${1:-}"
  [[ "$DRIVE_STARTED" =~ ^[0-9]+$ ]] || DRIVE_STARTED="$(date +%s)"
  DRIVE_PHASE=export DRIVE_DONE=0 DRIVE_CHILD="" DRIVE_TMP="" DRIVE_NAME="" DRIVE_SIZE=""
  trap drive_backup_exit EXIT
  trap 'exit 143' TERM INT HUP
  drive_status_write running export 0 "Packing up this server"
  [[ -x "$(migrate_backup_bin)" ]] || drive_fail "claude-backup is missing: run Update now."
  [[ -s "$DRIVE_PASS" ]] || drive_fail "No backup passphrase is set."
  drive_connected || drive_fail "Google Drive isn't connected."
  drive_client || drive_fail "Google Drive backup isn't set up (GOOGLE_DRIVE_CLIENT_ID, GOOGLE_DRIVE_CLIENT_SECRET)."

  local host line rc err="$DRIVE_WORK/err" try old id kept=1
  host="$(uname -n 2>/dev/null)"; host="${host%%.*}"; host="${host//[^A-Za-z0-9-]/-}"; host="${host:0:40}"
  DRIVE_NAME="clauderc-${host:-server}-$(date -u +%Y%m%d-%H%M%SZ).tar.gz.gpg"
  DRIVE_TMP="$DRIVE_WORK/$DRIVE_NAME"
  rm -f -- "$DRIVE_TMP"
  : >"$err"
  CLAUDE_BACKUP_PROGRESS=1 "$(migrate_backup_bin)" export --slim --out "$DRIVE_TMP" --pass-file "$DRIVE_PASS" </dev/null 2>&1 >/dev/null |
    while IFS= read -r line; do
      if [[ "$line" =~ ^PROGRESS\ ([a-z_]+)\ ([0-9]+) ]]; then
        drive_status_write running export $((BASH_REMATCH[2] * 45 / 100)) "Packing up this server (${BASH_REMATCH[1]})"
      elif [[ -n "$line" ]]; then
        printf '%s\n' "$line" >>"$err"
      fi
    done
  rc="${PIPESTATUS[0]}"
  ((rc == 0)) || drive_fail "The export failed: $(migrate_last_lines "$err")"
  [[ -s "$DRIVE_TMP" ]] || drive_fail "The export produced no file."
  DRIVE_SIZE="$(stat -c %s "$DRIVE_TMP")"

  DRIVE_PHASE=upload
  drive_status_write running upload 45 "Uploading to Google Drive"
  drive_access_token || drive_fail "$DRIVE_ERR"
  # On failure the whole upload starts over once (a new session).
  for try in 1 2; do
    drive_upload "$DRIVE_TMP" "$DRIVE_NAME" "$DRIVE_SIZE" && break
    ((try == 2)) && drive_fail "$DRIVE_ERR"
    sleep "${CLAUDERC_DRIVE_RETRY_WAIT:-5}"
    drive_access_token || drive_fail "$DRIVE_ERR"
  done
  rm -f -- "$DRIVE_TMP"; DRIVE_TMP=""
  jq -cn --arg n "$DRIVE_NAME" --argjson s "$DRIVE_SIZE" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{name:$n, size:$s, time:$t}' >"$DRIVE_LAST.new" &&
    mv -f "$DRIVE_LAST.new" "$DRIVE_LAST"

  # Keep the newest DRIVE_KEEP of ours; nothing else in Drive is ever touched.
  DRIVE_PHASE=cleanup
  drive_status_write running cleanup 96 "Removing older backups"
  if drive_access_token && old="$(drive_list_json)"; then
    while IFS= read -r id; do
      drive_id_ok "$id" || continue
      drive_delete_file "$id" || kept=0
    done < <(jq -r --argjson k "$DRIVE_KEEP" --arg p "clauderc-${host:-server}-" '[.[] | select(.name | startswith($p))] | .[$k:][] | .id' <<<"$old")   # only THIS server's: another server may share the folder
  else
    kept=0
  fi
  DRIVE_DONE=1
  if ((kept)); then
    drive_status_write "done" cleanup 100 "Backed up to Google Drive"
  else
    drive_status_write "done" cleanup 100 "Backed up to Google Drive (older backups couldn't be removed)"
  fi
}

# drive-login-start: the code to enter at Google's page; the app then polls drive-login-poll.
do_drive_login_start() {
  [[ $# -eq 0 ]] || bad_args "drive-login-start takes no arguments"
  migrate_need_run   # signing in to a Google account sends every backup there: not from a lost phone alone
  drive_need_client
  need curl
  local resp dc
  resp="$(printf 'data-urlencode = "client_id=%s"\ndata-urlencode = "scope=%s"\n' "$DRIVE_CID" "$DRIVE_SCOPE" |
    curl -sS --max-time 20 -K - https://oauth2.googleapis.com/device/code 2>/dev/null)"
  dc="$(jq -r '.device_code // empty' <<<"$resp" 2>/dev/null)"
  drive_safe "$dc" ||
    api_err not_logged_in "Google didn't start the sign-in: $(jq -r '.error_description // .error // "no answer"' <<<"$resp" 2>/dev/null). The client must be type 'TVs and Limited Input devices'."
  ( umask 077; jq -c '{device_code, interval:(.interval // 5)}' <<<"$resp" >"$DRIVE_PENDING" ) || api_err internal "Couldn't save the sign-in."
  api_ok "$(jq -c '{url:(.verification_url // .verification_uri), code:.user_code, interval:(.interval // 5), expires_in}' <<<"$resp")"
}

# drive-login-poll: {pending:true} until approved, then keeps the refresh token (drive-token.json, 600).
do_drive_login_poll() {
  [[ $# -eq 0 ]] || bad_args "drive-login-poll takes no arguments"
  drive_need_client
  [[ -f "$DRIVE_PENDING" ]] || api_err not_logged_in "No Google Drive sign-in in progress. Start it again."
  local dc resp err rt tmp
  dc="$(jq -r '.device_code // empty' "$DRIVE_PENDING" 2>/dev/null)"
  drive_safe "$dc" || { rm -f "$DRIVE_PENDING"; api_err not_logged_in "The sign-in got lost. Start it again."; }
  resp="$(printf 'data-urlencode = "client_id=%s"\ndata-urlencode = "client_secret=%s"\ndata-urlencode = "device_code=%s"\ndata-urlencode = "grant_type=urn:ietf:params:oauth:grant-type:device_code"\n' \
    "$DRIVE_CID" "$DRIVE_CSECRET" "$dc" | curl -sS --max-time 20 -K - https://oauth2.googleapis.com/token 2>/dev/null)"
  err="$(jq -r '.error // empty' <<<"$resp" 2>/dev/null)"
  case "$err" in
    authorization_pending | slow_down) api_ok '{"pending":true}' ;;
    "") ;;
    access_denied) rm -f "$DRIVE_PENDING"; api_err not_logged_in "Access wasn't allowed at Google. Start the sign-in again." ;;
    expired_token) rm -f "$DRIVE_PENDING"; api_err not_logged_in "The code expired. Start the sign-in again." ;;
    *) rm -f "$DRIVE_PENDING"; api_err not_logged_in "Google says: $(jq -r '.error_description // .error' <<<"$resp"). Start the sign-in again." ;;
  esac
  rt="$(jq -r '.refresh_token // empty' <<<"$resp" 2>/dev/null)"
  drive_safe "$rt" || { rm -f "$DRIVE_PENDING"; api_err not_logged_in "Google didn't return a lasting login. Start again."; }
  mkdir -p "$LAUNCHER_CONFIG_DIR"
  tmp="$(umask 077; mktemp "$DRIVE_TOKEN.XXXXXX")" || api_err internal "Couldn't save the login."
  if jq -cn --arg r "$rt" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{refresh_token:$r, connected:$t}' >"$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$DRIVE_TOKEN"; then
    unset rt resp
    rm -f "$DRIVE_PENDING"
    api_ok '{"connected":true}'
  fi
  rm -f "$tmp"
  api_err internal "Couldn't save the login."
}

# drive-status: what the card shows (no secrets).
do_drive_status() {
  [[ $# -eq 0 ]] || bad_args "drive-status takes no arguments"
  local configured=false connected=false pass=false last=null
  drive_client && configured=true
  drive_connected && connected=true
  [[ -s "$DRIVE_PASS" ]] && pass=true
  jq -e 'type == "object"' "$DRIVE_LAST" >/dev/null 2>&1 && last="$(jq -c '{name, size, time}' "$DRIVE_LAST")"
  api_ok "$(jq -cn --argjson c "$configured" --argjson n "$connected" --arg s "$(drive_schedule_state)" --argjson l "$last" --argjson p "$pass" \
    '{configured:$c, connected:$n, schedule:$s, last_backup:$l, has_passphrase:$p}')"
}

# drive-passphrase: stdin = the passphrase (12-200 characters, one line). An empty line, then the line "forget", removes
# the saved one; an empty line alone (or nothing in time) changes nothing.
do_drive_passphrase() {
  [[ $# -eq 0 ]] || bad_args "drive-passphrase reads the passphrase on stdin"
  local p tmp
  p="$(read_secret_line)"
  if [[ -z "$p" ]]; then
    p="$(read_secret_line)"
    exec 0</dev/null
    [[ "$p" == forget ]] || bad_args "empty passphrase (an empty line, then the line forget, removes the saved one)"
    migrate_need_run
    rm -f "$DRIVE_PASS"
    api_ok '{"saved":false,"removed":true}'
  fi
  exec 0</dev/null
  migrate_need_run   # backups are encrypted with it: a stranger's passphrase would make them readable to a stranger
  if ((${#p} < 12 || ${#p} > 200)) || [[ ! "$p" =~ ^[[:print:]]+$ ]]; then
    unset p
    api_err invalid_name "The passphrase must be one line of 12 to 200 characters."
  fi
  mkdir -p "$LAUNCHER_CONFIG_DIR"
  tmp="$(umask 077; mktemp "$DRIVE_PASS.XXXXXX")" || api_err internal "Couldn't save the passphrase."
  if printf '%s\n' "$p" >"$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$DRIVE_PASS"; then
    unset p
    api_ok '{"saved":true}'
  fi
  unset p
  rm -f "$tmp"
  api_err internal "Couldn't save the passphrase."
}

# drive-backup: starts a run in the background; the app polls drive-backup-status.
do_drive_backup() {
  [[ $# -eq 0 ]] || bad_args "drive-backup takes no arguments"
  drive_need_client
  drive_connected || api_err not_logged_in "Google Drive isn't connected."
  [[ -s "$DRIVE_PASS" ]] || api_err not_ready "Set a backup passphrase first."
  [[ -x "$(migrate_backup_bin)" ]] || api_err not_configured "claude-backup is missing: run Update now"
  mkdir -p "$DRIVE_WORK" && chmod 700 "$DRIVE_WORK" || api_err internal "Couldn't create $DRIVE_WORK."
  # The run inherits fd 8 and with it the lock, which goes when it exits.
  exec 8>>"$DRIVE_LOCK"
  flock -n 8 || api_err busy "A backup is already running."
  local started; started="$(date +%s)"
  DRIVE_STARTED="$started" DRIVE_NAME="" DRIVE_SIZE=""
  drive_status_write running export 0 "Starting the backup" || api_err internal "Couldn't write the status."
  setsid "$SCRIPT_PATH" --drive-backup-run "$started" </dev/null >/dev/null 2>&1 3>&- 9>&- &
  api_ok '{"started":true}'
}

# drive-backup-status: the current or last run; a run that died without finishing is reported (and recorded) as failed.
do_drive_backup_status() {
  [[ $# -eq 0 ]] || bad_args "drive-backup-status takes no arguments"
  jq -e 'type == "object" and has("state")' "$DRIVE_STATUS" >/dev/null 2>&1 || api_ok '{"state":"idle"}'
  if [[ "$(jq -r .state "$DRIVE_STATUS")" == running ]] && ! drive_backup_busy; then
    # Look again: a run that finished between the two reads has just written its own ending.
    jq -c 'if .state == "running" then .state = "failed" | .message = "The backup stopped unexpectedly." | .finished = (now | floor) else . end' "$DRIVE_STATUS" >"$DRIVE_STATUS.new" &&
      mv -f "$DRIVE_STATUS.new" "$DRIVE_STATUS"
  fi
  api_ok "$(jq -c . "$DRIVE_STATUS")"
}

do_drive_list() {
  [[ $# -eq 0 ]] || bad_args "drive-list takes no arguments"
  drive_need_token
  local list
  list="$(drive_list_json)" || api_err internal "Couldn't list the backups in Google Drive."
  api_ok "$list"
}

# drive_find <id>: DRIVE_ENTRY = the backup's entry from our own list (so only our files are ever deleted or fetched).
drive_find() {
  local list
  list="$(drive_list_json)" || api_err internal "Couldn't list the backups in Google Drive."
  DRIVE_ENTRY="$(jq -c --arg i "$1" 'map(select(.id == $i)) | .[0] // empty' <<<"$list")"
  [[ -n "$DRIVE_ENTRY" ]] || api_err invalid_name "There is no such backup in Google Drive."
}

do_drive_delete() {
  [[ $# -eq 1 ]] && drive_id_ok "$1" || bad_args "usage: drive-delete <id>"
  migrate_need_run   # the backup is gone for good
  drive_need_token
  drive_find "$1"
  drive_delete_file "$1" || api_err internal "Google Drive didn't delete the backup."
  api_ok '{"deleted":true}'
}

do_drive_schedule() {
  [[ $# -eq 1 && ( "$1" == on || "$1" == off ) ]] || bad_args "usage: drive-schedule on|off"
  if [[ "$1" == on ]]; then
    need crontab
    drive_need_client
    drive_connected || api_err not_logged_in "Google Drive isn't connected."
    [[ -s "$DRIVE_PASS" ]] || api_err not_ready "Set a backup passphrase first."
    [[ "$SCRIPT_PATH" =~ ^/[A-Za-z0-9._/-]+$ ]] || api_err internal "The script's path can't go in a crontab line."
    drive_cron_set on || api_err internal "Couldn't update your crontab."
  elif command -v crontab >/dev/null 2>&1; then
    drive_cron_set off || api_err internal "Couldn't update your crontab."
  fi
  api_ok "$(jq -cn --arg s "$(drive_schedule_state)" '{schedule:$s}')"
}

# ---- Developer knowledge pack: monthly refresh (docs: server/knowledge/README.md) ----
KNOWLEDGE_CRON_MARK="# clauderc-knowledge-refresh"
KNOWLEDGE_BIN="$HOME/.local/bin/clauderc-knowledge-refresh"
KNOWLEDGE_RSTATE="${XDG_STATE_HOME:-$HOME/.local/state}/claude-launcher"

knowledge_running() { [[ -f "$KNOWLEDGE_RSTATE/knowledge-refresh.lock" ]] && ! ( flock -n 9 ) 9>"$KNOWLEDGE_RSTATE/knowledge-refresh.lock" 2>/dev/null; }

# knowledge-status: {installed, schedule: monthly|off, running, last: {state,message,pr,started,finished}|null}
do_knowledge_status() {
  [[ $# -eq 0 ]] || bad_args "knowledge-status takes no arguments"
  local sched=off last=null
  command -v crontab >/dev/null 2>&1 && crontab -l 2>/dev/null | grep -qF -- "$KNOWLEDGE_CRON_MARK" && sched=monthly
  [[ -f "$KNOWLEDGE_RSTATE/knowledge-refresh.json" ]] && last="$(jq -c . "$KNOWLEDGE_RSTATE/knowledge-refresh.json" 2>/dev/null || echo null)"
  api_ok "$(jq -cn --argjson i "$([[ -x "$KNOWLEDGE_BIN" ]] && echo true || echo false)" --arg s "$sched" --argjson r "$(knowledge_running && echo true || echo false)" \
    --argjson l "${last:-null}" '{installed:$i, schedule:$s, running:$r, last:$l}')"
}

# knowledge-schedule on|off: on the 1st of every month at a quiet hour the refresh opens a pull request (never merges). "on" spends model usage and
# runs a model with web access on this server, so like the other such actions it needs ALLOW_RUN=1.
do_knowledge_schedule() {
  [[ $# -eq 1 && ( "$1" == on || "$1" == off ) ]] || bad_args "usage: knowledge-schedule on|off"
  if [[ "$1" == on ]]; then
    migrate_need_run
    need crontab
    [[ -x "$KNOWLEDGE_BIN" ]] || api_err not_configured "The refresh tool isn't installed: run Update now."
    [[ "$KNOWLEDGE_BIN" =~ ^/[A-Za-z0-9._/-]+$ ]] || api_err internal "The tool's path can't go in a crontab line."
    cron_line_set "$KNOWLEDGE_CRON_MARK" on "$((RANDOM % 60)) 4 1 * * env PATH='$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin' '$KNOWLEDGE_BIN' >/dev/null 2>&1 $KNOWLEDGE_CRON_MARK" ||
      api_err internal "Couldn't update your crontab."
  elif command -v crontab >/dev/null 2>&1; then
    cron_line_set "$KNOWLEDGE_CRON_MARK" off || api_err internal "Couldn't update your crontab."
  fi
  do_knowledge_status
}

# knowledge-refresh: start a refresh now (background; the app polls knowledge-status).
do_knowledge_refresh() {
  [[ $# -eq 0 ]] || bad_args "knowledge-refresh takes no arguments"
  migrate_need_run
  [[ -x "$KNOWLEDGE_BIN" ]] || api_err not_configured "The refresh tool isn't installed: run Update now."
  if knowledge_running; then api_err busy "A refresh is already running."; fi
  setsid env PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" "$KNOWLEDGE_BIN" </dev/null >/dev/null 2>&1 &
  api_ok '{"started":true}'
}

# drive-logout: revoke at Google (best effort), forget the token, stop the schedule. The passphrase stays.
do_drive_logout() {
  [[ $# -eq 0 ]] || bad_args "drive-logout takes no arguments"
  migrate_need_run   # it stops the backups
  local rt
  rt="$(jq -r '.refresh_token // empty' "$DRIVE_TOKEN" 2>/dev/null)"
  if drive_safe "$rt"; then
    printf 'data-urlencode = "token=%s"\n' "$rt" | curl -sS --max-time 15 -K - -o /dev/null https://oauth2.googleapis.com/revoke 2>/dev/null || true
  fi
  unset rt
  rm -f "$DRIVE_TOKEN" "$DRIVE_PENDING"
  if command -v crontab >/dev/null 2>&1; then drive_cron_set off || true; fi
  api_ok '{"disconnected":true}'
}

# drive-restore <id>: download into ~/backups (700, file 600, never overwriting). It does not import: the reply has the
# command that does (import replaces files).
do_drive_restore() {
  [[ $# -eq 1 ]] && drive_id_ok "$1" || bad_args "usage: drive-restore <id>"
  drive_need_token
  local name tmp dest base i=0 cmd
  drive_find "$1"
  name="$(jq -r .name <<<"$DRIVE_ENTRY")"
  [[ ${#name} -le 120 && "$name" =~ ^clauderc-[A-Za-z0-9._-]+$ ]] || name="clauderc-drive-$1.tar.gz.gpg"
  umask 077
  mkdir -p "$MIGRATE_BACKUPS" && chmod 700 "$MIGRATE_BACKUPS" || api_err internal "Couldn't create ~/backups."
  tmp="$(mktemp "$MIGRATE_BACKUPS/.drive-download.XXXXXX")" || api_err internal "Couldn't write to ~/backups."
  if ! drive_bearer --max-time 1800 -o "$tmp" "$DRIVE_FILES/$1?alt=media" || [[ ! -s "$tmp" ]]; then
    rm -f "$tmp"; api_err internal "Couldn't download the backup from Google Drive."
  fi
  chmod 600 "$tmp"
  # A hard link never replaces an existing file: name.tar.gz.gpg, then name-1.tar.gz.gpg, …
  base="${name%.tar.gz.gpg}"; dest="$MIGRATE_BACKUPS/$name"
  until ln -- "$tmp" "$dest" 2>/dev/null; do
    ((++i > 99)) && { rm -f "$tmp"; api_err internal "Couldn't find a free file name in ~/backups."; }
    if [[ "$base" == "$name" ]]; then dest="$MIGRATE_BACKUPS/$name-$i"; else dest="$MIGRATE_BACKUPS/$base-$i.tar.gz.gpg"; fi
  done
  rm -f "$tmp"
  cmd="claude-backup import $dest"
  [[ -s "$DRIVE_PASS" ]] && cmd+=" --pass-file $DRIVE_PASS"
  api_ok "$(jq -cn --arg p "$dest" --arg c "$cmd" '{path:$p, command:$c}')"
}

# remove-secret <NAME>: only names added with set-secret.
do_remove_secret() {
  [[ $# -eq 1 ]] || bad_args "usage: remove-secret <NAME>"
  custom_name_check "$1" "usage: remove-secret <NAME>"
  grep -qx "$1" "$CUSTOM_NAMES" 2>/dev/null || api_err invalid_name "$1 isn't a custom key."
  set_env "$1" ""
  rm -f "$SECRET_FILES_DIR/$1.json"
  custom_names_edit remove "$1"
  ensure_env_hook
  api_ok "$(jq -cn --arg n "$1" '{removed:$n}')"
}

# Update these scripts to <commit> by running that commit's install.sh.
do_self_update() {
  local sha="${1:-}" dir out
  [[ $# -eq 1 && "$sha" =~ ^[0-9a-f]{40}$ ]] || bad_args "usage: self-update <commit>"
  need curl
  # GitHub serves a commit of ANY fork through the parent repo's URL: only a commit that is on main may be installed (it runs as you).
  local where
  where="$(curl -fsSL --max-time 20 "$CLAUDERC_API/repos/$CLAUDERC_REPO/compare/$sha...main" 2>/dev/null | jq -r '.status // empty' 2>/dev/null)"
  [[ "$where" == ahead || "$where" == identical ]] ||
    api_err invalid_name "Commit ${sha:0:7} isn't on the main branch (or GitHub couldn't be asked), so it was not installed."
  dir="$(mktemp -d)"
  trap 'rc=$?; rm -rf "$dir"; (exit $rc); on_exit' EXIT
  curl -fsSL --max-time 30 "$CLAUDERC_RAW/$CLAUDERC_REPO/$sha/server/install.sh" -o "$dir/install.sh" 2>/dev/null ||
    api_err internal "Couldn't download install.sh for commit ${sha:0:7}."
  out="$(CLAUDERC_COMMIT="$sha" t 180 bash "$dir/install.sh" </dev/null 2>&1)" ||
    api_err internal "The update failed: $(tail -n 3 <<<"$out")"
  [[ "$(cat "$INSTALLED_COMMIT_FILE" 2>/dev/null)" == "$sha" ]] ||
    api_err internal "The update ran but didn't record commit ${sha:0:7}."
  api_ok "$(jq -cn --arg c "$sha" '{commit:$c}')"
}

# sudo_askpass <dir> <password>: later `sudo` calls in this shell read the
# password through an askpass helper from a private file: never on a command
# line, never in the environment.
sudo_askpass() {
  local dir="$1" real_sudo
  [[ -n "$2" ]] && real_sudo="$(command -v sudo)" || return 0
  printf '%s\n' "$2" >"$dir/pw"
  # "once" (a password test): the second prompt, after a wrong password, finds no file, so sudo gives up
  # after one failed try (three would count as three failures for pam_faillock).
  if [[ "${3:-}" == once ]]; then printf '#!/bin/sh\ncat %q && rm -f %q\n' "$dir/pw" "$dir/pw" >"$dir/askpass"
  else printf '#!/bin/sh\ncat %q\n' "$dir/pw" >"$dir/askpass"; fi
  chmod 700 "$dir/askpass"
  chmod 600 "$dir/pw"
  # (called again for the same dir: only the password and askpass change; a second wrapper would exec itself)
  [[ ! -x "$dir/bin/sudo" ]] || return 0
  mkdir -p "$dir/bin"
  printf '#!/bin/sh\nexec %q -A "$@"\n' "$real_sudo" >"$dir/bin/sudo"
  chmod 700 "$dir/bin/sudo"
  export SUDO_ASKPASS="$dir/askpass" PATH="$dir/bin:$PATH"
}

put_bin() {  # put_bin <file> <name>: into ~/.local/bin, replaced by rename
  mkdir -p "$HOME/.local/bin"
  install -m 755 "$1" "$HOME/.local/bin/$2.new" && mv -f "$HOME/.local/bin/$2.new" "$HOME/.local/bin/$2"
}

gh_latest_tag() { curl -fsSL --max-time 20 "https://api.github.com/repos/$1/releases/latest" 2>/dev/null | jq -r '.tag_name // empty'; }

# fetch <url> <file> [checksums-url]: download; with a checksums file, the
# file's sha256 must be listed in it.
fetch() {
  curl -fsSL --max-time 480 "$1" -o "$2" 2>/dev/null || api_err internal "Downloading $(basename "$1") failed."
  [[ -z "${3:-}" ]] && return 0
  curl -fsSL --max-time 30 "$3" -o "$2.sums" 2>/dev/null || api_err internal "Downloading the checksums failed."
  grep -qi "$(sha256sum "$2" | cut -d' ' -f1)" "$2.sums" ||
    api_err internal "$(basename "$1") failed its checksum check; nothing was installed."
}

# from_tar <tgz> <binary> <dir>: extract, set FOUND to <binary>'s path inside.
# (Not a $(…) helper: api_err must exit the script, not a subshell.)
from_tar() {
  mkdir -p "$3/x" && tar -xzf "$1" -C "$3/x" 2>/dev/null || api_err internal "$(basename "$1") isn't a valid archive."
  FOUND="$(find "$3/x" -type f -name "$2" | head -n 1)"
  [[ -n "$FOUND" ]] || api_err internal "$2 wasn't in $(basename "$1")."
}

INSTALLABLE="glab docker supabase flyctl stripe railway neon b2 vercel netlify firebase hf gcloud bun"

# Install a CLI the phone can't otherwise get onto the server: into ~/.local/bin,
# no sudo, checksum-verified where the vendor publishes checksums. Docker is
# the one that needs root: stdin line 1 = sudo password.
do_install_cli() {
  [[ $# -eq 1 && " $INSTALLABLE " == *" $1 "* ]] || bad_args "usage: install-cli <$INSTALLABLE>"
  local name="$1" pw="" dir tag ver f a64 bin out
  IFS= read -r -t 5 pw || true
  exec 0</dev/null
  case "$name" in docker | railway | neon | hf | gcloud | bun) migrate_need_run ;; esac   # their installers run unverified downloads (docker also takes your sudo password)
  need curl; need tar; need sha256sum
  case "$(uname -m)" in x86_64) a64=false ;; aarch64 | arm64) a64=true ;; *) api_err internal "No $name build for this CPU ($(uname -m))." ;; esac
  dir="$(mktemp -d)"
  trap 'rc=$?; rm -rf "$dir"; (exit $rc); on_exit' EXIT
  gh_ver() { tag="$(gh_latest_tag "$1")"; ver="${tag#v}"; [[ -n "$tag" ]] || api_err internal "Couldn't find the latest $name release."; }
  case "$name" in
    glab) install_glab "$dir" "$a64"; return ;;
    docker)
      sudo_askpass "$dir" "$pw"; unset pw
      fetch https://get.docker.com "$dir/get-docker.sh"
      out="$(t 600 sudo sh "$dir/get-docker.sh" </dev/null 2>&1 && sudo usermod -aG docker "$(id -un)" </dev/null 2>&1)" ||
        api_err internal "Installing Docker failed: $(tail -n 3 <<<"$out")"
      ver="$(docker --version 2>/dev/null)"
      # Running tmux (and so every Claude session) keeps the groups it started
      # with, so the new docker group only applies after a restart.
      id -nG | tr ' ' '\n' | grep -qx docker || NOTE="Docker is installed. Reboot the server so Claude's sessions can use docker without sudo." ;;
    supabase)
      gh_ver supabase/cli; f="supabase_${ver}_linux_$($a64 && echo arm64 || echo amd64).tar.gz"
      fetch "https://github.com/supabase/cli/releases/download/$tag/$f" "$dir/$f" "https://github.com/supabase/cli/releases/download/$tag/checksums.txt"
      from_tar "$dir/$f" supabase "$dir"; put_bin "$FOUND" supabase ;;
    flyctl)
      gh_ver superfly/flyctl; f="flyctl_${ver}_Linux_$($a64 && echo arm64 || echo x86_64).tar.gz"
      fetch "https://github.com/superfly/flyctl/releases/download/$tag/$f" "$dir/$f" "https://github.com/superfly/flyctl/releases/download/$tag/flyctl_${ver}_checksums.txt"
      from_tar "$dir/$f" flyctl "$dir"; put_bin "$FOUND" flyctl
      ln -sf flyctl "$HOME/.local/bin/fly" ;;
    stripe)
      gh_ver stripe/stripe-cli; f="stripe_${ver}_linux_$($a64 && echo arm64 || echo x86_64).tar.gz"
      fetch "https://github.com/stripe/stripe-cli/releases/download/$tag/$f" "$dir/$f" "https://github.com/stripe/stripe-cli/releases/download/$tag/stripe-linux-checksums.txt"
      from_tar "$dir/$f" stripe "$dir"; put_bin "$FOUND" stripe ;;
    railway)  # no checksums published
      gh_ver railwayapp/cli; f="railway-$tag-$($a64 && echo aarch64 || echo x86_64)-unknown-linux-musl.tar.gz"
      fetch "https://github.com/railwayapp/cli/releases/download/$tag/$f" "$dir/$f"
      from_tar "$dir/$f" railway "$dir"; put_bin "$FOUND" railway ;;
    bun)  # JavaScript runtime some plugins' hooks need (e.g. claude-mem); x64 CPUs without AVX2 get the baseline build
      need unzip
      f="bun-linux-$($a64 && echo aarch64 || { grep -qw avx2 /proc/cpuinfo && echo x64 || echo x64-baseline; })"
      fetch "https://github.com/oven-sh/bun/releases/latest/download/$f.zip" "$dir/$f.zip" \
        "https://github.com/oven-sh/bun/releases/latest/download/SHASUMS256.txt"
      unzip -q "$dir/$f.zip" -d "$dir/x" 2>/dev/null && [[ -f "$dir/x/$f/bun" ]] || api_err internal "$f.zip isn't a valid archive."
      put_bin "$dir/x/$f/bun" bun; ln -sf bun "$HOME/.local/bin/bunx"
      ver="$("$HOME/.local/bin/bun" --version 2>/dev/null)" ;;
    neon)  # standalone binary, no checksums published
      f="neon-linux-$($a64 && echo arm64 || echo x64)"
      fetch "https://github.com/neondatabase/neon-pkgs/releases/latest/download/$f" "$dir/$f"
      put_bin "$dir/$f" neon; ln -sf neon "$HOME/.local/bin/neonctl"; ver="latest" ;;
    b2)
      f="b2-linux$($a64 && echo -aarch64)"
      fetch "https://github.com/Backblaze/B2_Command_Line_Tool/releases/latest/download/$f" "$dir/$f" \
        "https://github.com/Backblaze/B2_Command_Line_Tool/releases/latest/download/${f}_hashes.txt"
      put_bin "$dir/$f" b2; ver="latest" ;;
    vercel | netlify | firebase)
      command -v npm >/dev/null 2>&1 || api_err internal "$name needs Node.js and npm on the server first (e.g. sudo apt install nodejs npm)."
      f="$name"; [[ "$name" == netlify ]] && f=netlify-cli; [[ "$name" == firebase ]] && f=firebase-tools
      out="$(t 480 npm install -g --prefix "$HOME/.local" "$f" </dev/null 2>&1)" || api_err internal "npm couldn't install $f: $(tail -n 3 <<<"$out")"
      ver="latest" ;;
    hf)  # Hugging Face's own installer: a venv in ~/.hf-cli and a wrapper in ~/.local/bin
      command -v python3 >/dev/null 2>&1 || api_err internal "hf needs Python 3.10+ on the server first."
      fetch https://hf.co/cli/install.sh "$dir/hf-install.sh"
      out="$(t 480 bash "$dir/hf-install.sh" --exclude-skill --no-modify-path </dev/null 2>&1)" || api_err internal "The hf installer failed: $(tail -n 3 <<<"$out")"
      ver="latest" ;;
    gcloud)
      [[ ! -e "$HOME/google-cloud-sdk" ]] || api_err internal "google-cloud-sdk already exists in your home folder; update it with 'gcloud components update'."
      f="google-cloud-cli-linux-$($a64 && echo arm || echo x86_64).tar.gz"
      fetch "https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/$f" "$dir/$f"
      tar -xzf "$dir/$f" -C "$HOME" 2>/dev/null || api_err internal "$f isn't a valid archive."
      out="$(t 480 "$HOME/google-cloud-sdk/install.sh" --quiet --usage-reporting=false --path-update=false --command-completion=false </dev/null 2>&1)" ||
        api_err internal "The gcloud installer failed: $(tail -n 3 <<<"$out")"
      for bin in gcloud gsutil bq; do ln -sf "$HOME/google-cloud-sdk/bin/$bin" "$HOME/.local/bin/$bin"; done
      ver="latest" ;;
  esac
  api_ok "$(jq -cn --arg n "$name" --arg v "${ver:-}" --arg note "${NOTE:-}" \
    '{installed:true, name:$n, version:$v} + (if $note == "" then {} else {note:$note} end)')"
}

# The latest official glab release from gitlab.com, checksum-verified.
install_glab() {
  local dir="$1" arch rel ver tgz sums_url tgz_url
  arch="$($2 && echo arm64 || echo amd64)"
  rel="$(curl -fsSL --max-time 20 "https://gitlab.com/api/v4/projects/gitlab-org%2Fcli/releases/permalink/latest" 2>/dev/null)"
  ver="$(jq -r '.tag_name // empty' <<<"$rel" 2>/dev/null)"; ver="${ver#v}"
  [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || api_err internal "Couldn't find the latest glab release on gitlab.com."
  tgz="glab_${ver}_linux_${arch}.tar.gz"
  tgz_url="$(jq -r --arg n "$tgz" '.assets.links[] | select(.name==$n) | .direct_asset_url' <<<"$rel")"
  sums_url="$(jq -r '.assets.links[] | select(.name=="checksums.txt") | .direct_asset_url' <<<"$rel")"
  [[ "$tgz_url" == https://gitlab.com/* && "$sums_url" == https://gitlab.com/* ]] ||
    api_err internal "The glab $ver release has no $tgz."
  fetch "$tgz_url" "$dir/$tgz" "$sums_url"
  from_tar "$dir/$tgz" glab "$dir"; put_bin "$FOUND" glab
  api_ok "$(jq -cn --arg v "$ver" '{installed:true, name:"glab", version:$v}')"
}

# Run a command typed on the phone (behind App lock there). Off unless the
# server's config says ALLOW_RUN=1, so a lost phone can't turn it on.
# stdin: line 1 = sudo password (may be empty), line 2 = timeout seconds,
# the rest = the command. Output is stdout+stderr, last 64 KB.
do_run() {
  [[ $# -eq 0 ]] || bad_args "run takes no arguments"
  [[ "$ALLOW_RUN" == 1 ]] ||
    api_err run_disabled "Running commands from the phone is off on this server. To allow it, run this on the server: echo 'ALLOW_RUN=1' >> ~/.config/claude-launcher/config"
  local pw secs cmd dir out rc
  IFS= read -r -t 15 pw || true; pw="${pw//$'\r'/}"
  IFS= read -r -t 15 secs || true
  cmd="$(head -c 65536)"
  exec 0</dev/null
  [[ "$secs" =~ ^[0-9]{1,3}$ ]] && ((secs >= 1 && secs <= 600)) || secs=120
  [[ -n "${cmd//[[:space:]]/}" ]] || bad_args "empty command"
  dir="$(mktemp -d)"
  trap 'rc=$?; rm -rf "$dir"; (exit $rc); on_exit' EXIT
  sudo_askpass "$dir" "$pw"
  unset pw
  out="$(cd "$HOME" && timeout --kill-after=5 "$secs" bash -c "$cmd" </dev/null 2>&1)"
  rc=$?
  rm -rf "$dir"
  ((rc == 124)) && out+=$'\n'"[stopped after $secs s]"
  api_ok "$(jq -cn --arg o "$(tail -c 65536 <<<"$out")" --argjson rc "$rc" '{exit_code:$rc, output:$o}')"
}

# Command Center: a fixed set of `claude` management commands (no shell).
# stdin: the arguments after `claude`, space separated, on one line.
do_claude_cmd() {
  [[ $# -eq 0 ]] || bad_args "claude-cmd takes its arguments on stdin"
  local line out rc x
  IFS= read -r -t 15 line || true
  exec 0</dev/null
  local -a a=()
  read -r -a a <<<"${line//$'\r'/}"   # plain word split: no globbing, no quotes, no expansion
  ((${#a[@]} > 0 && ${#a[@]} <= 20)) || bad_args "usage: claude-cmd (arguments on stdin)"
  for x in "${a[@]}"; do
    [[ "$x" =~ ^[A-Za-z0-9@._:/=+~-]{1,200}$ ]] || api_err invalid_name "'$x' has characters Command Center doesn't allow."
  done
  local allowed=false
  case "${a[0]}" in
    doctor | --version | update | upgrade) ((${#a[@]} == 1)) && allowed=true ;;
    plugin | plugins)
      case "${a[1]:-}" in
        list | install | i | uninstall | remove | enable | disable | update | details) allowed=true ;;
        marketplace) [[ "${a[2]:-}" =~ ^(list|add|remove|rm|update)$ ]] && allowed=true ;;
      esac ;;
    mcp) [[ "${a[1]:-}" =~ ^(list|get|remove)$ ]] && allowed=true ;;
  esac
  $allowed || api_err forbidden "Command Center runs: doctor, update, --version, plugin …, plugin marketplace …, mcp list/get/remove."
  # Installing or updating a plugin, or adding/updating a marketplace, brings in code that runs in every session.
  if [[ "${a[0]}" == plugin || "${a[0]}" == plugins ]]; then
    [[ "${a[1]:-}" =~ ^(install|i|update)$ || ( "${a[1]:-}" == marketplace && "${a[2]:-}" =~ ^(add|update)$ ) ]] && migrate_need_run
  fi
  need claude
  out="$(cd "$HOME" && t 300 env -u ANTHROPIC_API_KEY claude "${a[@]}" </dev/null 2>&1)"
  rc=$?
  out="$(sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' <<<"$out" | tail -c 65536)"
  api_ok "$(jq -cn --arg o "$out" --argjson rc "$rc" '{exit_code:$rc, output:$o}')"
}

# ---- MCP servers --------------------------------------------------------------
# `claude mcp list` starts every server to check it (~10 s), so its output is
# cached and refreshed in the background at most every 5 minutes.
MCP_CACHE="$CACHE_DIR/mcp-list.txt"

mcp_refresh_now() {
  local d; d="$(mktemp -d)"
  (cd "$d" && t 120 claude mcp list </dev/null >"$MCP_CACHE.tmp" 2>&1) && mv -f "$MCP_CACHE.tmp" "$MCP_CACHE"
  rm -rf "$d" "$MCP_CACHE.tmp"
}

# The cached list as JSON: name, scope (user|project|plugin|claude.ai), kind,
# target (a URL, or just the program for stdio: arguments can hold secrets),
# health (connected|failed|needs_auth|unknown).
mcp_json() {
  local users
  users="$(jq -c '.mcpServers // {} | keys' "$HOME/.claude.json" 2>/dev/null || echo '[]')"
  { grep -E '^.+: .+ - (✔|✘|!)' "$MCP_CACHE" 2>/dev/null || true; } | jq -Rsc --argjson users "$users" '
    split("\n") | map(select(length > 0)) | map(
      (index(": ")) as $i | .[0:$i] as $name | .[$i+2:] as $rest |
      ($rest | split(" - ") | last) as $st | ($rest | split(" - ") | .[0:-1] | join(" - ")) as $target |
      {name:$name,
       scope:(if ($name | startswith("claude.ai ")) then "claude.ai"
              elif ($name | startswith("plugin:")) then "plugin"
              elif ($users | index($name)) then "user" else "project" end),
       plugin:(if ($name | startswith("plugin:")) then ($name | split(":")[1]) else null end),
       label:(if ($name | startswith("claude.ai ")) then $name[10:]
              elif ($name | startswith("plugin:")) then ($name | split(":") | last) else $name end),
       kind:(if ($target | test("^https?://")) then "http" else "stdio" end),
       target:(if ($target | test("^https?://")) then ($target | split(" ")[0])
               else ($target | split(" ")[0:2] | join(" ") | .[0:60]) end),
       health:(if ($st | startswith("✔")) then "connected" elif ($st | startswith("!")) then "needs_auth"
               elif ($st | startswith("✘")) then "failed" else "unknown" end),
       detail:($st | sub("^[✔✘!] *"; "") | .[0:160])})'
}

# mcp: the cached list (starts a background refresh when it's stale).
do_mcp() {
  [[ $# -eq 0 ]] || bad_args "mcp takes no arguments"
  local age=999999 refreshing=false
  [[ -f "$MCP_CACHE" ]] && age=$(($(date +%s) - $(stat -c %Y "$MCP_CACHE")))
  if ((age > 300)) && command -v claude >/dev/null 2>&1 && ! pgrep -f "claude-setup.sh --mcp-refresh" >/dev/null; then
    # Fully detached, holding neither the SSH channel (fd 3) nor the lock (fd 9).
    setsid "$SCRIPT_PATH" --mcp-refresh </dev/null >/dev/null 2>&1 3>&- 9>&- &
    refreshing=true
  fi
  api_ok "$(jq -cn --argjson s "$(mcp_json)" --argjson age "$age" --argjson r "$refreshing" \
    '{servers:$s, checked_seconds_ago:(if $age == 999999 then null else $age end), refreshing:$r}')"
}

# mcp-refresh: check every server now (~10 s), then the list.
do_mcp_refresh() {
  [[ $# -eq 0 ]] || bad_args "mcp-refresh takes no arguments"
  need claude
  mcp_refresh_now
  api_ok "$(jq -cn --argjson s "$(mcp_json)" '{servers:$s, checked_seconds_ago:0, refreshing:false}')"
}

# MCP sign-in, driven through `claude /mcp` in a hidden session: the phone
# opens the sign-in link, then sends back the localhost callback URL from its
# address bar (that page fails to load on a phone, but the URL is all Claude
# needs). Only user and plugin servers: /mcp here doesn't list project ones.
MCP_AUTH_SESSION="mcp-auth"
DOCTOR_SESSION="claude-doctor"

# doctor-start: a fresh session of its own running /doctor (Claude's full
# checkup, which can also fix things), so it doesn't land in a project's chat.
# The app opens it in the chat.
do_doctor_start() {
  [[ $# -eq 0 ]] || bad_args "doctor-start takes no arguments"
  need tmux
  command -v claude >/dev/null 2>&1 || api_err internal "'claude' is not installed on the server."
  local dir="$CACHE_DIR/doctor"
  mkdir -p "$dir"
  trust_folder "$dir"
  tmux kill-session -t "=$DOCTOR_SESSION" 2>/dev/null
  # Only this run's conversation, so the chat shows the new one.
  rm -f "$HOME/.claude/projects/$(claude_proj_slug "$dir")/"*.jsonl
  tmux new-session -d -s "$DOCTOR_SESSION" -c "$dir" "env -u ANTHROPIC_API_KEY claude /doctor; exec bash" ||
    api_err internal "tmux could not start the checkup."
  api_ok "$(jq -cn --arg s "$DOCTOR_SESSION" '{session:$s}')"
}
mcp_auth_screen() { tmux capture-pane -p -t "=$MCP_AUTH_SESSION:" 2>/dev/null; }
mcp_auth_key() { tmux send-keys -t "=$MCP_AUTH_SESSION:" "$1"; sleep 0.4; }

# mcp-auth-start (server name on stdin): the sign-in URL.
do_mcp_auth_start() {
  local name i text sel url="" moves=0
  name="$(read_secret_line)"
  exec 0</dev/null
  [[ "$name" =~ ^[A-Za-z0-9_.:@-]{1,100}$ ]] || api_err invalid_name "That isn't an MCP server name."
  need tmux
  command -v claude >/dev/null 2>&1 || api_err internal "'claude' is not installed on the server."
  mkdir -p "$CACHE_DIR/mcp-auth"
  printf '%s' "$name" >"$CACHE_DIR/mcp-auth/server"
  (cd "$CACHE_DIR/mcp-auth" && start_login_session "$MCP_AUTH_SESSION" "$(command -v claude)" /mcp) ||
    api_err internal "Could not start Claude."
  for ((i = 0; i < 120; i++)); do
    sleep 0.5
    text="$(mcp_auth_screen)"
    url="$(grep -A3 -E 'copy this URL manually|Use the URL below' <<<"$text" | grep -oE 'https://[^[:space:]]+' | head -n 1)"
    [[ -n "$url" ]] && break
    sel="$(grep -m1 '❯' <<<"$text")"
    if grep -q 'Yes, I trust this folder' <<<"$text"; then
      [[ "$sel" == *"Yes, I trust"* ]] && mcp_auth_key Enter || mcp_auth_key Down
    elif grep -qE '([0-9]\. |^ *(❯ *)?)(Re-?a|A)uthenticate *$' <<<"$text"; then
      [[ "$sel" == *uthenticate* ]] && mcp_auth_key Enter || mcp_auth_key Down
    elif grep -qE 'Manage MCP servers|^ *MCP servers *$' <<<"$text"; then   # Claude Code 2.1.33x dropped "Manage"
      ((moves++ < 40)) || break
      [[ " $sel " == *" $name "* ]] && mcp_auth_key Enter || mcp_auth_key Down
    fi
  done
  # The provider can forget the app registration Claude saved for this server
  # ("Unrecognized client_id"): drop it so Claude registers again, and retry once.
  local probe=""
  [[ -n "$url" && -z "${MCP_AUTH_RETRY:-}" ]] && probe="$(t 15 curl -s --max-time 10 -w '\n%{http_code}' "$url" 2>/dev/null)"
  if [[ "${probe##*$'\n'}" =~ ^4[0-9][0-9]$ ]] && grep -qiE 'client_id|invalid_client|unknown client' <<<"$probe"; then
    end_login "$MCP_AUTH_SESSION"
    local cred="$HOME/.claude/.credentials.json" tmp
    tmp="$(mktemp "$cred.XXXXXX")" &&
      jq --arg n "$name" '.mcpOAuth |= with_entries(select(.value.serverName != $n))' "$cred" >"$tmp" 2>/dev/null &&
      chmod 600 "$tmp" && mv -f "$tmp" "$cred" || rm -f "$tmp"
    printf '%s\n' "$name" | MCP_AUTH_RETRY=1 "$SCRIPT_PATH" --api mcp-auth-start >&3
    EMITTED=1; exit 0
  fi
  if [[ -z "$url" ]]; then
    end_login "$MCP_AUTH_SESSION"
    api_err internal "Claude didn't offer a sign-in for $name." "$(jq -cn --arg t "$(grep -v '^\s*$' <<<"$text" | tail -n 12)" '{pane:$t}')"
  fi
  api_ok "$(jq -cn --arg u "$url" '{url:$u}')"
}

# mcp-auth-finish (callback URL on stdin): the MCP list, checked again.
# Claude can finish the sign-in by itself and leave the paste box, so the URL
# is only typed while that box is on screen (never into Claude's chat), and
# the answer comes from a fresh `claude mcp list`.
do_mcp_auth_finish() {
  local cb i text msg="" name
  cb="$(read_secret_line)"
  exec 0</dev/null
  cb="${cb//[[:space:]]/}"
  [[ "$cb" =~ ^http://(localhost|127\.0\.0\.1):[0-9]{1,5}/[A-Za-z0-9._~:/?#@!$\&\'()*+,\;=%-]*$ && ${#cb} -le 4000 ]] ||
    api_err invalid_name "Paste the whole address from the browser: it starts with http://localhost:"
  name="$(cat "$CACHE_DIR/mcp-auth/server" 2>/dev/null)"
  need claude
  if tmux has-session -t "=$MCP_AUTH_SESSION" 2>/dev/null && grep -q 'paste the URL' <<<"$(mcp_auth_screen)"; then
    tmux send-keys -t "=$MCP_AUTH_SESSION:" -l -- "$cb"
    tmux send-keys -t "=$MCP_AUTH_SESSION:" Enter
    for ((i = 0; i < 45; i++)); do
      sleep 1
      text="$(mcp_auth_screen)"
      # A URL from another sign-in: this one is still waiting for the right one.
      if ((i >= 3)) && msg="$(grep -m1 "isn't this sign-in" <<<"$text")"; then
        api_err invalid_name "$(sed 's/^ *//; s/ *$//' <<<"$msg")"
      fi
      grep -q 'paste the URL' <<<"$text" && continue
      # Back on the server's page: any error shows above its menu.
      grep -q 'Config location' <<<"$text" &&
        msg="$(awk '/Config location/{f=1; next} /❯/{f=0} f' <<<"$text" | sed 's/^ *//; s/ *$//' | grep -v '^$' | head -n 2)"
      break
    done
  fi
  end_login "$MCP_AUTH_SESSION"
  mcp_refresh_now
  local servers
  servers="$(mcp_json)"
  if [[ -n "$name" ]] && jq -e --arg n "$name" 'any(.[]; .name == $n and .health == "connected")' >/dev/null <<<"$servers"; then
    api_ok "$(jq -cn --argjson s "$servers" '{servers:$s, checked_seconds_ago:0, refreshing:false}')"
  fi
  api_err internal "Sign-in didn't complete${msg:+: $msg}. Start it again."
}

do_mcp_auth_cancel() {
  end_login "$MCP_AUTH_SESSION"
  api_ok '{"cancelled":true}'
}

# plugins: installed + available (from your marketplaces) + marketplaces + Claude's version.
do_plugins() {
  [[ $# -eq 0 ]] || bad_args "plugins takes no arguments"
  need claude
  local d pl mk ver
  d="$(mktemp -d)"
  pl="$(cd "$d" && t 60 claude plugin list --json --available </dev/null 2>/dev/null)"
  mk="$(cd "$d" && t 30 claude plugin marketplace list --json </dev/null 2>/dev/null)"
  ver="$(t 10 claude --version 2>/dev/null </dev/null | grep -oE '^[0-9]+\.[0-9]+\.[0-9]+' | head -n 1)"
  rm -rf "$d"
  # The plugin catalog is large: pass it to jq through files, not arguments.
  printf '%s' "$pl" >"$d.pl"; printf '%s' "$mk" >"$d.mk"
  jq -e . "$d.pl" >/dev/null 2>&1 || { rm -f "$d.pl" "$d.mk"; api_err internal "claude plugin list gave no answer."; }
  jq -e . "$d.mk" >/dev/null 2>&1 || echo '[]' >"$d.mk"
  local res
  res="$(jq -cn --slurpfile pp "$d.pl" --slurpfile mm "$d.mk" --arg v "$ver" '$pp[0] as $p | $mm[0] as $m |
    ($p.installed // []) as $inst | ($inst | map(.id)) as $ids |
    {claude_version:(if $v == "" then null else $v end),
     installed:($inst | map({id, name:(.id | split("@")[0]), marketplace:(.id | split("@")[1:] | join("@")),
       version:(.version // ""), enabled:(.enabled // false), scope:(.scope // "user")})),
     available:(($p.available // []) | map({id:.pluginId, name, marketplace:.marketplaceName,
       description:((.description // "") | .[0:200]), installs:(.installCount // 0),
       installed:(.pluginId as $x | $ids | index($x) != null)})),
     marketplaces:($m | map({name, source:(.repo // .url // .source // "")}))}')"
  rm -f "$d.pl" "$d.mk"
  printf '%s' "$res" >"$d.res"
  # Update lights: the helper says per plugin whether a newer version exists.
  # Not installed or failing: the list goes out without the extra fields.
  if [[ -x "$HOME/.local/bin/claude-plugin-updates" ]]; then
    t 100 "$HOME/.local/bin/claude-plugin-updates" </dev/null >"$d.up" 2>/dev/null || true
    if jq -e 'type == "object"' "$d.up" >/dev/null 2>&1 &&
      jq -c --slurpfile u "$d.up" '.installed |= map(if ($u[0][.id] | type) == "object"
        then . + {update:($u[0][.id].state // "unknown"), latest:($u[0][.id].latest // "")}
          + (if ($u[0][.id].via | type) == "string" and ($u[0][.id].source | type) == "string"
             then {via:$u[0][.id].via, source:$u[0][.id].source} else {} end) else . end)' "$d.res" >"$d.res2" 2>/dev/null; then
      mv -f "$d.res2" "$d.res"
    fi
    rm -f "$d.up" "$d.res2"
  fi
  api_ok_file "$d.res"
}

# skills-update <owner/repo>: update a plugin the `skills` CLI manages (npx skills add), which
# `claude plugin update` can't. Only a package already in the skills lock file: the phone can't
# install arbitrary repos this way.
do_skills_update() {
  local re='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' repo="${1:-}" lock="${CLAUDERC_SKILL_LOCK:-$HOME/.agents/.skill-lock.json}" d out rc
  [[ $# -eq 1 && "$repo" =~ $re ]] || bad_args "usage: skills-update <owner/repo>"
  jq -e --arg r "$repo" '[(.skills // {})[]? | .source? | strings | ascii_downcase] | index($r | ascii_downcase) != null' "$lock" >/dev/null 2>&1 ||
    api_err invalid_name "That skills package isn't installed on this server."
  need npx
  d="$(mktemp -d)"
  out="$(cd "$d" && t 240 npx -y skills add "$repo" -g -y -s '*' </dev/null 2>&1)"; rc=$?
  rm -rf "$d"
  out="$(sed 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\r//g' <<<"$out" | grep -v '^[[:space:]]*$')"
  [[ $rc -eq 0 ]] || api_err internal "Updating $repo failed: $(tail -n 3 <<<"$out")"
  api_ok "$(jq -cn --arg r "$repo" --arg o "$(tail -n 5 <<<"$out")" '{updated:$r, output:$o}')"
}

# disconnect <service>: forget a token service's credentials (and its key file).
do_disconnect() {
  [[ $# -eq 1 && " $TOKEN_SERVICES " == *" $1 "* ]] && svc_def "$1" || bad_args "usage: disconnect <service>"
  local v tmp
  for v in "${SVC_VARS[@]}"; do set_env "$v" ""; done
  [[ "$1" == gcp ]] && set_env CLOUDSDK_CORE_PROJECT ""
  [[ "$1" == googleplay ]] && { set_env SUPPLY_JSON_KEY ""; set_env ANDROID_PUBLISHER_CREDENTIALS ""; }
  [[ -n "$SVC_KEYFILE" ]] && rm -f "$LAUNCHER_CONFIG_DIR/$SVC_KEYFILE"
  if [[ -f "$SERVICES_INFO" ]]; then services_info_set 'del(.[$id])' --arg id "$1"; fi
  ensure_env_hook
  api_ok "$(jq -cn --arg id "$1" '{disconnected:$id}')"
}

# ---- In-app chat ----------------------------------------------------------------
CHAT_LOG="$API_STATE_DIR/chat.log"
chat_log() { printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >>"$CHAT_LOG" 2>/dev/null; }

# The chat PIN was removed (SCRIPT_API 56): the app lock guards the app. Apps still send a PIN line first: every chat action reads
# and drops it (read_secret_line >/dev/null).
# chat-pin-status / chat-pin-set: kept for older apps, which ask for a PIN they think is set; any PIN works.
do_chat_pin_status() {
  [[ $# -eq 0 ]] || bad_args "chat-pin-status takes no arguments"
  api_ok '{"set":true,"required":false,"locked_until":null}'
}
do_chat_pin_set() {
  [[ $# -eq 0 ]] || bad_args "chat-pin-set takes no arguments"
  exec 0</dev/null
  api_ok '{"set":true}'
}

# The session's live conversation file (newest transcript in its project folder).
chat_transcript() {
  local sess="$1" dir pdir sid
  dir="$(session_dir "$sess")"
  pdir="$HOME/.claude/projects/$(claude_proj_slug "$dir")"
  sid="$(live_conversation "$sess")"   # its own conversation first: a fork shares the folder
  [[ -n "$sid" && -f "$pdir/$sid.jsonl" ]] && { printf '%s\n' "$pdir/$sid.jsonl"; return 0; }
  ls -t "$pdir/"*.jsonl 2>/dev/null | head -n 1
}

# chat_session <arg>: validated, running session name in CHAT_SESS (or the call ends).
# Not echoed: api_err inside $(…) would only end the subshell and leave an empty name,
# which tmux reads as "any session".
chat_session() {
  valid_project "$1" || api_err invalid_name "Invalid project name."
  local s; s="$(resolve_session "$1")"
  tmux has-session -t "=$s" 2>/dev/null || api_err invalid_name "No running session named '$1'."
  # Login and sign-in helpers aren't project chats (their folder would be $HOME).
  [[ " $CLAUDE_LOGIN_SESSION $AWS_LOGIN_SESSION mcp-auth " != *" $s "* && "$s" != worker-login-* ]] || api_err invalid_name "No running session named '$1'."
  CHAT_SESS="$s"
}

# chat-open <session>: stdin = PIN. Just checks it (the app's gate).
do_chat_open() {
  [[ $# -eq 1 ]] || bad_args "usage: chat-open <session>"
  local sess; read_secret_line >/dev/null; exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  chat_log "$sess" open
  api_ok "$(jq -cn --arg s "$sess" '{session:$s}')"
}

# chat-history <session>: stdin = PIN. The last messages of the conversation:
# your text, Claude's text, and one-line summaries of its tool calls; plus
# whether it's working or waiting on a question (with that screen).
do_chat_history() {
  [[ $# -eq 1 ]] || bad_args "usage: chat-history <session>"
  local sess tmp; read_secret_line >/dev/null; exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  tmp="$(mktemp)"
  chat_history_json "$sess" "$tmp"
  api_ok_file "$tmp"
}

# chat_screen <sess>: the last 15 lines of the session's screen.
chat_screen() {
  tmux capture-pane -p -J -t "=$1:" 2>/dev/null | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | tail -n 15
}

# chat_mode <screen>: the permission mode Claude's status line shows (none shown = default).
chat_mode() {
  local mode
  mode="$(grep -oE '(auto mode|plan mode|accept edits|bypass permissions) on' <<<"$1" | tail -n 1)"
  case "$mode" in "auto mode"*) echo auto ;; "plan mode"*) echo plan ;; "accept edits"*) echo edits ;; "bypass"*) echo bypass ;; *) echo default ;; esac
}

# chat_token <sess>: changes whenever what the app shows changes. Transcript identity + size + mtime, waiting/busy,
# the mode, and a checksum of the screen only while waiting (while busy the spinner changes every second).
chat_token() {
  local sess="$1" f screen w=0 b=0 mode m=0 ck=0 st
  tmux has-session -t "=$sess" 2>/dev/null || { echo gone; return; }
  f="$(chat_transcript "$sess")"
  st="$({ [[ -n "$f" ]] && stat -c '%i.%s.%Y' "$f"; } 2>/dev/null)"
  screen="$(chat_screen "$sess")"
  grep -qE "$WAIT_RE" <<<"$screen" && w=1
  grep -q "esc to interrupt" <<<"$screen" && b=1
  mode="$(chat_mode "$screen")"
  case "$mode" in auto) m=1 ;; plan) m=2 ;; edits) m=3 ;; bypass) m=4 ;; esac
  ((w)) && ck="$(printf '%s' "$screen" | cksum | cut -d' ' -f1)"
  echo "v1.${st:-0.0.0}.$w$b$m.$ck"
}

# chat_history_json <sess> <out>: writes the chat-history answer (with its token) to <out>.
chat_history_json() {
  local sess="$1" out="$2" f screen waiting=false busy=false tmp mode model="" ask=null tok todos=null
  tok="$(chat_token "$sess")"
  f="$(chat_transcript "$sess")"
  screen="$(chat_screen "$sess")"
  mode="$(chat_mode "$screen")"
  grep -qE "$WAIT_RE" <<<"$screen" && waiting=true
  grep -q "esc to interrupt" <<<"$screen" && busy=true
  # Claude's multiple-choice question (AskUserQuestion) still waiting for an answer, as data for the app.
  if $waiting && [[ -n "$f" ]]; then
    ask="$(tail -n 400 "$f" 2>/dev/null | jq -c -s '
      [.[] | select(.type == "assistant" or .type == "user") | .message.content | if type == "array" then .[] else empty end] as $c
      | [$c[] | select(.type == "tool_result") | .tool_use_id] as $done
      | [$c[] | select(.type == "tool_use" and .name == "AskUserQuestion" and ((.id as $i | $done | index($i)) | not))] | last
      | (.input.questions // null)
      | if . == null then null else map({question:(.question // "" | .[0:500]), header:(.header // "" | .[0:30]), multiSelect:(.multiSelect // false),
          options:((.options // [])[0:8] | map({label:(.label // "" | .[0:120]), description:(.description // "" | .[0:300])}))}) end' 2>/dev/null)"
    [[ -n "$ask" ]] || ask=null
  fi
  # The model of Claude's latest reply.
  [[ -n "$f" ]] && model="$(tail -n 300 "$f" 2>/dev/null | jq -r 'select(.type == "assistant") | .message.model // empty' 2>/dev/null | grep -v '^<' | tail -n 1)"
  # Claude's task list: the newest TodoWrite anywhere in the conversation (one grep, one small jq).
  # TaskCreate/TaskUpdate are not folded in: their input shapes are # unverified (never seen in a real transcript).
  if [[ -n "$f" ]]; then
    todos="$(grep -F '"name":"TodoWrite"' "$f" 2>/dev/null | tail -n 1 | jq -c '
      [(.message.content // [])[]? | select(type == "object" and .type == "tool_use" and .name == "TodoWrite")] | last
      | (.input.todos // null) | if type == "array" then .[0:30] | map(select(type == "object") | {content:(.content // "" | tostring | .[0:200]),
          status:(.status // "" | tostring | if IN("pending","in_progress","completed") then . else "pending" end),
          active:(.activeForm // "" | tostring | .[0:200])}) else null end' 2>/dev/null || true)"
    jq -e . >/dev/null 2>&1 <<<"$todos" || todos=null
  fi
  tmp="$(mktemp)"
  { [[ -n "$f" ]] && tail -n 1500 "$f"; } 2>/dev/null | jq -c '
    # A tool call input for the app: only these keys, each capped (edits: 5 items, old/new 1000 each).
    def cap($n): if type == "string" then .[0:$n] elif type == "boolean" or type == "number" or type == "null" then . else tostring | .[0:$n] end;
    def tinput: (.input // {}) | if type != "object" then {} else
      with_entries(select(.key | IN("command","description","file_path","notebook_path","path","pattern","glob","url","query",
        "subagent_type","prompt","old_string","new_string","content","replace_all","edits"))
      | .key as $k | .value |= (
          if $k == "edits" then (if type == "array" then .[0:5] | map(select(type == "object")
              | {old_string:(.old_string // "" | cap(1000)), new_string:(.new_string // "" | cap(1000))} + (if has("replace_all") then {replace_all} else {} end)) else [] end)
          elif $k == "old_string" or $k == "new_string" or $k == "content" then cap(2000)
          else cap(500) end)) end;
    # A tool result as text (images left out), kept short here; pass 2 decides what leaves.
    def rtext: if type == "string" then . elif type == "array" then [.[]? | select(type == "object" and .type == "text") | .text // "" | tostring] | join("\n") else "" end;
    select(.type == "user" or .type == "assistant" or (.type == "attachment" and .attachment.type == "queued_command")) | . as $l |
    if .type == "attachment" then
      # A message you sent while Claude was working.
      (.attachment.prompt // "") | tostring | select(length > 0 and (startswith("<") | not))
      | {id:$l.uuid, role:"user", text:.[0:8000], ts:$l.timestamp}
    elif .type == "user" then
      ((.message.content | if type == "string" then [.] else [.[]? | select(.type == "text") | .text] end)[]
      | if startswith("<bash-input>") then
          # A "!" command you typed: shown as you typed it, then its output.
          {id:$l.uuid, role:"user", text:("!" + (capture("<bash-input>(?<c>.*)</bash-input>"; "s").c)[0:8000]), ts:$l.timestamp}
        elif contains("<command-name>") then
          # A slash command you ran: shown as you typed it.
          (capture("<command-name>(?<n>[^<]*)</command-name>") | .n) as $n
          | ((capture("<command-args>(?<a>.*)</command-args>"; "s") | .a) // "") as $a
          | {id:$l.uuid, role:"user", text:(($n + (if $a != "" then " " + $a else "" end))[0:8000]), ts:$l.timestamp}
        elif startswith("<bash-stdout>") then
          (capture("<bash-stdout>(?<o>.*)</bash-stdout><bash-stderr>(?<e>.*)</bash-stderr>"; "s") | (.o + .e)) as $out
          | select($out | length > 0) | {id:$l.uuid, role:"assistant", text:("```\n" + $out[0:8000] + "\n```"), ts:$l.timestamp}
        elif length > 0 and (startswith("<") | not) then {id:$l.uuid, role:"user", text:.[0:8000], ts:$l.timestamp}
        else empty end),
      # Tool results: helper rows, joined to their call and dropped in pass 2.
      (($l.message.content | if type == "array" then .[] else empty end) | select(type == "object" and .type == "tool_result")
        | (.content | rtext) as $o
        | {role:"tool_result", rid:(.tool_use_id // ""), out:$o[0:1000], cut:($o | length > 1000), err:(.is_error == true),
           lines:($o | rtrimstr("\n") | if . == "" then 0 else split("\n") | length end)})
    else
      (.message.content // [])[] |
      if .type == "text" then {id:$l.uuid, role:"assistant", text:(.text[0:12000]), ts:$l.timestamp}
      elif .type == "tool_use" and .name == "SendUserFile" then
        # A file Claude sent to the Claude app: shown as a card, fetched with chat-file.
        {id:($l.uuid + "-" + (.id // "")), role:"file", ts:$l.timestamp,
         text:((.input.caption // "") | tostring | .[0:2000]), files:((.input.files // []) | map(tostring) | .[0:10])}
      elif .type == "tool_use" then
        {id:($l.uuid + "-" + (.id // "")), role:"tool", ts:$l.timestamp,
         text:(.name + ": " + ((.input.description // .input.command // .input.file_path // .input.path // .input.pattern // .input.url // .input.query // "") | tostring | .[0:160])),
         tool:{name:(.name // "" | tostring), input:tinput}, tid:(.id // "")}
      else empty end
    end' 2>/dev/null | jq -sc '
      # Results by tool id; the helper rows go BEFORE the window is counted.
      (map(select(.role == "tool_result" and (.rid | type) == "string" and .rid != "")) | map({key:.rid, value:.}) | from_entries) as $res
      | map(select(.role != "tool_result"))
      # The last 60 of your messages and Claude replies, with the tool steps between them.
      | ([to_entries[] | select(.value.role != "tool") | .key] | .[-60] // 0) as $from | .[$from:]
      # Only the last 50 tool rows carry `tool`. Output text only for these tools; others (Read, MCP, web) get error + lines.
      | ([to_entries[] | select(.value.role == "tool") | .key] | .[-50] // 0) as $tf
      | to_entries | map(.key as $i | .value
          | if .role != "tool" then .
            elif $i < $tf or .tool == null then del(.tool, .tid)
            else $res[.tid // ""] as $r
              | if $r == null then del(.tid)
                else .tool.result = ({error:$r.err, lines:$r.lines}
                    + (if (.tool.name | IN("Bash","Grep","Glob","Task","Agent")) then {text:$r.out, cut:$r.cut} else {} end)) | del(.tid) end
            end)' >"$tmp"
  jq -e . "$tmp" >/dev/null 2>&1 || echo '[]' >"$tmp"
  jq -c --arg s "$sess" --argjson w "$waiting" --argjson b "$busy" --arg sc "$screen" --arg mo "$mode" --arg md "$model" --argjson ak "$ask" --arg tk "$tok" --argjson td "$todos" \
    '{session:$s, messages:., waiting:$w, busy:$b, mode:$mo, model:$md, ask:$ak, screen:(if $w then $sc else null end), token:$tk, todos:$td}' "$tmp" >"$out"
  rm -f "$tmp"
}

# chat-watch <session>: stdin = PIN line, then the app's last token (empty = none). Answers like chat-history,
# plus changed:true, as soon as the token differs; else {changed:false, token} after CLAUDERC_WATCH_SECS.
# Polls with stat once a second (no inotify). Two watchers per session at most (flock slots); no shared lock,
# so chat-send is never blocked. A bare newline every CLAUDERC_WATCH_BEAT ticks to the answer stream: when the
# client has gone the write fails and we leave (the launcher execs us, so the pipe is the client's own).
do_chat_watch() {
  [[ $# -eq 1 ]] || bad_args "usage: chat-watch <session>"
  local have sess tok fd="" i n=0 end tmp d="$LAUNCHER_CONFIG_DIR/watch"
  read_secret_line >/dev/null; have="$(read_secret_line)"; exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  [[ "$have" =~ ^[A-Za-z0-9.:-]{0,120}$ ]] || have=""
  mkdir -p "$d" && chmod 700 "$d"
  for i in 1 2; do
    exec {fd}>>"$d/$sess.$i"
    flock -n "$fd" && break
    exec {fd}>&-; fd=""
  done
  [[ -n "$fd" ]] || api_ok "$(jq -cn --arg s "$sess" '{session:$s,changed:false,token:"",retry:true}')"
  end=$((SECONDS + ${CLAUDERC_WATCH_SECS:-25}))
  while :; do
    tok="$(chat_token "$sess")"
    [[ "$tok" != gone ]] || api_err invalid_name "No running session named '$1'."
    if [[ "$tok" != "$have" ]]; then
      tmp="$(mktemp)"
      chat_history_json "$sess" "$tmp"
      jq -c '. + {changed:true}' "$tmp" >"$tmp.out" 2>/dev/null; rm -f "$tmp"
      api_ok_file "$tmp.out"
    fi
    ((SECONDS < end)) || api_ok "$(jq -cn --arg s "$sess" --arg t "$tok" '{session:$s,changed:false,token:$t}')"
    sleep 1
    ((++n % ${CLAUDERC_WATCH_BEAT:-5})) || printf '\n' >&3 2>/dev/null || exit 0
  done
}

# chat-changes <session>: stdin = PIN line. What the session's folder changed against HEAD (read-only):
# {session, dir, git, branch, stat, files:[{path, added, removed, binary, hidden, patch, cut}], untracked, cut_total}.
# Caps: 30 files, 20 KB patch per file, 200 KB in all (over = stat only + cut). Secret-looking paths: stat only.
# git never runs repo-configured commands (fsmonitor, hooks, external diff, textconv) and never writes (no index refresh).
CHANGES_HIDDEN_RE='(^|/)\.env|\.pem$|\.key$|id_[rd]sa|credentials|secret'
secret_path() { local LC_ALL=C; [[ "$1" =~ $CHANGES_HIDDEN_RE ]]; }   # the one rule for secret-looking paths (Files uses it too)
do_chat_changes() {
  [[ $# -eq 1 ]] || bad_args "usage: chat-changes <session>"
  local sess dir gdir base branch sstat tmp pf lines n=0 total=0 cut_total=false added removed path binary hidden cut size untracked
  read_secret_line >/dev/null; exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  dir="$(session_dir "$sess")"; gdir="$dir"
  cgit() { t 20 env GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 GIT_PAGER=cat git --no-pager --literal-pathspecs -C "$gdir" \
    -c core.fsmonitor= -c core.hooksPath=/dev/null -c core.untrackedCache=false "$@" </dev/null 2>/dev/null; }
  if [[ -z "$dir" || ! -d "$dir" || "$(cgit rev-parse --is-inside-work-tree)" != true ]]; then
    api_ok "$(jq -cn --arg s "$sess" --arg d "$dir" '{session:$s, dir:$d, git:false}')"
  fi
  # Paths are repo-root relative (numstat), so every later call runs at the top.
  gdir="$(cgit rev-parse --show-toplevel)"
  [[ -n "$gdir" ]] || api_err internal "Couldn't read the repository."
  if cgit rev-parse -q --verify HEAD >/dev/null; then base=HEAD
  else base="$(cgit hash-object -t tree /dev/null)"; fi   # no commit yet: against the empty tree (hash-object without -w writes nothing)
  [[ -n "$base" ]] || api_err internal "Couldn't read the repository."
  branch="$(cgit symbolic-ref --short -q HEAD || cgit rev-parse --short HEAD || true)"
  local -a dopts=(diff "$base" --no-color --no-ext-diff --no-textconv --no-renames)
  sstat="$(cgit "${dopts[@]}" --shortstat | sed 's/^ *//')"
  tmp="$(mktemp -d)"; pf="$tmp/patch"; lines="$tmp/files"; : >"$lines"
  while IFS=$'\t' read -r -d '' added removed path; do
    if ((n >= 30)); then cut_total=true; break; fi
    n=$((n + 1)); binary=false; hidden=false; cut=false
    [[ "$added" == - ]] && binary=true
    [[ "$added" =~ ^[0-9]+$ && "$removed" =~ ^[0-9]+$ ]] || { added=0; removed=0; }
    secret_path "$path" && hidden=true
    : >"$pf"
    if ! $binary && ! $hidden; then
      cgit "${dopts[@]}" -- "$path" | head -c 20481 >"$pf"
      size="$(stat -c %s "$pf")"
      if ((size > 20480)); then cut=true; : >"$pf"
      elif ((total + size > 204800)); then cut=true; cut_total=true; : >"$pf"
      else total=$((total + size)); fi
    fi
    jq -cn --arg p "$path" --argjson a "${added:-0}" --argjson r "${removed:-0}" --argjson b "$binary" --argjson h "$hidden" --argjson c "$cut" --rawfile pt "$pf" \
      '{path:$p, added:$a, removed:$r, binary:$b, hidden:$h, patch:(if $b or $h or $c then null else $pt end), cut:$c}' >>"$lines" 2>/dev/null
  done < <(cgit "${dopts[@]}" --numstat -z)
  untracked="$(cgit ls-files --others --exclude-standard -z | head -z -n 50 | jq -Rsc 'split("\u0000") | map(select(length > 0))')"
  [[ -n "$untracked" ]] || untracked='[]'
  jq -sc --arg s "$sess" --arg d "$dir" --arg br "$branch" --arg st "$sstat" --argjson u "$untracked" --argjson ct "$cut_total" \
    '{session:$s, dir:$d, git:true, branch:$br, stat:$st, files:., untracked:$u, cut_total:$ct}' "$lines" >"$tmp/out"
  mv "$tmp/out" "$tmp.out"; rm -rf "$tmp"
  api_ok_file "$tmp.out"
}

# ---- Web preview (SCRIPT_API 62, docs/tools-design.md): a dev server running in a project, carried to the phone ----
# One python3 program (stdlib) for both actions, so both use the same rule. A port is allowed only when it is 1024 or
# higher and EVERY listener that could answer on it is on loopback or any address, belongs to this user, and is held
# only by processes whose working folder is inside the projects folder (links resolved).
#   list <projects>            prints {"ports":[...]}
#   connect <projects> <port>  a refusal prints the usual error JSON; else raw bytes stdin -> port -> stdout
# (No single quotes inside: it is one single-quoted string.)
PREVIEW_PY='
import json, os, select, socket, struct, sys

def listeners():
    """{port: {4 or 6: [(uid, inode, is_any)]}} for listeners a connection to loopback can reach."""
    found = {}
    for path, fam in (("/proc/net/tcp", 4), ("/proc/net/tcp6", 6)):
        try:
            with open(path) as f:
                rows = f.read().splitlines()[1:]
        except OSError:
            continue
        for row in rows:
            col = row.split()
            if len(col) < 10 or col[3] != "0A":
                continue
            addr, port = col[1].split(":")
            raw = b"".join(struct.pack("=I", int(addr[i:i + 8], 16)) for i in range(0, len(addr), 8))
            kind = fam
            if fam == 6 and raw[:12] == bytes(10) + b"\xff\xff":   # ::ffff:127.0.0.1 (Java)
                raw, kind = raw[12:], 4
            is_any = not any(raw)
            if is_any or raw == (b"\x7f\0\0\x01" if kind == 4 else bytes(15) + b"\x01"):
                found.setdefault(int(port, 16), {}).setdefault(kind, []).append((int(col[7]), col[9], is_any))
    return found

def holders():
    """{socket inode: [pid]} for the processes this user can look into."""
    held = {}
    for pid in sorted(int(p) for p in os.listdir("/proc") if p.isdigit()):
        try:
            fds = os.listdir("/proc/%d/fd" % pid)
        except OSError:
            continue
        for fd in fds:
            try:
                link = os.readlink("/proc/%d/fd/%s" % (pid, fd))
            except OSError:
                continue
            if link.startswith("socket:["):
                held.setdefault(link[8:-1], set()).add(pid)
    return {k: sorted(v) for k, v in held.items()}

def project_of(pid, root):
    try:
        cwd = os.readlink("/proc/%d/cwd" % pid)
    except OSError:
        return None
    if not cwd.startswith(root + "/") or not os.path.isdir(cwd):
        return None
    return cwd[len(root) + 1:].split("/")[0]

def owner(rows, held, root):
    """(pid, project) when every listener in rows passes the rule, else None."""
    first = None
    for uid, inode, _ in rows:
        pids = held.get(inode, [])
        if uid != os.getuid() or not pids:
            return None
        for pid in pids:
            project = project_of(pid, root)
            if project is None:
                return None
            first = first or (pid, project)
    return first

def name_of(pid):
    try:
        with open("/proc/%d/comm" % pid, errors="replace") as f:
            name = f.read().strip()
        if name.endswith("MainThread"):   # what newer Node versions call themselves
            name = os.path.basename(os.readlink("/proc/%d/exe" % pid))
        return name
    except OSError:
        return ""

def allowed(port, fams, held, root):
    """[(family, address, pid, project)] to dial for this port, best first."""
    ok = []
    for kind, fam, addr in ((4, socket.AF_INET, "127.0.0.1"), (6, socket.AF_INET6, "::1")):
        who = owner(fams[kind], held, root) if port >= 1024 and kind in fams else None
        if who:
            ok.append((fam, addr) + who)
            if kind == 6 and 4 not in fams and any(r[2] for r in fams[6]):   # [::] takes IPv4 too
                ok.append((socket.AF_INET, "127.0.0.1") + who)
    return ok

def refuse(code, message):
    print(json.dumps({"ok": False, "error": {"code": code, "message": message}}))
    sys.exit(1)

def pump(sock):
    """Raw bytes both ways, at most one 64 KB block held per direction. Client EOF is passed on as a half-close;
    ends when the dev server ends or the client has gone."""
    size = 65536
    for fd in (0, 1):
        os.set_blocking(fd, False)
    sock.setblocking(False)
    s = sock.fileno()
    up = down = b""
    up_open = down_open = True
    while down or down_open:
        want = {1: select.POLLOUT if down else 0}   # 0 still reports a client that has gone
        if up_open and not up:
            want[0] = select.POLLIN
        mask = (select.POLLOUT if up else 0) | (select.POLLIN if down_open and not down else 0)
        if mask:
            want[s] = mask
        poll = select.poll()
        for fd, events in want.items():
            poll.register(fd, events)
        ready = dict(poll.poll())
        if ready.get(1, 0) & (select.POLLERR | select.POLLHUP | select.POLLNVAL):
            return
        if 0 in ready:
            try:
                up = os.read(0, size)
                up_open = bool(up)
            except BlockingIOError:
                pass
            except OSError:
                up_open = False
            if not up_open:
                try:
                    sock.shutdown(socket.SHUT_WR)
                except OSError:
                    pass
        if s in ready and up:
            try:
                up = up[sock.send(up):]
            except BlockingIOError:
                pass
            except OSError:   # it takes no more from us, but may still have an answer to read
                up, up_open = b"", False
        if s in ready and down_open and not down:
            try:
                down = sock.recv(size)
                down_open = bool(down)
            except BlockingIOError:
                pass
            except OSError:
                down_open = False
        if down:
            try:
                down = down[os.write(1, down):]
            except BlockingIOError:
                pass
            except OSError:
                return

root = os.path.realpath(sys.argv[2])
if sys.argv[1] == "list":
    held, ports = holders(), []
    for port, fams in sorted(listeners().items()):
        ok = allowed(port, fams, held, root)
        if ok:
            ports.append({"port": port, "process": name_of(ok[0][2]), "project": ok[0][3]})
    print(json.dumps({"ports": ports}))
else:
    port = int(sys.argv[3])
    fams = listeners().get(port)
    targets = allowed(port, fams, holders(), root) if fams else []
    if not targets:
        refuse("forbidden", "No dev server of one of your projects is listening on that port.")
    for fam, addr, _, _ in targets:
        sock = socket.socket(fam, socket.SOCK_STREAM)
        try:
            sock.settimeout(5)
            sock.connect((addr, port))
            break
        except OSError:
            sock.close()
    else:
        refuse("internal", "The dev server did not accept the connection.")
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    pump(sock)
'

# preview-ports -> {ports:[{port, process, project}]}
do_preview_ports() {
  [[ $# -eq 0 ]] || bad_args "preview-ports takes no arguments"
  need python3
  api_ok "$(python3 -I -c "$PREVIEW_PY" list "$PROJECTS_DIR")"
}

# preview-connect <port>: checks the port again, then becomes the byte pump (exec, so no process is left behind it).
do_preview_connect() {
  [[ $# -eq 1 && "$1" =~ ^[1-9][0-9]{3,4}$ ]] && (($1 >= 1024 && $1 <= 65535)) || bad_args "usage: preview-connect <port 1024-65535>"
  need python3
  exec python3 -I -c "$PREVIEW_PY" connect "$PROJECTS_DIR" "$1" >&3 3>&-
}

# dialog_open <screen>: a question has the keyboard, so a pasted message would be lost and its Enter could answer it.
# Not when Claude's input box (a rule, then a line starting with ❯) is there: then the match is only text in the chat.
# Not when the cursor is on a question's own "type something else" row: that row takes the text (the app's answerAsk).
dialog_open() {
  grep -qE "$WAIT_RE" <<<"$1" || return 1
  ! grep -qE 'enter to submit|❯ [0-9]+\. Type something' <<<"$1" || return 1
  ! awk '/^❯/ && prev ~ /^──────/ { box = 1 } { prev = $0 } END { exit !box }' <<<"$1"
}

# chat_paste <session> <message> [guard]: paste the message into the session's box (bracketed paste) and press Enter.
# The pane is read again right before the paste and before every Enter: an open question aborts it (with guard, the
# queue: anything that looks like one, or a busy session), so an Enter can never confirm a dialog that appeared in the gap.
chat_paste() {
  local sess="$1" msg="$2" guard="${3:-}" scr
  chat_guard() {   # 0 = safe to go on
    scr="$(chat_screen "$sess")"
    [[ -n "$guard" ]] || { ! dialog_open "$scr"; return; }
    ! grep -qE "$WAIT_RE" <<<"$scr"
  }
  if [[ -n "$guard" ]]; then
    scr="$(chat_screen "$sess")"
    ! grep -qE "$WAIT_RE|esc to interrupt" <<<"$scr" || api_err internal "The session is busy or waiting for you."
  else
    chat_guard || api_err session_waiting "Claude is waiting for an answer. Answer the question first, then send your message."
  fi
  printf '%s' "$msg" | tmux load-buffer -b "clauderc-chat-$$" - || api_err internal "Couldn't hand the message to tmux."
  tmux paste-buffer -p -d -b "clauderc-chat-$$" -t "=$sess:" || api_err internal "Couldn't paste the message."
  # A long or multi-line paste is collapsed to "[Pasted text …]" and takes a moment to register: give it longer, and press Enter again if it is still sitting in the box.
  if [[ ${#msg} -gt 300 || "$msg" == *$'\n'* ]]; then sleep 1; else sleep 0.3; fi
  chat_guard || api_err session_waiting "Claude just asked a question. Answer it first, then send your message."
  tmux send-keys -t "=$sess:" Enter
  if [[ ${#msg} -gt 300 || "$msg" == *$'\n'* ]]; then
    local i
    for i in 1 2 3 4 5; do   # a busy session can swallow the Enter more than once
      sleep 1
      tmux capture-pane -p -t "=$sess:" 2>/dev/null | tail -n 6 | grep -q '^❯ .*\[Pasted text' || break
      chat_guard || api_err session_waiting "Claude just asked a question. Answer it first, then send your message."
      tmux send-keys -t "=$sess:" Enter
    done
  fi
}

# chat-send <session>: stdin = PIN, then the message (multi-line is fine: it
# goes in as a bracketed paste, then Enter).
do_chat_send() {
  [[ $# -eq 1 ]] || bad_args "usage: chat-send <session>"
  local sess msg
  read_secret_line >/dev/null
  msg="$(head -c 20002; echo x)"   # the x keeps trailing newlines, so the size check below is exact
  exec 0</dev/null
  msg="${msg%x}"; msg="${msg%$'\n'}"   # one closing newline isn't part of the message
  chat_session "$1"; sess="$CHAT_SESS"
  (($(printf '%s' "$msg" | wc -c) <= 20000)) || api_err invalid_name "That message is too long (20,000 characters at most)."
  while [[ "$msg" == *$'\n' ]]; do msg="${msg%$'\n'}"; done
  [[ -n "${msg//[[:space:]]/}" ]] || bad_args "empty message"
  chat_paste "$sess" "$msg"
  unset msg
  chat_log "$sess" send
  api_ok "$(jq -cn --arg s "$sess" '{sent:true, session:$s}')"
}

# ---- Auto-continue queue (docs/queue-design.md): state under <launcher config>/queue, files 600, dir 700 ----
QUEUE_DIR="$LAUNCHER_CONFIG_DIR/queue"
QUEUE_CRON_MARK="# clauderc-queue"
QUEUE_LOG_MAX="${CLAUDERC_QUEUE_LOG_MAX:-1048576}"
QUEUE_DEFAULTS='{"enabled":false,"parallel":1,"max_5h":90,"max_7d":95,"max_turn_min":240,"stars":[]}'

queue_init() { mkdir -p "$QUEUE_DIR" && chmod 700 "$QUEUE_DIR"; }

# queue_lock: one writer at a time (the tick takes the same lock); fd 7 stays open until the call ends.
queue_lock() { queue_init; exec 7>>"$QUEUE_DIR/lock"; flock -w 20 7 || api_err busy "The queue is busy. Try again in a moment."; }

# queue_conf: the owner's settings, with defaults for anything missing.
queue_conf() { jq -c --argjson d "$QUEUE_DEFAULTS" '$d + (. // {})' "$QUEUE_DIR/queue.json" 2>/dev/null || printf '%s' "$QUEUE_DEFAULTS"; }

# queue_conf_write <json>: atomic, mode 600.
queue_conf_write() {
  local tmp; queue_init
  tmp="$(mktemp "$QUEUE_DIR/queue.json.XXXXXX")" || api_err internal "Couldn't save the queue settings."
  printf '%s\n' "$1" >"$tmp" && chmod 600 "$tmp" && mv "$tmp" "$QUEUE_DIR/queue.json" || api_err internal "Couldn't save the queue settings."
}

# queue_log_add <session|-> <event> [detail]: names and states only, never chat text. Rotated at QUEUE_LOG_MAX.
queue_log_add() {
  local f="$QUEUE_DIR/log" d="${3:-}"
  queue_init
  d="${d//[$'\t\r\n']/ }"
  if [[ -f "$f" ]] && (($(stat -c %s "$f" 2>/dev/null || echo 0) >= QUEUE_LOG_MAX)); then mv -f "$f" "$f.1"; fi
  (umask 077; printf '%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" "$d" >>"$f")
}

# queue_cron: the one-minute tick line exists exactly while something is starred.
queue_cron() {
  if [[ "$(jq -r '.stars | length' <<<"$(queue_conf)")" -gt 0 ]]; then
    cron_line_set "$QUEUE_CRON_MARK" on "* * * * * '$HOME/.local/bin/claude-queue' >/dev/null 2>&1 $QUEUE_CRON_MARK"
  else
    cron_line_set "$QUEUE_CRON_MARK" off
  fi
}

# queue_status_json: settings, usage numbers and each starred chat's state (names and states only).
queue_status_json() {
  local usage='{}' st='{}'
  [[ -f "$LAUNCHER_CONFIG_DIR/usage-cache/_main.json" ]] && usage="$(jq -c '{five, seven, five_resets, seven_resets}' "$LAUNCHER_CONFIG_DIR/usage-cache/_main.json" 2>/dev/null || echo '{}')"
  [[ -f "$QUEUE_DIR/state.json" ]] && st="$(jq -c . "$QUEUE_DIR/state.json" 2>/dev/null || echo '{}')"
  jq -cn --argjson c "$(queue_conf)" --argjson u "$usage" --argjson st "$st" --argjson now "${CLAUDERC_NOW:-$(date +%s)}" '
    {enabled:$c.enabled, parallel:$c.parallel, max_5h:$c.max_5h, max_7d:$c.max_7d,
     usage:({five:null, seven:null, five_resets:null, seven_resets:null} + $u),
     limited_until:($st._limited_until // 0),
     chats:[$c.stars[] as $s | ($st[$s] // {}) as $e
       | {session:$s, state:(if $e.waiting then "needs_you" elif $e.gone then "stopped" else ($e.state // "idle") end), since:($e.since // 0), note:($e.note // ""), turns:($e.turns // 0),
          next_try:($e.next_try // 0),
          running_min:(if $e.state == "running" and $e.turn.started then (($now - $e.turn.started) / 60 | floor) else 0 end)}]}'
}

# queue-status
do_queue_status() { [[ $# -eq 0 ]] || bad_args "queue-status takes no arguments"; api_ok "$(queue_status_json)"; }

# queue-on: stdin = PIN. Switching the queue on lets the server type into starred chats unattended.
do_queue_on() {
  [[ $# -eq 0 ]] || bad_args "queue-on takes no arguments"
  read_secret_line >/dev/null; exec 0</dev/null
  queue_lock
  queue_conf_write "$(queue_conf | jq -c '.enabled = true')"
  queue_log_add - on
  api_ok "$(queue_status_json)"
}

# queue-off: no PIN, the kill switch must always work. A running turn finishes its task.
do_queue_off() {
  [[ $# -eq 0 ]] || bad_args "queue-off takes no arguments"
  # A tick holds the lock for up to a minute and never writes queue.json: wait a moment for a star action, then switch off anyway.
  queue_init; exec 7>>"$QUEUE_DIR/lock"; flock -w 2 7 || true
  queue_conf_write "$(queue_conf | jq -c '.enabled = false')"
  queue_log_add - off
  api_ok "$(queue_status_json)"
}

# queue-star <session> on|off: stdin = PIN for "on" only. Un-starring needs none.
do_queue_star() {
  [[ $# -eq 2 && ( "$2" == on || "$2" == off ) ]] || bad_args "usage: queue-star <session> on|off"
  local sess screen
  if [[ "$2" == on ]]; then
    read_secret_line >/dev/null; exec 0</dev/null
    chat_session "$1"; sess="$CHAT_SESS"
    [[ ! "$sess" =~ $GENERAL_SESS_RE ]] || api_err invalid_name "General chats can't join the queue."
    screen="$(tmux capture-pane -p -J -t "=$sess:" 2>/dev/null)"
    ! grep -q 'bypass permissions on' <<<"$screen" || api_err unsafe_mode "This chat skips all permission prompts, so the queue won't run it."
  else
    valid_project "$1" || api_err invalid_name "Invalid project name."
    sess="$(resolve_session "$1")"
  fi
  queue_lock
  if [[ "$2" == on ]]; then
    queue_conf_write "$(queue_conf | jq -c --arg s "$sess" '.stars = ((.stars - [$s]) + [$s])')"
    queue_log_add "$sess" star
  else
    queue_conf_write "$(queue_conf | jq -c --arg s "$sess" '.stars -= [$s]')"
    # A fresh star starts clean: drop its state (failures, error) with the star.
    if [[ -f "$QUEUE_DIR/state.json" ]]; then
      jq -c --arg s "$sess" 'del(.[$s])' "$QUEUE_DIR/state.json" >"$QUEUE_DIR/state.json.new" 2>/dev/null &&
        chmod 600 "$QUEUE_DIR/state.json.new" && mv "$QUEUE_DIR/state.json.new" "$QUEUE_DIR/state.json" || rm -f "$QUEUE_DIR/state.json.new"
    fi
    queue_log_add "$sess" unstar
  fi
  queue_cron
  api_ok "$(jq -cn --arg s "$sess" --argjson on "$([[ "$2" == on ]] && echo true || echo false)" '{session:$s, starred:$on}')"
}

# queue-log [--lines N]: the last N log lines (default 100, at most 500).
do_queue_log() {
  local n=100
  if [[ $# -eq 2 && "$1" == --lines && "$2" =~ ^[0-9]{1,3}$ ]]; then n=$((10#$2)); ((n >= 1 && n <= 500)) || n=500
  elif [[ $# -ne 0 ]]; then bad_args "usage: queue-log [--lines N]"; fi
  api_ok "$(tail -n "$n" "$QUEUE_DIR/log" 2>/dev/null | jq -Rcn '{lines:[inputs | split("\t") | {ts:.[0], session:.[1], event:.[2], detail:(.[3] // "")}]}')"
}

# ---- The tick (claude-queue runs it every minute under flock; see docs/queue-design.md). Never sends keys or answers a prompt. ----
# The same text for every chat: no names, paths or replies from one chat ever go into another.
QUEUE_MSG='[cLaudeRC queue] Automatic turn. Follow "Auto-continue queue" in ~/.claude/CLAUDE.md: Session start, then ONE task from PLAN.md, finished completely (tested, committed, PLAN.md updated). All "Always ask first" stops still apply. If you need the owner, put the question last, on a line starting with QUESTION:. If nothing is left, reply exactly: QUEUE: nothing to do'
QUEUE_RESUME_MSG='[cLaudeRC queue] Usage window reset: continue the task you were on.'
# unverified: the wording of Claude's usage-limit banner (none was found in a real transcript); matched loosely.
QUEUE_LIMIT_RE='usage limit|limit reached|resets [0-9]'

# qmod <session> <jq filter on that session's entry> [jq args]: update the in-memory state ($QST).
qmod() { local s="$1" f="$2"; shift 2; QST="$(jq -c --arg s "$s" --argjson now "$QNOW" "$@" ".[\$s] = ((.[\$s] // {}) | $f)" <<<"$QST")"; }
qget() { jq -r --arg s "$1" "(.[\$s] // {}) | $2" <<<"$QST"; }
# queue_alert <session> <kind>: push to the phone in the background (claude-push knows the opt-in rules; names only, no chat text).
queue_alert() {
  local bin="$HOME/.local/bin/claude-push"
  [[ -x "$bin" ]] || return 0
  ( timeout 30 "$bin" --alert "$1" "$2" </dev/null >/dev/null 2>&1 3>&- 6>&- 7>&- 8>&- 9>&- & ) || true
}
# qstate <session> <state> [note]: set the state (log only a change; names and states, never chat text).
qstate() {
  local old; old="$(qget "$1" '.state // ""')"
  qmod "$1" '(if .state != $st then .since = $now else . end) | .state = $st | .note = $n' --arg st "$2" --arg n "${3:-}"
  [[ "$old" == "$2" ]] && return 0
  case "$2" in question | needs_you | error) queue_alert "$1" "$2" ;; esac
  case "$2" in
    idle | running) ;;
    stopped | unsafe) queue_log_add "$1" skip "$2 ${3:-}" ;;
    backoff | error) queue_log_add "$1" fail "$2 ${3:-}" ;;
    *) queue_log_add "$1" "$2" "${3:-}" ;;
  esac
}
qpane() { tmux capture-pane -p -J -t "=$1:" 2>/dev/null | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' | tail -n 15; }

# queue_usage: sets QFIVE/QSEVEN (empty = unknown) and their reset times. One shared cache with clauderc-team (same keys
# plus five_resets/seven_resets): the endpoint rate-limits, so at most one call per 120 s and none before retry_until.
# shortcut: Retry-After is not read (curl -f hides the headers): a failure waits 120 s; cluster_account still calls the endpoint itself.
queue_usage() {
  local f="$LAUNCHER_CONFIG_DIR/usage-cache/_main.json" c ts ru tok exp raw new
  c="$(jq -c 'if type == "object" then . else {} end' "$f" 2>/dev/null || echo '{}')"
  ts="$(jq -r '.ts // 0 | floor' <<<"$c")"; ru="$(jq -r '.retry_until // 0 | floor' <<<"$c")"
  ((ts > QNOW)) && ts=0                  # the clock went backwards: that number is not from "now"
  ((ru > QNOW + 900)) && ru=$((QNOW + 900))
  if ((QNOW - ts >= 120 && QNOW >= ru)); then
    tok=""; exp=0
    if creds_ok "$HOME/.claude/.credentials.json"; then
      tok="$(jq -r '.claudeAiOauth.accessToken // empty' "$HOME/.claude/.credentials.json")"
      exp="$(jq -r '.claudeAiOauth.expiresAt // 0' "$HOME/.claude/.credentials.json")"
    fi
    if [[ -z "$tok" ]]; then :   # not signed in: nothing to ask
    elif [[ "$exp" =~ ^[0-9]+$ ]] && ((exp > 0 && exp / 1000 <= QNOW)); then
      c="$(jq -c --argjson r "$((QNOW + 120))" '.retry_until = $r' <<<"$c")"   # Claude refreshes its own token when it next runs
    else
      raw="$(usage_fetch_raw "$tok")"
      new="$(jq -c --argjson now "$QNOW" 'def n: if type == "number" then . else null end;
        {ts:$now, retry_until:0, five:(.five_hour.utilization | n), seven:(.seven_day.utilization | n),
         five_resets:(.five_hour.resets_at // null), seven_resets:(.seven_day.resets_at // null)}' <<<"$raw" 2>/dev/null || true)"
      if [[ -n "$new" ]]; then c="$(jq -c --argjson n "$new" '. + $n' <<<"$c")"
      else c="$(jq -c --argjson r "$((QNOW + 120))" '.retry_until = $r' <<<"$c")"; fi
    fi
    ( mkdir -p "${f%/*}" && chmod 700 "${f%/*}" && umask 077 && printf '%s\n' "$c" >"$f.$$" && mv "$f.$$" "$f" ) 2>/dev/null || true
    ts="$(jq -r '.ts // 0 | floor' <<<"$c")"
  fi
  QFIVE=""; QSEVEN=""; QFIVE_R=""; QSEVEN_R=""
  if ((ts <= QNOW && QNOW - ts < 1800)); then   # a failed refresh keeps the last numbers 30 minutes (same as clauderc-team)
    QFIVE="$(jq -r '.five // empty' <<<"$c")"; QSEVEN="$(jq -r '.seven // empty' <<<"$c")"
    QFIVE_R="$(jq -r '.five_resets // empty' <<<"$c")"; QSEVEN_R="$(jq -r '.seven_resets // empty' <<<"$c")"
  fi
}

# queue_over <value> <max>: true when the value is known and at or over max.
queue_over() { [[ -n "$1" ]] && awk -v v="$1" -v m="$2" 'BEGIN{exit !(v+0 >= m+0)}'; }

# queue_reset_at: epoch of the reset of the window that is over its limit (+120 s), else now + 15 min.
queue_reset_at() {
  local r="" t=""
  queue_over "$QFIVE" "$QMAX5" && r="$QFIVE_R"
  [[ -z "$r" ]] && queue_over "$QSEVEN" "$QMAX7" && r="$QSEVEN_R"
  [[ -n "$r" ]] && t="$(date -d "$r" +%s 2>/dev/null || true)"
  if [[ "$t" =~ ^[0-9]+$ ]] && ((t + 120 > QNOW)); then echo $((t + 120)); else echo $((QNOW + 900)); fi
}

# queue_reply <transcript> <skip lines>: {n, stop, api, err, text} of Claude's newest reply after the first <skip> lines.
# api/err: the newest record is Claude Code's own error record (isApiErrorMessage, model "<synthetic>", stop_reason
# stop_sequence; seen on a real transcript: "API Error: Connection lost ...", error "server_error").
queue_reply() {
  tail -n +$(($2 + 1)) "$1" 2>/dev/null | jq -cs '[.[] | select(.type == "assistant")] as $a
    | ([.[] | select(.type == "user" or .type == "assistant")] | last // {}) as $l   # not .[-1]: Claude Code appends system/last-prompt/ai-title/mode records after the last turn
    | {n:($a | length), stop:($a | last | .message.stop_reason // ""), api:(($a | last | .isApiErrorMessage) == true), err:(($a | last | .error) // ""),
       # Esc / "No" on a tool prompt: Claude Code writes a user record "[Request interrupted by user ..." and nothing after it.
       intr:(($l.type == "user") and ((($l.message.content // "") | if type == "string" then . else ([.[]? | select(.type == "text") | .text] | join(" ")) end) | startswith("[Request interrupted by user"))),
       text:((([$a[] | select(any(.message.content[]?; .type == "text"))] | last | [.message.content[]? | select(.type == "text") | .text]) // []) | join("\n"))}' 2>/dev/null ||
    echo '{"n":0,"stop":"","api":false,"err":"","intr":false,"text":""}'
}

# queue_last_event <session> [action regex]: epoch of the newest chat.log entry for the session (0 = none).
# Every chat.log action counts as the owner being there: send, keys, interrupt, open, upload ...
queue_last_event() {
  local last t
  last="$(awk -F'\t' -v s="$1" -v a="${2:-.}" '$2 == s && $3 ~ a {t = $1} END {print t}' "$CHAT_LOG" 2>/dev/null)"
  [[ -n "$last" ]] && t="$(date -d "$last" +%s 2>/dev/null)" && echo "$t" || echo 0
}

# queue_has <regex> <text>: some line of the text matches, after stripping what Claude wraps markers in (quotes, bold, code, a final period).
queue_has() { sed -E 's/^[[:space:]>*_`#-]+//; s/[[:space:]*_`.]+$//' <<<"$2" | grep -qE "$1"; }

# queue_busy_owner <session>: the owner is in the chat (any chat.log entry in the last 20 minutes, or a terminal is attached).
queue_busy_owner() {
  local t
  [[ -n "$(tmux list-clients -t "=$1" 2>/dev/null)" ]] && return 0
  t="$(queue_last_event "$1")"
  ((t > 0 && QNOW - t < 1200))
}

# queue_fail <session> <reason>: backoff 15 min, then 60 min, then error (un-star and star again resets).
queue_fail() {
  local n; n=$(($(qget "$1" '.fails // 0') + 1))
  qmod "$1" '.fails = $n | .next_try = $nt | del(.turn)' --argjson n "$n" --argjson nt "$((QNOW + (n == 1 ? 900 : 3600)))"
  if ((n >= 3)); then qstate "$1" error "$2"; else qstate "$1" backoff "$2"; fi
}

queue_plan_sum() { sha1sum "$(session_dir "$1")/PLAN.md" 2>/dev/null | cut -d' ' -f1 || true; }

# queue_park <session> <note>: the turn is over (or was stopped) and the chat waits for the owner (any chat.log entry newer than now).
queue_park() { qmod "$1" 'del(.turn, .waiting, .wait_since, .done_ticks, .resume)'; qstate "$1" needs_you "$2"; }

# queue_check_running <session>: has the turn finished, hit a prompt, a limit or an error, or gone on too long?
# A prompt keeps the chat `running` with waiting=true: the turn is still the chat's (slot and repo stay held) and is read
# normally once the owner has answered from the app.
queue_check_running() {
  local s="$1" screen f base started r n stop apierr errk text mt ticks tail3 dur cur prev quick
  tmux has-session -t "=$s" 2>/dev/null || { queue_park "$s" "session gone"; return; }   # a reboot: park, never a fresh turn
  started="$(qget "$s" '.turn.started // 0')"
  screen="$(qpane "$s")"
  if ((started > 0 && $(queue_last_event "$s" '^interrupt$') >= started)); then queue_park "$s" "interrupted"; return; fi
  # The turn's own transcript while it exists (a newer file in the folder is another conversation).
  f="$(qget "$s" '.turn.transcript // ""')"; base="$(qget "$s" '.turn.lines // 0')"
  [[ -n "$f" && -f "$f" ]] || { f="$(chat_transcript "$s")"; base=0; }
  r="$(queue_reply "$f" "$base")"; n="$(jq -r .n <<<"$r")"; stop="$(jq -r .stop <<<"$r")"
  apierr="$(jq -r .api <<<"$r")"; errk="$(jq -r .err <<<"$r")"; text="$(jq -r .text <<<"$r")"
  if [[ "$(jq -r .intr <<<"$r")" == true ]]; then queue_park "$s" "interrupted"; return; fi
  if grep -qE "$WAIT_RE" <<<"$screen"; then
    [[ "$(qget "$s" '.waiting // false')" == true ]] || { qmod "$s" '.waiting = true | .wait_since = $now'; queue_log_add "$s" needs_you "waiting for you"; }
    return
  fi
  # Answered: the time spent waiting does not count against max_turn_min.
  [[ "$(qget "$s" '.waiting // false')" != true ]] || { qmod "$s" '.turn.started += ($now - (.wait_since // $now)) | del(.waiting, .wait_since)'; started="$(qget "$s" '.turn.started')"; }
  if ((QNOW - started > QMAXTURN * 60)); then queue_log_add "$s" fail overrun; queue_park "$s" "turn took too long"; return; fi
  if grep -q "esc to interrupt" <<<"$screen"; then qmod "$s" '.done_ticks = 0'; return; fi
  if [[ "$apierr" == true ]]; then
    if [[ "$errk" == rate_limit ]] || grep -qiE "$QUEUE_LIMIT_RE" <<<"$text"; then
      qmod "$s" '.resume = true | del(.turn, .done_ticks)'; qstate "$s" limited "usage limit"; QLU="$(queue_reset_at)"
    else queue_fail "$s" "api error"; fi
    return
  fi
  if ((n == 0)) || [[ "$stop" != end_turn ]]; then
    # No finished reply: a limit banner can only be the last lines of the pane (Claude's own reply text never counts).
    tail3="$(tail -n 3 <<<"$screen")"
    if ((QNOW - started >= 30)) && grep -qiE "$QUEUE_LIMIT_RE" <<<"$tail3"; then
      qmod "$s" '.resume = true | del(.turn, .done_ticks)'; qstate "$s" limited "usage limit"; QLU="$(queue_reset_at)"; return
    fi
    ((n == 0 && QNOW - started >= 90)) && queue_fail "$s" "no reply"   # the paste did not land
    qmod "$s" '.done_ticks = 0'
    return
  fi
  mt="$(stat -c %Y "$f" 2>/dev/null || echo "$QNOW")"
  if ((QNOW - mt < 90)); then qmod "$s" '.done_ticks = 0'; return; fi
  ticks=$(($(qget "$s" '.done_ticks // 0') + 1))
  if ((ticks < 2)); then qmod "$s" '.done_ticks = $t' --argjson t "$ticks"; return; fi
  dur=$((QNOW - started)); cur="$(queue_plan_sum "$s")"; prev="$(qget "$s" '.plan_last // "-"')"
  # Flood guard: three quick turns in a row with PLAN.md unchanged (a "nothing to do" in words the markers miss) park it.
  if ((dur < 300)) && [[ "$prev" == "-" || "$prev" == "x$cur" ]]; then quick=$(($(qget "$s" '.quick // 0') + 1)); else quick=0; fi
  qmod "$s" 'del(.turn, .done_ticks, .resume) | .fails = 0 | .turns = ((.turns // 0) + 1) | .quick = $q | .plan_last = $p' --argjson q "$quick" --arg p "x$cur"
  if queue_has '^QUESTION:' "$text"; then qstate "$s" question "asked you"
  elif queue_has '^QUEUE: nothing to do$' "$text" || ((quick >= 3)); then
    qmod "$s" '.plan_sum = $p | .nothing_at = $now | .quick = 0' --arg p "$cur"
    qstate "$s" nothing "plan empty"
  else qstate "$s" idle; queue_log_add "$s" "done"; fi
}

# queue_eligible <session>: may it get a turn now? Sets states (stopped, needs_you, unsafe) as it finds them; QREPO = its checkout.
queue_eligible() {
  local s="$1" st screen f base r dir repo o nt
  st="$(qget "$s" '.state // "idle"')"
  case "$st" in running | error) return 1 ;; esac
  [[ "$(qget "$s" '.turn // empty')" == "" ]] || return 1
  # No session (a reboot before claude-autostart ran): leave every park as it is, just say "stopped".
  tmux has-session -t "=$s" 2>/dev/null || { [[ "$(qget "$s" '.gone // false')" == true ]] || { qmod "$s" '.gone = true'; queue_log_add "$s" skip "session not running"; }; return 1; }
  [[ "$(qget "$s" '.gone // false')" != true ]] || qmod "$s" 'del(.gone)'
  [[ "$st" == unsafe ]] && st=idle   # re-checked below
  case "$st" in
    needs_you) (($(queue_last_event "$s") > $(qget "$s" '.since // 0'))) || return 1 ;;   # parked until the owner has done something here
    backoff)
      nt="$(qget "$s" '.next_try // 0')"
      ((nt > QNOW + 3600)) && { nt=$((QNOW + 3600)); qmod "$s" '.next_try = $n' --argjson n "$nt"; }   # the clock went backwards once
      ((QNOW >= nt)) || return 1 ;;
    nothing)
      ((QNOW - $(qget "$s" '.nothing_at // 0') >= 86400)) || [[ "$(queue_plan_sum "$s")" != "$(qget "$s" '.plan_sum // ""')" ]] || return 1 ;;
  esac
  # An unanswered question in the newest reply parks the chat whatever the state says (fresh star, lost state file, reboot).
  f="$(chat_transcript "$s")"; base=$(($([[ -f "$f" ]] && wc -l <"$f" || echo 0) - 400)); ((base < 0)) && base=0
  r="$(queue_reply "$f" "$base")"
  if queue_has '^QUESTION:' "$(jq -r .text <<<"$r")"; then [[ "$st" == question ]] || qstate "$s" question "asked you"; return 1; fi
  screen="$(qpane "$s")"
  if grep -qE "$WAIT_RE" <<<"$screen"; then qstate "$s" needs_you "waiting for you"; return 1; fi
  grep -q "esc to interrupt" <<<"$screen" && return 1
  if grep -q 'bypass permissions on' <<<"$screen"; then qstate "$s" unsafe "bypass permissions"; return 1; fi
  queue_busy_owner "$s" && return 1
  dir="$(session_dir "$s")"
  repo="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || echo "$dir")"
  QREPO="$repo"
  # The checkout is taken by another starred chat that holds a turn (running or still has one), will resume one, or is busy right now.
  [[ "$(jq -r --arg me "$s" --arg r "$repo" '[to_entries[] | select(.key | startswith("_") | not) | select(.key != $me)
    | select(.value.state == "running" or .value.turn != null or .value.resume == true) | select(.value.repo == $r)] | length' <<<"$QST")" == 0 ]] || return 1
  for o in "${QSTARS[@]}"; do
    [[ "$o" != "$s" ]] && qpane "$o" | grep -q "esc to interrupt" || continue
    dir="$(session_dir "$o")"
    [[ "$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null || echo "$dir")" == "$repo" ]] && return 1
  done
  return 0
}

queue_enabled() { [[ "$(queue_conf | jq -r .enabled)" == true ]]; }

queue_tick() {
  exec 3>/dev/null   # api_err (inside chat_paste) writes here; the tick has no caller to answer
  queue_init
  local conf s i n running slots par room msg start f lines
  QNOW="${CLAUDERC_NOW:-$(date +%s)}"
  conf="$(queue_conf)"
  [[ "$(jq -r .enabled <<<"$conf")" == true && "$(jq -r '.stars | length' <<<"$conf")" -gt 0 ]] || return 0
  restart_all_running && return 0   # never start a turn in a chat that is about to restart
  QMAX5="$(jq -r .max_5h <<<"$conf")"; QMAX7="$(jq -r .max_7d <<<"$conf")"; QMAXTURN="$(jq -r .max_turn_min <<<"$conf")"; par="$(jq -r .parallel <<<"$conf")"
  QST="$(jq -c 'if type == "object" then . else {} end' "$QUEUE_DIR/state.json" 2>/dev/null || echo '{}')"
  QLU="$(jq -r '._limited_until // 0' <<<"$QST")"
  ((QLU > QNOW + 8 * 86400)) && QLU=$((QNOW + 8 * 86400))   # the clock went backwards once: a window is at most a week
  mapfile -t QSTARS < <(jq -r '.stars[]' <<<"$conf")
  queue_usage
  running=0
  for s in "${QSTARS[@]}"; do
    [[ "$(qget "$s" '.state // ""')" == running ]] && queue_check_running "$s"
    # A chat holds a slot while it has a turn, or while its pane is busy (the owner or an overrun turn).
    if [[ "$(qget "$s" '.state // ""')" == running || "$(qget "$s" '.turn // empty')" != "" ]] || qpane "$s" | grep -q "esc to interrupt"; then running=$((running + 1)); fi
  done
  if ((QNOW >= QLU)); then   # else: waiting for a window reset
    room=true
    queue_over "$QFIVE" "$QMAX5" && room=false
    queue_over "$QSEVEN" "$QMAX7" && room=false
    if [[ "$room" == false ]]; then
      ((QLU == 0)) && queue_log_add - limited "5h ${QFIVE:-?}% 7d ${QSEVEN:-?}%"
      QLU="$(queue_reset_at)"
    elif ((QLU > 0)); then QLU=0; queue_log_add - resumed
    fi
    if [[ "$room" == true ]]; then
      [[ -n "$QFIVE" && -n "$QSEVEN" ]] || par=1   # unknown usage: one turn at a time whatever the setting says
      slots=$((par - running))
      # Round-robin: start after the entry the last send went to, wrap once.
      start=0; n=${#QSTARS[@]}
      for ((i = 0; i < n; i++)); do [[ "${QSTARS[i]}" == "$(jq -r '._cursor // ""' <<<"$QST")" ]] && start=$((i + 1)); done
      for ((i = 0; i < n && slots > 0; i++)); do
        s="${QSTARS[(start + i) % n]}"
        queue_eligible "$s" || continue
        queue_enabled || break   # the owner switched the queue off while this tick ran
        if [[ "$(qget "$s" '.resume // false')" == true ]]; then msg="$QUEUE_RESUME_MSG"; else msg="$QUEUE_MSG"; fi
        f="$(chat_transcript "$s")"; lines="$([[ -f "$f" ]] && wc -l <"$f" || echo 0)"   # counted before the paste
        if ( chat_paste "$s" "$msg" guard ) >/dev/null 2>&1; then
          qmod "$s" 'del(.resume, .waiting) | .done_ticks = 0 | .repo = $r | .turn = {started:$now, transcript:$f, lines:$l}' \
            --arg r "$QREPO" --arg f "$f" --argjson l "$lines"
          qstate "$s" running
          QST="$(jq -c --arg s "$s" '._cursor = $s' <<<"$QST")"
          queue_log_add "$s" sent
          slots=$((slots - 1))
        else
          queue_fail "$s" "paste failed"
        fi
      done
    fi
  fi
  QST="$(jq -c --argjson lu "$QLU" '._limited_until = $lu' <<<"$QST")"
  printf '%s\n' "$QST" >"$QUEUE_DIR/state.json.new" && chmod 600 "$QUEUE_DIR/state.json.new" && mv "$QUEUE_DIR/state.json.new" "$QUEUE_DIR/state.json"
}

# ---- Save and restart (.claude/rules/app-server.md): tell every Code chat a restart is coming, wait until each has saved
# its place, restart it, and tell the ones that were in the middle of something to go on. ----
# A detached worker does it, so the phone can leave. It holds restart-all/lock (fd 8) as long as it lives: lock taken =
# running. Nothing is ever forced: a chat with an open question, or one that doesn't finish in time, is left alone.
RESTART_ALL_DIR="$LAUNCHER_CONFIG_DIR/restart-all"
RESTART_ALL_WAIT="${CLAUDERC_RESTART_WAIT:-600}"     # seconds a chat gets to save (the tests make these short)
RESTART_ALL_POLL="${CLAUDERC_RESTART_POLL:-5}"
RESTART_ALL_RESUME="${CLAUDERC_RESTART_RESUME:-120}" # seconds a restarted chat gets to show its input box
# The same text for every chat: no names, paths or replies from one chat ever go into another.
RESTART_ALL_MSG='[cLaudeRC restart] This session restarts in a few minutes. The conversation is kept, but background commands, helper agents and anything you are watching will stop. Finish the step you are on and start nothing new. Save your place: if this project has a PLAN.md, bring "Current task" up to date so the work can go on from there, and commit finished work on its branch. Do not push, merge or deploy just for this. If there is nothing new to save, change nothing. If you are waiting for the owner to answer a question, repeat that question. Then end your reply with one line: RESTART: continue (you still have work to go on with after the restart, including something you were waiting for) or RESTART: ready (nothing to go on with).'
RESTART_ALL_GO='[cLaudeRC restart] The restart is done. Go on with what you were doing. Background commands and helper agents you had running were stopped: check what they finished, and start again only what is still needed.'

restart_all_running() { [[ -e "$RESTART_ALL_DIR/lock" ]] && ! flock -n "$RESTART_ALL_DIR/lock" true; }

restart_all_json() {
  local running=false; restart_all_running && running=true   # read before the file: a job that just ended has written its end by then
  jq -c --argjson r "$running" '{running:$r, started, deadline, finished, sessions}' "$RESTART_ALL_DIR/status.json" 2>/dev/null ||
    echo '{"running":false,"started":0,"deadline":0,"finished":0,"sessions":[]}'
}

do_restart_all_status() { [[ $# -eq 0 ]] || bad_args "restart-all-status takes no arguments"; api_ok "$(restart_all_json)"; }

do_restart_all_start() {
  [[ $# -eq 0 ]] || bad_args "restart-all-start takes no arguments"
  local names now
  mkdir -p "$RESTART_ALL_DIR" && chmod 700 "$RESTART_ALL_DIR" || api_err internal "Couldn't prepare the restart."
  exec 8>>"$RESTART_ALL_DIR/lock"
  flock -w 2 8 || api_err busy "A save and restart is already running."
  # General chats have their own tab and are left out, as in "Restart all".
  names="$(sessions_list_json | jq -c '[.[] | select(.general | not) | .name]')"
  [[ -n "$names" && "$names" != "[]" ]] || api_err invalid_name "No Code chats are running."
  now="$(date +%s)"
  inbox_put "$RESTART_ALL_DIR/status.json" "$(jq -cn --argjson n "$names" --argjson t "$now" --argjson w "$RESTART_ALL_WAIT" \
    '{started:$t, deadline:($t + $w), finished:0, sessions:[$n[] | {session:., state:"waiting"}]}')" || api_err internal "Couldn't prepare the restart."
  setsid "$SCRIPT_PATH" --restart-all-worker </dev/null >/dev/null 2>&1 3>&- 9>&- &   # keeps fd 8, the lock
  exec 8>&-
  api_ok "$(restart_all_json)"
}

# ra_set <session> <state>. States: waiting, saving, restarting, resuming, then one of the ends: restarted, resumed,
# fresh (restarted, but the old conversation didn't open), answer (restarted, needs the owner), question, late, failed.
ra_set() {
  RA="$(jq -c --arg s "$1" --arg st "$2" '(.sessions[] | select(.session == $s) | .state) = $st' <<<"$RA")"
  inbox_put "$RESTART_ALL_DIR/status.json" "$RA" || true
}
ra_in() { jq -r --arg st "$1" '.sessions[] | select(.state == $st) | .session' <<<"$RA"; }

# ra_restart <session> <go on: 1|0>
ra_restart() {
  local out
  ra_set "$1" restarting
  # Its own process (api_ok exits), without the lock: a tmux server it has to start would keep it forever.
  out="$("$SCRIPT_PATH" --api restart "$1" </dev/null 2>/dev/null 8>&-)"
  if [[ "$(jq -r '.ok' <<<"$out" 2>/dev/null)" != true ]]; then
    # Busy again (the owner wrote something): back to waiting.
    if [[ "$(jq -r '.error.code // ""' <<<"$out" 2>/dev/null)" == session_busy ]]; then ra_set "$1" saving; else ra_set "$1" failed; fi
  elif [[ "$(jq -r '.data.resumed' <<<"$out")" != true ]]; then
    if [[ -n "${RA_FILE[$1]}" ]]; then ra_set "$1" fresh; else ra_set "$1" restarted; fi
  elif [[ "$2" == 1 ]]; then RA_UNTIL[$1]=$(($(date +%s) + RESTART_ALL_RESUME)); ra_set "$1" resuming
  elif [[ "$(jq -r '.data.waiting' <<<"$out")" == true ]]; then ra_set "$1" answer
  else ra_set "$1" restarted; fi
}

restart_all_worker() {
  exec 3>/dev/null   # api_err (inside chat_paste) writes here; nobody is listening
  local s screen r f n deadline
  declare -A RA_FILE=() RA_BASE=() RA_UNTIL=()
  RA="$(jq -c . "$RESTART_ALL_DIR/status.json")" || return 1
  deadline="$(jq -r .deadline <<<"$RA")"
  for s in $(ra_in waiting); do
    screen="$(chat_screen "$s")"
    if grep -qE "$WAIT_RE" <<<"$screen"; then ra_set "$s" question; continue; fi
    f="$(chat_transcript "$s")"; RA_FILE[$s]="$f"
    n="$([[ -f "$f" ]] && wc -l <"$f" || echo 0)"; RA_BASE[$s]="$n"
    if ! grep -q "esc to interrupt" <<<"$screen"; then
      ((n > 0)) || continue   # never used: nothing to save, restarted below
      r="$(queue_reply "$f" $((n > 400 ? n - 400 : 0)))"
      if queue_has '^QUESTION:' "$(jq -r .text <<<"$r")"; then ra_set "$s" question; continue; fi
    fi
    if ( chat_paste "$s" "$RESTART_ALL_MSG" ) >/dev/null 2>&1; then ra_set "$s" saving; else ra_set "$s" failed; fi
  done
  # Only now: a restart takes a while, and the others should be saving meanwhile.
  for s in $(ra_in waiting); do ra_restart "$s" 0; done
  while [[ -n "$(ra_in saving)$(ra_in resuming)" ]]; do
    for s in $(ra_in saving); do
      tmux has-session -t "=$s" 2>/dev/null || { ra_set "$s" failed; continue; }
      screen="$(chat_screen "$s")"
      if ! grep -qE "$WAIT_RE|esc to interrupt" <<<"$screen"; then
        f="${RA_FILE[$s]}"; [[ -n "$f" ]] || { f="$(chat_transcript "$s")"; RA_FILE[$s]="$f"; }
        r="$(queue_reply "$f" "${RA_BASE[$s]}")"
        if [[ "$(jq -r .api <<<"$r")" == true ]]; then ra_set "$s" failed; continue; fi   # a usage limit or an API error
        if [[ "$(jq -r .stop <<<"$r")" == end_turn ]]; then
          if queue_has '^RESTART: continue$' "$(jq -r .text <<<"$r")"; then ra_restart "$s" 1; continue; fi
          if queue_has '^RESTART: ready$' "$(jq -r .text <<<"$r")"; then ra_restart "$s" 0; continue; fi
        fi
      fi
      (($(date +%s) < deadline)) && continue
      if grep -qE "$WAIT_RE" <<<"$screen"; then ra_set "$s" question; else ra_set "$s" late; fi
    done
    for s in $(ra_in resuming); do
      screen="$(chat_screen "$s")"
      # Only once Claude's input box is up, and never into a question (e.g. a new MCP server to approve).
      if grep -q '^❯' <<<"$screen" && ! grep -qE "$WAIT_RE" <<<"$screen" && ( chat_paste "$s" "$RESTART_ALL_GO" guard ) >/dev/null 2>&1; then
        ra_set "$s" resumed
      elif (($(date +%s) >= RA_UNTIL[$s])); then ra_set "$s" answer; fi
    done
    sleep "$RESTART_ALL_POLL"
  done
  inbox_put "$RESTART_ALL_DIR/status.json" "$(jq -c --argjson t "$(date +%s)" '.finished = $t' <<<"$RA")"
}

# ---------------- Inbox: what needs the owner right now (SCRIPT_API 55, docs/ultimate-design.md section 1) ----------------
# Read-only: panes are only captured (never typed into); the queue state, transcripts and the gh cache are only read.
# Items carry names, states, tool names, PR numbers/titles and workflow names; never pane text, reply text, the
# QUESTION line, commands or file paths. State in $INBOX_DIR (700, files 600, written tmp + mv):
#   gh.json   {ts, repos:{"o/r":{dir, branch, ts, stale, prs:[…], builds:[…]}}, logins:{claude, github, workers:{…}}}
#   seen      TSV id fp ts: when a prompt / login item was first seen (its `since`)
#   dismissed TSV id fp ts: hidden while the pair still matches; pruned after 7 days
INBOX_DIR="$LAUNCHER_CONFIG_DIR/inbox"
INBOX_TTL=300                                        # the gh cache: 5 minutes
INBOX_GH_TIMEOUT="${CLAUDERC_INBOX_GH_TIMEOUT:-8}"   # per gh call (the tests make it short)
INBOX_GH_BUDGET=25                                   # every gh call of one refresh together, in seconds
INBOX_MAX_REPOS=30
INBOX_KEEP=604800                                    # dismissals: 7 days
# unverified: the wording of Claude Code's permission prompts (from current Claude Code, not seen on a real pane here).
# Check it on a real pane before `act` (P3) relies on it; a miss only drops approve/deny (the item stays, open only).
PERM_RE='Do you want to (proceed|make this edit|create|run)|Allow .* to'
INBOX_ID_RE='^[a-z]{2,10}-[0-9a-f]{12}$'
INBOX_FP_RE='^[0-9a-f]{12}$'
GITHUB_URL_RE='^(https://([^/@]+@)?|ssh://([^/@]+@)?|[A-Za-z0-9._-]+@)github\.com[:/]'

inbox_init() { mkdir -p "$INBOX_DIR" && chmod 700 "$INBOX_DIR"; }
inbox_sha() { printf '%s' "$1" | sha1sum | cut -c1-12; }

# inbox_put <file> <content>: atomic, mode 600.
inbox_put() {
  local tmp; tmp="$(mktemp "$1.XXXXXX")" || return 1
  { printf '%s\n' "$2" >"$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$1"; } || { rm -f "$tmp"; return 1; }
}

# inbox_tsv_map <file>: {"<id> <fp>": ts} from an "id fp ts" TSV file ({} when there is none).
inbox_tsv_map() {
  [[ -f "$1" ]] || { echo '{}'; return; }   # (jq -Rs on a missing file still prints a value, then fails)
  jq -Rsc 'split("\n") | map(split("\t") | select(length == 3 and (.[2] | test("^[0-9]+$"))) | {key:(.[0] + " " + .[1]), value:(.[2] | tonumber)}) | from_entries' "$1" 2>/dev/null || echo '{}'
}

# inbox_cache: the gh cache, {} when there is none or it is broken.
inbox_cache() { jq -c 'if type == "object" then . else {} end' "$INBOX_DIR/gh.json" 2>/dev/null || echo '{}'; }
inbox_fresh() {
  local ts; ts="$(jq -r '.ts // 0 | numbers | floor' <<<"$1" 2>/dev/null)"
  [[ "$ts" =~ ^[0-9]+$ ]] && ((ts > 0 && ts <= INOW && INOW - ts < INBOX_TTL))   # stamped in the future = the clock moved: refresh
}

# inbox_prompt_lines <session>: the pane's last lines minus Claude's status bar: what a prompt's fp is made of.
inbox_prompt_lines() {
  qpane "$1" | grep -vE '^[[:space:]]*$|^[─━╭╰│ ]+$|⏵⏵|shift\+tab|for shortcuts|esc to interrupt|full +\$[0-9]|last +\$[0-9]|tokens\)$' | sed -e 's/[[:space:]]*$//' || true
}

# inbox_pending_tool <transcript>: "<tool_use id> <tool name>" of the newest tool_use with no tool_result (last 200
# lines), or nothing. Only these two fields leave here; the tool's input (commands, paths) never does.
# unverified: that a waiting permission prompt's tool_use is already in the transcript (P3 checks it on a real server).
inbox_pending_tool() {
  [[ -n "$1" && -f "$1" ]] || return 0
  tail -n 200 "$1" 2>/dev/null | jq -Rc 'fromjson? // empty' 2>/dev/null | jq -rs '
    [.[] | objects | .message.content? | arrays | .[] | objects] as $b
    | [$b[] | select(.type == "tool_result") | .tool_use_id] as $done
    | [$b[] | select(.type == "tool_use" and ((.id // "") | type == "string" and length > 0)) | select(.id as $i | $done | index($i) | not)]
    | last // empty | "\(.id) \(.name // "")"' 2>/dev/null || true
}

# inbox_prompt_rows: a row per Claude session whose pane waits on a question (WAIT_RE, the same test `sessions` makes).
# Approve/deny only for a permission prompt (PERM_RE) whose pending tool_use was found. fp = session + tool_use id +
# the prompt's lines, so a new prompt in the same chat is a new item.
inbox_prompt_rows() {
  local s screen pend tid tool act
  while IFS= read -r s; do
    [[ -n "$s" ]] || continue
    screen="$(qpane "$s")"
    grep -qE "$WAIT_RE" <<<"$screen" || continue
    tid=""; tool=""
    pend="$(inbox_pending_tool "$(chat_transcript "$s")")"
    [[ -n "$pend" ]] && read -r tid tool <<<"$pend"
    [[ "$tid" =~ ^[A-Za-z0-9_-]{1,100}$ ]] || tid=""
    [[ "$tool" =~ ^[A-Za-z0-9_.:-]{1,64}$ ]] || tool=""
    act=false
    grep -qE "$PERM_RE" <<<"$screen" && [[ -n "$tid" && -n "$tool" ]] && act=true
    jq -cn --arg s "$s" --arg tool "$tool" --argjson act "$act" \
      --arg fp "$(inbox_sha "$s"$'\n'"$tid"$'\n'"$(inbox_prompt_lines "$s")")" \
      '{kind:"prompt", key:"prompt|\($s)", fp:$fp, scope:$s, session:$s,
        text:(if $act then "wants to use \($tool)" else "is waiting for an answer" end), title:null, since:null,
        actions:(if $act then ["open","approve","deny","dismiss"] else ["open","dismiss"] end), number:null, run:null}'
  done < <(claude_panes | awk -F'@@' '{print $1}')
}

# inbox_queue_rows <live sessions json>: starred chats the queue parked. question -> "asked you a question"; needs_you,
# error, stopped -> `parked` with the queue's note (fixed strings set by the tick, never reply text). fp = the state's since.
inbox_queue_rows() {
  [[ -f "$QUEUE_DIR/queue.json" ]] || return 0
  queue_status_json | jq -c --argjson live "$1" '.chats[]
    | select(.state == "question" or .state == "needs_you" or .state == "error" or .state == "stopped")
    | (if .state == "question" then "question" else "parked" end) as $k
    | ((.note // "") | tostring | gsub("[[:cntrl:]]"; "") | .[0:60]) as $n
    | .session as $s
    | {kind:$k, key:"\($k)|\($s)", fpsrc:"\(.since // 0)", scope:$s,
       session:(if .state != "stopped" and ($live | index($s)) != null then $s else null end),
       text:(if $k == "question" then "asked you a question" elif .state == "stopped" then "session not running" elif $n != "" then $n else "needs you" end),
       title:null, since:(.since // 0), actions:["open","dismiss"], number:null, run:null}' 2>/dev/null || true
}

# inbox_gh_rows <cache> <live sessions json>: pr and build rows from the gh cache (session = the project's tmux session if it runs).
inbox_gh_rows() {
  jq -c --argjson live "$2" '(.repos // {}) | to_entries[] | .key as $slug | .value as $e
    | (($e.dir // "") | gsub("[.:]"; "-")) as $s
    | (if $s != "" and ($live | index($s)) != null then $s else null end) as $sess
    | (($e.prs // [])[] | {kind:"pr", key:"pr|\($slug)|\(.number)", fpsrc:"\(.head)|\(.concl)", scope:$slug, session:$sess,
         text:"#\(.number) ready to merge · \(.checks) checks green", title, since, actions:["merge","open","dismiss"], number, run:null}),
      (($e.builds // [])[] | {kind:"build", key:"build|\($slug)|\(.workflow)", fpsrc:"\(.run)", scope:$slug, session:$sess,
         text:"\(.workflow) failed on \($e.branch)", title:null, since, actions:["open","dismiss"], number:null, run})' <<<"$1" 2>/dev/null || true
}

# inbox_login_rows <cache>: Claude / GitHub signed out, workers without a login (from the cached checks).
# Workers are keyed login|worker:<name> so a worker named like a service can't share its id.
inbox_login_rows() {
  jq -c 'def row($k; $scope; $t; $st): {kind:"login", key:"login|\($k)", fpsrc:$st, scope:$scope, session:null, text:$t,
           title:null, since:null, actions:["open","dismiss"], number:null, run:null};
    (.logins // {}) as $l
    | (if $l.claude == false then row("claude"; "claude"; "Claude sign-in failed"; "claude:signed_out") else empty end),
      (if $l.github == false then row("github"; "github"; "GitHub sign-in failed"; "github:signed_out") else empty end),
      (($l.workers // {}) | to_entries[] | select(.value == false) | row("worker:\(.key)"; .key; "worker sign-in failed"; "worker:\(.key):signed_out"))' <<<"$1" 2>/dev/null || true
}

# inbox_finish: rows (stdin, one JSON object per line) get id = <kind>- + 12 hex of sha1(key) and fp = 12 hex of sha1 of
# the state an action would act on (prompt rows bring their own fp).
inbox_finish() {
  local row k key fp fps
  while IFS= read -r row; do
    [[ -n "$row" ]] || continue
    IFS=$'\x1f' read -r k key fp fps < <(jq -r '[.kind, .key, (.fp // ""), (.fpsrc // "")] | map(tostring) | join("\u001f")' <<<"$row")
    [[ -n "$fp" ]] || fp="$(inbox_sha "$fps")"
    jq -c --arg id "$k-$(inbox_sha "$key")" --arg fp "$fp" '{id:$id, fp:$fp} + del(.key, .fpsrc, .fp)' <<<"$row"
  done
}

# inbox_dismissed: {"<id> <fp>": ts} of dismissals younger than 7 days. Takes inbox/dismiss.lock (fd 4) unless
# INBOX_DLOCK is set (the caller holds it), and drops older or broken lines from the file.
inbox_dismissed() {
  local f="$INBOX_DIR/dismissed" m locked=1
  if [[ -z "${INBOX_DLOCK:-}" ]]; then
    exec 4>>"$INBOX_DIR/dismiss.lock"
    flock -w 10 4 || locked=0   # busy: read only, prune next time
  fi
  m="$(inbox_tsv_map "$f" | jq -c --argjson min "$((INOW - INBOX_KEEP))" 'with_entries(select(.value >= $min))')"
  if ((locked)) && [[ -f "$f" && "$(jq -r length <<<"$m")" != "$(grep -c . "$f" 2>/dev/null)" ]]; then
    inbox_put "$f" "$(jq -r 'to_entries | map("\(.key | sub(" "; "\t"))\t\(.value)") | join("\n")' <<<"$m")" || true
  fi
  printf '%s' "$m"
}

# inbox_repos <gh user>: "<o/r> <folder> <default branch>" for each project folder whose origin is a github.com repo of
# the owner (gh user or DEFAULT_OWNER), each repo once, at most INBOX_MAX_REPOS.
inbox_repos() {
  local d name url slug br owner seen=" " n=0 u="${1,,}" o="${DEFAULT_OWNER,,}"
  for d in "$PROJECTS_DIR"/*/; do
    d="${d%/}"; name="${d##*/}"
    [[ -e "$d/.git" && "$name" =~ $PROJECT_RE ]] || continue
    url="$(git -C "$d" remote get-url origin 2>/dev/null </dev/null)" || continue
    [[ "$url" =~ $GITHUB_URL_RE ]] || continue
    slug="$(origin_slug "$d")"
    [[ "$slug" =~ $REPO_RE && "$seen" != *" $slug "* ]] || continue
    owner="${slug%%/*}"
    [[ ( -n "$u" && "$owner" == "$u" ) || ( -n "$o" && "$owner" == "$o" ) ]] || continue
    br="$(git -C "$d" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null </dev/null)"; br="${br#origin/}"
    [[ "$br" =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]{0,99}$ ]] || br=main
    seen+="$slug "
    printf '%s %s %s\n' "$slug" "$name" "$br"
    n=$((n + 1)); ((n >= INBOX_MAX_REPOS)) && break
  done
  return 0
}

# inbox_gh <deadline epoch> <gh args…>: one gh call, at most INBOX_GH_TIMEOUT seconds and never past the deadline.
inbox_gh() {
  local left now
  now="$(date +%s)"; left=$(($1 - now)); shift
  ((left > INBOX_GH_TIMEOUT)) && left=$INBOX_GH_TIMEOUT
  ((left >= 1)) || return 1
  timeout --kill-after=2 "$left" gh "$@" </dev/null 2>/dev/null
}

# inbox_fetch_repo <o/r> <default branch> <deadline>: {prs, builds} of one repo, only what qualifies; fails on any error.
# PR: open, not draft, not from a fork, base = default branch, mergeable, every check green (non-empty rollup).
# Build: per workflow the newest completed run on the default branch; failure/timed_out/startup_failure = an item.
# unverified: the shapes of gh's JSON (statusCheckRollup entries with __typename CheckRun {conclusion} / StatusContext
# {state} in upper case, run conclusions in lower case) are from gh's docs, not from a real call on this server.
inbox_fetch_repo() {
  local prs runs
  prs="$(inbox_gh "$3" pr list -R "$1" --state open -L 20 --json number,title,headRefOid,isDraft,mergeable,isCrossRepository,baseRefName,statusCheckRollup,updatedAt)" || return 1
  runs="$(inbox_gh "$3" run list -R "$1" -b "$2" -L 10 --json databaseId,workflowName,status,conclusion,headSha,createdAt)" || return 1
  jq -cn --argjson p "$prs" --argjson r "$runs" --arg b "$2" '
    def clean($n): tostring | gsub("[[:cntrl:]]"; "") | .[0:$n];
    def epoch: (try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch 0) // 0;
    def ok_check: if .__typename == "StatusContext" then .state == "SUCCESS"
      else ((.conclusion // "") | tostring | ascii_upcase) as $c | $c == "SUCCESS" or $c == "NEUTRAL" or $c == "SKIPPED" end;
    def green: (.statusCheckRollup | type) == "array" and (.statusCheckRollup | length) > 0 and all(.statusCheckRollup[]; ok_check);
    {prs: [$p[]? | select((.number | type) == "number" and .isDraft == false and .isCrossRepository == false
                          and .mergeable == "MERGEABLE" and .baseRefName == $b and green)
           | {number, title:((.title // "") | clean(80)), head:((.headRefOid // "") | clean(64)), checks:(.statusCheckRollup | length),
              concl:([.statusCheckRollup[] | (.conclusion // .state // "") | tostring] | join(",")), since:((.updatedAt // "") | epoch)}],
     builds: [[$r[]? | select(.status == "completed" and (.databaseId | type) == "number" and (.workflowName | type) == "string")]
              | group_by(.workflowName)[] | max_by(.createdAt // "")
              | select(((.conclusion // "") | tostring | ascii_downcase) as $c | $c == "failure" or $c == "timed_out" or $c == "startup_failure")
              | {workflow:(.workflowName | clean(60)), run:.databaseId, since:((.createdAt // "") | epoch)}]}' 2>/dev/null
}

# inbox_refresh: rebuild gh.json (the caller holds inbox/lock). A repo whose calls fail or time out keeps its old entry,
# marked stale. Logins: the same local checks `status` and `worker-list` make, no new probes.
inbox_refresh() {
  local old user="" gh_in=false gh_ok=false repos='{}' deadline slug dir br e w='{}' d n s
  old="$(inbox_cache)"
  deadline=$(($(date +%s) + INBOX_GH_BUDGET))
  if command -v gh >/dev/null 2>&1; then
    gh_in=true
    github_logged_in && user="$(t 10 gh api user --jq .login </dev/null 2>/dev/null)"
    if [[ "$user" =~ $OWNER_RE ]]; then gh_ok=true; else user=""; fi
  fi
  if [[ "$gh_ok" == true ]]; then
    while read -r slug dir br; do
      [[ -n "$slug" ]] || continue
      if e="$(inbox_fetch_repo "$slug" "$br" "$deadline")" && [[ -n "$e" ]]; then
        e="$(jq -c --arg d "$dir" --arg b "$br" --argjson now "$INOW" '. + {dir:$d, branch:$b, ts:$now, stale:false}' <<<"$e")"
      else
        e="$(jq -c --arg k "$slug" --arg d "$dir" --arg b "$br" '({prs:[], builds:[]} + (.repos[$k] // {})) + {dir:$d, branch:$b, stale:true}' <<<"$old")"
      fi
      repos="$(jq -c --arg k "$slug" --argjson e "$e" '.[$k] = $e' <<<"$repos")"
    done < <(inbox_repos "$user")
  fi
  for d in "$WORKERS_DIR"/*/; do
    [[ -f "$d/meta.json" ]] || continue
    n="$(basename "$d")"; [[ "$n" =~ $WORKER_RE ]] || continue
    s=false; worker_signed "${d%/}" && s=true
    w="$(jq -c --arg n "$n" --argjson s "$s" '.[$n] = $s' <<<"$w")"
  done
  inbox_put "$INBOX_DIR/gh.json" "$(jq -cn --argjson now "$INOW" --argjson r "$repos" --argjson w "$w" \
    --argjson c "$(creds_ok "${LOGIN_CONFIG_DIR:-$HOME/.claude}/.credentials.json" && echo true || echo false)" \
    --argjson g "$(if [[ "$gh_in" == true ]]; then echo "$gh_ok"; else echo null; fi)" \
    '{ts:$now, repos:$r, logins:{claude:$c, github:$g, workers:$w}}')" || true
}

# inbox_build <cache> <stale true|false>: the answer {now, gh_age, stale, count, items}. Keeps inbox/seen (first-seen
# times of prompt and login items still there) and leaves out dismissed id+fp pairs.
inbox_build() {
  local live rows items dis age stale="$2"
  live="$({ tmux list-sessions -F '#{session_name}' 2>/dev/null || true; } | jq -Rsc 'split("\n") | map(select(. != ""))')"
  rows="$({ inbox_prompt_rows; inbox_queue_rows "$live"; inbox_gh_rows "$1" "$live"; inbox_login_rows "$1"; } | inbox_finish)"
  items="$(jq -sc --argjson seen "$(inbox_tsv_map "$INBOX_DIR/seen")" --argjson now "$INOW" \
    'map(.since = (.since // $seen[.id + " " + .fp] // $now))' <<<"$rows")" || return 1
  inbox_put "$INBOX_DIR/seen" "$(jq -r 'map(select(.kind == "prompt" or .kind == "login") | "\(.id)\t\(.fp)\t\(.since)") | join("\n")' <<<"$items")" || true
  dis="$(inbox_dismissed)"
  age="$(jq -r --argjson now "$INOW" '(.ts // null | numbers | $now - . | if . < 0 then 0 else . end) // "null"' <<<"$1")"
  [[ "$(jq -r '[(.repos // {})[] | .stale == true] | any' <<<"$1")" == true ]] && stale=true
  jq -cn --argjson items "$items" --argjson dis "${dis:-{\}}" --argjson now "$INOW" --argjson age "${age:-null}" --argjson stale "$stale" '
    {"prompt":0, "question":1, "parked":2, "pr":3, "build":4, "login":5} as $rank
    | [$items[] | select($dis[.id + " " + .fp] == null)] | sort_by([($rank[.kind] // 9), .since])
    | {now:$now, gh_age:$age, stale:$stale, count:length,
       items:map({id, fp, kind, scope, session, text, title, since, actions, number, run})}'
}

# inbox: what needs the owner now. Uses the gh cache; when it is older than 5 minutes it is refreshed here under
# inbox/lock (fd 5). A refresh already running is waited for up to 30 s, then the old cache is answered, marked stale.
do_inbox() {
  [[ $# -eq 0 ]] || bad_args "inbox takes no arguments"
  inbox_init || api_err internal "Couldn't create the inbox folder."
  INOW="${CLAUDERC_NOW:-$(date +%s)}"
  local cache stale=false
  cache="$(inbox_cache)"
  if ! inbox_fresh "$cache"; then
    exec 5>>"$INBOX_DIR/lock"
    if flock -w 30 5; then
      cache="$(inbox_cache)"   # another call may have refreshed it while we waited
      inbox_fresh "$cache" || { inbox_refresh; cache="$(inbox_cache)"; }
    else
      stale=true
    fi
    exec 5>&-
  fi
  api_ok "$(inbox_build "$cache" "$stale")"
}

# inbox-dismiss <id> <fp>: hide that item until its fp changes. No PIN: hiding can't do harm, and it comes back as
# soon as anything about it changes. Answers {count} (from the cache; never refreshes).
do_inbox_dismiss() {
  [[ $# -eq 2 && "$1" =~ $INBOX_ID_RE && "$2" =~ $INBOX_FP_RE ]] || bad_args "usage: inbox-dismiss <id> <fp>"
  inbox_init || api_err internal "Couldn't create the inbox folder."
  INOW="${CLAUDERC_NOW:-$(date +%s)}"
  exec 4>>"$INBOX_DIR/dismiss.lock"
  flock -w 10 4 || api_err busy "The inbox is busy. Try again in a moment."
  INBOX_DLOCK=1 inbox_dismissed >/dev/null   # prune first
  grep -q "^$1"$'\t'"$2"$'\t' "$INBOX_DIR/dismissed" 2>/dev/null ||
    (umask 077; printf '%s\t%s\t%s\n' "$1" "$2" "$INOW" >>"$INBOX_DIR/dismissed") || api_err internal "Couldn't save the dismissal."
  exec 4>&-
  api_ok "$(inbox_build "$(inbox_cache)" false | jq -c '{count}')"
}

# ---------------- Project files and chat search (SCRIPT_API 62, docs/tools-design.md) ----------------
# files-list/-read/-write/-search <project> and chats-search read ONE JSON line on stdin. Requested paths, search words
# and file text stay out of argv, the environment and the logs (only the rename that ends a save names its file).
# Path safety: the project folder is entered with `cd -P`; a file is opened first and then judged by where the kernel
# says the open file really is (/proc/self/fd), so no link, in any part of the path, leads out of the project.
# Text goes to jq as base64: `jq -Rs` breaks a character that sits on a 64 KB boundary.
FILES_MAX_TEXT=524288
FILES_SNIP='def snip($i): (if $i > 60 then "…" + .[$i - 60:] else . end) as $s | $s[0:220] + (if ($s | length) > 220 then "…" else "" end);'
FILES_UNB64='def unb64: if . == "" then "" else @base64d end;'

# files_input <max bytes>: the JSON line into $FILES_TMP/in. The folder and an unfinished save go when the script ends.
files_input() {
  FILES_SAVE=""
  FILES_TMP="$(mktemp -d)" || api_err internal "Couldn't create a temporary folder."
  trap 'rc=$?; rm -rf -- "$FILES_TMP"; [[ -z "$FILES_SAVE" ]] || rm -f -- "$FILES_SAVE"; (exit $rc); on_exit' EXIT
  t 60 head -n 1 | head -c "$1" >"$FILES_TMP/in"
  exec 0</dev/null
  jq -es 'length == 1 and (.[0] | type == "object")' "$FILES_TMP/in" >/dev/null 2>&1 || bad_args "Send one JSON object on stdin."
}

# files_get <key>: that string of the input into the variable of the same name (fails when missing or with a NUL).
files_get() {
  IFS= read -r -d '' "$1" < <(jq -j --arg k "$1" '.[$k] | strings | select(any(explode[]; . == 0) | not) | . + "\u0000"' "$FILES_TMP/in")
}

# files_query <min length>: checks `q` (one line, up to 200 characters).
files_query() {
  jq -e --argjson n "$1" '.q | type == "string" and length >= $n and length <= 200 and (any(explode[]; . < 32 or . == 127) | not)' \
    "$FILES_TMP/in" >/dev/null 2>&1 || bad_args "Search for $1 to 200 characters on one line."
}

# files_root <project>: enter the project folder; its real path in FILES_ROOT.
files_root() {
  valid_project "$1" && [[ "$1" != .git ]] || api_err invalid_name "Invalid project name."
  [[ -d "$PROJECTS_DIR/$1" ]] || api_err invalid_name "No project named '$1'."
  [[ ! -L "$PROJECTS_DIR/$1" ]] && cd -P -- "$PROJECTS_DIR/$1" 2>/dev/null || api_err forbidden "That project folder can't be opened."
  FILES_ROOT="$PWD"
}

# A relative path without "..", ".", empty parts or .git.
files_rel_ok() {
  [[ -n "$1" && ${#1} -le 4096 ]] || return 1
  case "/$1/" in */../* | */./* | *//* | */.git/*) return 1 ;; esac
}

# files_inside <real path>: it is in the project and not in .git; its path from there in FILES_REL.
files_inside() {
  [[ "$1" == "$FILES_ROOT"/* ]] || return 1
  FILES_REL="${1#"$FILES_ROOT"/}"
  files_rel_ok "$FILES_REL"
}

# files_open <path>: a readable, regular, not secret file of the project, open as FILES_SRC (each `<"$FILES_SRC"` starts at 0).
files_open() {
  local real="" fd=""
  files_rel_ok "$1" || api_err forbidden "That path isn't allowed."
  ! secret_path "$1" || api_err forbidden "That file may hold secrets, so it isn't shown."
  [[ -e "./$1" ]] || api_err invalid_name "That file isn't on the server any more."
  [[ -f "./$1" ]] || api_err invalid_name "That isn't a regular file."   # before opening: a FIFO would block
  { exec {fd}<"./$1"; } 2>/dev/null || api_err forbidden "That file can't be read."
  IFS= read -r -d '' real < <(readlink -z /proc/self/fd/0 <&"$fd")
  files_inside "$real" || api_err forbidden "That file isn't in this project."
  ! secret_path "$FILES_REL" || api_err forbidden "That file may hold secrets, so it isn't shown."
  FILES_SRC="/proc/self/fd/$fd"
}

# files_text <file> <out>: the file as a JSON string; fails unless it comes back byte for byte (binary: a NUL or not UTF-8).
files_text() {
  tr -d '\000' <"$1" | cmp -s - "$1" || return 1
  base64 -w0 <"$1" | jq -Rs "$FILES_UNB64 unb64" >"$2" 2>/dev/null && jq -j . "$2" | cmp -s - "$1"
}

files_sha() { sha256sum | cut -d' ' -f1; }

# files-list <project>: {"path"} ("" = the project folder) -> {path, entries:[{name,dir,size,mtime,secret}], cut}.
# A link that leaves the project is only a name: no size, not a folder, nothing about its target.
do_files_list() {
  [[ $# -eq 1 ]] || bad_args "usage: files-list <project>"
  local path="" at="" type size mtime name dir secret real n=0 cut=false
  files_input 65536; files_root "$1"
  files_get path || bad_args "files-list needs a path."
  if [[ -n "$path" ]]; then
    files_rel_ok "$path" || api_err forbidden "That path isn't allowed."
    [[ -d "./$path" ]] || api_err invalid_name "That folder isn't on the server any more."
    cd -P -- "./$path" 2>/dev/null || api_err forbidden "That folder can't be opened."
    files_inside "$PWD" || api_err forbidden "That folder isn't in this project."
    at="$FILES_REL/"
  fi
  [[ -r . ]] || api_err forbidden "That folder can't be read."
  : >"$FILES_TMP/rows"
  # "/" can't be in a name, so it separates the fields; the first one puts folders (and links to one) first.
  while IFS=/ read -r -d '' _ type size mtime name; do
    if ((++n > 1000)); then cut=true; break; fi
    dir=false secret=false
    if secret_path "$at$name" || secret_path "$path/$name"; then secret=true; fi
    case "$type" in
      d) dir=true size=0 ;;
      f) ;;
      l)
        size=0 real=""
        IFS= read -r -d '' real < <(realpath -ez -- "./$name" 2>/dev/null)
        if files_inside "$real"; then
          if [[ -d "$real" ]]; then dir=true
          elif [[ -f "$real" ]]; then read -r size mtime < <(stat -L -c '%s %Y' -- "./$name" 2>/dev/null); fi
          if secret_path "$FILES_REL"; then secret=true; fi
        fi ;;
      *) size=0 ;;
    esac
    printf '%s\0' "$name" "$dir" "${size:-0}" "${mtime%%.*}" "$secret" >>"$FILES_TMP/rows"
  done < <(t 15 find . -mindepth 1 -maxdepth 1 ! -name .git \( -xtype d -printf 0 -o -printf 1 \) -printf '/%y/%s/%T@/%f\0' 2>/dev/null |
    LC_ALL=C sort -z -t/ -k1,1 -k5 | head -z -n 1001)
  base64 -w0 <"$FILES_TMP/rows" | jq -Rsc --slurpfile in "$FILES_TMP/in" --argjson cut "$cut" "$FILES_UNB64"'
    unb64 | split("\u0000") | [range(0; length - 1; 5) as $i | .[$i:$i + 5]
      | {name:.[0], dir:(.[1] == "true"), size:(.[2] | tonumber), mtime:(.[3] | tonumber? // 0), secret:(.[4] == "true")}]
    | {path:$in[0].path, entries:sort_by((.dir | not), .name), cut:$cut}' >"$FILES_TMP/out"
  api_ok_file "$FILES_TMP/out"
}

# files-read <project>: {"path"} -> {path, size, sha, text, binary, cut}. Text up to 512 KB (cut = the file goes on).
do_files_read() {
  [[ $# -eq 1 ]] || bad_args "usage: files-read <project>"
  local path="" raw size sha n cut=false binary=true
  files_input 65536; files_root "$1"
  files_get path || bad_args "files-read needs a path."
  files_open "$path"
  raw="$FILES_TMP/raw"
  head -c $((FILES_MAX_TEXT + 1)) <"$FILES_SRC" >"$raw"
  size="$(stat -c %s "$raw")"
  if ((size > FILES_MAX_TEXT)); then
    cut=true
    size="$(stat -c %s - <"$FILES_SRC")"
    sha="$(t 20 sha256sum <"$FILES_SRC" | cut -d' ' -f1)"   # empty for a file too big to hash in 20 s (it can't be saved anyway)
    for n in 0 1 2 3; do   # the cut may fall inside a character
      truncate -s $((FILES_MAX_TEXT - n)) "$raw"
      if files_text "$raw" "$FILES_TMP/text"; then binary=false; break; fi
    done
  else
    sha="$(files_sha <"$raw")"
    if files_text "$raw" "$FILES_TMP/text"; then binary=false; fi
  fi
  if $binary; then echo '""' >"$FILES_TMP/text"; fi
  jq -nc --slurpfile in "$FILES_TMP/in" --slurpfile tx "$FILES_TMP/text" --argjson size "$size" --arg sha "$sha" --argjson b "$binary" --argjson c "$cut" \
    '{path:$in[0].path, size:$size, sha:$sha, text:$tx[0], binary:$b, cut:$c}' >"$FILES_TMP/out"
  api_ok_file "$FILES_TMP/out"
}

# files-write <project>: {"path", "sha", "text"} -> {path, size, sha}. Only an existing text file whose content still has
# that sha (else `changed`), never through a link: a temp file next to it, then a rename.
do_files_write() {
  [[ $# -eq 1 ]] || bad_args "usage: files-write <project>"
  local path="" sha="" new old size base lk=""
  files_input 4000000; files_root "$1"   # 512 KB of text can be six times that as JSON
  new="$FILES_TMP/new" old="$FILES_TMP/old"
  files_get path && files_get sha && [[ "$sha" =~ ^[0-9a-f]{64}$ ]] && jq -e '.text | type == "string"' "$FILES_TMP/in" >/dev/null ||
    bad_args "files-write needs a path, a sha and a text."
  jq -j .text "$FILES_TMP/in" >"$new" || api_err internal "Couldn't store the text."
  size="$(stat -c %s "$new")"
  ((size <= FILES_MAX_TEXT)) || api_err invalid_name "That text is bigger than 512 KB."
  files_text "$new" "$FILES_TMP/text" || bad_args "Only plain text can be saved."
  files_open "$path"
  [[ "$FILES_REL" == "$path" ]] || api_err forbidden "Files behind a link can't be saved."
  [[ -w "$FILES_SRC" ]] || api_err forbidden "That file is read-only."
  head -c $((FILES_MAX_TEXT + 1)) <"$FILES_SRC" >"$old"
  (($(stat -c %s "$old") <= FILES_MAX_TEXT)) || api_err invalid_name "Files bigger than 512 KB can't be saved."
  [[ "$(files_sha <"$old")" == "$sha" ]] || api_err changed "That file changed on the server. Open it again."
  files_text "$old" "$FILES_TMP/text" || api_err invalid_name "Only text files can be saved."
  # Stay in the file's own folder from here on, so swapping a parent folder for a link changes nothing.
  if [[ "$path" == */* ]]; then cd -P -- "./${path%/*}" 2>/dev/null || api_err changed "That folder changed on the server."; fi
  base="${path##*/}"
  [[ "$PWD/$base" == "$FILES_ROOT/$path" ]] || api_err forbidden "Files behind a link can't be saved."
  exec {lk}>>"$API_STATE_DIR/files.lock"
  flock -w 20 "$lk" || api_err busy "Another save is still running. Try again in a moment."
  FILES_SAVE="$(mktemp ./.clauderc-save.XXXXXX 2>/dev/null)" || api_err forbidden "The server can't write in that folder."
  cat "$new" >"$FILES_SAVE" && chmod --reference="$FILES_SRC" "$FILES_SAVE" || api_err internal "Couldn't save the file."
  # Last look, right before the rename: Claude may have edited it meanwhile.
  [[ -f "./$base" && ! -L "./$base" && "$(files_sha <"./$base")" == "$sha" ]] || api_err changed "That file changed on the server. Open it again."
  mv -fT -- "$FILES_SAVE" "./$base" || api_err internal "Couldn't save the file."
  FILES_SAVE=""
  jq -nc --slurpfile in "$FILES_TMP/in" --argjson size "$size" --arg sha "$(files_sha <"$new")" '{path:$in[0].path, size:$size, sha:$sha}' >"$FILES_TMP/out"
  api_ok_file "$FILES_TMP/out"
}

# files-search <project>: {"q", "kind":"name"|"text"} -> {hits:[{path, line, text}], cut}; name hits have line 0 and no
# text. At most 200 hits and 15 s (cut = there may be more). Links, .git, build output, secret and binary files are skipped.
do_files_search() {
  [[ $# -eq 1 ]] || bad_args "usage: files-search <project>"
  local q="" kind="" p line n=0 cut=false left end=$((SECONDS + 15)) list
  local -a codes
  files_input 65536; files_root "$1"
  files_query 1; files_get q
  files_get kind && [[ "$kind" == name || "$kind" == text ]] || bad_args "kind is name or text."
  list="$FILES_TMP/list"; : >"$FILES_TMP/rows"
  t 15 find . -type d \( -name .git -o -name node_modules -o -name build -o -name dist -o -name out -o -name target -o -name .gradle \
    -o -name .next -o -name .cache -o -name __pycache__ \) -prune -o -type f ! -name .git -print0 2>/dev/null |
    LC_ALL=C grep -zvE -- "$CHANGES_HIDDEN_RE" | LC_ALL=C sort -z >"$list"
  codes=("${PIPESTATUS[@]}")
  if ((codes[0] >= 124)); then cut=true; fi   # out of time
  if [[ "$kind" == name ]]; then
    while IFS= read -r -d '' p; do
      if ((SECONDS >= end)); then cut=true; break; fi
      [[ "${p##*/}" == *"$q"* ]] || continue
      if ((++n > 200)); then cut=true; break; fi
      printf '%s\0' "${p#./}" 0 "" >>"$FILES_TMP/rows"
    done <"$list"
  else
    printf '%s\n' "$q" >"$FILES_TMP/q"
    left=$((end - SECONDS)); ((left > 0)) || left=1
    LC_ALL=C t "$left" xargs -0 -r grep -FnHZI -D skip -m 201 -f "$FILES_TMP/q" -- <"$list" 2>/dev/null |
      LC_ALL=C cut -b1-5000 | head -n 1000 >"$FILES_TMP/found"
    codes=("${PIPESTATUS[@]}")
    if ((codes[0] == 124 || codes[0] == 137 || $(wc -l <"$FILES_TMP/found") >= 1000)); then cut=true; fi
    # Each hit is "path NUL line:text"; a path may hold newlines, the text can't.
    while IFS= read -r -d '' p && IFS= read -r line; do
      if ((++n > 200)); then cut=true; break; fi
      printf '%s\0' "${p#./}" "${line%%:*}" "${line#*:}" >>"$FILES_TMP/rows"
    done <"$FILES_TMP/found"
  fi
  base64 -w0 <"$FILES_TMP/rows" | jq -Rsc --slurpfile in "$FILES_TMP/in" --argjson cut "$cut" "$FILES_UNB64 $FILES_SNIP"'
    $in[0].q as $q | unb64 | split("\u0000") | [range(0; length - 1; 3) as $i | .[$i:$i + 3]
      | {path:.[0], line:(.[1] | tonumber? // 0), text:(.[2] | sub("\\s+$"; "") | sub("^\\s+"; "")
          | snip(split($q) | if length > 1 then .[0] | length else 0 end))}] | {hits:., cut:$cut}' >"$FILES_TMP/out"
  api_ok_file "$FILES_TMP/out"
}

# chats-search: {"q"} -> {hits:[{session, general, title, role, ts, snippet}], cut}, newest first: at most 50, 3 per
# conversation, 20 s. Only what chat-history can open: the live conversation of each running code session, and General
# chats (general = the id; session "" while stopped). Only your messages and Claude's replies, never tools' input or
# output; also left out: subagent prompts, injected notes and the summary after a compaction (they can quote either).
do_chats_search() {
  [[ $# -eq 0 ]] || bad_args "chats-search reads the search on stdin"
  local end=$((SECONDS + 20)) cut=false line name id d f left running title
  local -a panes codes
  local -A read_files=()
  files_input 65536; files_query 2
  : >"$FILES_TMP/chats"; : >"$FILES_TMP/hits"
  jq -r '.q | tojson | .[1:-1]' "$FILES_TMP/in" >"$FILES_TMP/q"   # as it is written inside a transcript line
  mapfile -t panes < <(claude_panes)
  running=" "
  for line in "${panes[@]}"; do
    name="${line%%@@*}"; running+="$name "
    valid_project "$name" && ! general_dir_of "$name" >/dev/null || continue
    f="$(chat_transcript "$name")"
    [[ -z "$f" ]] || printf '%s\x1f%s\x1f\x1f%s\n' "$(stat -c %Y -- "$f")" "$name" "$f" >>"$FILES_TMP/chats"
  done
  for d in "$CHAT_DIR"/*/; do
    d="${d%/}"; id="${d##*/}"
    [[ "$id" =~ $GENERAL_ID_RE && ! -L "$d" ]] || continue
    if ((SECONDS >= end)); then cut=true; break; fi
    f="$(general_transcript "$d")"; [[ -n "$f" ]] || continue
    name=""
    if [[ "$running" == *" chat-$id "* ]] && general_dir_of "chat-$id" >/dev/null; then name="chat-$id"; fi
    printf '%s\x1f%s\x1f%s\x1f%s\n' "$(stat -c %Y -- "$f")" "$name" "$id" "$f" >>"$FILES_TMP/chats"
  done
  while IFS=$'\x1f' read -r _ name id f; do
    [[ -z "${read_files[$f]:-}" ]] || continue   # two sessions in one folder can share a conversation
    read_files[$f]=1
    left=$((end - SECONDS))
    if ((left <= 0)); then cut=true; break; fi
    # grep picks the few lines worth parsing; jq then looks at the message text only.
    LC_ALL=C.UTF-8 t "$left" grep -aiF -f "$FILES_TMP/q" -- "$f" 2>/dev/null </dev/null | t "$left" jq -Rc --slurpfile in "$FILES_TMP/in" "$FILES_SNIP"'
      ($in[0].q | gsub("(?<c>[\\\\^$.|?*+()\\[\\]{}])"; "\\\(.c)")) as $re
      | fromjson? | objects | select((.isMeta or .isSidechain or .isCompactSummary) | not) | . as $l
      | (if .type == "assistant" then "assistant" else "user" end) as $role
      | (if .type == "user" or .type == "assistant" then (.message.content? | if type == "array" then .[] | objects | select(.type == "text") | .text else . end)
         elif .type == "attachment" and .attachment.type? == "queued_command" then .attachment.prompt
         else empty end)
      | strings | select($role == "assistant" or (startswith("<") | not))
      | ([match($re; "i").offset][0] // empty) as $i
      | {role:$role, ts:($l.timestamp // "" | tostring), snippet:(snip($i) | gsub("\\s+"; " "))}' >"$FILES_TMP/found" 2>/dev/null
    codes=("${PIPESTATUS[@]}")
    if ((codes[0] >= 124 || codes[1] >= 124)); then cut=true; fi
    [[ -s "$FILES_TMP/found" ]] || continue
    title="$name"
    if [[ -n "$id" ]]; then title="$(general_title "$CHAT_DIR/$id" "$f")"; fi
    printf '%s' "$title" >"$FILES_TMP/title"
    jq -sc --arg s "$name" --arg g "$id" --rawfile ti "$FILES_TMP/title" '{cut:(length > 3), hits:(sort_by(.ts) | .[-3:]
      | map({session:$s, general:(if $g == "" then null else $g end), title:$ti} + .))}' "$FILES_TMP/found" >>"$FILES_TMP/hits"
  done < <(sort -rn "$FILES_TMP/chats")
  jq -sc --argjson cut "$cut" '[.[].hits[]] as $h | {hits:($h | sort_by(.ts) | reverse | .[0:50]), cut:($cut or any(.[]; .cut) or ($h | length) > 50)}' \
    "$FILES_TMP/hits" >"$FILES_TMP/out"
  api_ok_file "$FILES_TMP/out"
}

# chat-commands <session>: stdin = PIN. The slash commands Claude can run there beyond the built-ins:
# your skills and commands, the project's, and those of enabled plugins (as plugin:name).
do_chat_commands() {
  [[ $# -eq 1 ]] || bad_args "usage: chat-commands <session>"
  local sess dir; read_secret_line >/dev/null; exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  dir="$(tmux display-message -p -t "=$sess:" '#{pane_current_path}' 2>/dev/null || true)"
  local plug="$HOME/.claude/plugins/cache" enabled
  enabled="$(jq -r '.enabledPlugins // {} | to_entries[] | select(.value == true) | .key' "$HOME/.claude/settings.json" 2>/dev/null || true)"
  local list
  list="$({
    cmds_in "" "$HOME/.claude"
    [[ -n "$dir" && "$dir" != "$HOME" ]] && cmds_in "" "$dir/.claude"
    local m p v
    for p in "$plug"/*/*/; do
      [[ -d "$p" ]] || continue
      m="$(basename "$(dirname "$p")")"; p="${p%/}"
      grep -qx "$(basename "$p")@$m" <<<"$enabled" || continue
      v="$(ls -v "$p" 2>/dev/null | tail -n 1)"
      [[ -n "$v" ]] && cmds_in "$(basename "$p"):" "$p/$v"
    done
  } 2>/dev/null | sort -u -t$'\t' -k1,1 | head -n 400 | jq -Rcn '[inputs | split("\t") | {name:.[0], hint:(.[1] // "")}]' 2>/dev/null)" || list='[]'
  api_ok "$(jq -cn --argjson c "${list:-[]}" '{commands:$c}')"
}

# cmds_in <prefix> <dir>: "name<TAB>hint" for each skill and command under <dir>/skills and <dir>/commands.
cmds_in() {
  local pre="$1" d="$2" f n h
  for f in "$d"/skills/*/SKILL.md; do
    [[ -f "$f" ]] || continue
    n="$(basename "$(dirname "$f")")"; h="$(skill_hint "$f")"
    printf '/%s%s\t%s\n' "$pre" "$n" "$h"
  done
  for f in "$d"/commands/*.md; do
    [[ -f "$f" ]] || continue
    n="$(basename "$f" .md)"; h="$(skill_hint "$f")"
    printf '/%s%s\t%s\n' "$pre" "$n" "$h"
  done
}

# skill_hint <file>: the front matter's description, first line only, cut short.
skill_hint() {
  awk '/^---/ {c++; next} c==1 && /^description:/ {sub(/^description:[ ]*/, ""); if ($0 ~ /^[>|]/) {w=1; next} print; exit} w && NF {print; exit}' "$1" 2>/dev/null \
    | sed 's/^["'"'"']//; s/["'"'"']$//' | tr -d '\t' | sed 's/^ *//' | cut -c1-80
}

# perm_file <scope> <dir>: the settings file for user (all projects), project (shared) or local (just you, here).
perm_file() {
  case "$1" in
    user) PERM_FILE="$HOME/.claude/settings.json" ;;
    project) PERM_FILE="$2/.claude/settings.json" ;;
    local) PERM_FILE="$2/.claude/settings.local.json" ;;
    *) api_err invalid_name "Scope must be user, project or local." ;;
  esac
}

# perm_dir <session>: the folder the session runs in (never $HOME: the user scope is its own file).
perm_dir() {
  PERM_DIR="$(tmux display-message -p -t "=$1:" '#{pane_current_path}' 2>/dev/null || true)"
  [[ -n "$PERM_DIR" && -d "$PERM_DIR" ]] || api_err internal "Couldn't find the session's folder."
}

# permissions-get <session>: stdin = PIN. Allow/ask/deny rules, default mode and extra folders from each scope's settings file.
do_permissions_get() {
  [[ $# -eq 1 ]] || bad_args "usage: permissions-get <session>"
  local sess sc out="{}" one; read_secret_line >/dev/null; exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  perm_dir "$sess"
  for sc in user project local; do
    perm_file "$sc" "$PERM_DIR"
    if [[ ! -f "$PERM_FILE" ]]; then
      one='{"exists":false,"allow":[],"ask":[],"deny":[],"mode":"","dirs":[]}'
    else
      one="$(jq -c '{exists:true, allow:(.permissions.allow // []), ask:(.permissions.ask // []), deny:(.permissions.deny // []),
          mode:(.permissions.defaultMode // ""), dirs:(.permissions.additionalDirectories // [])}' "$PERM_FILE" 2>/dev/null)" ||
        one='{"exists":true,"invalid":true,"allow":[],"ask":[],"deny":[],"mode":"","dirs":[]}'
    fi
    out="$(jq -c --arg k "$sc" --argjson v "$one" '.[$k]=$v' <<<"$out")"
  done
  api_ok "$(jq -cn --arg d "$PERM_DIR" --argjson s "$out" '{dir:$d, scopes:$s}')"
}

# permissions-set <session>: stdin = PIN, then one JSON line {scope, op, list, rule, new, mode}.
# op: add | remove | edit (rule -> new) | move (rule from list to new = another list) | mode. Other keys in the file are kept.
do_permissions_set() {
  [[ $# -eq 1 ]] || bad_args "usage: permissions-set <session>"
  local req sess scope op list rule new mode tmp
  read_secret_line >/dev/null; req="$(head -c 2000 | tr -d '\000')"; exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  jq -e 'type=="object"' >/dev/null 2>&1 <<<"$req" || api_err invalid_name "The request isn't valid."
  scope="$(jq -r '.scope // ""' <<<"$req")"; op="$(jq -r '.op // ""' <<<"$req")"; list="$(jq -r '.list // ""' <<<"$req")"
  rule="$(jq -r '.rule // ""' <<<"$req")"; new="$(jq -r '.new // ""' <<<"$req")"; mode="$(jq -r '.mode // ""' <<<"$req")"
  perm_dir "$sess"; perm_file "$scope" "$PERM_DIR"
  local rx='^[A-Za-z][A-Za-z0-9_.:-]{0,79}(\([^()]{1,250}\))?$'
  case "$op" in
    add | remove | edit | move)
      [[ "$list" == allow || "$list" == ask || "$list" == deny ]] || api_err invalid_name "List must be allow, ask or deny."
      [[ "$rule" =~ $rx ]] || api_err invalid_name "A rule looks like Bash(git status:*), Read or Edit(src/**)."
      if [[ "$op" == edit ]]; then [[ "$new" =~ $rx ]] || api_err invalid_name "The new rule isn't valid."; fi
      if [[ "$op" == move ]]; then [[ "$new" == allow || "$new" == ask || "$new" == deny ]] || api_err invalid_name "Move to allow, ask or deny."; fi
      ;;
    mode)
      case "$mode" in "" | default | acceptEdits | plan) ;; *) api_err invalid_name "Mode must be default, acceptEdits or plan." ;; esac
      ;;
    *) api_err invalid_name "Unknown change." ;;
  esac
  mkdir -p -- "$(dirname "$PERM_FILE")" || api_err internal "Couldn't create the settings folder."
  [[ -f "$PERM_FILE" ]] || printf '{}\n' >"$PERM_FILE" || api_err internal "Couldn't create the settings file."
  jq -e 'type=="object"' "$PERM_FILE" >/dev/null 2>&1 || api_err invalid_name "That settings file isn't valid JSON; fix it by hand first."
  tmp="$(mktemp "$PERM_FILE.XXXXXX")" || api_err internal "Couldn't write the settings."
  jq --arg op "$op" --arg l "$list" --arg r "$rule" --arg n "$new" --arg m "$mode" '
    def add($k; $v): .permissions[$k] = (((.permissions[$k] // []) + [$v]) | unique_by(.));
    def del($k; $v): .permissions[$k] = ((.permissions[$k] // []) | map(select(. != $v)));
    .permissions = (.permissions // {}) |
    if $op=="add" then add($l; $r)
    elif $op=="remove" then del($l; $r)
    elif $op=="edit" then del($l; $r) | add($l; $n)
    elif $op=="move" then del($l; $r) | add($n; $r)
    else (if $m=="" then del(.permissions.defaultMode) else .permissions.defaultMode=$m end) end' "$PERM_FILE" >"$tmp" 2>/dev/null &&
    jq -e . "$tmp" >/dev/null 2>&1 || { rm -f -- "$tmp"; api_err internal "Couldn't update the settings."; }
  chmod --reference="$PERM_FILE" -- "$tmp" 2>/dev/null || true
  mv -f -- "$tmp" "$PERM_FILE" || { rm -f -- "$tmp"; api_err internal "Couldn't save the settings."; }
  api_ok '{"saved":true}'
}

# chat-interrupt <session>: stdin = PIN. Stops what Claude is doing (Esc).
do_chat_interrupt() {
  [[ $# -eq 1 ]] || bad_args "usage: chat-interrupt <session>"
  local sess; read_secret_line >/dev/null; exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  tmux send-keys -t "=$sess:" Escape
  chat_log "$sess" interrupt
  api_ok '{"interrupted":true}'
}

# upload <session>: stdin = PIN, file name, then the file base64-encoded (up to
# ~15 MB). Saved as <project>/uploads/<name> so Claude can open it; returns
# that path.
do_upload() {
  [[ $# -eq 1 ]] || bad_args "usage: upload <session>"
  local name sess dir d tmp size
  read_secret_line >/dev/null; name="$(read_secret_line)"
  tmp="$(mktemp)"
  trap 'rc=$?; rm -f "$tmp"; (exit $rc); on_exit' EXIT
  head -c 21000000 | tr -d '[:space:]' | base64 -d >"$tmp" 2>/dev/null || { rm -f "$tmp"; api_err invalid_name "The file didn't come through."; }
  exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  # A plain file name: no folders, no leading dot or dash.
  name="$(basename -- "$name")"
  name="$(printf '%s' "$name" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^[.-]*//' | cut -c1-100)"
  [[ -n "$name" ]] || name="upload-$(date +%s)"
  size=$(stat -c %s "$tmp")
  ((size > 0 && size <= 15728640)) || { rm -f "$tmp"; api_err invalid_name "The file is empty or bigger than 15 MB."; }
  dir="$(session_dir "$sess")"
  [[ -d "$dir" ]] || { rm -f "$tmp"; api_err internal "Couldn't find the session's folder."; }
  d="$dir/uploads"; mkdir -p "$d"
  [[ -e "$d/.gitignore" ]] || printf '*\n' >"$d/.gitignore"   # private files: keep them out of `git add -A`
  [[ -e "$d/$name" ]] && name="$(date +%H%M%S)-$$-$name"
  install -m 600 "$tmp" "$d/$name"; rm -f "$tmp"
  chat_log "$sess" upload
  api_ok "$(jq -cn --arg p "uploads/$name" --argjson n "$size" '{path:$p, bytes:$n}')"
}

# chat-file <session>: stdin = PIN, then a file path. A file from this session's
# project folder or Claude's temp folder for it, or one Claude itself sent to
# you in this conversation (SendUserFile), wherever it is; up to 10 MB, base64
# in `data`.
do_chat_file() {
  [[ $# -eq 1 ]] || bad_args "usage: chat-file <session>"
  local path sess dir real size ok=false tf p
  read_secret_line >/dev/null; path="$(read_secret_line)"; exec 0</dev/null
  chat_session "$1"; sess="$CHAT_SESS"
  dir="$(session_dir "$sess")"
  [[ -d "$dir" ]] || api_err internal "Couldn't find the session's folder."
  [[ "$path" == /* ]] || path="$dir/$path"   # Claude sends relative paths: they mean the project folder, not this script's cwd
  real="$(realpath -e -- "$path" 2>/dev/null)" && [[ -f "$real" ]] || api_err invalid_name "That file isn't on the server any more."
  case "$real" in
    "$(realpath "$dir")"/* | "/tmp/claude-$(id -u)/$(claude_proj_slug "$dir")"/*) ok=true ;;
  esac
  if ! $ok; then   # a file Claude sent in this conversation counts, wherever it is
    tf="$(chat_transcript "$sess")"
    if [[ -n "$tf" ]]; then
      while IFS= read -r p; do
        [[ "$(realpath -e -- "$p" 2>/dev/null)" == "$real" ]] && { ok=true; break; }
      done < <(tail -n 3000 "$tf" 2>/dev/null | jq -r 'select(.message.content | type == "array") | .message.content[] | select(.type == "tool_use" and .name == "SendUserFile") | .input.files[]? | strings' 2>/dev/null)
    fi
  fi
  $ok || api_err forbidden "That file isn't in this project and wasn't sent in this conversation."
  size=$(stat -c %s "$real")
  ((size <= 10485760)) || api_err invalid_name "That file is bigger than 10 MB."
  chat_log "$sess" file
  api_ok "$(jq -cn --arg n "$(basename -- "$real")" --argjson b "$size" --rawfile d <(base64 -w0 -- "$real") '{name:$n, bytes:$b, data:$d}')"
}

# chat-log: the last chat opens/sends/uploads (no contents), newest first.
do_chat_log() {
  [[ $# -eq 0 ]] || bad_args "chat-log takes no arguments"
  api_ok "$( { tail -n 100 "$CHAT_LOG" 2>/dev/null || true; } | jq -Rsc '
    split("\n") | map(select(length > 0) | split("\t") | {ts:.[0], session:.[1], action:.[2]}) | reverse')"
}

# ======================================================================
# Morning briefing and live progress (SCRIPT_API 62; docs/tools-design.md, docs/ultimate-design.md section 2)
# State in $BRIEFING_DIR (700, files 600): last = when the owner last saw a briefing, schedule.json = {time, tz, from}
# (from = the first local day to send on), sent = "<local day> ok" or "<local day> <tries so far>".
# ======================================================================
BRIEFING_DIR="$LAUNCHER_CONFIG_DIR/briefing"
BRIEFING_CRON_MARK="# clauderc-briefing"
BRIEFING_TRIES=6                                     # pushes no phone took, per day (one try per 5-minute tick)
PROGRESS_ON="$LAUNCHER_CONFIG_DIR/push-progress/on"  # exists = live progress pushes on (read by claude-push, which keeps its state next to it)

briefing_init() { mkdir -p "$BRIEFING_DIR" && chmod 700 "$BRIEFING_DIR"; }

# The parts of a briefing: each prints one JSON value and runs in its own background subshell, so a broken one costs only its own field.
briefing_sessions() {
  sessions_list_json | jq -c '{total:length, working:(map(select(.busy and (.waiting | not))) | length), waiting:(map(select(.waiting)) | length)}
    | . + {idle:(.total - .working - .waiting)}'
}

# Counts from the queue log since $1 (now = $2). limited_min: minutes between "limited" and "resumed" (or "off") in that time.
briefing_queue() {
  { cat "$QUEUE_DIR/log.1" "$QUEUE_DIR/log" 2>/dev/null || true; } |
    jq -Rnc --argjson since "$1" --argjson now "$2" --argjson on "$(queue_conf | jq -c '.enabled == true')" '
      def after($t): [$t, $since] | max;
      reduce (inputs | split("\t") | select(length >= 3) | {t:(.[0] | try fromdateiso8601 catch null), s:.[1], e:.[2]} | select(.t != null and .t <= $now)) as $l
        ({done:0, questions:0, per:{}, lim:null, sec:0};
         if $l.e == "limited" then .lim = (.lim // $l.t)
         elif ($l.e == "resumed" or $l.e == "off") and .lim != null then .sec += ([$l.t - after(.lim), 0] | max) | .lim = null
         elif $l.t < $since then .
         elif $l.e == "done" then .done += 1 | .per[$l.s] += 1
         elif $l.e == "question" then .questions += 1
         else . end)
      | (if .lim != null then .sec += ($now - after(.lim)) else . end)
      | {enabled:$on, done, questions, limited_min:(.sec / 60 | floor), per_chat:(.per | to_entries | map({session:.key, done:.value}) | sort_by(-.done))}'
}

# {repo, commits, subjects} per project folder. Local branches of the main folder only: they include its worktrees' commits.
briefing_repos() {
  local d slug n seen=" "
  for d in "$PROJECTS_DIR"/*/; do
    d="${d%/}"
    [[ -d "$d/.git" ]] || continue
    slug="$(origin_slug "$d")"; [[ "$slug" =~ $REPO_RE ]] || slug="${d##*/}"
    [[ "$seen" != *" $slug "* ]] || continue
    seen+="$slug "
    n="$(t 10 git -C "$d" rev-list --count --since="@$1" HEAD --branches 2>/dev/null </dev/null)"
    [[ "$n" =~ ^[0-9]+$ ]] || n=0   # an empty or broken repo
    { ((n == 0)) || t 10 git -C "$d" log --since="@$1" --format=%s -n 3 HEAD --branches 2>/dev/null </dev/null || true; } |
      jq -Rnc --arg r "$slug" --argjson n "$n" '{repo:$r, commits:$n, subjects:[inputs | gsub("[[:cntrl:]]"; "") | .[0:80]]}'
  done | jq -sc .
}

briefing_usage() {
  QNOW="$1"; queue_usage   # the shared cache (it refreshes itself, rate-limited); numbers older than 30 minutes are dropped
  jq -cn --arg f "$QFIVE" --arg s "$QSEVEN" --arg fr "$QFIVE_R" --arg sr "$QSEVEN_R" 'def v: if . == "" then null else . end;
    {five:($f | tonumber? // null), seven:($s | tonumber? // null), five_resets:($fr | v), seven_resets:($sr | v)}'
}

briefing_health() {
  local f ok=true k="" dr=""
  for f in "$HOME/claude-setup.sh" "$HOME/bin/claude-launcher-api" "$HOME/.local/bin/claude-backup" "$HOME/.local/bin/clauderc-team" "$HOME/.local/bin/claude-push"; do
    [[ -x "$f" ]] || ok=false
  done
  k="$(head -n 1 "$LAUNCHER_CONFIG_DIR/knowledge/VERSION" 2>/dev/null)"
  if [[ "$k" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then k="$(date -d "$k" +%s 2>/dev/null)"; else k=""; fi
  dr="$(jq -r '.time // empty' "$DRIVE_LAST" 2>/dev/null)"
  [[ -z "$dr" ]] || dr="$(date -d "$dr" +%s 2>/dev/null)"
  jq -cn --argjson now "$1" --argjson ok "$ok" --arg k "$k" --arg dr "$dr" \
    --arg disk "$(df -P "$HOME" 2>/dev/null | awk 'NR == 2 {print 100 - $5}')" --arg load "$(cut -d' ' -f1 /proc/loadavg 2>/dev/null)" \
    --arg up "$(awk '{print int($1 / 86400)}' /proc/uptime 2>/dev/null)" '
    def num: tonumber? // null;
    def age: num | if . == null then null else ([($now - .) / 86400 | floor, 0] | max) end;
    {disk_free_pct:($disk | num), load1:($load | num), uptime_days:($up | num), scripts_ok:$ok, knowledge_age_days:($k | age), drive_backup_age_days:($dr | age)}'
}

# briefing_part <file> <default>: what that part wrote, or the default when it failed.
briefing_part() { jq -ec 'objects, arrays' "$1" 2>/dev/null || printf '%s' "$2"; }

# briefing_json <now>: the whole briefing; names, counts, times and commit subjects, never chat text.
briefing_json() {
  local now="$1" since tmp rc=0 nousage='{"five":null,"seven":null,"five_resets":null,"seven_resets":null}'
  since="$(cat "$BRIEFING_DIR/last" 2>/dev/null)"
  [[ "$since" =~ ^[1-9][0-9]{0,10}$ ]] && ((since <= now)) || since=$((now - 86400))
  tmp="$(mktemp -d)" || return 1
  ( briefing_sessions ) >"$tmp/sessions" 2>/dev/null &
  ( briefing_queue "$since" "$now" ) >"$tmp/queue" 2>/dev/null &
  ( briefing_repos "$since" ) >"$tmp/repos" 2>/dev/null &
  ( briefing_usage "$now" ) >"$tmp/usage" 2>/dev/null &
  ( briefing_health "$now" ) >"$tmp/health" 2>/dev/null &
  ( do_inbox ) 3>"$tmp/inbox" >/dev/null 2>&1 &   # refreshes the gh cache when it is old; its answer (or error) lands in the file
  wait
  inbox_cache >"$tmp/gh"
  jq -cn --argjson now "$now" --argjson since "$since" --slurpfile gh "$tmp/gh" \
    --argjson s "$(briefing_part "$tmp/sessions" null)" --argjson q "$(briefing_part "$tmp/queue" null)" \
    --argjson r "$(briefing_part "$tmp/repos" '[]')" --argjson h "$(briefing_part "$tmp/health" null)" \
    --argjson u "$(briefing_part "$tmp/usage" "$nousage")" --argjson i "$(briefing_part "$tmp/inbox" null)" '
    def n($c; $one; $many): if ($c // 0) > 0 then "\($c) \(if $c == 1 then $one else $many end)" else empty end;
    ($gh[0] // {}) as $g | ($g.logins // {}) as $l
    | [$r[] | ($g.repos[.repo]? // null) as $e
       | . + {fails:($e.builds // [] | length), prs_ready:($e.prs // [] | length)}
       | . + {build:(if $e == null then null elif .fails > 0 then "red" else "green" end)}
       | select(.commits > 0 or .fails > 0 or .prs_ready > 0)] as $repos
    | {since:$since, now:$now,
       headline:([n($q.done; "task done"; "tasks done"), n($q.questions; "question"; "questions"), n($s.waiting; "chat waiting"; "chats waiting"),
                  n($repos | map(.prs_ready) | add; "PR to merge"; "PRs to merge"), n($repos | map(.fails) | add; "build failed"; "builds failed")]
                 | join(" · ") | if . == "" then "Nothing needs you" else . end),
       sessions:$s, queue:$q, repos:($repos | map({repo, commits, subjects, build, prs_ready})), usage:$u,
       health:(if $h == null then null else $h + {logins_failed:[(if $l.claude == false then "claude" else empty end), (if $l.github == false then "github" else empty end),
         (($l.workers // {}) | to_entries[] | select(.value == false) | "worker:\(.key)")]} end),
       inbox_count:($i.data.count? // null)}' || rc=1
  rm -rf -- "$tmp"
  return "$rc"
}

# briefing [--seen]: the briefing since the owner last saw one (default: 24 hours). --seen = it was shown, so the next one starts now.
do_briefing() {
  [[ $# -eq 0 || ( $# -eq 1 && "$1" == --seen ) ]] || bad_args "usage: briefing [--seen]"
  local now="${CLAUDERC_NOW:-$(date +%s)}"
  if [[ $# -eq 1 ]]; then
    briefing_init && inbox_put "$BRIEFING_DIR/last" "$now" || api_err internal "Couldn't save that the briefing was seen."
    api_ok "$(jq -cn --argjson t "$now" '{seen:$t}')"
  fi
  api_ok "$(briefing_json "$now")"
}

briefing_tz_ok() { [[ "$1" =~ ^[A-Za-z]+(/[A-Za-z0-9_+-]+){0,2}$ ]] && [[ "$1" == UTC || -f "/usr/share/zoneinfo/$1" ]]; }

# briefing-schedule [<HH:MM> [tz] | off]: the daily push. No arguments = just answer {time, tz} (both null when off).
# Without a tz: the saved one, else the server's. A time already past today starts tomorrow.
do_briefing_schedule() {
  local f="$BRIEFING_DIR/schedule.json" tz now day hm out
  if [[ $# -eq 1 && "$1" == off ]]; then
    rm -f "$f"
    if command -v crontab >/dev/null 2>&1; then cron_line_set "$BRIEFING_CRON_MARK" off || api_err internal "Couldn't update your crontab."; fi
  elif [[ $# -ge 1 && $# -le 2 && "$1" =~ ^([01][0-9]|2[0-3]):(00|15|30|45)$ ]]; then
    tz="${2:-$(jq -r '.tz // empty' "$f" 2>/dev/null)}"
    [[ -n "$tz" ]] || tz="$(readlink -f /etc/localtime 2>/dev/null | sed -n 's#.*/zoneinfo/##p')"
    briefing_tz_ok "${tz:=UTC}" || api_err invalid_name "The server doesn't know that time zone."
    need crontab
    [[ "$SCRIPT_PATH" =~ ^/[A-Za-z0-9._/-]+$ ]] || api_err internal "The script's path can't go in a crontab line."
    now="${CLAUDERC_NOW:-$(date +%s)}"
    read -r day hm < <(TZ="$tz" date -d "@$now" '+%F %H:%M')
    [[ "$hm" < "$1" ]] || day="$(date -d "$day +1 day" +%F)"
    briefing_init && inbox_put "$f" "$(jq -cn --arg t "$1" --arg z "$tz" --arg d "$day" '{time:$t, tz:$z, from:$d}')" || api_err internal "Couldn't save the schedule."
    cron_line_set "$BRIEFING_CRON_MARK" on "*/5 * * * * '$SCRIPT_PATH' --briefing-tick >/dev/null 2>&1 $BRIEFING_CRON_MARK" || api_err internal "Couldn't update your crontab."
  elif [[ $# -ne 0 ]]; then
    bad_args "usage: briefing-schedule [<HH:00|15|30|45> [time zone] | off]"
  fi
  out="$(jq -c '{time, tz}' "$f" 2>/dev/null)"
  api_ok "${out:-$(jq -cn '{time:null, tz:null}')}"
}

# briefing_tick (cron, every 5 minutes): push the headline once per local day, at the first tick at or after the chosen time.
# A push no phone took is tried again on the next ticks, BRIEFING_TRIES times in all.
briefing_tick() {
  exec 3>/dev/null </dev/null   # no caller to answer
  local f="$BRIEFING_DIR/schedule.json" bin="$HOME/.local/bin/claude-push" now time tz from day hm sday="" tries=0 r
  [[ -f "$f" && -x "$bin" ]] || return 0
  exec 8>>"$BRIEFING_DIR/tick.lock"
  flock -n 8 || return 0
  now="${CLAUDERC_NOW:-$(date +%s)}"
  read -r time tz from < <(jq -r '"\(.time) \(.tz) \(.from)"' "$f" 2>/dev/null)
  briefing_tz_ok "${tz:-}" || return 0
  read -r day hm < <(TZ="$tz" date -d "@$now" '+%F %H:%M')
  [[ ! "$hm" < "$time" && ! "$day" < "$from" ]] || return 0
  read -r sday tries < <(cat "$BRIEFING_DIR/sent" 2>/dev/null)
  if [[ "$sday" != "$day" ]]; then tries=0; fi
  [[ "$tries" =~ ^[0-9]$ ]] && ((tries < BRIEFING_TRIES)) || return 0   # "ok" = sent
  inbox_put "$BRIEFING_DIR/sent" "$day $((tries + 1))" || return 0       # saved first: a crash can't make it push all day
  r="$(briefing_json "$now" | jq -c '{title:"Morning briefing", body:.headline}' | timeout 90 "$bin" --briefing 2>/dev/null)"
  if jq -e '.sent > 0' >/dev/null 2>&1 <<<"$r"; then inbox_put "$BRIEFING_DIR/sent" "$day ok"; fi
}

# progress-push [on|off]: live progress messages from Claude's hooks (start, todo counts, end). Off by default.
do_progress_push() {
  local on=false
  case "$#:${1:-}" in
    0:) ;;
    1:on)
      mkdir -p "${PROGRESS_ON%/*}" && chmod 700 "${PROGRESS_ON%/*}" && : >"$PROGRESS_ON" || api_err internal "Couldn't save the setting."
      ensure_push_hook ;;
    1:off) rm -f "$PROGRESS_ON" ;;
    *) bad_args "usage: progress-push [on|off]" ;;
  esac
  [[ -e "$PROGRESS_ON" ]] && on=true
  api_ok "$(jq -cn --argjson on "$on" '{on:$on}')"
}

# ======================================================================
# Migrate: move this server's setup to another one (the contract is docs/migrate-design.md).
# These actions touch only ~/.config/claude-launcher/migrate, ~/.local/state/claude-launcher/migrate,
# ~/backups and the clauderc-migrate lines of ~/.ssh/authorized_keys. Passphrases live in mode-600
# files and on stdin, never in argv, the environment or a log.
# ======================================================================
MIGRATE_CFG="$LAUNCHER_CONFIG_DIR/migrate"       # the ephemeral ssh key, the passphrase, the pinned known_hosts
MIGRATE_STATE="$API_STATE_DIR/migrate"           # status.json, manifest.json
MIGRATE_STATUS="$MIGRATE_STATE/status.json"
MIGRATE_BACKUPS="$HOME/backups"
MIGRATE_HOST_RE='^([A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?|[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,7})$'
MIGRATE_USER_RE='^[A-Za-z_][A-Za-z0-9_.-]{0,31}$'
MIGRATE_HOSTKEY_TYPE_RE='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521))$'
MIGRATE_BLOB_RE='^[A-Za-z0-9+/]{20,2000}={0,2}$'
MIGRATE_PUBKEY_RE='^ssh-ed25519 [A-Za-z0-9+/]+={0,2}( [A-Za-z0-9@._-]{1,64})?$'
MIGRATE_ADDR_RE='^[A-Za-z0-9][A-Za-z0-9.:-]{0,252}$'
MIGRATE_INCOMING_RE='^incoming-[0-9]{8}-[0-9]{6}(-[0-9]{1,3})?\.gpg$'

# claude-backup does the real work; the env override is for the tests.
migrate_backup_bin() { printf '%s' "${CLAUDERC_BACKUP_BIN:-$HOME/.local/bin/claude-backup}"; }
migrate_need_backup() {
  [[ -x "$(migrate_backup_bin)" ]] || api_err not_configured "claude-backup is missing: run Update now"
}
# Same switch as `run`: the actions that sudo, read the passphrase or push this server's secrets need ALLOW_RUN=1 here.
migrate_need_run() {
  [[ "$ALLOW_RUN" == 1 ]] ||
    api_err run_disabled "Running commands from the phone is off on this server. To allow it, run this on the server: echo 'ALLOW_RUN=1' >> ~/.config/claude-launcher/config"
}

migrate_last_lines() {   # the last few lines of a file, colours stripped, on one line
  tail -n 5 "$1" 2>/dev/null | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\r//g' | grep -v '^[[:space:]]*$' | tr '\n' ' ' | cut -c1-500
}

# migrate_status_write <job> <phase> <message> <pct> <bytes> <file> <started> <error>
# (pid = MIGRATE_PID while a worker is writing; migrate-status never shows it)
migrate_status_write() {
  local tmp
  mkdir -p "$MIGRATE_STATE" && chmod 700 "$MIGRATE_STATE" || return 1
  tmp="$(mktemp "$MIGRATE_STATE/status.XXXXXX")" || return 1
  if jq -cn --arg job "$1" --arg phase "$2" --arg message "$3" --argjson pct "$4" --argjson bytes "$5" \
    --arg file "$6" --argjson started "$7" --arg error "$8" --argjson pid "${MIGRATE_PID:-null}" --argjson updated "$(date +%s)" \
    '{job:$job, phase:$phase, message:$message, pct:$pct, bytes:$bytes, file:$file, started:$started, updated:$updated, error:$error, pid:$pid}' >"$tmp"; then
    mv -f "$tmp" "$MIGRATE_STATUS"
  else
    rm -f "$tmp"
    return 1
  fi
}

# Is the worker named in status.json still running? (A worker that never wrote its pid counts for a minute.)
migrate_job_alive() {
  local pid updated
  pid="$(jq -r '(.pid // "") | tostring' "$MIGRATE_STATUS" 2>/dev/null)"
  if [[ "$pid" =~ ^[0-9]+$ ]]; then
    kill -0 "$pid" 2>/dev/null && grep -aq -- '--migrate-worker' "/proc/$pid/cmdline" 2>/dev/null
  else
    updated="$(jq -r '.updated // 0' "$MIGRATE_STATUS" 2>/dev/null)"
    [[ "$updated" =~ ^[0-9]+$ ]] || updated=0
    (($(date +%s) - updated < 60))
  fi
}

# 0 when status.json describes a job that is still running.
migrate_job_active() {
  [[ -s "$MIGRATE_STATUS" ]] || return 1
  case "$(jq -r '.phase // ""' "$MIGRATE_STATUS" 2>/dev/null)" in
    export | transfer | restore | pack | apply) migrate_job_alive ;;
    *) return 1 ;;
  esac
}

# Takes the one-job-at-a-time lock (fd 8, released when this action exits) and refuses while a job runs.
migrate_take_job() {
  mkdir -p "$MIGRATE_STATE" "$MIGRATE_CFG" "$MIGRATE_BACKUPS" && chmod 700 "$MIGRATE_STATE" "$MIGRATE_CFG" "$MIGRATE_BACKUPS" ||
    api_err internal "Couldn't create the migration folders."
  exec 8>"$MIGRATE_STATE/job.lock"
  flock -n 8 || api_err busy "A migration step is already running."
  migrate_job_active && api_err busy "A migration step is already running."
  return 0
}

# migrate-plan: what a move would take (claude-backup's plan, plus the running sessions and connected services).
do_migrate_plan() {
  [[ $# -eq 0 ]] || bad_args "migrate-plan takes no arguments"
  migrate_need_backup
  local plan sessions svc
  plan="$(t 120 "$(migrate_backup_bin)" plan --json 2>/dev/null </dev/null)" || api_err internal "claude-backup couldn't check this server."
  jq -e 'type == "object"' >/dev/null 2>&1 <<<"$plan" || api_err internal "claude-backup gave no usable plan."
  sessions="$(sessions_list_json | jq -c 'map({name, project, general, busy, waiting})')"
  svc="$(services_json | jq -c 'to_entries | map(select(.value.logged_in == true) | .key)')"
  api_ok "$(jq -c --argjson s "${sessions:-[]}" --argjson v "${svc:-[]}" '{
    sessions:$s, repos:(.repos // []), logins:(.logins // {claude:false, workers:[]}), services:$v,
    docker_volumes:(.docker_volumes // []), estimate_mb:(.estimate_mb // 0), other_dirs:(.other_dirs // [])}' <<<"$plan")"
}

# migrate-keygen: the ephemeral key this server uses to push the backup (kept between calls).
do_migrate_keygen() {
  [[ $# -eq 0 ]] || bad_args "migrate-keygen takes no arguments"
  umask 077
  need ssh-keygen
  local key="$MIGRATE_CFG/key" pub
  mkdir -p "$MIGRATE_CFG" && chmod 700 "$MIGRATE_CFG" || api_err internal "Couldn't create $MIGRATE_CFG."
  if [[ ! -s "$key" || ! -s "$key.pub" ]]; then
    rm -f "$key" "$key.pub"
    ssh-keygen -q -t ed25519 -N '' -C clauderc-migrate -f "$key" </dev/null >/dev/null 2>&1 || api_err internal "Couldn't create the transfer key."
  fi
  chmod 600 "$key"
  pub="$(awk 'NR == 1 {print $1, $2, "clauderc-migrate"}' "$key.pub")"
  [[ "$pub" =~ ^ssh-ed25519\ [A-Za-z0-9+/]+=*\ clauderc-migrate$ ]] || api_err internal "The transfer key is unreadable: delete $MIGRATE_CFG and try again."
  api_ok "$(jq -cn --arg k "$pub" '{public_key:$k}')"
}

# migrate-authorize: stdin = the From server's public key line, then (optional) its address.
# The key may only run `claude-backup receive`; an older clauderc-migrate line is replaced.
do_migrate_authorize() {
  [[ $# -eq 0 ]] || bad_args "migrate-authorize reads the key on stdin"
  local key addr blob opts
  key="$(read_secret_line)"; addr="$(read_secret_line)"
  exec 0</dev/null
  migrate_need_run   # it lets another key push a backup here that migrate-restore unpacks: never from a lost phone alone
  umask 077
  [[ "$key" =~ $MIGRATE_PUBKEY_RE && ${#key} -le 300 ]] || api_err invalid_name "That isn't a public key line (ssh-ed25519 AAAA…)."
  [[ -z "$addr" || "$addr" =~ $MIGRATE_ADDR_RE ]] || api_err invalid_name "That isn't a host name or IP address."
  [[ "$HOME" =~ ^/[A-Za-z0-9._/-]+$ ]] || api_err internal "The home folder name can't be put in an authorized_keys option."
  [[ -x "$HOME/.local/bin/claude-backup" ]] || api_err not_configured "claude-backup is missing: run Update now"
  blob="$(awk '{print $2}' <<<"$key")"
  opts="restrict,command=\"$HOME/.local/bin/claude-backup receive\""
  # from= only for a literal IP (sshd compares it with the client's IP, it doesn't resolve names): a host name would lock the sender out.
  addr="${addr,,}"
  if migrate_is_ip "$addr"; then opts+=",from=\"$addr\""; fi
  with_state_lock migrate_ak_put clauderc-migrate "$opts" "$blob"
}

# migrate_ak_put <marker> <options> <blob>: the one authorized_keys line carrying <marker> (the key's comment) becomes
# "<options> ssh-ed25519 <blob> <marker>"; other lines, including the other marker's, stay. Answers and exits.
migrate_ak_put() {
  local marker="$1" opts="$2" blob="$3" tmp ak="$HOME/.ssh/authorized_keys"
  [[ -d "$HOME/.ssh" ]] || mkdir -m 700 "$HOME/.ssh" || api_err internal "Couldn't create ~/.ssh."
  # An existing file is copied first (minus the older line of this marker); if that fails it is left exactly as it was.
  if [[ -e "$ak" && ( ! -f "$ak" || ! -r "$ak" ) ]]; then
    api_err internal "Your authorized_keys file can't be read: left as it is."
  fi
  tmp="$(mktemp "$HOME/.ssh/authorized_keys.XXXXXX")" || api_err internal "Couldn't write ~/.ssh/authorized_keys."
  if [[ -f "$ak" ]] && ! awk -v m="$marker" '$NF != m' "$ak" >"$tmp"; then
    rm -f "$tmp"
    api_err internal "Couldn't read ~/.ssh/authorized_keys: left as it is."
  fi
  if printf '%s ssh-ed25519 %s %s\n' "$opts" "$blob" "$marker" >>"$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$ak"; then
    api_ok '{"authorized":true}'
  fi
  rm -f "$tmp"
  api_err internal "Couldn't write ~/.ssh/authorized_keys."
}

# A literal IPv4 (no leading zeros) or IPv6 address, nothing else.
migrate_is_ip() {
  local o='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
  [[ "$1" =~ ^$o\.$o\.$o\.$o$ ]] && return 0
  [[ "$1" == *:*:* && "$1" =~ ^[0-9a-f:]{2,39}$ && "$1" != *:::* ]]
}

# ---- the detached jobs (internal: started as `claude-setup.sh --migrate-worker`, not reachable through the runner)

MIGRATE_JOB="" MIGRATE_STARTED=0 MIGRATE_FILE="" MIGRATE_FINISHED=0 MIGRATE_CHILD="" MIGRATE_FAIL_HOOK="" MIGRATE_RESULT_FILE=""
MIGRATE_ON_FAIL=() MIGRATE_ALWAYS=() MIGRATE_RMDIRS=()   # files removed when the job fails / whenever it ends; folders removed either way

migrate_progress() { migrate_status_write "$MIGRATE_JOB" "$1" "$2" "$3" "$4" "$MIGRATE_FILE" "$MIGRATE_STARTED" ""; }

migrate_fail() {
  local f pct=0 bytes=0
  read -r pct bytes < <(jq -r '[(.pct // 0), (.bytes // 0)] | @tsv' "$MIGRATE_STATUS" 2>/dev/null) || true
  for f in "${MIGRATE_ON_FAIL[@]}" "${MIGRATE_ALWAYS[@]}"; do rm -f -- "$f"; done
  for f in "${MIGRATE_RMDIRS[@]}"; do rm -rf -- "$f"; done
  [[ -z "$MIGRATE_FAIL_HOOK" ]] || "$MIGRATE_FAIL_HOOK" || true   # copy-apply closes its key line
  MIGRATE_FINISHED=1
  migrate_status_write "$MIGRATE_JOB" failed "Failed" "${pct:-0}" "${bytes:-0}" "$MIGRATE_FILE" "$MIGRATE_STARTED" "$1"
  exit 1
}

migrate_worker_exit() {
  local f
  [[ -z "$MIGRATE_CHILD" ]] || kill "$MIGRATE_CHILD" 2>/dev/null
  ((MIGRATE_FINISHED == 1)) || migrate_fail "The job stopped unexpectedly"
  for f in "${MIGRATE_ALWAYS[@]}"; do rm -f -- "$f"; done
  for f in "${MIGRATE_RMDIRS[@]}"; do rm -rf -- "$f"; done
}

# PROGRESS lines (CLAUDE_BACKUP_PROGRESS=1) on stdin; anything else is kept in $1 for the error text.
# $2 = send|restore decides how a phase's percent maps onto the job's 0-100.
migrate_read_progress() {
  local log="$1" kind="$2" line ph p lo hi msg
  while IFS= read -r line; do
    line="${line//$'\r'/}"
    if [[ "$line" =~ ^PROGRESS[[:space:]]+([A-Za-z_-]+)[[:space:]]+([0-9]{1,3})([[:space:]].*)?$ ]]; then
      ph="${BASH_REMATCH[1]}"; p=$((10#${BASH_REMATCH[2]})); ((p > 100)) && p=100
      if [[ "$kind" == send ]]; then
        lo=0 hi=60 msg="Packing up this server ($ph)"
      else
        case "$ph" in
          verify)  lo=0  hi=20 msg="Checking the file" ;;
          extract) lo=20 hi=70 msg="Unpacking" ;;
          clone)   lo=70 hi=99 msg="Cloning the repos" ;;
          *)       lo=0  hi=99 msg="Restoring ($ph)" ;;
        esac
      fi
      migrate_progress "$([[ "$kind" == send ]] && echo export || echo restore)" "$msg" $((lo + p * (hi - lo) / 100)) 0
    elif [[ -n "$line" ]]; then
      printf '%s\n' "$line" >>"$log"
    fi
  done
}

# migrate_ssh_push <host> <port> <user> <host-key type> <known_hosts file> <key> <file to send> <stdout file> <stderr file> <size>
# Streams the file to `receive` on the other server over ssh (pinned host key) and reports 60-99% from the stream's position.
# A failure ends the job (migrate_fail).
migrate_ssh_push() {
  local host="$1" port="$2" user="$3" ktype="$4" kh="$5" key="$6" out="$7" sshout="$8" errlog="$9" size="${10}"
  local hostalg="$4" rc pos pct msg t0
  [[ "$ktype" == ssh-rsa ]] && hostalg="rsa-sha2-512,rsa-sha2-256,ssh-rsa"
  ssh -F /dev/null -i "$key" -o BatchMode=yes -o IdentitiesOnly=yes -o IdentityAgent=none \
    -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$kh" -o GlobalKnownHostsFile=/dev/null -o UpdateHostKeys=no \
    -o "HostKeyAlgorithms=$hostalg" -o ConnectTimeout=30 -o ServerAliveInterval=30 -o ServerAliveCountMax=10 \
    -o ForwardAgent=no -o LogLevel=ERROR -T -p "$port" "$user@$host" receive <"$out" >"$sshout" 2>"$errlog" &
  MIGRATE_CHILD=$!
  t0=$SECONDS
  while kill -0 "$MIGRATE_CHILD" 2>/dev/null; do
    # How far ssh has read the file: fd 0's offset.
    pos="$(awk '/^pos:/ {print $2}' "/proc/$MIGRATE_CHILD/fdinfo/0" 2>/dev/null)"
    if [[ "$pos" =~ ^[0-9]+$ ]] && ((size > 0)); then
      ((pos > size)) && pos="$size"
      pct=$((60 + 39 * pos / size)); msg="Sending to the new server: $((pos / 1048576)) of $((size / 1048576)) MB"
    else
      pos=0 pct=60 msg="Sending to the new server: $((SECONDS - t0)) s, $((size / 1048576)) MB"
    fi
    migrate_progress transfer "$msg" "$pct" "$pos"
    sleep 1
  done
  wait "$MIGRATE_CHILD"; rc=$?
  MIGRATE_CHILD=""
  ((rc == 0)) || migrate_fail "Couldn't send the file: $(migrate_last_lines "$errlog")"
}

# migrate_worker_send <host> <port> <user> <host-key type> <known_hosts file> <out file> <started>
migrate_worker_send() {
  local host="$1" port="$2" user="$3" ktype="$4" kh="$5" out="$6" started="$7"
  local pf="$MIGRATE_CFG/passphrase" errlog sshout rc size name
  MIGRATE_JOB=send MIGRATE_STARTED="$started"
  errlog="$(mktemp "$MIGRATE_STATE/err.XXXXXX")"; sshout="$(mktemp "$MIGRATE_STATE/out.XXXXXX")"
  MIGRATE_ON_FAIL=("$out"); MIGRATE_ALWAYS=("$kh" "$errlog" "$sshout")
  migrate_progress export "Packing up this server" 0 0

  CLAUDE_BACKUP_PROGRESS=1 "$(migrate_backup_bin)" export --no-claude-login --pass-file "$pf" --out "$out" </dev/null 2>&1 >/dev/null |
    migrate_read_progress "$errlog" send
  rc="${PIPESTATUS[0]}"
  ((rc == 0)) || migrate_fail "The export failed: $(migrate_last_lines "$errlog")"
  [[ -s "$out" ]] || migrate_fail "The export produced no file."
  size="$(stat -c %s "$out")"

  : >"$errlog"
  migrate_progress transfer "Sending to the new server" 60 0
  migrate_ssh_push "$host" "$port" "$user" "$ktype" "$kh" "$MIGRATE_CFG/key" "$out" "$sshout" "$errlog" "$size"
  name="$(grep -oE 'incoming-[0-9]{8}-[0-9]{6}(-[0-9]{1,3})?\.gpg' "$sshout" | head -n 1 || true)"
  [[ -n "$name" ]] || migrate_fail "The new server didn't confirm that it got the file."
  MIGRATE_FINISHED=1
  migrate_status_write send "done" "Sent to the new server" 100 "$size" "$name" "$started" ""
}

# migrate_worker_restore <incoming file name> <pass file> <started>
migrate_worker_restore() {
  local name="$1" pf="$2" started="$3" file="$MIGRATE_BACKUPS/$1" errlog rc detail
  MIGRATE_JOB=restore MIGRATE_STARTED="$started" MIGRATE_FILE="$name"
  errlog="$(mktemp "$MIGRATE_STATE/err.XXXXXX")"
  MIGRATE_ALWAYS=("$pf" "$errlog")   # the incoming file stays after a failure, so a retry works
  migrate_progress restore "Checking the file" 0 0

  CLAUDE_BACKUP_PROGRESS=1 "$(migrate_backup_bin)" import "$file" --pass-file "$pf" --clone \
    --manifest-out "$MIGRATE_STATE/manifest.json" </dev/null 2>&1 | migrate_read_progress "$errlog" restore
  rc="${PIPESTATUS[0]}"
  if ((rc != 0)); then
    detail="$(migrate_last_lines "$errlog")"
    if grep -qiE 'decrypt|passphrase|bad session key' "$errlog" 2>/dev/null; then
      migrate_fail "The passphrase didn't work (decryption failed). Check it and try again. $detail"
    fi
    migrate_fail "The restore failed: $detail"
  fi
  rm -f -- "$file"
  MIGRATE_FINISHED=1
  MIGRATE_FILE=""
  migrate_status_write restore "done" "Restored" 100 0 "" "$started" ""
}

migrate_worker() {
  local kind="${1:-}"
  shift || true
  umask 077
  MIGRATE_PID=$$
  trap migrate_worker_exit EXIT
  trap 'exit 143' TERM INT HUP
  case "$kind" in
    send) migrate_worker_send "$@" ;;
    restore) migrate_worker_restore "$@" ;;
    copy-send) copy_ctx; copy_worker_send "$@" ;;
    copy-apply) copy_ctx; copy_worker_apply "$@" ;;
    *) MIGRATE_FINISHED=1; exit 2 ;;
  esac
}

# migrate-send: stdin = host, port, user, host-key type, host-key base64 (the To server as the app pinned it).
do_migrate_send() {
  [[ $# -eq 0 ]] || bad_args "migrate-send reads the target on stdin"
  migrate_need_run
  local host port user ktype blob kh out pass started hostpat
  host="$(read_secret_line)"; port="$(read_secret_line)"; user="$(read_secret_line)"
  ktype="$(read_secret_line)"; blob="$(read_secret_line)"
  exec 0</dev/null
  umask 077
  [[ "$host" =~ $MIGRATE_HOST_RE ]] || api_err invalid_name "That isn't a host name or IP address."
  [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) || api_err invalid_name "The port must be 1-65535."
  port=$((10#$port))
  [[ "$user" =~ $MIGRATE_USER_RE ]] || api_err invalid_name "That isn't a valid user name."
  [[ "$ktype" =~ $MIGRATE_HOSTKEY_TYPE_RE ]] || api_err invalid_name "That host key type isn't supported."
  [[ "$blob" =~ $MIGRATE_BLOB_RE ]] || api_err invalid_name "That host key isn't valid base64."
  migrate_need_backup
  need ssh
  migrate_take_job
  [[ -s "$MIGRATE_CFG/key" ]] || api_err not_ready "The transfer key doesn't exist yet (migrate-keygen)."

  # known_hosts with exactly the one pinned key: no other host is accepted.
  host="${host,,}"
  if ((port == 22)); then hostpat="$host"; else hostpat="[$host]:$port"; fi
  kh="$MIGRATE_CFG/known_hosts"
  printf '%s %s %s\n' "$hostpat" "$ktype" "$blob" >"$kh" || api_err internal "Couldn't write the pinned host key."

  # Five groups of four, no look-alike characters (I, O, 0, 1).
  pass="$(LC_ALL=C tr -dc 'A-HJ-NP-Z2-9' </dev/urandom | head -c 20 || true)"
  ((${#pass} == 20)) || api_err internal "Couldn't generate a passphrase."
  printf '%s-%s-%s-%s-%s\n' "${pass:0:4}" "${pass:4:4}" "${pass:8:4}" "${pass:12:4}" "${pass:16:4}" >"$MIGRATE_CFG/passphrase.new" &&
    mv -f "$MIGRATE_CFG/passphrase.new" "$MIGRATE_CFG/passphrase" || api_err internal "Couldn't save the passphrase."
  unset pass

  started="$(date +%s)"
  out="$MIGRATE_BACKUPS/migrate-$(date +%Y%m%d-%H%M%S).gpg"
  migrate_status_write send export "Starting the export" 0 0 "" "$started" "" || api_err internal "Couldn't write the status."
  # Detach fully: fd 3 is the SSH channel, 8 the job lock.
  setsid "$SCRIPT_PATH" --migrate-worker send "$host" "$port" "$user" "$ktype" "$kh" "$out" "$started" \
    </dev/null >/dev/null 2>&1 3>&- 8>&- 9>&- &
  api_ok '{"started":true}'
}

# migrate-passphrase: the passphrase migrate-send generated (the app shows it to Jonathan to type on the new server).
do_migrate_passphrase() {
  [[ $# -eq 0 ]] || bad_args "migrate-passphrase takes no arguments"
  migrate_need_run
  [[ -s "$MIGRATE_CFG/passphrase" ]] || api_err not_ready "The export hasn't started yet."
  api_ok "$(jq -cn --rawfile p "$MIGRATE_CFG/passphrase" '{passphrase:($p | rtrimstr("\n"))}')"
}

# migrate-status: where the current job is. A job whose worker died without finishing is reported (and recorded) as failed.
do_migrate_status() {
  [[ $# -eq 0 ]] || bad_args "migrate-status takes no arguments"
  local out
  if [[ -s "$MIGRATE_STATUS" ]] && jq -e 'type == "object" and has("phase")' "$MIGRATE_STATUS" >/dev/null 2>&1; then
    case "$(jq -r '.phase' "$MIGRATE_STATUS")" in
      export | transfer | restore | pack | apply)
        if ! migrate_job_alive; then
          rm -f "$MIGRATE_STATE"/restore-pass.*   # a dead restore leaves its passphrase file behind
          # Look again: a worker that finished between the two reads has just written its own ending.
          jq -c 'if (.phase | IN("export", "transfer", "restore", "pack", "apply"))
            then .phase = "failed" | .message = "Failed" | .error = "The job stopped unexpectedly" | .updated = (now | floor) | .pid = null else . end' \
            "$MIGRATE_STATUS" >"$MIGRATE_STATUS.new" && mv -f "$MIGRATE_STATUS.new" "$MIGRATE_STATUS"
        fi
        ;;
    esac
    # copy jobs keep what they skipped or refused in result.json
    out="$(jq -c 'del(.pid)' "$MIGRATE_STATUS")"
    [[ ! -s "${MIGRATE_RESULT_FILE:-}" ]] || out="$(jq -c --slurpfile r "$MIGRATE_RESULT_FILE" '. + {result:$r[0]}' <<<"$out")"
    api_ok "$out"
  fi
  api_ok '{"job":"none","phase":"none","message":"","pct":0,"bytes":0}'
}

# migrate-restore <incoming file>: stdin = the passphrase. Runs claude-backup import --clone in the background.
do_migrate_restore() {
  [[ $# -eq 1 && "$1" =~ $MIGRATE_INCOMING_RE ]] || bad_args "usage: migrate-restore <incoming-….gpg> (passphrase on stdin)"
  local name="$1" pass pf started
  pass="$(read_secret_line)"
  exec 0</dev/null
  migrate_need_run   # unpacking a backup writes anywhere in the home folder
  umask 077
  [[ "$pass" =~ ^[[:print:]]{8,200}$ ]] || api_err invalid_name "That passphrase doesn't look right."
  migrate_need_backup
  [[ -f "$MIGRATE_BACKUPS/$name" && ! -L "$MIGRATE_BACKUPS/$name" ]] || api_err invalid_name "There is no $name in ~/backups."
  migrate_take_job
  pf="$(mktemp "$MIGRATE_STATE/restore-pass.XXXXXX")" || api_err internal "Couldn't save the passphrase."
  printf '%s\n' "$pass" >"$pf"
  unset pass
  started="$(date +%s)"
  migrate_status_write restore restore "Starting the restore" 0 0 "$name" "$started" "" || { rm -f "$pf"; api_err internal "Couldn't write the status."; }
  setsid "$SCRIPT_PATH" --migrate-worker restore "$name" "$pf" "$started" </dev/null >/dev/null 2>&1 3>&- 8>&- 9>&- &
  api_ok '{"started":true}'
}

# ======================================================================
# Migrate, second half: sudo check, new user, verify, sign out, reboot (docs/migrate-design.md).
# The sudo password is read from stdin and reaches sudo only through the askpass helper (a mode-600 file in a
# private temp dir): never in argv, the environment or a log. Tests put stub sudo/adduser/systemctl/... on PATH.
# ======================================================================
MIGRATE_NAME_RE='^[a-z][a-z0-9_-]{0,30}$'
MIGRATE_RESERVED_RE='^(admin|root|daemon|bin|sys|sync|games|man|lp|mail|news|uucp|proxy|www-data|backup|list|irc|gnats|nobody|sshd|syslog|messagebus|operator|shutdown|halt|ftp|adm|sudo|wheel|docker|users|staff|postgres|mysql|redis|nginx|apache|tcpdump|polkitd|chrony|dnsmasq|avahi|tss|uuidd|lxd|landscape|pollinate|usbmux|systemd-.*)$'
MIGRATE_HOME_RE='^/[A-Za-z0-9._/-]+$'
MIGRATE_NOSUDO_RE='may not run sudo|not allowed to run sudo|not in the sudoers'
MIGRATE_SUDO=""    # root | nopasswd | password_ok | password_needed | none (set by migrate_sudo_mode)
MIGRATE_TMO=120    # seconds msudo / as_user allow one command
MIG_LOG=""         # where migrate_step keeps a step's output
MIG_STDIN=""       # a file migrate_step feeds the command on stdin

# migrate_sudo_mode <dir> <password>: sets MIGRATE_SUDO. A given password is tested through the askpass helper (one try).
migrate_sudo_mode() {
  local dir="$1" pw="$2" out
  if [[ "$(id -u)" == 0 ]]; then MIGRATE_SUDO=root; return 0; fi
  command -v sudo >/dev/null 2>&1 || { MIGRATE_SUDO=none; return 0; }
  if t 15 sudo -n true </dev/null >/dev/null 2>&1; then MIGRATE_SUDO=nopasswd; return 0; fi
  out="$(t 15 sudo -n -l </dev/null 2>&1)"
  if [[ "$out" =~ $MIGRATE_NOSUDO_RE ]]; then MIGRATE_SUDO=none; return 0; fi
  MIGRATE_SUDO=password_needed
  [[ -n "$pw" ]] || return 0
  sudo_askpass "$dir" "$pw" once   # (puts a `sudo -A` wrapper first on PATH)
  if out="$(t 30 sudo -k true </dev/null 2>&1)"; then MIGRATE_SUDO=password_ok
  elif [[ "$out" =~ $MIGRATE_NOSUDO_RE ]]; then MIGRATE_SUDO=none; fi
  return 0
}

# Stops the action unless sudo works (root, no password, or the password that was given); sets up the askpass for later calls.
migrate_need_sudo() {   # migrate_need_sudo <dir> <password>
  migrate_sudo_mode "$1" "$2"
  case "$MIGRATE_SUDO" in
    root | nopasswd) ;;
    password_ok) sudo_askpass "$1" "$2" ;;
    password_needed) api_err sudo_password "The sudo password is missing or wrong." ;;
    *) api_err sudo_none "This user can't use sudo on this server." ;;
  esac
}

# A command as root: bare for root, `sudo -n` when no password is needed, else sudo through the askpass wrapper.
msudo() {
  case "$MIGRATE_SUDO" in
    root) t "$MIGRATE_TMO" "$@" ;;
    nopasswd) t "$MIGRATE_TMO" sudo -n "$@" ;;
    *) t "$MIGRATE_TMO" sudo "$@" ;;
  esac
}

# as_user <name> <command...>: the command as that user, with their HOME.
as_user() {
  local u="$1"
  shift
  case "$MIGRATE_SUDO" in
    root)
      if command -v sudo >/dev/null 2>&1; then t "$MIGRATE_TMO" sudo -u "$u" -H "$@"
      else t "$MIGRATE_TMO" runuser -u "$u" -- env "HOME=$(getent passwd "$u" | cut -d: -f6)" "$@"; fi ;;
    nopasswd) t "$MIGRATE_TMO" sudo -n -u "$u" -H "$@" ;;
    *) t "$MIGRATE_TMO" sudo -u "$u" -H "$@" ;;
  esac
}

# migrate_step <id> <what> <command...>: output to $MIG_LOG; a failure ends the action and names the step.
migrate_step() {
  local id="$1" what="$2"
  shift 2
  "$@" >"$MIG_LOG" 2>&1 <"${MIG_STDIN:-/dev/null}" ||
    api_err internal "Couldn't $what: $(migrate_last_lines "$MIG_LOG")" "$(jq -cn --arg s "$id" '{step:$s}')"
}

# Is claude-autostart's boot service enabled (for user $1)? The unit dir override is for the tests.
migrate_autostart_enabled() {
  local unit="${CLAUDERC_UNIT_DIR:-/etc/systemd/system}/claude-sessions.service"
  command -v systemctl >/dev/null 2>&1 || return 1
  [[ "$(t 10 systemctl is-enabled claude-sessions.service 2>/dev/null </dev/null)" == enabled ]] || return 1
  [[ ! -r "$unit" ]] || grep -qx "User=$1" "$unit"
}

# migrate-sudo-check: how can this SSH user get root? stdin line 1 (optional) = a sudo password to test.
do_migrate_sudo_check() {
  [[ $# -eq 0 ]] || bad_args "migrate-sudo-check takes no arguments (an optional password on stdin)"
  migrate_need_run
  local pw dir
  pw="$(read_secret_line)"
  exec 0</dev/null
  umask 077
  dir="$(mktemp -d)"
  trap 'rc=$?; rm -rf "$dir"; (exit $rc); on_exit' EXIT
  migrate_sudo_mode "$dir" "$pw"
  unset pw
  api_ok "$(jq -cn --arg m "$MIGRATE_SUDO" '{mode:$m}')"
}

# migrate_prereqs: the tools the scripts and Claude need (jq tmux git curl gpg flock) and the GitHub CLI, from apt (other distros: the checklist says what is missing).
migrate_prereqs() {
  command -v apt-get >/dev/null 2>&1 || return 0
  export DEBIAN_FRONTEND=noninteractive
  msudo apt-get update -qq || true
  msudo apt-get install -y -qq jq tmux git curl ca-certificates gnupg util-linux || return 1
  command -v gh >/dev/null 2>&1 && return 0
  msudo apt-get install -y -qq gh && return 0
  # Older releases don't have gh: GitHub's own apt repository.
  msudo bash -c 'set -e; mkdir -p -m 755 /etc/apt/keyrings
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" >/etc/apt/sources.list.d/github-cli.list
    apt-get update -qq; apt-get install -y -qq gh'
}

# migrate-create-user <name>: stdin line 1 = sudo password (empty for root / no-password sudo), line 2 = the phone's public key,
# line 3 (optional) = a public key for a normal shell login (the app keeps the private half for the user to save).
# Every step can be repeated: a user an earlier try created (its root-owned marker file is there) is reused.
do_migrate_create_user() {
  [[ $# -eq 1 ]] || bad_args "usage: migrate-create-user <name> (sudo password, then the phone key, on stdin)"
  migrate_need_run
  local name="$1" pw key shellkey dir home pwent uid mark out blob line url inst akscript pending=true created=0
  pw="$(read_secret_line)"; key="$(read_secret_line)"; shellkey="$(read_secret_line)"
  exec 0</dev/null
  umask 077
  [[ "$name" =~ $MIGRATE_NAME_RE && ! "$name" =~ $MIGRATE_RESERVED_RE ]] ||
    api_err invalid_name "That isn't a user name I can create (lower case letters, digits, - and _; not a system name)."
  [[ "$key" =~ $MIGRATE_PUBKEY_RE && ${#key} -le 300 ]] || api_err invalid_name "That isn't a public key line (ssh-ed25519 AAAA…)."
  [[ -z "${CLAUDERC_BASE:-}" || "$CLAUDERC_BASE" =~ ^[A-Za-z0-9:/._@%+=~-]{1,300}$ ]] || api_err internal "CLAUDERC_BASE has characters I won't pass on."
  [[ "$CLAUDERC_RAW" =~ ^[A-Za-z0-9:/._@%+=~-]{1,300}$ && "$CLAUDERC_REPO" =~ ^[A-Za-z0-9._/-]{1,100}$ ]] ||
    api_err internal "CLAUDERC_RAW or CLAUDERC_REPO has characters I won't pass on."
  [[ -z "$shellkey" || ( "$shellkey" =~ $MIGRATE_PUBKEY_RE && ${#shellkey} -le 300 ) ]] || api_err invalid_name "That isn't a public key line (ssh-ed25519 AAAA…)."
  dir="$(mktemp -d)"
  trap 'rc=$?; rm -rf "$dir"; (exit $rc); on_exit' EXIT
  MIG_LOG="$dir/log"
  migrate_need_sudo "$dir" "$pw"
  unset pw
  MIGRATE_TMO=600 migrate_step prereqs "install jq, tmux, git, curl and gh" migrate_prereqs

  mark=".clauderc-migrate-user"
  pwent="$(getent passwd "$name" 2>/dev/null || true)"
  if [[ -n "$pwent" ]]; then
    # Already there: only a user this feature created is reused. Its marker file was written as root (a regular file
    # owned by root, mode 644), which the user can delete but can't forge.
    home="$(cut -d: -f6 <<<"$pwent")"; uid="$(cut -d: -f3 <<<"$pwent")"
    [[ "$uid" =~ ^[0-9]+$ && "$uid" -ge 1000 && "$home" =~ $MIGRATE_HOME_RE ]] || api_err user_exists "A user named $name already exists on this server."
    [[ "$(msudo stat -c '%U %a %F' -- "$home/$mark" 2>/dev/null)" == "root 644 regular file" ]] ||
      api_err user_exists "A user named $name already exists on this server (and wasn't created by Migrate)."
  else
    ! getent group "$name" >/dev/null 2>&1 || api_err user_exists "A group named $name already exists on this server."
    if command -v adduser >/dev/null 2>&1; then
      migrate_step adduser "create the user" msudo adduser --disabled-password --gecos "" "$name"
    else
      migrate_step adduser "create the user" msudo useradd -m -s /bin/bash "$name"
    fi
    created=1
    pwent="$(getent passwd "$name" 2>/dev/null || true)"
    home="$(cut -d: -f6 <<<"$pwent")"
    [[ "$home" =~ $MIGRATE_HOME_RE ]] || api_err internal "The user was created but I can't find the home folder." '{"step":"adduser"}'
    # The marker goes in first, as root, so a retry after any later failure finds the user again.
    migrate_step marker "write the marker file" msudo install -m 644 -o root -g root /dev/null "$home/$mark"
  fi
  # Whoever creates this user must not hand out root: a sudo rule (a catch-all group rule, say) deletes the new user again.
  if command -v sudo >/dev/null 2>&1; then
    out="$(msudo sudo -l -U "$name" 2>&1 </dev/null || true)"
    if ! [[ "$out" =~ $MIGRATE_NOSUDO_RE ]]; then
      if ((created)); then
        msudo userdel -r "$name" >"$MIG_LOG" 2>&1 || true
        api_err sudo_rule "The new user $name would have sudo rights on this server (a sudoers rule matches it), so it was deleted again. Pick another name or fix the sudoers rule." '{"step":"sudo_rule"}'
      fi
      api_err sudo_rule "The user $name has sudo rights on this server: Migrate won't use it." '{"step":"sudo_rule"}'
    fi
  fi
  if ((created)) && getent group docker >/dev/null 2>&1; then
    migrate_step docker "add $name to the docker group" msudo usermod -aG docker "$name"
  fi
  migrate_step home "find the home folder" msudo test -d "$home"

  # The phone key, locked to the runner exactly like install-launcher-key.sh does it (restrict + the forced command).
  # (The line goes in on stdin; a line with the same key is replaced.)
  blob="$(awk '{print $2}' <<<"$key")"
  line="restrict,command=\"$home/bin/claude-launcher-api\" ssh-ed25519 $blob clauderc"
  printf '%s\n' "$line" >"$dir/ak"
  read -r -d '' akscript <<'EOS' || true
umask 077
ak="$HOME/.ssh/authorized_keys"
mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh" || exit 1
IFS= read -r line || exit 1
blob="$(awk '{ for (i = 1; i < NF; i++) if ($i == "ssh-ed25519") { print $(i + 1); exit } }' <<<"$line")"
[ -n "$blob" ] || exit 1
tmp="$(mktemp "$HOME/.ssh/authorized_keys.XXXXXX")" || exit 1
{ awk -v b="$blob" '{ for (i = 1; i <= NF; i++) if ($i == b) next } 1' "$ak" 2>/dev/null; printf '%s\n' "$line"; } >"$tmp" &&
  chmod 600 "$tmp" && mv -f "$tmp" "$ak" || { rm -f "$tmp"; exit 1; }
EOS
  MIG_STDIN="$dir/ak" migrate_step authorize "authorize the phone key" as_user "$name" bash -c "$akscript"
  if [[ -n "$shellkey" ]]; then   # a plain login key (no forced command): for ssh from a computer
    printf 'ssh-ed25519 %s clauderc-shell\n' "$(awk '{print $2}' <<<"$shellkey")" >"$dir/ak2"
    MIG_STDIN="$dir/ak2" migrate_step authorize_shell "authorize the login key" as_user "$name" bash -c "$akscript"
  fi

  # Claude Code (the official installer), then the cLaudeRC scripts without a key.
  if ! as_user "$name" test -x "$home/.local/bin/claude" >/dev/null 2>&1; then
    MIGRATE_TMO=300 migrate_step claude_install "install Claude Code" as_user "$name" bash -lc 'set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash'
  fi
  if [[ -n "${CLAUDERC_BASE:-}" ]]; then url="$CLAUDERC_BASE/install.sh"; else url="$CLAUDERC_RAW/$CLAUDERC_REPO/main/server/install.sh"; fi
  inst="set -o pipefail; export CLAUDERC_RAW=$(printf %q "$CLAUDERC_RAW");"
  [[ -z "${CLAUDERC_BASE:-}" ]] || inst+=" export CLAUDERC_BASE=$(printf %q "$CLAUDERC_BASE");"
  inst+=" curl -fsSL $(printf %q "$url") | bash"
  # (its own sudo step for autostart can't ask anything: no terminal and stdin closed, so it declines)
  MIGRATE_TMO=300 migrate_step installer "install the cLaudeRC scripts" as_user "$name" bash -lc "$inst"
  # claude-autostart asks for the user's own sudo and this user has none: write its boot service as root instead (not fatal: no systemd, say).
  if ! migrate_autostart_enabled "$name" && [[ -x "$home/.local/bin/claude-autostart" ]]; then
    msudo env "CLAUDERC_AUTOSTART_USER=$name" "$home/.local/bin/claude-autostart" install >"$MIG_LOG" 2>&1 </dev/null || true
  fi
  ! migrate_autostart_enabled "$name" || pending=false
  api_ok "$(jq -cn --arg h "$home" --argjson p "$pending" --argjson k "$([[ -n "$shellkey" ]] && echo true || echo false)" '{created:true, home:$h, autostart_pending:$p, shell_key:$k}')"
}

# ---- migrate-verify

# migrate_vitem <id> <ok true|false> <detail>: adds a checklist item to MIGRATE_ITEMS.
MIGRATE_ITEMS="[]"
migrate_vitem() {
  MIGRATE_ITEMS="$(jq -c --arg id "$1" --argjson ok "$2" --arg d "$3" '. + [{id:$id, ok:$ok, detail:$d}]' <<<"$MIGRATE_ITEMS")"
}

migrate_names() {   # "a, b, c (+2 more)": the first 8 of the arguments
  local out="" i=0 x
  for x; do
    ((i++ < 8)) && out+="${out:+, }$x"
  done
  ((i > 8)) && out+=" (+$((i - 8)) more)"
  printf '%s' "$out"
}

# The folder a manifest repo has on this server: its path relative to $HOME (where claude-backup restores it), else under the projects folder.
migrate_repo_path() {
  local p="$1" d="$2"
  if [[ "$p" =~ ^[A-Za-z0-9._][A-Za-z0-9._/-]*$ && "/$p/" != *"/../"* && -d "$HOME/$p" ]]; then printf '%s' "$HOME/$p"; return 0; fi
  if [[ "$d" =~ $PROJECT_RE && "$d" != . && "$d" != .. && -d "$PROJECTS_DIR/$d" ]]; then printf '%s' "$PROJECTS_DIR/$d"; return 0; fi
  return 1
}

migrate_ak_drop_migrate() {
  local ak="$HOME/.ssh/authorized_keys" tmp
  tmp="$(mktemp "$ak.XXXXXX")" || return 1
  awk '$NF != "clauderc-migrate"' "$ak" >"$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$ak" || { rm -f "$tmp"; return 1; }
}

# migrate-verify [manifest file]: the checklist at the end of the wizard. Read-only, except that it removes the migrate key.
do_migrate_verify() {
  [[ $# -le 1 ]] || bad_args "usage: migrate-verify [manifest file name]"
  local mf="" f m w miss=() rest=() cfg_bad=() out v ak tmp
  if [[ $# -eq 1 ]]; then
    [[ "$1" =~ ^[A-Za-z0-9._-]{1,100}$ && "$1" != .* ]] || bad_args "That isn't a manifest file name."
    mf="$MIGRATE_STATE/$1"
    [[ -f "$mf" && ! -L "$mf" ]] || api_err invalid_name "There is no manifest named $1."
    jq -e 'type == "object"' "$mf" >/dev/null 2>&1 || api_err invalid_name "The manifest $1 can't be read."
  fi
  MIGRATE_ITEMS="[]"

  # scripts and API
  for f in "$HOME/claude-setup.sh" "$HOME/bin/claude-launcher-api" "$HOME/.local/bin/claude-backup" "$HOME/.local/bin/clauderc-team" "$HOME/.local/bin/claude-push"; do
    [[ -x "$f" ]] || miss+=("${f#"$HOME"/}")
  done
  if ((${#miss[@]} == 0)); then migrate_vitem scripts_installed true "all in place"
  else migrate_vitem scripts_installed false "missing: $(migrate_names "${miss[@]}"). Run Update now."; fi
  if ((SCRIPT_API >= 36)); then migrate_vitem script_api_current true "script API $SCRIPT_API"
  else migrate_vitem script_api_current false "script API $SCRIPT_API is older than 36: run Update now."; fi

  # folders and their modes
  if [[ -d "$HOME/.claude" && "$(stat -c %a "$HOME/.claude" 2>/dev/null)" == 700 ]]; then migrate_vitem claude_home true "the .claude folder is there (mode 700)"
  elif [[ -d "$HOME/.claude" ]]; then migrate_vitem claude_home false "the .claude folder has mode $(stat -c %a "$HOME/.claude" 2>/dev/null), it should be 700"
  else migrate_vitem claude_home false "the .claude folder is missing"; fi
  if [[ ! -d "$LAUNCHER_CONFIG_DIR" ]]; then cfg_bad+=("$LAUNCHER_CONFIG_DIR is missing")
  else
    [[ "$(stat -c %a "$LAUNCHER_CONFIG_DIR" 2>/dev/null)" == 700 ]] || cfg_bad+=("the launcher folder has mode $(stat -c %a "$LAUNCHER_CONFIG_DIR" 2>/dev/null), it should be 700")
    [[ ! -e "$SERVICES_ENV" || "$(stat -c %a "$SERVICES_ENV" 2>/dev/null)" == 600 ]] || cfg_bad+=("the env file has mode $(stat -c %a "$SERVICES_ENV" 2>/dev/null), it should be 600")
  fi
  if ((${#cfg_bad[@]} == 0)); then migrate_vitem launcher_config true "present, modes are right"
  else migrate_vitem launcher_config false "$(printf '%s; ' "${cfg_bad[@]}" | sed 's/; $//')"; fi

  # what the manifest says should be here
  if [[ -n "$mf" ]]; then
    miss=()
    while IFS= read -r w; do
      [[ "$w" =~ $WORKER_RE && -d "$WORKERS_DIR/$w" ]] || miss+=("$w")
    done < <(jq -r '(.claude_logins.workers // [])[]? | strings' "$mf")
    if ((${#miss[@]} == 0)); then migrate_vitem workers true "all worker folders are there"
    else migrate_vitem workers false "missing worker folders: $(migrate_names "${miss[@]}")"; fi

    local present=() broken=() rdir rpath rstate p
    miss=()
    while IFS=$'\x1f' read -r rdir rpath rstate; do
      if p="$(migrate_repo_path "$rpath" "$rdir")"; then
        present+=("$p")
        if [[ "$rstate" == clean ]] && ! git -C "$p" rev-parse HEAD >/dev/null 2>&1; then broken+=("${rdir:-$rpath}"); fi
      else
        miss+=("${rdir:-$rpath}")
      fi
    done < <(jq -r '(.repos // [])[]? | select(type == "object") | [(.dir // ""), (.path // ""), (.state // "")] | join("\u001f")' "$mf")
    if ((${#miss[@]} == 0 && ${#broken[@]} == 0)); then migrate_vitem repos true "${#present[@]} repo(s) present"
    else
      out=""
      ((${#miss[@]} == 0)) || out="missing: $(migrate_names "${miss[@]}")"
      ((${#broken[@]} == 0)) || out+="${out:+; }no commits (clone incomplete): $(migrate_names "${broken[@]}")"
      migrate_vitem repos false "$out"
    fi

    # remotes: the lookups run at once, 15 s at most, for the first 12 repos
    local td i=0 bad=()
    td="$(mktemp -d)"
    for p in "${present[@]:0:12}"; do
      f="$(git -C "$p" remote 2>/dev/null | grep -x origin || git -C "$p" remote 2>/dev/null | head -n 1)"
      [[ -n "$f" ]] || continue
      printf '%s\n' "$(basename -- "$p")" >"$td/$i.name"
      ( t 15 git -C "$p" ls-remote --heads "$f" </dev/null >/dev/null 2>&1; echo $? >"$td/$i.rc" ) 3>&- 9>&- &
      i=$((i + 1))
    done
    wait
    for ((m = 0; m < i; m++)); do
      [[ "$(cat "$td/$m.rc" 2>/dev/null)" == 0 ]] || bad+=("$(cat "$td/$m.name")")
    done
    rm -rf "$td"
    if ((i == 0)); then migrate_vitem remotes true "not checked"
    elif ((${#bad[@]} == 0)); then migrate_vitem remotes true "$i remote(s) reachable"
    else migrate_vitem remotes false "can't reach the remote of: $(migrate_names "${bad[@]}")"; fi
  fi

  # tools
  if ! command -v claude >/dev/null 2>&1; then migrate_vitem claude_runs false "claude isn't installed for this user"
  elif v="$(t 20 claude --version </dev/null 2>&1)"; then migrate_vitem claude_runs true "$(head -n 1 <<<"$v" | cut -c1-80)"
  else migrate_vitem claude_runs false "claude --version failed"; fi
  if ! command -v gh >/dev/null 2>&1; then migrate_vitem gh false "gh isn't installed for this user"
  elif t 20 gh auth status </dev/null >/dev/null 2>&1; then migrate_vitem gh true "signed in to GitHub"
  else migrate_vitem gh false "gh isn't signed in to GitHub"; fi
  if migrate_autostart_enabled "$(id -un)"; then migrate_vitem autostart true "sessions come back after a reboot"
  else migrate_vitem autostart false "claude-autostart isn't set up (no boot service): run 'claude-autostart install' on the server as this user; it asks for sudo"; fi

  # sign-ins the user still has to do (information only)
  if [[ -n "$mf" ]]; then
    rest=()
    [[ "$(jq -r '.claude_logins.main // false' "$mf")" != true ]] || creds_ok "$HOME/.claude/.credentials.json" || rest+=(main)
    while IFS= read -r w; do
      [[ "$w" =~ $WORKER_RE ]] || continue
      worker_signed "$WORKERS_DIR/$w" || rest+=("$w")
    done < <(jq -r '(.claude_logins.workers // [])[]? | strings' "$mf")
    if ((${#rest[@]} == 0)); then migrate_vitem pending_logins true "nothing to sign in"
    else migrate_vitem pending_logins true "still to sign in: $(migrate_names "${rest[@]}")"; fi

    # tools and timers the old server had and this one lacks (information only); cron lines can't be compared
    local ot=() ct=() nt tl
    nt="$({ systemctl --user list-timers --all --no-legend 2>/dev/null || true; systemctl list-timers --all --no-legend 2>/dev/null || true; } |
      grep -oE '[A-Za-z0-9@:._-]+\.timer' | sed 's/\.timer$//' || true)"
    while IFS= read -r tl; do
      [[ "$tl" =~ ^[A-Za-z0-9._+-]{1,40}$ ]] && ! command -v "$tl" >/dev/null 2>&1 && ot+=("$tl")
    done < <(jq -r '(.tools // [])[]? | strings' "$mf")
    while IFS= read -r tl; do
      grep -qxF -- "$tl" <<<"$nt" || ct+=("timer $tl")
    done < <(jq -r '(.timers // [])[]? | strings' "$mf")
    rest=("${ot[@]}" "${ct[@]}")
    out=""
    ((${#rest[@]} == 0)) || out="missing here: $(migrate_names "${rest[@]}")"
    if [[ "$(jq -r '(.cron // []) | length' "$mf")" -gt 0 ]]; then
      out+="${out:+; }the old server had cron lines, re-create if still needed: $(jq -r '[(.cron // [])[]? | strings | .[0:60]] | .[:3] | join(" | ")' "$mf")"
    fi
    migrate_vitem tools_match true "${out:-same tools and timers}"
  fi

  # the transfer key must not stay authorized
  ak="$HOME/.ssh/authorized_keys"
  if [[ -f "$ak" ]] && awk '$NF == "clauderc-migrate" { f = 1 } END { exit !f }' "$ak"; then
    if with_state_lock migrate_ak_drop_migrate; then migrate_vitem migrate_key_removed true removed
    else migrate_vitem migrate_key_removed false "couldn't remove the transfer key from ~/.ssh/authorized_keys"; fi
  else
    migrate_vitem migrate_key_removed true "no transfer key found"
  fi
  api_ok "$(jq -c '{items:., ok:(all(.[]; .ok))}' <<<"$MIGRATE_ITEMS")"
}

# ---- migrate-clone <manifest file>: clone the repos the restore couldn't (e.g. GitHub wasn't signed in yet).
do_migrate_clone() {
  [[ $# -eq 1 && "$1" =~ ^[A-Za-z0-9._-]{1,100}$ && "$1" != .* ]] || bad_args "usage: migrate-clone <manifest file name>"
  local mf="$MIGRATE_STATE/$1" out rc=0
  [[ -f "$mf" && ! -L "$mf" ]] || api_err invalid_name "There is no manifest named $1."
  [[ -x "$HOME/.local/bin/claude-backup" ]] || api_err not_ready "claude-backup isn't installed here: run Update now."
  out="$(t 580 "$HOME/.local/bin/claude-backup" clone "$mf" </dev/null 2>&1)" || rc=$?
  ((rc == 0)) || api_err internal "Some repos still can't be cloned: $(migrate_last_lines <(printf '%s\n' "$out"))"
  api_ok "$(jq -cn --arg m "$(tail -n 1 <<<"$out")" '{message:$m}')"
}

# ---- migrate-signout-old <claude|workers|github|autostart...>: local files only; nothing is revoked on Anthropic's or GitHub's side.
do_migrate_signout_old() {
  [[ $# -ge 1 && $# -le 4 ]] || bad_args "usage: migrate-signout-old <claude|workers|github|autostart>..."
  local item seen=" " f n done_=() names=() list="$AUTOSTART_LIST" kept=true
  for item in "$@"; do
    [[ "$item" =~ ^(claude|workers|github|autostart)$ && "$seen" != *" $item "* ]] || bad_args "Each of claude, workers, github, autostart at most once."
    seen+="$item "
  done
  migrate_need_run   # it deletes logins and the migration backups
  for item in "$@"; do
    case "$item" in
      claude)   # only the local token file (`claude auth logout` would revoke the grant)
        if [[ -e "$HOME/.claude/.credentials.json" ]]; then
          rm -f "$HOME/.claude/.credentials.json" || api_err internal "Couldn't delete ~/.claude/.credentials.json."
          done_+=(claude)
        fi ;;
      workers)
        n=0
        for f in "$WORKERS_DIR"/*/home/.credentials.json; do
          [[ -e "$f" ]] || continue
          rm -f "$f" || api_err internal "Couldn't delete $f."
          n=$((n + 1))
        done
        ((n == 0)) || done_+=(workers) ;;
      github)
        if command -v gh >/dev/null 2>&1 && t 20 gh auth status </dev/null >/dev/null 2>&1; then
          t 30 gh auth logout --hostname github.com </dev/null >/dev/null 2>&1 || api_err internal "gh couldn't sign out of GitHub."
          done_+=(github)
        fi ;;
      autostart)
        # Stop the sessions (the saved list and any running Claude session), then set the saved list aside so a restore does nothing.
        while IFS= read -r n; do names+=("$n"); done < <({ awk -F'\t' 'NF {print $1}' "$list" 2>/dev/null; sessions_list_json | jq -r '.[].name'; } | sort -u)
        for n in "${names[@]}"; do tmux kill-session -t "=$n" 2>/dev/null || true; done
        n=0
        if [[ -e "$list" ]]; then
          mv -f "$list" "$list.migrated" || api_err internal "Couldn't set the saved session list aside."
          n=1
        fi
        if ((n == 1 || ${#names[@]} > 0)); then done_+=(autostart); fi ;;
    esac
  done
  # Whatever was ticked, the transfer key (the private half) goes. The passphrase files and the exported backups go only
  # once migrate-send finished: until then they may be the only copy of what was meant to reach the new server.
  rm -rf -- "${MIGRATE_CFG:?}" || api_err internal "Couldn't delete the transfer key folder $MIGRATE_CFG."
  if [[ "$(jq -r '(.job // "") + "/" + (.phase // "")' "$MIGRATE_STATUS" 2>/dev/null)" == send/done ]]; then
    kept=false
    for f in "$MIGRATE_STATE"/restore-pass.* "$MIGRATE_BACKUPS"/migrate-*.gpg; do
      [[ -e "$f" || -L "$f" ]] || continue
      rm -f -- "$f" || api_err internal "Couldn't delete $f."
    done
  fi
  api_ok "$(jq -cn --argjson k "$kept" '{done:$ARGS.positional, kept_backups:$k}
    + (if $k then {message:"The backups in ~/backups were kept: the send to the new server never finished."} else {} end)' --args "${done_[@]}")"
}

# ---- migrate-reboot: stdin line 1 = sudo password. The answer goes out first; the reboot follows a few seconds later from a detached job.
do_migrate_reboot() {
  [[ $# -eq 0 ]] || bad_args "migrate-reboot takes no arguments (the sudo password on stdin)"
  migrate_need_run
  migrate_job_active && api_err busy "A migration step is still running: wait for it to finish before rebooting."
  local pw dir delay="${CLAUDERC_REBOOT_DELAY:-5}"
  pw="$(read_secret_line)"
  exec 0</dev/null
  umask 077
  [[ "$delay" =~ ^[0-9]{1,3}$ ]] || delay=5
  dir="$(mktemp -d)"
  trap 'rc=$?; rm -rf "$dir"; (exit $rc); on_exit' EXIT
  migrate_need_sudo "$dir" "$pw"
  unset pw
  # From here the detached job owns $dir (it holds the password file) and removes it after the reboot call.
  trap on_exit EXIT
  setsid bash -c '
    sleep "$2"
    case "$3" in root) c=() ;; nopasswd) c=(sudo -n) ;; *) c=(sudo) ;; esac
    if command -v systemctl >/dev/null 2>&1; then "${c[@]}" systemctl reboot; else "${c[@]}" reboot; fi
    rm -rf "$1"' _ "$dir" "$delay" "$MIGRATE_SUDO" </dev/null >/dev/null 2>&1 3>&- 8>&- 9>&- &
  api_ok '{"rebooting":true}'
}

# ======================================================================
# Copy between servers (the contract is docs/copy-design.md). Same machinery as Migrate, with its own marker
# (clauderc-copy), folders and status file: copy_ctx points the migrate helpers at them.
#   COPY_CFG   ~/.config/claude-launcher/copy: the one-time key, the copy files B receives, staging folders
#   COPY_STATE ~/.local/state/claude-launcher/copy: status.json, result.json, the job lock
# Nothing here deletes anything on the source. Secret values never leave a server except inside the tar.gz that goes
# straight to the other server over the pinned SSH key.
# ======================================================================
COPY_CFG="$LAUNCHER_CONFIG_DIR/copy"
COPY_STATE="$API_STATE_DIR/copy"
COPY_FILE_RE='^copy-[0-9]{8}-[0-9]{6}(-[0-9]{1,3})?\.tgz$'
COPY_PROJECT_RE='^[A-Za-z0-9_][A-Za-z0-9._-]{0,99}$'   # no leading dot or dash
COPY_BRANCH_RE='^[A-Za-z0-9._/@+-]{1,200}$'
COPY_MAX_LIST=20000
COPY_JUNK_RE='(^|/)(node_modules|build|\.gradle|target|\.cache|__pycache__)(/|$)'
# Only names set-secret or a built-in service could set are merged from another server's env file (an allowlist), and never
# GOOGLE_APPLICATION_CREDENTIALS (the app's Firebase service owns it).
COPY_GIT=(git -c core.fsmonitor=false -c core.hooksPath=/dev/null)   # the server's own git calls on received repos
COPY_ROOT=""   # set by copy_project_root / the secrets kind

copy_ctx() {
  MIGRATE_CFG="$COPY_CFG"; MIGRATE_STATE="$COPY_STATE"; MIGRATE_STATUS="$COPY_STATE/status.json"
  MIGRATE_RESULT_FILE="$COPY_STATE/result.json"
}

# A relative path with no .., no leading / and no control characters or backslashes.
copy_rel_ok() {
  local r="$1"
  [[ -n "$r" && "$r" != /* && ! "$r" =~ [[:cntrl:]] && "$r" != *'\'* ]] || return 1
  case "/$r/" in */../* | */./* | *//*) return 1 ;; esac
  return 0
}

# No folder on the way from <root> to <rel> is a link (or a file).
copy_parents_ok() {
  local p="$1" c
  local -a parts
  [[ "$2" == */* ]] || return 0
  IFS=/ read -ra parts <<<"${2%/*}"
  for c in "${parts[@]}"; do
    p="$p/$c"
    if [[ -L "$p" || ( -e "$p" && ! -d "$p" ) ]]; then return 1; fi
  done
  return 0
}

# copy_project_root <name>: sets COPY_ROOT; the folder must resolve to <projects dir>/<name>, inside the home folder.
copy_project_root() {
  local pd hd
  [[ "$1" =~ $COPY_PROJECT_RE ]] || return 1
  pd="$(realpath -m -- "$PROJECTS_DIR")"; hd="$(realpath -m -- "$HOME")"
  [[ "$pd" == "$hd"/* ]] || return 1
  COPY_ROOT="$PROJECTS_DIR/$1"
  [[ "$(realpath -m -- "$COPY_ROOT")" == "$pd/$1" ]]
}

# copy_ak_drop all|expired: remove the clauderc-copy line(s) of authorized_keys (a line without a readable expiry counts as
# expired). Other lines, the migrate line included, are never touched. Run it through with_state_lock.
copy_ak_drop() {
  local ak="$HOME/.ssh/authorized_keys" tmp
  [[ -f "$ak" ]] && grep -q ' clauderc-copy$' "$ak" 2>/dev/null || return 0
  tmp="$(mktemp "$ak.XXXXXX")" || return 1
  if awk -v mode="$1" -v now="$(date -u +%Y%m%d%H%M)" '
      $NF == "clauderc-copy" { if (mode == "all") next; i = index($0, "expiry-time=\""); if (i == 0 || substr($0, i + 13, 12) + 0 < now + 0) next }
      { print }' "$ak" >"$tmp"; then
    if cmp -s "$tmp" "$ak"; then rm -f "$tmp"; else chmod 600 "$tmp" && mv -f "$tmp" "$ak"; fi
  else
    rm -f "$tmp"; return 1
  fi
}
copy_drop_key() { with_state_lock copy_ak_drop all; }

# Called by do_status (every app poll): expired keys and leftovers older than a day go.
copy_prune() {
  if [[ -f "$HOME/.ssh/authorized_keys" ]] && grep -q ' clauderc-copy$' "$HOME/.ssh/authorized_keys" 2>/dev/null; then
    with_state_lock copy_ak_drop expired
  fi
  [[ -d "$COPY_CFG" ]] || return 0
  find "$COPY_CFG" -maxdepth 1 \( -name 'copy-*.tgz' -o -name 'copy-*.tgz.part' -o -name 'stage.*' -o -name 'send.*' \) -mmin +1440 \
    -exec rm -rf -- {} + 2>/dev/null
  return 0
}

# ---- copy-list

# Relative paths (NUL-separated) on stdin -> "size<TAB>mtime<TAB>mode<TAB>path" lines; junk, odd names and vanished files dropped.
copy_files_tsv() {
  LC_ALL=C grep -zvE "$COPY_JUNK_RE|[[:cntrl:]]" | (cd "$1" && xargs -0 -r stat --printf='%s\t%Y\t%a\t%n\n' --) 2>/dev/null
}

# The files of project folder $1 that are worth copying: a git repo = untracked and ignored files only (the rest comes from git),
# anything else = every file. $2 = all: the whole folder, .git included.
copy_project_nul() {
  if [[ "${2:-}" != all && -d "$1/.git" && "$("${COPY_GIT[@]}" -C "$1" rev-parse --show-toplevel 2>/dev/null)" == "$(realpath -- "$1")" ]]; then
    "${COPY_GIT[@]}" -C "$1" ls-files -z --others 2>/dev/null | grep -zv '/$'
  else
    (cd "$1" && find . \( -name node_modules -o -name build -o -name .gradle -o -name target -o -name .cache -o -name __pycache__ \) -prune \
      -o \( -type f -o -type l \) -printf '%P\0')
  fi
}

copy_secrets_tsv() {
  local m n
  if [[ -f "$SERVICES_ENV" ]]; then
    m="$(stat -c %Y "$SERVICES_ENV")"
    sed -nE 's/^export ([A-Z_][A-Z0-9_]*)=.*/\1/p' "$SERVICES_ENV" | while IFS= read -r n; do printf '0\t%s\t600\tenv/%s\n' "$m" "$n"; done
  fi
  find "$SECRET_FILES_DIR" -maxdepth 1 -type f -printf 'secret-files/%f\0' 2>/dev/null | copy_files_tsv "$LAUNCHER_CONFIG_DIR"
  { find "$KEYSTORE_DIR" -maxdepth 1 -type f -name '*.jks' -printf 'keystores/%f\0' 2>/dev/null
    [[ ! -f "$APPLE_DIR/AuthKey.p8" ]] || printf 'apple/AuthKey.p8\0'; } | copy_files_tsv "$LAUNCHER_CONFIG_DIR" | sed 's/$/\t1/'
}

# Local branches of repo $1 that some commit no remote has: "commits<TAB>time<TAB>sha<TAB>name" (what a bundle would carry).
copy_bundle_tsv() {
  local b sha ts n
  "${COPY_GIT[@]}" -C "$1" for-each-ref --format='%(refname:short)%09%(objectname)%09%(committerdate:unix)' refs/heads 2>/dev/null |
    while IFS=$'\t' read -r b sha ts; do
      [[ "$b" =~ $COPY_BRANCH_RE && "$b" != -* ]] || continue
      n="$("${COPY_GIT[@]}" -C "$1" rev-list --count "$sha" --not --remotes 2>/dev/null)" || continue
      if [[ "$n" =~ ^[0-9]+$ ]] && ((n > 0)); then printf '%s\t%s\t%s\t%s\n' "$n" "$ts" "$sha" "$b"; fi
    done
}

# copy-list <project|secrets|bundle> [project]: what this server has, names and sizes only. A bundle list on a server that is
# sent "name sha" lines on stdin answers which of those commits it already has.
do_copy_list() {
  local kind="${1:-}" proj="${2:-}" tsv="" exists=null line n sha
  case "$kind" in
    secrets) [[ $# -eq 1 ]] ;;
    project | bundle) [[ $# -eq 2 ]] ;;
    *) false ;;
  esac || bad_args "usage: copy-list <project|secrets|bundle> [project]"
  local -a have=()
  if [[ "$kind" == bundle ]]; then
    while IFS= read -r -t 5 line; do
      line="${line//$'\r'/}"
      [[ -z "$line" ]] || have+=("$line")
      ((${#have[@]} <= COPY_MAX_LIST)) || break
    done
  fi
  exec 0</dev/null
  if [[ "$kind" == secrets ]]; then
    tsv="$(copy_secrets_tsv | head -n $((COPY_MAX_LIST + 1)))"
  else
    copy_project_root "$proj" || api_err invalid_name "That isn't a project folder name."
    if [[ -d "$COPY_ROOT" ]]; then
      exists=true
      if [[ "$kind" == project ]]; then
        tsv="$(copy_project_nul "$COPY_ROOT" | head -z -n $((COPY_MAX_LIST + 1)) | copy_files_tsv "$COPY_ROOT")"
      elif ((${#have[@]} == 0)); then
        tsv="$(copy_bundle_tsv "$COPY_ROOT" | head -n $((COPY_MAX_LIST + 1)))"
      else
        for line in "${have[@]}"; do
          n="${line%% *}"; sha="${line#* }"
          [[ "$n" =~ $COPY_BRANCH_RE && "$n" != -* && "$sha" =~ ^[0-9a-f]{40,64}$ ]] || continue
          "${COPY_GIT[@]}" -C "$COPY_ROOT" cat-file -e "$sha^{commit}" 2>/dev/null && tsv+="0"$'\t'"0"$'\t'"$sha"$'\t'"$n"$'\n'
        done
      fi
    else
      exists=false
    fi
  fi
  api_ok "$(jq -Rn --argjson cap "$COPY_MAX_LIST" --argjson ex "$exists" '
    [inputs | select(length > 0) | split("\t") | {path:.[3], size:(.[0] | tonumber), mtime:(.[1] | tonumber), mode:.[2]}
      + (if .[4] == "1" then {optional:true} else {} end)] as $e
    | {entries:$e[:$cap], truncated:($e | length > $cap)} + (if $ex == null then {} else {exists:$ex} end)' <<<"$tsv")"
}

# ---- copy-keygen / copy-authorize / copy-probe

# copy-keygen: a NEW key for this copy (the old one is deleted), and this server's Tailscale IPv4 if it has one.
do_copy_keygen() {
  [[ $# -eq 0 ]] || bad_args "copy-keygen takes no arguments"
  umask 077
  need ssh-keygen
  copy_ctx
  local key="$COPY_CFG/key" pub tip=""
  mkdir -p "$COPY_CFG" "$COPY_STATE" && chmod 700 "$COPY_CFG" "$COPY_STATE" || api_err internal "Couldn't create $COPY_CFG."
  migrate_job_active && api_err busy "A copy is running."
  rm -f "$key" "$key.pub"
  ssh-keygen -q -t ed25519 -N '' -C clauderc-copy -f "$key" </dev/null >/dev/null 2>&1 || api_err internal "Couldn't create the copy key."
  chmod 600 "$key"
  pub="$(awk 'NR == 1 {print $1, $2, "clauderc-copy"}' "$key.pub")"
  [[ "$pub" =~ ^ssh-ed25519\ [A-Za-z0-9+/]+=*\ clauderc-copy$ ]] || api_err internal "The copy key is unreadable."
  if command -v tailscale >/dev/null 2>&1; then
    tip="$(t 5 tailscale ip -4 2>/dev/null </dev/null | head -n 1)" || tip=""
    migrate_is_ip "$tip" || tip=""
  fi
  api_ok "$(jq -cn --arg k "$pub" --arg ip "$tip" '{public_key:$k, tailnet_ip:$ip}')"
}

# copy-authorize: stdin = the source's public key line, its address (optional), minutes to live (default 120, max 720).
# One line, forced to `claude-backup receive --copy`, that sshd itself stops honouring at expiry-time.
do_copy_authorize() {
  [[ $# -eq 0 ]] || bad_args "copy-authorize reads the key on stdin"
  local key addr mins blob opts exp
  key="$(read_secret_line)"; addr="$(read_secret_line)"; mins="$(read_secret_line)"
  exec 0</dev/null
  migrate_need_run   # it lets another key push files here that copy-apply unpacks: never from a lost phone alone
  umask 077
  [[ "$key" =~ $MIGRATE_PUBKEY_RE && ${#key} -le 300 ]] || api_err invalid_name "That isn't a public key line (ssh-ed25519 AAAA…)."
  [[ -z "$addr" || "$addr" =~ $MIGRATE_ADDR_RE ]] || api_err invalid_name "That isn't a host name or IP address."
  [[ -z "$mins" ]] && mins=120
  [[ "$mins" =~ ^[0-9]{1,4}$ ]] && ((10#$mins >= 1 && 10#$mins <= 720)) || api_err invalid_name "The minutes must be 1-720."
  [[ "$HOME" =~ ^/[A-Za-z0-9._/-]+$ ]] || api_err internal "The home folder name can't be put in an authorized_keys option."
  [[ -x "$HOME/.local/bin/claude-backup" ]] || api_err not_configured "claude-backup is missing: run Update now"
  blob="$(awk '{print $2}' <<<"$key")"
  opts="restrict,command=\"$HOME/.local/bin/claude-backup receive --copy\""
  addr="${addr,,}"
  if migrate_is_ip "$addr"; then opts+=",from=\"$addr\""; fi
  exp="$(date -u -d "+$((10#$mins)) minutes" +%Y%m%d%H%M)Z"
  opts+=",expiry-time=\"$exp\""
  mkdir -p "$COPY_CFG" && chmod 700 "$COPY_CFG"
  with_state_lock migrate_ak_put clauderc-copy "$opts" "$blob"
}

# copy-probe: stdin = host, port, host-key type, host-key base64. Does that server answer with exactly that host key?
# (No identity at all: "Permission denied" means the SSH door is there and the pinned key matched.)
do_copy_probe() {
  [[ $# -eq 0 ]] || bad_args "copy-probe reads the target on stdin"
  local host port ktype blob d kh out hostalg reach=false ok=false
  host="$(read_secret_line)"; port="$(read_secret_line)"; ktype="$(read_secret_line)"; blob="$(read_secret_line)"
  exec 0</dev/null
  umask 077
  [[ "$host" =~ $MIGRATE_HOST_RE ]] || api_err invalid_name "That isn't a host name or IP address."
  [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) || api_err invalid_name "The port must be 1-65535."
  port=$((10#$port))
  [[ "$ktype" =~ $MIGRATE_HOSTKEY_TYPE_RE ]] || api_err invalid_name "That host key type isn't supported."
  [[ "$blob" =~ $MIGRATE_BLOB_RE ]] || api_err invalid_name "That host key isn't valid base64."
  need ssh
  host="${host,,}"; hostalg="$ktype"
  [[ "$ktype" == ssh-rsa ]] && hostalg="rsa-sha2-512,rsa-sha2-256,ssh-rsa"
  d="$(mktemp -d)" || api_err internal "Couldn't make a temporary folder."
  kh="$d/known_hosts"
  if ((port == 22)); then printf '%s %s %s\n' "$host" "$ktype" "$blob" >"$kh"; else printf '[%s]:%s %s %s\n' "$host" "$port" "$ktype" "$blob" >"$kh"; fi
  # -i names a file that doesn't exist: an explicit identity switches the default ~/.ssh/id_* keys off.
  out="$(t 25 ssh -F /dev/null -i "$d/none" -o BatchMode=yes -o IdentitiesOnly=yes -o IdentityAgent=none -o PreferredAuthentications=publickey \
    -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$kh" -o GlobalKnownHostsFile=/dev/null -o UpdateHostKeys=no \
    -o "HostKeyAlgorithms=$hostalg" -o ConnectTimeout=8 -o LogLevel=ERROR -T -p "$port" "clauderc-probe@$host" true </dev/null 2>&1)" || true
  rm -rf "$d"
  case "$out" in
    *"Permission denied"*) reach=true ok=true ;;
    *"Host key verification failed"* | *"REMOTE HOST IDENTIFICATION HAS CHANGED"*) reach=true ;;
  esac
  api_ok "$(jq -cn --argjson r "$reach" --argjson k "$ok" '{reachable:$r, hostkey_ok:$k}')"
}

# ---- copy-send

# copy-send <secrets | project NAME | bundle NAME>: stdin = host, port, user, host-key type, host-key base64 (as migrate-send), then
# optionally the chosen relative paths (secrets: env/NAME, secret-files/…; bundle: branch names) one per line. No line = everything
# listed. For a project, the single line "." means the whole folder including .git (the folder is missing on the other server).
do_copy_send() {
  local kind="${1:-}" proj="${2:-}" host port user ktype blob kh started hostpat line n=0 p
  case "$kind" in
    secrets) [[ $# -eq 1 ]] ;;
    project | bundle) [[ $# -eq 2 ]] ;;
    *) false ;;
  esac || bad_args "usage: copy-send <secrets|project|bundle> [project] (the target on stdin)"
  migrate_need_run
  host="$(read_secret_line)"; port="$(read_secret_line)"; user="$(read_secret_line)"
  ktype="$(read_secret_line)"; blob="$(read_secret_line)"
  local -a chosen=()
  while IFS= read -r -t 15 line; do
    line="${line//$'\r'/}"
    [[ -z "$line" ]] && continue
    chosen+=("$line")
    ((${#chosen[@]} <= COPY_MAX_LIST)) || api_err invalid_name "Too many paths (the limit is $COPY_MAX_LIST)."
  done
  exec 0</dev/null
  umask 077
  [[ "$host" =~ $MIGRATE_HOST_RE ]] || api_err invalid_name "That isn't a host name or IP address."
  [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) || api_err invalid_name "The port must be 1-65535."
  port=$((10#$port))
  [[ "$user" =~ $MIGRATE_USER_RE ]] || api_err invalid_name "That isn't a valid user name."
  [[ "$ktype" =~ $MIGRATE_HOSTKEY_TYPE_RE ]] || api_err invalid_name "That host key type isn't supported."
  [[ "$blob" =~ $MIGRATE_BLOB_RE ]] || api_err invalid_name "That host key isn't valid base64."
  if [[ "$kind" != secrets ]]; then
    copy_project_root "$proj" || api_err invalid_name "That isn't a project folder name."
    [[ -d "$COPY_ROOT" && ! -L "$COPY_ROOT" ]] || api_err invalid_name "There is no project folder $proj."
  fi
  for p in "${chosen[@]}"; do
    case "$kind" in
      bundle) [[ "$p" =~ $COPY_BRANCH_RE && "$p" != -* ]] ;;
      project) [[ "$p" == . ]] || copy_rel_ok "$p" ;;
      secrets) [[ "$p" =~ ^(secret-files/[^/]+|keystores/[^/]+\.jks|apple/AuthKey\.p8|env/[A-Z_][A-Z0-9_]*)$ ]] && copy_rel_ok "$p" ;;
    esac || api_err invalid_name "That path can't be copied: ${p:0:60}"
  done
  need ssh; need tar
  copy_ctx
  migrate_take_job
  [[ -s "$COPY_CFG/key" ]] || api_err not_ready "The copy key doesn't exist yet (copy-keygen)."
  rm -f "$COPY_STATE/result.json"
  host="${host,,}"
  if ((port == 22)); then hostpat="$host"; else hostpat="[$host]:$port"; fi
  kh="$COPY_CFG/known_hosts"
  printf '%s %s %s\n' "$hostpat" "$ktype" "$blob" >"$kh" || api_err internal "Couldn't write the pinned host key."
  : >"$COPY_CFG/chosen"
  for p in "${chosen[@]}"; do printf '%s\n' "$p" >>"$COPY_CFG/chosen"; done
  started="$(date +%s)"
  migrate_status_write send pack "Packing the files" 0 0 "" "$started" "" || api_err internal "Couldn't write the status."
  setsid "$SCRIPT_PATH" --migrate-worker copy-send "$kind" "${proj:--}" "$host" "$port" "$user" "$ktype" "$kh" "$started" \
    </dev/null >/dev/null 2>&1 3>&- 8>&- 9>&- &
  api_ok '{"started":true}'
}

# Packs the chosen files into $1/out.tgz (.clauderc-copy.json first) and sends it. Everything it made, and the private key, goes at the end.
copy_worker_send() {
  local kind="$1" proj="$2" host="$3" port="$4" user="$5" ktype="$6" kh="$7" started="$8"
  local tmpd root="" list p tsv size name src rc line
  local -a chosen=() tarargs
  MIGRATE_JOB=send MIGRATE_STARTED="$started"
  tmpd="$(mktemp -d "$COPY_CFG/send.XXXXXX")" || migrate_fail "Couldn't make a working folder."
  MIGRATE_RMDIRS=("$tmpd"); MIGRATE_ALWAYS=("$kh" "$COPY_CFG/key" "$COPY_CFG/key.pub" "$COPY_CFG/chosen")
  list="$tmpd/list.nul"; tsv="$tmpd/files.tsv"
  while IFS= read -r line; do chosen+=("$line"); done <"$COPY_CFG/chosen"
  src="$(hostname -s 2>/dev/null | tr -cd 'A-Za-z0-9-' | cut -c1-40)"; [[ -n "$src" ]] || src=other
  migrate_progress pack "Looking at the files" 5 0
  : >"$list"; : >"$tsv"
  case "$kind" in
    project)
      copy_project_root "$proj" || migrate_fail "That isn't a project folder."
      root="$COPY_ROOT"
      if ((${#chosen[@]} == 1)) && [[ "${chosen[0]}" == . ]]; then copy_project_nul "$root" all >"$list"
      elif ((${#chosen[@]} > 0)); then for p in "${chosen[@]}"; do printf '%s\0' "$p"; done >"$list"
      else copy_project_nul "$root" >"$list"; fi
      # a link on the way would let a chosen name reach outside the folder; what isn't there any more is dropped
      for p in "${chosen[@]}"; do
        [[ "$p" == . ]] || copy_parents_ok "$root" "$p" || migrate_fail "A folder on the way to $p is a link."
      done
      copy_files_tsv "$root" <"$list" >"$tsv"
      # the manifest lists exactly what is packed: the stat'ed names (junk-free, still there)
      awk -F'\t' '{ printf "%s\0", substr($0, length($1 $2 $3) + 4) }' "$tsv" >"$list"
      ;;
    secrets)
      root="$LAUNCHER_CONFIG_DIR"
      local env_names=() entry opt
      if ((${#chosen[@]} == 0)); then
        while IFS=$'\t' read -r _ _ _ entry opt; do [[ "$opt" == 1 ]] || chosen+=("$entry"); done < <(copy_secrets_tsv)
      fi
      for p in "${chosen[@]}"; do
        case "$p" in env/*) env_names+=("${p#env/}") ;; *) printf '%s\0' "$p" ;; esac
      done >"$list"
      if ((${#env_names[@]} > 0)) && [[ -f "$SERVICES_ENV" ]]; then
        # only the chosen names go into the copy of the env file
        for p in "${env_names[@]}"; do grep -E "^export ${p}=" "$SERVICES_ENV" || true; done >"$tmpd/env"
        chmod 600 "$tmpd/env"
        [[ ! -s "$tmpd/env" ]] || printf '%s\t%s\t600\tenv\n' "$(stat -c %s "$tmpd/env")" "$(stat -c %Y "$tmpd/env")" >"$tsv"
      fi
      copy_files_tsv "$root" <"$list" >>"$tsv"
      ;;
    bundle)
      copy_project_root "$proj" || migrate_fail "That isn't a project folder."
      root="$COPY_ROOT"
      local -a want=() b
      copy_bundle_tsv "$root" >"$tmpd/branches.tsv"
      if ((${#chosen[@]} == 0)); then while IFS=$'\t' read -r _ _ _ b; do want+=("$b"); done <"$tmpd/branches.tsv"; else want=("${chosen[@]}"); fi
      ((${#want[@]} > 0)) || migrate_fail "There is no commit here that a remote lacks."
      for b in "${want[@]}"; do
        awk -F'\t' -v b="$b" '$4 == b {f = 1} END {exit !f}' "$tmpd/branches.tsv" || migrate_fail "Branch $b has nothing to bundle."
      done
      "${COPY_GIT[@]}" -C "$root" bundle create "$tmpd/bundle" "${want[@]}" --not --remotes >/dev/null 2>"$tmpd/err" ||
        migrate_fail "git couldn't make the bundle: $(migrate_last_lines "$tmpd/err")"
      ;;
  esac
  migrate_progress pack "Packing the files" 20 0
  jq -n --arg kind "$kind" --arg project "$([[ "$kind" == secrets ]] && echo "" || echo "$proj")" --arg source "$src" --argjson now "$(date +%s)" \
    --rawfile tsv "$tsv" --rawfile br "$([[ -f "$tmpd/branches.tsv" ]] && echo "$tmpd/branches.tsv" || echo /dev/null)" '
    {version:1, kind:$kind, project:$project, source:$source, created:$now,
     files:[$tsv | split("\n")[] | select(length > 0) | split("\t") | {path:.[3], size:(.[0] | tonumber), mtime:(.[1] | tonumber), mode:.[2]}],
     branches:[$br | split("\n")[] | select(length > 0) | split("\t") | {name:.[3], sha:.[2]}]}' >"$tmpd/.clauderc-copy.json" ||
    migrate_fail "Couldn't write the manifest."
  if [[ "$kind" == bundle ]]; then
    # only the asked-for branches are named in the manifest
    jq -c --argjson w "$(printf '%s\n' "${want[@]}" | jq -R . | jq -sc .)" '.branches |= map(select(.name as $n | $w | index($n)))' "$tmpd/.clauderc-copy.json" >"$tmpd/m2" &&
      mv -f "$tmpd/m2" "$tmpd/.clauderc-copy.json"
  fi
  tarargs=(-czf "$tmpd/out.tgz" --numeric-owner --hard-dereference --no-recursion --null --verbatim-files-from -C "$tmpd" .clauderc-copy.json)
  [[ "$kind" != bundle ]] || tarargs+=(bundle)
  [[ ! -f "$tmpd/env" || "$kind" != secrets ]] || tarargs+=(env)
  [[ "$kind" == bundle ]] || tarargs+=(-C "$root" -T "$list")
  tar "${tarargs[@]}" 2>"$tmpd/err"; rc=$?
  ((rc <= 1)) || migrate_fail "Packing failed: $(migrate_last_lines "$tmpd/err")"
  size="$(stat -c %s "$tmpd/out.tgz")"
  : >"$tmpd/err"
  migrate_progress transfer "Sending to the other server" 60 0
  migrate_ssh_push "$host" "$port" "$user" "$ktype" "$kh" "$COPY_CFG/key" "$tmpd/out.tgz" "$tmpd/out" "$tmpd/err" "$size"
  name="$(grep -oE 'copy-[0-9]{8}-[0-9]{6}(-[0-9]{1,3})?\.tgz' "$tmpd/out" | head -n 1 || true)"
  [[ -n "$name" ]] || migrate_fail "The other server didn't confirm that it got the file."
  MIGRATE_FINISHED=1
  migrate_status_write send "done" "Sent to the other server" 100 "$size" "$name" "$started" ""
}

# ---- copy-status / copy-cancel

do_copy_status() {
  [[ $# -eq 0 ]] || bad_args "copy-status takes no arguments"
  copy_ctx
  do_migrate_status
}

# copy-cancel: close the door and tidy up (this server's key line, the received copy files, a stopped job's leftovers, the key).
do_copy_cancel() {
  [[ $# -eq 0 ]] || bad_args "copy-cancel takes no arguments"
  copy_ctx
  migrate_job_active && api_err busy "A copy is running: wait for it to end."
  copy_drop_key || api_err internal "Couldn't update ~/.ssh/authorized_keys."
  if [[ -d "$COPY_CFG" ]]; then
    rm -rf -- "$COPY_CFG"/copy-*.tgz "$COPY_CFG"/copy-*.tgz.part "$COPY_CFG"/stage.* "$COPY_CFG"/send.* "$COPY_CFG/key" "$COPY_CFG/key.pub" \
      "$COPY_CFG/known_hosts" "$COPY_CFG/chosen"
  fi
  api_ok '{"cancelled":true}'
}

# ---- copy-apply

# copy-apply <copy file>: stdin = the policy (new-only | newer), then the relative paths the owner agreed to overwrite.
do_copy_apply() {
  [[ $# -eq 1 && "$1" =~ $COPY_FILE_RE ]] || bad_args "usage: copy-apply <copy-….tgz> (policy and overwrite list on stdin)"
  local name="$1" policy line started p
  local -a ow=()
  policy="$(read_secret_line)"
  while IFS= read -r -t 15 line; do
    line="${line//$'\r'/}"
    [[ -z "$line" ]] && continue
    ow+=("$line")
    ((${#ow[@]} <= COPY_MAX_LIST)) || api_err invalid_name "Too many paths (the limit is $COPY_MAX_LIST)."
  done
  exec 0</dev/null
  migrate_need_run   # it unpacks into projects and the secrets folder
  umask 077
  [[ "$policy" == new-only || "$policy" == newer ]] || api_err invalid_name "The policy must be new-only or newer."
  for p in "${ow[@]}"; do copy_rel_ok "$p" || api_err invalid_name "That path can't be overwritten: ${p:0:60}"; done
  need tar
  copy_ctx
  [[ -f "$COPY_CFG/$name" && ! -L "$COPY_CFG/$name" ]] || api_err invalid_name "There is no $name here."
  migrate_take_job
  rm -f "$COPY_STATE/result.json"
  for p in "${ow[@]}"; do printf '%s\n' "$p"; done >"$COPY_STATE/overwrite" || api_err internal "Couldn't save the list."
  started="$(date +%s)"
  migrate_status_write apply apply "Checking the file" 0 0 "$name" "$started" "" || api_err internal "Couldn't write the status."
  setsid "$SCRIPT_PATH" --migrate-worker copy-apply "$name" "$policy" "$COPY_STATE/overwrite" "$started" </dev/null >/dev/null 2>&1 3>&- 8>&- 9>&- &
  api_ok '{"started":true}'
}

COPY_STAGE="" COPY_BACKUP="" COPY_POLICY="" COPY_RES=""
COPY_OW=()

copy_res() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >>"$COPY_RES"; }
copy_fail() { migrate_fail "$1"; }

# copy_scan_archive <file>: every member must be a plain file, folder or symlink with a safe unique name, none under a symlink.
# Writes names.nul (files) and links.nul (symlinks) into the staging folder and members.txt (names, one per line).
copy_scan_archive() {
  local f="$1" st="$COPY_STAGE" line type rest nm p n_plain n_verbose=0 total=0 avail
  local -A seen=() lset=()
  local -a names=() lnames=()
  local re='^(.)[-rwxsStT]{9} [^ ]+ +([0-9]+) [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}(:[0-9]{2})? (.*)$'
  n_plain="$(LC_ALL=C.UTF-8 tar --quoting-style=escape -tzf "$f" 2>/dev/null | wc -l)"
  LC_ALL=C.UTF-8 tar --quoting-style=escape --numeric-owner -tvzf "$f" >"$st/verbose" 2>/dev/null || copy_fail "That isn't a readable copy file."
  while IFS= read -r line; do
    n_verbose=$((n_verbose + 1))
    [[ "$line" =~ $re ]] || copy_fail "The copy file has a member line I can't read: refused."
    type="${BASH_REMATCH[1]}"; total=$((total + 10#${BASH_REMATCH[2]})); rest="${BASH_REMATCH[4]}"
    case "$type" in
      -) nm="$rest" ;;
      d) nm="${rest%/}" ;;
      l) nm="${rest%% -> *}" ;;
      *) copy_fail "The copy file has a member that isn't a plain file, folder or link: refused." ;;
    esac
    copy_rel_ok "$nm" || copy_fail "The copy file has an unsafe member name: refused."
    [[ -z "${seen[k$nm]:-}" ]] || copy_fail "The copy file lists $nm twice: refused."
    seen[k$nm]=1
    case "$type" in
      l) lset["k$nm"]=1; lnames+=("$nm") ;;
      -) [[ "$nm" == .clauderc-copy.json ]] || names+=("$nm") ;;
    esac
  done <"$st/verbose"
  ((n_plain == n_verbose)) || copy_fail "The copy file's member list doesn't add up: refused."
  # the unpacked size (a gzip bomb) must fit on this disk with 1 GB to spare
  avail="$(df -Pk -- "$COPY_CFG" 2>/dev/null | awk 'NR == 2 { printf "%.0f\n", $4 * 1024 }')"
  [[ "$avail" =~ ^[0-9]+$ ]] || avail=0
  ((total + 1073741824 <= avail)) || copy_fail "Not enough free disk space to unpack the copy ($((total / 1048576)) MB needed): refused."
  # no member may sit below a member that is a symlink
  for nm in "${names[@]}" "${lnames[@]}"; do
    p="$nm"
    while [[ "$p" == */* ]]; do
      p="${p%/*}"
      [[ -z "${lset[k$p]:-}" ]] || copy_fail "The copy file writes below a symlink ($p): refused."
    done
  done
  for nm in "${names[@]}"; do printf '%s\0' "$nm"; done >"$st/names.nul"
  for nm in "${lnames[@]}"; do printf '%s\0' "$nm"; done >"$st/links.nul"
  printf '%s\n' "${names[@]}" "${lnames[@]}" | LC_ALL=C sort >"$st/members.txt"
}

# copy_backup <root> <rel>: B's version is kept in ~/backups/pre-copy-<time>/ before anything overwrites it.
copy_backup() {
  if [[ -z "$COPY_BACKUP" ]]; then
    COPY_BACKUP="$HOME/backups/pre-copy-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$HOME/backups" "$COPY_BACKUP" && chmod 700 "$HOME/backups" "$COPY_BACKUP" || copy_fail "Couldn't create $COPY_BACKUP."
  fi
  mkdir -p "$COPY_BACKUP/$(dirname -- "$2")" && cp -a --no-dereference -- "$1/$2" "$COPY_BACKUP/$2" || copy_fail "Couldn't back up $2 first."
}

# copy_place <staged root> <dest root> <rel> <secret 0|1> <mode>: policy, backup, move.
copy_place() {
  local x="$1" root="$2" rel="$3" secret="$4" mode="$5" src dest named=0 p am bm
  src="$x/$rel"; dest="$root/$rel"
  copy_parents_ok "$root" "$rel" || { copy_res refused "$rel" "a folder on the way is a link or a file"; return 0; }
  for p in "${COPY_OW[@]}"; do [[ "$p" == "$rel" ]] && named=1; done
  if [[ -e "$dest" || -L "$dest" ]]; then
    if [[ -d "$dest" && ! -L "$dest" ]]; then copy_res refused "$rel" "a folder is in the way"; return 0; fi
    if [[ -f "$src" && ! -L "$src" && -f "$dest" && ! -L "$dest" ]] && cmp -s "$src" "$dest"; then copy_res skipped "$rel" "same"; return 0; fi
    am="$(stat -c %Y "$src")"; bm="$(stat -c %Y "$dest")"
    if ((named == 0)); then
      if [[ "$COPY_POLICY" == newer ]] && ((am > bm)); then :; else copy_res skipped "$rel" "exists"; return 0; fi
    fi
    copy_backup "$root" "$rel"
  fi
  mkdir -p "$(dirname -- "$dest")" && mv -f -T -- "$src" "$dest" || { copy_res refused "$rel" "couldn't move it into place"; return 0; }
  if [[ -L "$dest" ]]; then
    # a link that lands outside the destination once B's own folders are in the picture is taken back out
    local rr; rr="$(realpath -m -- "$root")"; p="$(realpath -m -- "$dest")"
    if [[ "$p" != "$rr"/* ]]; then rm -f -- "$dest"; copy_res refused "$rel" "a symlink that points outside the folder"; return 0; fi
  else
    if ((secret == 1)); then chmod 600 "$dest"
    elif [[ "$mode" =~ ^[0-7]{3,4}$ ]]; then chmod "$(printf '%o' $((8#${mode: -3} & 8#755)))" "$dest"; fi
  fi
  copy_res copied "$rel"
}

# The other server's env file names merged into this one: only names this server lacks; another value = a conflict, never written.
copy_env_merge() {
  local f="$1" line n v cur added=0
  [[ -f "$f" ]] || return 0
  [[ ! -f "$SERVICES_ENV" ]] || { copy_backup "$LAUNCHER_CONFIG_DIR" env 2>/dev/null || true; }
  while IFS= read -r line; do
    [[ "$line" =~ ^export\ ([A-Z_][A-Z0-9_]*)=\'(.*)\'$ ]] || continue
    n="${BASH_REMATCH[1]}"; v="${BASH_REMATCH[2]}"
    if [[ "$n" == GOOGLE_APPLICATION_CREDENTIALS ]] || ! { custom_name_ok "$n" || service_var_name "$n"; }; then
      copy_res refused "env/$n" "this name can't be copied"; continue
    fi
    if [[ -z "$v" || ${#v} -gt 4000 || "$v" == *"'"* ]]; then copy_res refused "env/$n" "the value is empty, too long, or has a single quote"; continue; fi
    if grep -q "^export $n=" "$SERVICES_ENV" 2>/dev/null; then
      cur="$(sed -n "s/^export $n='\\(.*\\)'\$/\\1/p" "$SERVICES_ENV" | head -n 1)"
      if [[ "$cur" == "$v" ]]; then copy_res skipped "env/$n" "same"; else copy_res env_conflict "$n"; fi
    else
      set_env "$n" "$v"; service_var_name "$n" || custom_names_edit add "$n"
      copy_res env_added "$n"; added=1
    fi
  done <"$f"
  if ((added == 1)); then ensure_env_hook; fi
}

copy_apply_bundle() {
  local x="$1" proj="$2" src="$3" manifest="$4" b root rc made=0
  local -a refs=() names=()
  copy_project_root "$proj" || copy_fail "The copy names a project folder that isn't allowed."
  root="$COPY_ROOT"
  [[ -f "$x/bundle" && ! -L "$x/bundle" ]] || copy_fail "The copy has no bundle in it."
  while IFS= read -r b; do
    [[ "$b" =~ $COPY_BRANCH_RE && "$b" != -* ]] || copy_fail "The copy names a branch that isn't allowed."
    names+=("$b"); refs+=("+refs/heads/$b:refs/remotes/from-$src/$b")
  done < <(jq -r '.branches[].name' "$manifest")
  ((${#names[@]} > 0)) || copy_fail "The copy names no branch."
  if [[ -d "$root" ]]; then
    [[ "$("${COPY_GIT[@]}" -C "$root" rev-parse --show-toplevel 2>/dev/null)" == "$(realpath -- "$root")" ]] || copy_fail "$proj is a folder here but not a git repository: copy the project instead."
  else
    mkdir -p "$PROJECTS_DIR" && git init -q "$root" || copy_fail "Couldn't create the repository."
    made=1
  fi
  # fetch only writes refs/remotes/from-<source>/…: no local branch moves. Hooks off.
  "${COPY_GIT[@]}" -C "$root" fetch -q --no-tags "$x/bundle" "${refs[@]}" 2>"$COPY_STAGE/giterr"; rc=$?
  if ((rc != 0)); then
    ((made == 0)) || rm -rf -- "$root"   # a repository this job just made, still empty
    copy_fail "git couldn't take the bundle (copy the project first if the repository is missing here): $(migrate_last_lines "$COPY_STAGE/giterr")"
  fi
  # a repository made just now has no branch: the first one becomes the local branch
  if ! "${COPY_GIT[@]}" -C "$root" rev-parse -q --verify HEAD >/dev/null 2>&1; then
    "${COPY_GIT[@]}" -C "$root" checkout -q -b "${names[0]}" "refs/remotes/from-$src/${names[0]}" 2>/dev/null || true
  fi
  for b in "${names[@]}"; do copy_res fetched "$b" "refs/remotes/from-$src/$b"; done
}

# The detached apply job: check, stage, place file by file, close the door.
copy_worker_apply() {
  local name="$1" policy="$2" owf="$3" started="$4" file="$COPY_CFG/$1" st x kind proj src root secret rel mode n total i line rc
  MIGRATE_JOB=apply MIGRATE_STARTED="$started" MIGRATE_FILE="$name" MIGRATE_FAIL_HOOK=copy_drop_key
  COPY_POLICY="$policy"; COPY_OW=()
  while IFS= read -r line; do COPY_OW+=("$line"); done <"$owf"
  st="$(mktemp -d "$COPY_CFG/stage.XXXXXX")" || copy_fail "Couldn't make a staging folder."
  COPY_STAGE="$st"; COPY_RES="$st/res.tsv"; : >"$COPY_RES"
  MIGRATE_RMDIRS=("$st"); MIGRATE_ALWAYS=("$owf")   # the copy file stays after a failure so a retry works
  x="$st/x"; mkdir -p "$x"
  migrate_progress apply "Checking the file" 2 0
  tar -xzOf "$file" .clauderc-copy.json >"$st/manifest.json" 2>/dev/null || copy_fail "The copy file has no manifest."
  jq -e 'type == "object" and .version == 1 and (.kind | IN("project", "secrets", "bundle")) and (.files | type == "array") and (.branches | type == "array")' \
    "$st/manifest.json" >/dev/null 2>&1 || copy_fail "The manifest isn't valid."
  kind="$(jq -r .kind "$st/manifest.json")"; proj="$(jq -r '.project // ""' "$st/manifest.json")"; src="$(jq -r '.source // ""' "$st/manifest.json")"
  [[ "$src" =~ ^[A-Za-z0-9-]{1,40}$ ]] || src=other
  copy_scan_archive "$file"
  if [[ "$kind" == bundle ]]; then
    [[ "$(cat "$st/members.txt")" == bundle ]] || copy_fail "The copy has members a bundle doesn't have: refused."
  else
    jq -r '.files[].path' "$st/manifest.json" | LC_ALL=C sort >"$st/listed.txt"
    [[ -z "$(LC_ALL=C comm -13 "$st/listed.txt" "$st/members.txt" | head -n 1)" ]] || copy_fail "The copy has files its manifest doesn't list: refused."
  fi
  migrate_progress apply "Unpacking" 10 0
  # files first, then the symlinks: nothing can be written through a link, because none exists while files are written
  if [[ -s "$st/names.nul" ]]; then
    tar -xzf "$file" -C "$x" --no-same-owner --no-same-permissions --no-overwrite-dir --no-wildcards --null --verbatim-files-from -T "$st/names.nul" \
      2>"$st/tarerr" || copy_fail "Unpacking failed: $(migrate_last_lines "$st/tarerr")"
  fi
  if [[ -s "$st/links.nul" ]]; then
    tar -xzf "$file" -C "$x" --no-same-owner --no-wildcards --null --verbatim-files-from -T "$st/links.nul" 2>"$st/tarerr" ||
      copy_fail "Unpacking failed: $(migrate_last_lines "$st/tarerr")"
  fi
  [[ -z "$(find "$x" ! -type f ! -type d ! -type l -print -quit)" ]] || copy_fail "Unpacking made something that isn't a file, folder or link: refused."
  # a symlink must resolve to somewhere inside the unpacked tree (real resolution, so ".." after a link can't climb out)
  local xr l
  xr="$(realpath -- "$x")"
  while IFS= read -r -d '' rel; do
    n="$(realpath -m -- "$x/$rel")"; l="$(realpath -m -s -- "$x/$(dirname -- "$rel")/$(readlink -- "$x/$rel")")"
    if [[ "$n" != "$xr" && "$n" != "$xr"/* ]] || [[ "$l" != "$x" && "$l" != "$x"/* ]]; then
      rm -f -- "$x/$rel"; copy_res refused "$rel" "a symlink that points outside the folder"
    fi
  done < <(cd "$x" && find . -type l -printf '%P\0')
  case "$kind" in
    bundle)
      migrate_progress apply "Fetching the branches" 60 0
      copy_apply_bundle "$x" "$proj" "$src" "$st/manifest.json"
      ;;
    *)
      secret=0
      if [[ "$kind" == project ]]; then
        copy_project_root "$proj" || copy_fail "The copy names a project folder that isn't allowed."
        root="$COPY_ROOT"
        mkdir -p "$PROJECTS_DIR" || copy_fail "Couldn't create the projects folder."
        if [[ -d "$root" ]]; then COPY_OW_GIT=0; else COPY_OW_GIT=1; mkdir -p "$root" || copy_fail "Couldn't create $root."; fi
      else
        secret=1; root="$LAUNCHER_CONFIG_DIR"; COPY_OW_GIT=0
        mkdir -p "$root" && chmod 700 "$root" || copy_fail "Couldn't create $root."
        # the env file is merged by name below, never placed as a file
        [[ ! -f "$x/env" ]] || { copy_env_merge "$x/env"; rm -f -- "$x/env"; }
      fi
      total="$(cd "$x" && find . \( -type f -o -type l \) | wc -l)"; i=0
      while IFS= read -r -d '' rel; do
        i=$((i + 1))
        ((total > 0 && i % 50 == 0)) && migrate_progress apply "Placing the files ($i of $total)" $((20 + 78 * i / total)) 0
        if [[ "$kind" == project && "$COPY_OW_GIT" == 0 ]] && [[ "/$rel/" == */.git/* ]]; then
          copy_res refused "$rel" "the .git folder is never overwritten"; continue
        fi
        if [[ "$kind" == secrets ]] && ! [[ "$rel" =~ ^(secret-files/[^/]+|keystores/[^/]+\.jks|apple/AuthKey\.p8)$ ]]; then
          copy_res refused "$rel" "not a secrets file"; continue
        fi
        mode="$(jq -r --arg p "$rel" '[.files[] | select(.path == $p) | .mode][0] // ""' "$st/manifest.json")"
        copy_place "$x" "$root" "$rel" "$secret" "$mode"
      done < <(cd "$x" && find . \( -type f -o -type l \) -printf '%P\0' | LC_ALL=C sort -z)
      ;;
  esac
  migrate_progress apply "Closing the door" 99 0
  copy_drop_key
  rm -f -- "$file"
  jq -Rn --arg bk "$COPY_BACKUP" --argjson kr "$(grep -q ' clauderc-copy$' "$HOME/.ssh/authorized_keys" 2>/dev/null && echo false || echo true)" '
    [inputs | split("\t")] as $r
    | {copied:[$r[] | select(.[0] == "copied") | .[1]],
       skipped:[$r[] | select(.[0] == "skipped") | {path:.[1], reason:.[2]}],
       refused:[$r[] | select(.[0] == "refused") | {path:.[1], reason:.[2]}],
       env_added:[$r[] | select(.[0] == "env_added") | .[1]],
       env_conflicts:[$r[] | select(.[0] == "env_conflict") | .[1]],
       fetched:[$r[] | select(.[0] == "fetched") | .[1]],
       backup:$bk, key_removed:$kr}' "$COPY_RES" >"$COPY_STATE/result.json" || copy_fail "Couldn't write the result."
  MIGRATE_FINISHED=1
  migrate_status_write apply "done" "Copied" 100 0 "" "$started" ""
}

api_main() {
  # fd 3 = the one JSON object; everything else goes to stderr.
  exec 3>&1 1>&2
  trap on_exit EXIT
  command -v jq >/dev/null 2>&1 ||
    { printf '{"ok":false,"error":{"code":"internal","message":"jq is not installed on the server"}}\n' >&3; EMITTED=1; exit 1; }
  unset ANTHROPIC_API_KEY GH_TOKEN GITHUB_TOKEN
  export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 GIT_TERMINAL_PROMPT=0 AWS_PAGER=""

  local cmd="${1:-}"
  shift || true
  case "$cmd" in
    login-claude-code | login-github | login-aws-keys | login-gitlab | login-docker | run | claude-cmd | login-token | install-cli | set-secret | set-secret-file | login-keystore | login-apple | youtube-login-start | \
      files-list | files-read | files-write | files-search | chats-search | \
      chat-pin-set | queue-on | queue-star | chat-open | chat-history | chat-watch | chat-changes | general-rename | chat-send | chat-interrupt | chat-commands | permissions-get | permissions-set | chat-file | upload | mcp-auth-start | mcp-auth-finish | push-setup | worker-add | worker-set | worker-set-key | worker-login-code | cluster-assign | \
      migrate-authorize | migrate-send | migrate-restore | migrate-sudo-check | migrate-create-user | migrate-reboot | copy-list | copy-authorize | copy-probe | copy-send | copy-apply | preview-connect | host-probe | host-add | host-keyimport | host-authorize | host-harden | drive-passphrase) ;;  # these read stdin
    *) exec 0</dev/null ;;
  esac

  case "$cmd" in
    status)              [[ $# -eq 0 ]] || bad_args "status takes no arguments"; do_status ;;
    owners)              [[ $# -eq 0 ]] || bad_args "owners takes no arguments"; do_owners ;;
    repos)               [[ $# -eq 0 || ( $# -eq 1 && "$1" == --refresh ) ]] || bad_args "usage: repos [--refresh]"; do_repos "$@" ;;
    push-config)         [[ $# -eq 0 ]] || bad_args "push-config takes no arguments"; do_push_config ;;
    push-setup)          [[ $# -eq 0 ]] || bad_args "push-setup reads the key on stdin"; do_push_setup ;;
    push-register)       do_push_register "$@" ;;
    push-session)        do_push_session "$@" ;;
    push-categories)     [[ $# -eq 0 ]] || bad_args "push-categories takes no arguments"; do_push_categories ;;
    push-category)       do_push_category "$@" ;;
    push-notify-once)    do_push_notify_once "$@" ;;
    push-test)           [[ $# -eq 0 ]] || bad_args "push-test takes no arguments"; do_push_test ;;
    queue-status)        do_queue_status "$@" ;;
    queue-on)            do_queue_on "$@" ;;
    queue-off)           do_queue_off "$@" ;;
    queue-star)          do_queue_star "$@" ;;
    queue-log)           do_queue_log "$@" ;;
    inbox)               do_inbox "$@" ;;
    inbox-dismiss)       do_inbox_dismiss "$@" ;;
    files-list)          do_files_list "$@" ;;
    files-read)          do_files_read "$@" ;;
    files-write)         do_files_write "$@" ;;
    files-search)        do_files_search "$@" ;;
    chats-search)        do_chats_search "$@" ;;
    briefing)            do_briefing "$@" ;;
    briefing-schedule)   do_briefing_schedule "$@" ;;
    progress-push)       do_progress_push "$@" ;;
    sessions)            [[ $# -eq 0 ]] || bad_args "sessions takes no arguments"; do_sessions ;;
    general-list)        do_general_list "$@" ;;
    general-new)         do_general_new "$@" ;;
    general-open)        do_general_open "$@" ;;
    general-rename)      do_general_rename "$@" ;;
    general-stop)        do_general_stop "$@" ;;
    general-delete)      do_general_delete "$@" ;;
    new)                 do_new "$@" ;;
    open)                do_open "$@" ;;
    clone-status)        do_clone_status "$@" ;;
    start)               do_start "$@" ;;
    stop)                do_stop "$@" ;;
    tail)                do_tail "$@" ;;
    login-claude-start)  do_login_claude_start ;;
    login-claude-code)   do_login_claude_code ;;
    login-claude-cancel) do_login_claude_cancel ;;
    login-github)        do_login_github ;;
    login-aws-keys)      do_login_aws_keys ;;
    login-aws-sso-start) do_login_aws_sso_start ;;
    login-gitlab)        do_login_gitlab ;;
    login-docker)        do_login_docker ;;
    login-token)         do_login_token "$@" ;;
    self-update)         do_self_update "$@" ;;
    install-cli)         do_install_cli "$@" ;;
    run)                 do_run "$@" ;;
    claude-cmd)          do_claude_cmd "$@" ;;
    restart)             do_restart "$@" ;;
    restart-all-start)   do_restart_all_start "$@" ;;
    restart-all-status)  do_restart_all_status "$@" ;;
    chat-fork)           do_chat_fork "$@" ;;
    session-worktree)    do_session_worktree "$@" ;;
    keys)                do_keys "$@" ;;
    set-secret)          do_set_secret "$@" ;;
    set-secret-file)     do_set_secret_file "$@" ;;
    remove-secret)       do_remove_secret "$@" ;;
    login-keystore)      do_login_keystore "$@" ;;
    login-apple)         do_login_apple "$@" ;;
    remove-apple)        do_remove_apple "$@" ;;
    youtube-login-start) do_youtube_login_start "$@" ;;
    youtube-login-poll)  do_youtube_login_poll "$@" ;;
    drive-login-start)   do_drive_login_start "$@" ;;
    drive-login-poll)    do_drive_login_poll "$@" ;;
    drive-status)        do_drive_status "$@" ;;
    drive-passphrase)    do_drive_passphrase "$@" ;;
    drive-backup)        do_drive_backup "$@" ;;
    drive-backup-status) do_drive_backup_status "$@" ;;
    drive-list)          do_drive_list "$@" ;;
    drive-delete)        do_drive_delete "$@" ;;
    drive-schedule)      do_drive_schedule "$@" ;;
    drive-logout)        do_drive_logout "$@" ;;
    drive-restore)       do_drive_restore "$@" ;;
    repo-edit)           do_repo_edit "$@" ;;
    doctor-start)        do_doctor_start "$@" ;;
    cluster)             [[ $# -eq 0 ]] || bad_args "cluster takes no arguments"; do_cluster ;;
    worker-list)         [[ $# -eq 0 ]] || bad_args "worker-list takes no arguments"; do_worker_list ;;
    worker-add)          do_worker_add "$@" ;;
    worker-set)          do_worker_set "$@" ;;
    worker-rename)       do_worker_rename "$@" ;;
    worker-set-key)      do_worker_set_key "$@" ;;
    cluster-config)      do_cluster_config "$@" ;;
    cluster-config-set)  do_cluster_config_set "$@" ;;
    worker-remove)       do_worker_remove "$@" ;;
    worker-runs)         do_worker_runs "$@" ;;
    cluster-session)     do_cluster_session "$@" ;;
    cluster-attach)      do_cluster_attach "$@" ;;
    cluster-assign)      do_cluster_assign "$@" ;;
    host-list)           [[ $# -eq 0 ]] || bad_args "host-list takes no arguments"; do_host_list ;;
    host-probe)          [[ $# -eq 0 ]] || bad_args "host-probe reads the address on stdin"; do_host_probe ;;
    host-keygen)         do_host_keygen "$@" ;;
    host-keyimport)      do_host_keyimport "$@" ;;
    host-add)            do_host_add "$@" ;;
    host-test)           do_host_test "$@" ;;
    host-authorize)      do_host_authorize "$@" ;;
    host-key-export)     do_host_key_export "$@" ;;
    knowledge-status)    do_knowledge_status "$@" ;;
    knowledge-schedule)  do_knowledge_schedule "$@" ;;
    knowledge-refresh)   do_knowledge_refresh "$@" ;;
    host-harden)         do_host_harden "$@" ;;
    host-remove)         do_host_remove "$@" ;;
    host-session)        do_host_session "$@" ;;
    host-attach)         do_host_attach "$@" ;;
    worker-login-start)  do_worker_login_start "$@" ;;
    worker-login-code)   do_worker_login_code "$@" ;;
    worker-login-cancel) do_worker_login_cancel "$@" ;;
    mcp)                 do_mcp "$@" ;;
    mcp-refresh)         do_mcp_refresh "$@" ;;
    mcp-auth-start)      [[ $# -eq 0 ]] || bad_args "mcp-auth-start reads the name on stdin"; do_mcp_auth_start ;;
    mcp-auth-finish)     [[ $# -eq 0 ]] || bad_args "mcp-auth-finish reads the URL on stdin"; do_mcp_auth_finish ;;
    mcp-auth-cancel)     do_mcp_auth_cancel ;;
    plugins)             do_plugins "$@" ;;
    skills-update)       do_skills_update "$@" ;;
    migrate-plan)        do_migrate_plan "$@" ;;
    migrate-keygen)      do_migrate_keygen "$@" ;;
    migrate-authorize)   do_migrate_authorize "$@" ;;
    migrate-send)        do_migrate_send "$@" ;;
    migrate-passphrase)  do_migrate_passphrase "$@" ;;
    migrate-status)      do_migrate_status "$@" ;;
    migrate-restore)     do_migrate_restore "$@" ;;
    migrate-sudo-check)  do_migrate_sudo_check "$@" ;;
    migrate-create-user) do_migrate_create_user "$@" ;;
    migrate-verify)      do_migrate_verify "$@" ;;
    migrate-clone)       do_migrate_clone "$@" ;;
    migrate-signout-old) do_migrate_signout_old "$@" ;;
    migrate-reboot)      do_migrate_reboot "$@" ;;
    copy-list)           do_copy_list "$@" ;;
    copy-keygen)         do_copy_keygen "$@" ;;
    copy-authorize)      do_copy_authorize "$@" ;;
    copy-probe)          do_copy_probe "$@" ;;
    copy-send)           do_copy_send "$@" ;;
    copy-status)         do_copy_status "$@" ;;
    copy-apply)          do_copy_apply "$@" ;;
    copy-cancel)         do_copy_cancel "$@" ;;
    disconnect)         do_disconnect "$@" ;;
    chat-pin-status)     do_chat_pin_status "$@" ;;
    chat-pin-set)        do_chat_pin_set "$@" ;;
    chat-open)           do_chat_open "$@" ;;
    chat-history)        do_chat_history "$@" ;;
    chat-watch)          do_chat_watch "$@" ;;
    chat-changes)        do_chat_changes "$@" ;;
    preview-ports)       do_preview_ports "$@" ;;
    preview-connect)     do_preview_connect "$@" ;;
    chat-send)           do_chat_send "$@" ;;
    chat-interrupt)      do_chat_interrupt "$@" ;;
    chat-commands)       do_chat_commands "$@" ;;
    permissions-get)     do_permissions_get "$@" ;;
    permissions-set)     do_permissions_set "$@" ;;
    upload)              do_upload "$@" ;;
    chat-file)           do_chat_file "$@" ;;
    chat-log)            do_chat_log "$@" ;;
    remove-keystore)     do_remove_keystore "$@" ;;
    "")                  bad_args "missing subcommand" ;;
    *)                   bad_args "unknown subcommand '$cmd'" ;;
  esac
  api_err internal "no result"
}

# ======================================================================

main() {
  load_config
  case "${1:-}" in
    --api) shift; api_main "$@" ;;
    --clone-worker) shift; clone_worker "$@" ;;
    --migrate-worker) shift; migrate_worker "$@" ;;
    --drive-backup-run) shift; drive_backup_run "$@" ;;
    --queue-tick) queue_tick ;;
    --restart-all-worker) restart_all_worker ;;
    --briefing-tick) briefing_tick ;;
    --mcp-refresh) mcp_refresh_now ;;
    --version) echo "$SCRIPT_API" ;;
    -h | --help) sed -n '2,10p' "$SCRIPT_PATH" | sed 's/^# \{0,1\}//' ;;
    "") menu_main ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
}

main "$@"
