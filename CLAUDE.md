# cLaudeRC — notes for Claude Code sessions

## APK signing (read before building or sending any APK)

Releases are signed with the private release key: certificate SHA-256
`b62dd1599ca2dd7f9a637f215da28321e6ec1c45981a940e594f4595efd570f7`
(CN=cLaudeRC, O=myGIGlife). CI reads it from the Actions secrets
`SIGNING_KEYSTORE_BASE64`, `SIGNING_STORE_PASSWORD`, `SIGNING_KEY_ALIAS`,
`SIGNING_KEY_PASSWORD`, and fails any APK signed with anything else. The
keystore is never in this repo; the owner keeps the backup.

- Never generate a new keystore: a different key means every user has to
  uninstall and lose the app's SSH key and settings.
- Never give anyone an APK that isn't a CI release build. Pull-request builds
  (no secrets) and local builds are signed with the committed
  `app/debug.keystore`, which is public: those are for testing only.
- `versionCode` must only go up. CI uses `100 + GITHUB_RUN_NUMBER`.

## Layout

- `app/`: Android app (Kotlin, Compose), package `life.mygig.clauderc`.
- `server/`: `install.sh` (curl-able installer, no clone), `claude-setup.sh` (the user's interactive menu, unchanged, plus
  `--api` JSON mode), `claude-launcher-api` (forced-command runner),
  `install-launcher-key.sh`, and `claude-autostart.sh` (the user's original: keep changes small).

## Checks

Build and test the app on GitHub Actions only (push, then `gh run download`),
not on the server: it saves server resources. The server shell tests are fine locally.

```bash
server/tests/test-api.sh                 # server, stub CLIs
sudo server/tests/test-sshd.sh --app     # real sshd + app SSH code
./gradlew testDebugUnitTest assembleDebug
```

## Server script API

`claude-setup.sh` has `SCRIPT_API`; the app has `Updates.MIN_SCRIPT_API`.
When the app starts needing a new server action or field, bump `SCRIPT_API`
and raise `MIN_SCRIPT_API` so old servers see "Server scripts need an update".

## Credentials for Claude's sessions

Anything a Claude session needs from its environment (service tokens, key
file paths) goes in `~/.config/claude-launcher/env` through `set_env` in
`claude-setup.sh`. `ensure_env_hook` mirrors it into the `env` block of
`~/.claude/settings.json` (kept mode 600): Claude Code sets those on its own
process, so commands Claude runs and MCP servers (including `${VAR}` in
`.mcp.json`) see them. Claude sessions do NOT read `~/.bashrc`: tmux starts
`claude` directly and Claude's shell snapshot keeps only functions, aliases
and PATH. Changes apply when a session restarts. Tools install into
`~/.local/bin`, which is on the sessions' PATH. Group changes (e.g.
`docker`) only reach sessions after the server restarts, so tell the user.

## Public repo

No personal values in code, docs or commits: usernames, home paths,
hostnames, IPs, emails, org names, keys. They live in
`~/.config/claude-launcher/config` on the server and in the app's settings.

## Project notes

- Workflow: branch, PR, merge right away; then watch only the main build
  (`gh run list -b main -w build`). The owner updates through the app's
  **Update now**; server-only changes reach the server the same way.
- Server tests: `server/tests/stubs/` fake the CLIs (state in `$STUB_STATE`).
  They take ~1.5 min; run them after any server change.
- `api_err` exits the script: never call it inside `$(…)`.
- `claude-autostart.sh` runs with `set -euo pipefail`: end pipelines that may
  find nothing with `|| true`.
- Driving Claude's TUI in tmux: use a wide pane (`-x 1000`) so URLs don't
  wrap; `claude /mcp` and `claude /doctor` open those directly; a new folder
  shows the trust prompt first (`trust_folder` avoids it).
- A session's live conversation is the newest `*.jsonl` in
  `~/.claude/projects/<dir with / and . as ->/`.
- Push alerts: `server/claude-push` (python, stdlib) is both the Claude hook and
  `--setup/--test`; `server/tests/test-push.py` runs it against a fake Google.
  Config in `~/.config/claude-launcher/`: `fcm-key.json` (600), `push.json`,
  `push-tokens`, `push-done/`. `ensure_push_hook` adds the hooks to
  `~/.claude/settings.json` (via `status`). An FCM token has a `:`, so
  `claude-launcher-api` skips its generic TOKEN_RE for `push-register`. Sender key and project may differ: `push-project` (one line, optional) names the Firebase project for `--setup`, and `push.json` holds the ids the app starts Firebase from; the app restarts Firebase when `push-config` reports another project id. Old settings from a switch go in `push-old/`.
- iOS (branch `iOS`): `ios/` is a native SwiftUI port (no Mac here, so it is only
  ever compiled by `.github/workflows/ios.yml` on a macOS runner: unsigned IPA
  artifact). The Xcode project is generated from `ios/project.yml` with XcodeGen.
  SSH is swift-nio-ssh (`Ssh.swift`), same forced-command protocol as Android.
  Not ported yet: logins, MCP/plugins, cluster, file transfer, push (APNs needs
  an Apple developer account). Android code is untouched.
- Worker logins (`workers/<name>/home`): CodeWriter was logged out three times. REAL cause: a worker that runs
  `server/tests/test-api.sh` inherits its own `CLAUDE_CONFIG_DIR`, and the stub `claude auth login` overwrote the worker's
  real credentials (`{"claudeAiOauth":{}}`). The tests now unset `CLAUDE_CONFIG_DIR` and the stub refuses to write outside
  /tmp. (Concurrent token refresh was the first guess: `clauderc-team` still starts a run alone when its token would expire
  mid-run.) Never run `claude` with a worker's
  `CLAUDE_CONFIG_DIR` by hand. The usage endpoint rate-limits (429): lookups go through one shared file cache (`usage-cache/`).
- Grok workers (SCRIPT_API 50/51, kind `grok`, xAI's `grok` CLI): two ways in, and the account wins when both exist (a key uses xAI credits). Account: `grok login --device-code` in a tmux session with HOME = the worker's home, so its login lands in `<worker home>/.grok/auth.json` (that name is `unverified`, from xAI's installer notes). `worker-login-start` answers `{url, code, session}`; `worker-login-code` waits up to 120 s and answers `login_pending` (retry, the session stays up) until `grok login` itself exits. Success is that exit, never `worker_signed`, which is already true for a worker with a key or an older login. The finished session stays so a retry after a lost connection gets the same answer; the app then ends it with `worker-login-cancel` (or it goes by itself in 15 min). There is no sign-out: a worker with both can't go back to its key without deleting `auth.json`. API key: `<worker home>/xai-api-key` (saved by `worker-set-key`; the first save or sign-in also runs xAI's official installer). At run time the wrapper `GROK_SH` runs INSIDE the sandbox: with no account login it reads the key file and exports `XAI_API_KEY`, because bubblewrap's `--setenv` would put the key in argv. Sandbox-only: Grok has no read-only or limited-approval headless mode, so every mode runs `--always-approve` and sandbox off/unavailable refuses the task; plan = read-only workspace mount. Its HOME is the worker's home, so `~/.grok` (sessions for `-r`) is private and kept; only the binary's own folder of the owner's `~/.grok` is mounted. Never run against the real CLI when written: the JSON answer keys (`GROK_TEXT_KEYS`), error shape and plain-text fallback are guesses marked `unverified` in `clauderc-team`; check them after a first real run.
- Gemini workers (SCRIPT_API 52, kind `gemini`): 2026-11-27 Google ended Gemini CLI sign-in for personal accounts ("no longer supported for Gemini Code Assist"), so only an API key works now; `gemini_error` maps it to `GEMINI_RETIRED_MSG`. Two ways in, and the account wins when both exist; saving a key never removes the login. Account: the INTERACTIVE CLI (`gemini --skip-trust`, `NO_BROWSER=true`) in a tmux pane prints an accounts.google.com link and "Enter the authorization code:"; `worker-login-start` answers `{url, session, paste_code:true}`, `worker-login-code` takes the code on stdin, types it into the pane and waits up to 45 s (a wrong code = `login_failed`, retry in the same session; the CLI exiting ends it). It runs in `<worker home>/.gemini-signin` (HOME and GEMINI_CLI_HOME), because a CLI that finds a cached login shows no link and a re-sign-in must not cost the old login; on success `.gemini/oauth_creds.json` moves to the worker's home. The pane has `timeout 900`; `worker-login-cancel` ends it and removes the folder. There is no sign-out: a worker with both can't go back to its key without deleting that file. API key: `<worker home>/gemini-api-key`. Before each run `clauderc-team` writes `.gemini/settings.json` (`gemini_select_auth`: oauth-personal when the login exists, else gemini-api-key). That folder is worker-writable and this runs as the owner, so links are removed, never followed. The key reaches the CLI through `GEMINI_KEY_SH` inside the sandbox, never argv or `--setenv`. Fail fast: `watch_gemini` (in the thread that waits on the run, Gemini only) reads `.err`/`.out` every 2 s; `TerminalQuotaError`, "exhausted your daily quota", "Quota exceeded for metric", or 3+ `Attempt N failed with status 503` end the run's whole session (`end_run`; not a process group, `timeout` makes its own) with a plain message; "Manual authorization is required" maps to "sign in again". The watcher lives in the MCP process: a run it left behind ends by itself and `finalize` still gives the plain message. Unverified against a real sign-in (only the link and prompt were seen): the login file's name, that the CLI writes it right after the code, the refused-code wording (matched loosely: invalid/error/failed/expired), and that headless runs reuse the login.
- Plugins managed by `npx skills` (lock file `~/.agents/.skill-lock.json`) are updated by the `skills-update` action,
  not `claude plugin update`; `claude-plugin-updates` gives each installed plugin an update state for the app's lights.
- `claude-backup` (server/): `export` = one encrypted file (tar|gzip|gpg AES256, passphrase only via file/tty, printed once) with the Claude/launcher/agents/cloud logins, ssh, scripts, chat history and a rescue copy of git repos that are unpushed/dirty/without a remote; `import [--from user@host:FILE] [--clone]` restores it (pre-restore copies kept), `list` shows the manifest (no secret values). Tests: `server/tests/test-backup.sh`.
- Migrate (docs/migrate-design.md): `claude-backup` (`export --no-claude-login`, `plan --json`, `receive` as the SSH forced command of a restricted transfer key, `import --manifest-out`; `import` never restores `.ssh/authorized_keys` or the launcher `config` unless `--with-authorized-keys`) plus `migrate-*` actions (SCRIPT_API 35); privileged ones need `ALLOW_RUN=1`. Tests never touch the real system: stubs for sudo/adduser/userdel/reboot/ssh, temp HOME, CLAUDE_CONFIG_DIR unset.
- Team workers (`server/clauderc-team`): each task runs in a PRIVATE CLONE (`workers/<name>/trees/<id>`, objects copied, no remote), not a git
  worktree; `sync_branch` fetches the finished branch into the project with hooks off (`transfer.fsckObjects`). The worker can write its clone's
  `.git`, so the server's git there goes through `neutralise` (minimal `.git/config`, no info/attributes or commondir) and `clone_git` (no
  attributes, own GIT_DIR, inside the sandbox when on): a `[filter]` in the clone must never run as the owner. Every worker run is also wrapped in a bubblewrap SANDBOX (`sandbox_argv`): read-only system, EMPTY tmpfs home, only the worker's own
  login folder, the CLI tool dirs and the task workspace mounted (workspace read-only in plan mode), no other processes, network open. So a worker
  can't read the owner's credentials/SSH keys/other projects even though it runs as the same Unix user (no sudo needed). Setting `sandbox` in
  cluster.json (app: Cluster settings): auto (default; unsandboxed with `sandbox:"unavailable"` in list_workers if bwrap doesn't work), on (refuse to run
  without it), off. Codex's own sandbox can't nest inside ours (needs namespaces), so inside ours it runs with `danger-full-access` and plan mode is a
  read-only mount. Ubuntu 24.04+ may need `kernel.apparmor_restrict_unprivileged_userns=0` for bwrap. Tests run with `CLAUDERC_SANDBOX=off`
  (stub paths live in the hidden home) plus dedicated sandbox checks that skip when bwrap is unusable.
- `.gitleaksignore` fingerprints contain the commit hash, and PRs are squash-merged: a false positive must be re-ignored under the hash it gets on `main` (find it with `gitleaks git --log-opts=main --gitleaks-ignore-path /dev/null -r out.json -f json .`), not the branch hash.
- Window sizes: `ui/Adaptive.kt` (`layoutKind(widthDp)` / `currentLayoutKind()` from `currentWindowAdaptiveInfo()`): compact < 600dp (bottom bar), medium 600-840 (rail), expanded >= 840 (rail + Connections list/detail side by side); width only, never device type or orientation.
- Local stores: `settings`, `session_watch`, `push`, `chat_drafts`, `host_draft` and `chat_voice` are DataStore (`data/LocalStores.kt`, one delegate per file, `SharedPreferencesMigration` with the old names and keys; UI reads go through `CachedPrefs`); `ssh_key` deliberately stays SharedPreferences (Keystore-encrypted blob: a lossy migration would force re-authorizing the phone). The old `chat_pin` file and its Keystore key are deleted at start (`data/OldChatPin.kt`), never read.
- View model layout: one `MainViewModel` (status, projects, sessions, terminal, servers, settings, migrate wrappers) plus feature groups in `ui/vm/` (`vm.chats`, `vm.team`, `vm.webHosts`, `vm.push`, `vm.drive`, `vm.knowledge`, `vm.logins`, `vm.connections`, `vm.services`): plain classes built by `MainViewModel` with its scope and `VmTools` (action/say/report), never a reference to it; per-server resets go through each group's `clearServerState()` from `MainViewModel.clearServerState`.
- General chats (SCRIPT_API 47, `general-*` actions): plain conversations, each in its own folder `~/Chat/<id>` (`CHAT_DIR`, env `CLAUDERC_CHAT_DIR`; id `YYYYMMDD-HHMMSS-<4 hex>`, UTC) run by the tmux session `chat-<id>`; a session counts as a chat only if its `session_path` is that folder (a project named `chat-…` stays a code session). `~/Chat/CLAUDE.md` (the chats' rules) is written once, never overwritten. Chats are never autostarted (`claude-autostart save` and `autostart_save` skip them); they resume their newest conversation on `general-open`. Delete moves the folder to `~/Chat/.deleted/`.
- General chats (SCRIPT_API 47): the Sessions screen (`SessionsScreen.kt`) has two tabs, General chat (`ui/screens/GeneralChatTab.kt`, logic in `ui/vm/GeneralChats.kt` as `vm.general`, `general-*` actions, ids `GENERAL_CHAT_ID_RE`) and Code chat (the old list minus `Session.general`); a chat runs as session `chat-<id>`, always `general-open` before `chats.openChat`.
- Android toolchain: AGP 9 with built-in Kotlin (no `kotlin.android` plugin) and a version catalog (`gradle/libs.versions.toml`); release builds use R8 (`app/proguard-rules.pro`: JSch, Bouncy Castle and serialization keeps). If a release-only crash appears, suspect a missing keep rule first.
- Permissions screen (SCRIPT_API 48): `permissions-get/-set <session>` (stdin = the empty PIN line, then one JSON line for set) edit allow/ask/deny + defaultMode in user/project/local settings.json with jq, atomic, other keys kept; rule text can't be an argument (the runner only allows `[A-Za-z0-9 ._/:=-]`), so it travels on stdin. App: `PermissionsSheet.kt` opened by the chat's Permissions chip or by typing `/permissions` (intercepted in `ChatController.sendChat`).
- Natural voice (Settings › App › Voice): Kokoro run on the phone by sherpa-onnx. `voice/NaturalVoice.kt` downloads `kokoro-multi-lang-v1_0.tar.bz2` (pinned SHA-256, streamed through bzip2/tar into `filesDir/natural-voice`, only the needed files), `ui/screens/ChatVoice.kt` makes each sentence on a single worker thread and plays it through a streaming `AudioTrack` (falls back to the phone's TextToSpeech if anything throws). Native libs (arm64 only) come from the `fetchSherpaLibs` Gradle task; `com.k2fsa.sherpa.onnx` is vendored and R8-kept. Speaker ids (Heart 3, Bella 2, Nicole 6, Sarah 9) are for the v1_0 model; the fp32 model sounded clearly better than int8. Verified on the owner's Samsung foldable: model loads in ~1.3 s, makes speech faster than real time. GOTCHA: float PCM with a 30 s `AudioTrack` buffer was silent there (player said "playing", peak 0.37); 16-bit PCM with ~2 s buffer works. The Settings status line (load time, speed, peak, player state) is the diagnostic. bzip2 reads the stream byte by byte: keep `BufferedInputStream` around it or the progress bar and speed suffer.
- OVHcloud (SCRIPT_API 49): service `ovh` in `TOKEN_SERVICES` (four values on stdin: `OVH_ENDPOINT` = ovh-eu|ovh-ca|ovh-us, application key, application secret, consumer key; verified with a signed `GET /auth/currentCredential`, which needs no access rule). App: Keys › OVHcloud (`Catalog.kt`). The MCP server `ovh` (tools `ovh_request`, `ovh_schema`; signs requests itself, destructive calls need `confirm=true`, `OVH_READONLY=1` allows GET only) lives outside this repo in `~/projects/ovh`, registered at user scope with `${OVH_*}` env, so it only works after the keys are added in the app and sessions restart. Untested against a real OVH account.
- UI refresh (calm look): the approved design is `docs/mockups/ui-refresh.html` (open it in a browser; tokens and every screen are in it). In code: shared pieces in `ui/components/Tiles.kt` (`CardBox`, `InfoTile`, `SectionLabel`, `CalmGroup`, `CalmDivider`, `groupedShape`, `PillTabs`); screens use a large title, pill tabs, list rows in a soft group (20dp corners, `surfaceContainerLow`), section labels in small caps, one filled accent button per screen, tonal pills for secondary actions. Status dots: amber needs you, green working, grey idle (`claudeHealth`). Check imports one by one when adding a composable (a `grep` for a prefix like `layout.height` also matches `heightIn` and hides a missing import).
- Home-screen widgets (Glance, `widget/`): Sessions, Quick actions, Usage; each placed widget has its own settings (`WidgetConfig`, saved per appWidgetId in `widgetStore`, edited in `WidgetConfigActivity`) and `WidgetLayout.kt` picks a layout from its size (cover screen < 180dp, 180-320, unfolded >= 320dp). They only read one JSON snapshot (`WidgetStore`): written by the app after its own refreshes and by `WidgetRefreshWorker` (every 15 min while a widget is placed; a failed fetch keeps the old data, a locked phone can't use the SSH key). Taps carry `WidgetLink` extras that `MainActivity` hands to `vm.openFromWidget` once the app is unlocked (App lock is the only gate; `MainActivity` is exported, so every extra is validated). Widgets show names, status and usage numbers only, never chat text. Never rendered on a device by Claude: check them on the phone (fold and unfold, dark mode, long-press > Reconfigure).
- tmux 3.6 reports a new pane's folder as the server's own until its process starts: `settle_pane` waits for the real one before `autostart_save` (CI failed on it).
- Server purpose ("what this server is for"): `Server.purpose` in `data/SettingsStore.kt` (phone-only, default "" so old lists and backups load; `cleanPurpose` = no control chars, trimmed, max 40; `PURPOSE_PRESETS` chips). Edited in `ui/screens/ServerPurpose.kt` (`PurposeField`, `PurposeDialog`) from Settings › Servers › Edit and the password setup form; shown in the server switcher, Migrate pickers and the cluster offer. No server-side change.
- Chat message rendering (`ui/screens/ChatMarkdown.kt`): `parseBlocks` cuts a message into Text / Heading / Code (``` or ~~~ fences, unclosed = code to the end, runs of `$ ` lines = shell code with prompts removed, conservative 4-space indented code); every block keeps its source slice (`parseSegments`) and the property test checks nothing is lost. `CodeBlock` has a "Copy" word button (copies exactly `Block.Code.code`, `LocalClipboard`); replies also get a whole-reply Copy next to Play. `[attached: path]` tokens show as file-name chips (`splitAttachments`); the sent text is unchanged.
- Chat attachments: the paperclip menu (`ui/screens/ChatAttachments.kt`) opens Photos (`PickMultipleVisualMedia(20)`, falls back to the document picker for `image/*` if it won't start) or Files (`OpenMultipleDocuments`); both launchers stay in `ChatScreen` and call `externalScreen()` first. Picked files upload at once, 3 at a time (`ChatController.attachFiles`/`startUpload`, state in `vm.chats.attachments`, pure logic and the queue reducer in `ui/vm/Attachments.kt`, tested by `ChatAttachmentsTest`); photos are re-encoded by `ChatImage.prepare` (EXIF orientation, long edge <= 2560, JPEG 85; PNG kept unless > 2 MB; others unchanged, 15 MB max). Send appends one ` [attached: path]` per ready file (the server/Claude protocol: keep it). Memory only: not kept across process death; closing the chat cancels them.
- Connect with a password (setup screen › "Connect with a password", `ui/screens/AddServerScreen.kt`, `ui/vm/AddServer.kt` as `vm.addServerFlow`): probe + human-confirmed host key, then ONE password login (`SshRunner.execWithPassword`, password answered once, max 3 tries per open) runs `bash -s` with the script from `api/ServerSetup.kt` on stdin (sudo password -> private file + askpass, apt for missing tools, Claude Code, then `Updates.installCommand(key)`; `@@clauderc k=v` lines report each step). The server is added only after the phone key answers `status`; the passwords live in the screen's `remember` only (never saveable state, DataStore, drafts or backups). `install.sh`/`claude-autostart.sh` use `sudo -A` when `SUDO_ASKPASS` is set. test-api.sh extracts that script from the Kotlin file and runs it (keep it a `$$"""` string with nothing interpolated).
- Knowledge pack frontmatter (`server/knowledge/skills/*/SKILL.md`): a `description:` containing ": " (or quotes) must be wrapped in double quotes with inner quotes escaped, or Claude Code's /doctor reports a broken header; `lint.sh` checks it. The installed copies in `~/.claude/skills` are overwritten by every install/refresh, so fix headers here, never only there, and run `server/knowledge/make-manifest.sh` after any edit.
- App backup to Drive (`data/DriveBackup.kt` pure `DriveLogic` + `HttpDriveApi`, `data/DriveAuth.kt`, UI in `AppBackupSection.kt`): Google Identity Authorization (`play-services-auth`), scope `drive.appdata` only, matched by package + release SHA-1 in the Google Cloud Android OAuth client (no client id/secret in code), so only CI release builds can sign in (debug/PR builds get a plain "not set up for this build" message). The access token lives in memory only; Google gets only the already-encrypted `.clrcbk`; newest 3 kept. Not verified on a device.
- First-run restore: the setup screen (`SettingsScreen` with `firstRun`) embeds `AppBackupSection(vm, restoreOnly = true)`: same Drive/file/passphrase/confirm flow as Settings, only the restore buttons shown. `restoreBackup` makes the server configured, so `AppRoot` leaves setup by itself; `vm.afterRestore()` refreshes the shown phone key and connects (failure = the usual plain error, restored data kept). App lock is not in the backup.
- No chat PIN (app 2026-11-27, server SCRIPT_API 56): App lock is the only protection. Every chat action (and `queue-on`, `queue-star … on`) still reads one PIN line first and ignores it, so the app sends `NO_PIN` ("") as that first line, then the action's own lines; keep that order. `MIN_SCRIPT_API` is 56 so older servers ask for an update instead of a PIN.
- Server calls: foreground polls stop in the background (`vm.foreground`; the chat via `pauseChat`/`resumeChat` from `MainActivity` plus `setOnScreen` from `ChatScreen`, so it also stops behind App lock). `LauncherApi.run` shares one SSH call between identical in-flight reads listed in `COALESCED` (no stdin but the empty PIN line), and never joins a read that started before the last other call finished. Only add read-only actions to that list.
- Server script updates (Jonathan, 2026-11-24, standing OK): after a server-script PR merges on green CI and main's build is green, install it yourself with `~/claude-setup.sh --api self-update <main sha>` and check `~/.config/claude-launcher/installed-commit`. He only updates the app. Covers cLaudeRC's own scripts only; never on red.
- shellcheck isn't installed on the server; CI runs it. Check before pushing: `docker run --rm -v "$PWD:/mnt:ro" -w /mnt koalaman/shellcheck:stable -S warning server/*.sh server/claude-launcher-api server/claude-backup server/tests/*.sh server/tests/stubs/*`.
- Connections (SCRIPT_API 57): `ClaudeRcApp` drops cached SSH on a network change (`SshRunner.retireAll`); JSch asks for zlib compression; `Server.tailnetHost` is tried first (4 s) with the normal host as fallback, same pinned key. `chat-watch` (long-poll, token in stdin line 2, heartbeat newlines, 2 watchers per session) replaces chat-history polling from SCRIPT_API 57; the runner `exec`s it (not captured). Never add it to COALESCED.
- Activity view (SCRIPT_API 59, docs/activity-design.md): chat-history tool rows get an optional `tool` object (whitelisted, capped input; output text only for Bash/Grep/Glob/Task/Agent; `text` unchanged), top-level `todos` (newest TodoWrite), and the read-only `chat-changes <session>` (git diff vs HEAD, hidden secret-looking paths, caps).
- Copy between servers (SCRIPT_API 58, docs/copy-design.md): copy-* actions, one-use `clauderc-copy` key (restrict, forced `claude-backup receive --copy`, from=, expiry-time), env merge only through `custom_name_ok || service_var_name`. Migrate and copy keys never remove each other's line; authorized_keys writers share the state lock (install-launcher-key: best effort, must never block adding the phone key).
- Push categories (SCRIPT_API 60): `push-categories`, `push-category <action|done> on|off` (a file in `~/.config/claude-launcher/push-off/` = switched off, none = both on; `claude-push` `category_on`) and `push-notify-once <session>` (marker in `push-once/`, the next Stop sends "finished" even with the done category or session bell off, then `claude-push` removes it). Action = Notification hook + `--alert`; done = Stop. `--test` ignores them. App: switches in Settings notifications and a row in `ChatControlsSheet`, both hidden below `PUSH_CATEGORIES_MIN_SCRIPT_API`.
- Fork and worktree (SCRIPT_API 61, app `FORK_MIN_SCRIPT_API`): `chat-fork <session>` starts `<base>-fork-<n>` in the SAME folder with `claude --resume <id> --fork-session` (via `resume_session`'s 4th arg); `session-worktree <project>` runs plain `git worktree add <projects>/<p>-wt-<6 hex> -b wt/<id>` (not `claude --worktree`: a session must own its folder) and starts a session there; nothing is ever removed. Since two sessions can now share a folder, `chat_transcript`, `do_restart` and claude-autostart's saved list (optional 3rd column) prefer the conversation the session's Claude reports in `~/.claude/sessions/<pid>.json` and fall back to the folder's newest transcript.
- Open questions and typing: `WAIT_RE` decides "waiting" (Claude's footers are lower case now: "enter to confirm"). `chat-send` refuses with `session_waiting` when `dialog_open` says a question has the keyboard; it lets text through when Claude's input box is on screen (the match is only chat text) or the cursor is on a question's "Type something else" row (footer "enter to submit"), which the app's `answerAsk` relies on.
- Two project names can map to one tmux session (`my.app`, `my-app`): `launch_session` returns 3 when the running session belongs to another folder. Stop/chat by the dotted name still resolve to the shared session name.
