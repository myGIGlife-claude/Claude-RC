Last updated: 2027-01-01 02:00 UTC

## Goal
cLaudeRC: an Android app plus server scripts to run, watch, chat with and manage Claude Code sessions on your own server from a phone.

## Current task
Save and restart (Jonathan 2027-01-01, branch feat/save-and-restart): server + app built, server tests green. Next: PR on green CI, merge, main build green, self-update the server. Jonathan: Update now, then Sessions > Restart all > Save and restart (first real run).
N1-N6 built 2026-12-27 (server PR #289, installed; app PR #290). Tried on an emulator against a throwaway server: search, tables/colors, briefing, files (edit, conflict), web preview (live reload, outside app refused). Jonathan: Update now on every phone, then switch on Live progress and the daily briefing push and check one of each arrives (real pushes are untested).
Audit fixes (11 findings) done 2026-12-24: PR #288 merged, server scripts installed (88e4edf), no session restarted. Jonathan: Update now.
P0 parity done 2026-12-20 (PRs #273-#282, SCRIPT_API 61 installed). Jonathan: Update now, then try on the phone: effort/Fast, Camera, share into a chat, tool cards + todo chip + Changes, search/copy/unread dots, push switches + notify once, Fork / new worktree. The copy/restore test flake was a real race (a finished job reported as failed), fixed 2026-12-27.
Fix-all pass done 2026-11-28 (PRs #254-#266), server scripts installed (main b42a1b3+). Q3b real queue run passed 2026-11-28 (paused on the 7d limit, resumed 18:02, two chats took turns, each finished T1, "plan empty" ended them); test folders deleted, queue off.
Open:
- Jonathan: Update now and check the release opens/connects (Gradle bump #241); Gemini worker needs an API key (Google ended personal sign-in); re-enable Drive backup / knowledge schedules if used (cron was missing until 2026-11-28); a real Copy between two servers once a second server is on SCRIPT_API 58.
- Old AWS server (Lightsail ai_paradise) STOPPED, not deleted, until Jonathan confirms everything works.

## Model rule
The master rule is "Models and delegation" in ~/.claude/CLAUDE.md; it isn't repeated here.

## Tasks (open work only; each has its model and why)
- [x] N1 Tables and colored code in replies. Check: unit tests, screenshot. Model: Sonnet (one file).
- [x] N2 Project file browser: list, read, search, edit. Check: server tests, open and save a file in the app. Model: Sonnet, Opus reviews the path checks.
- [x] N3 Search across all chats. Check: server tests, a hit opens its chat. Model: Sonnet.
- [x] N4 Morning briefing (screen + daily push). Check: server tests, a push arrives. Model: Sonnet.
- [x] N5 Live progress notification. Check: test-push.py, seen on a device. Model: Sonnet.
- [x] N6 Web preview of a dev server. Check: a real dev server opens in the app, other phone apps are refused. Model: Opus (security).
- [x] P0 Parity with the official Claude app (Jonathan 2026-12-19: "add all the features missing from the Claude app"). Gap list from official docs (code.claude.com/docs/en/mobile, /remote-control) vs our app:
  - [x] P1 Effort picker (/effort low|medium|high|max) + Fast toggle (/fast) in ChatControlsSheet. Check: buttons send the commands. Model: orchestrator (small).
  - [x] P2 (mic dropped by Jonathan 2026-12-19, it was removed on purpose in Oct) camera photo in the paperclip menu. Check: CI build, unit test of text merge. Model: Sonnet worker.
  - [x] P3 Share-sheet intake (ACTION_SEND/SEND_MULTIPLE text+images+files -> pick a chat -> draft + attachments). Check: CI, manual on phone. Model: Sonnet worker, after P2 (shares ChatAttachments).
  - [x] P4 Activity view: tool-call cards (Bash/Edit/Read), todo list (TodoWrite), diff of edits + git diff of the session. Needs chat-history to carry tool_use; bump SCRIPT_API. Model: Opus designs, Sonnet builds.
  - [x] P5 Search in chat + Copy whole conversation + unread marker per session. Model: Sonnet.
  - [x] P6 Push split: "action required" vs "Claude decides" toggles + "notify me when done". Model: Sonnet (server claude-push + app).
  - [x] P7 Fork a chat from a message / start a session in a git worktree. Model: Opus design (server), Sonnet build.
  - Skipped: Claude.ai-only items (cloud sessions, artifacts, memory, Apple Watch/CarPlay, prompt-built widgets).
- [x] T1 README PR #229 (README brought up to date, CI green): merge, then watch main build. Owner OK needed (merging was blocked once). Model: orchestrator, mechanical.
- [x] T2 old PRs merged on green (#228, #241 Gradle: test release on the phone, #242).
- [x] T3 #195 merged.
- [x] T4 general-open lock (already in #231).
- [ ] T14 Star button + queue protocol (Jonathan 2026-11-16): a star icon in the chat top bar adds the chat to the auto-continue queue (server-side state, new action, bump SCRIPT_API and MIN_SCRIPT_API). Markers a session prints: `QUESTION:` (waiting for Jonathan) and `QUEUE: nothing to do`. Model: Opus writes the protocol (unattended, system-wide), Sonnet builds app + server.
- [ ] T15 `claude-queue` scheduler on the server, running all the time for maximum usage: round-robin over starred chats; each turn the chat finishes one PLAN task completely; reads each account's 5-hour/weekly usage and keeps going while there is room, resumes right after a window resets; skips chats waiting on a QUESTION, empty plans, and two chats in one repo at once; kill switch in the app; log. A session may merge its own PR when CI is green, never on red. Hard stops stay: deleting data, production, DNS/mail, spending money, access changes. Model: Opus designs and reviews, Sonnet builds.
- [ ] Q3 follow-ups (queue tick built on branch queue-tick, tests green): (a) TODO push alert on question/needs_you/error: `claude-push` has no "send an alert" mode (only the Claude hook events and `--test`), so add a small `--alert <session> <kind>` option to it, then call it from `qstate` in claude-setup.sh; (b) one manual run on the real server with two throwaway projects; (c) the usage-limit banner wording stays `unverified` (QUEUE_LIMIT_RE), none was found in a real transcript. `stop_reason == "end_turn"` was verified on 231 real replies. Model: Sonnet.
- [ ] T16 Make the "ask first" rules real: `permissions.ask` for DNS/mail/public-post tools (done 2026-11-16 in settings.json); branch protection done 2026-12-27; a done-check per queue turn (`/goal` or a Stop hook), `--max-turns`. Model: Opus.
- [x] T17 Ask another session (#258).
- [x] T5/T6 2026-11-28: real runs: Claude (role routing), Codex and Grok (account login, sandbox) answer; per-chat limit of 3 enforced; Gemini personal sign-in retired by Google (API key only, plain message added). GROK_TEXT_KEYS and the error shapes stay unverified (no failing run seen).
- [x] T7 cluster wait returns on finish (#261).
- [x] T8 unit tests (#257).
- [x] T9 README mock-ups (#257).
- [x] T10 migrate follow-ups (#260).
- [ ] T11 Collaboration relay hardening (Cloudflare Worker in ~/projects/clauderc-relay, not in this repo): one-time/expiring invites, per-person revoke, encryption at rest. Model: Opus designs and reviews (security), Sonnet implements.
- [-] T12 iOS: PAUSED by Jonathan 2026-11-16 (Android only, no release planned). Leave `ios/` and the iOS workflow untouched; no iOS work in any task.
- [ ] T13 Widgets, optional next: more actions, general-chat session names, refresh-button feedback. Model: Sonnet. Only after Jonathan has seen them on the phone.

## Owner (Jonathan: needs the phone, an account or a decision)
- [ ] Collaboration tools: this session has pair_* but not collab_new/collab_invite/collab_list because PAIR_RELAY_URL is a channel link, not the hub link (the relay only lists hub tools for the hub link). Put the hub link in the app (+ > Custom API key > PAIR_RELAY_URL), then Sessions > Restart.
- [ ] Update now + Restart sessions, then try on the phone, one pass: release APK (SSH connect, chat, push; R8), fold/unfold and chat PIN lock, widgets (cover screen, unfolded, dark, taps), natural voice (+ speed idea), General chat, Permissions screen, add-server with a password, server purpose, Copy boxes and multi-photo attach, Plugins lights, Cluster settings, Gemini and Grok account sign-in, Apple key dialog.
- [ ] Google Drive backup (needs real Google: Drive API, consent screen drive.appdata, OAuth client "TVs and Limited Input devices", keys GOOGLE_DRIVE_CLIENT_ID / _SECRET in the app). Untested against real Google. Phase 2 native sign-in later.
- [ ] OVHcloud: create a read-only token, add the 4 values in the app, then test `ovh_request GET /me`. Open question: VPS or Public Cloud.
- [ ] Hosts: run "Set up this server" on the web VPS and report.
- [ ] Decisions: Grok video (blocked by zero data retention even with an R2 bucket; the Antigravity worker was advised against, consumer-terms risk) drop or pursue; Gemini free tier is 20 requests a day, so use a paid key or accept fail-fast; GitHub token with `delete_repo` if repo delete is wanted; claude-mem via OmniRoute (offered, undecided).

## Decisions
- 2027-01-01: Jonathan: app builds (APK, AAB, IPA, Gradle tests) run only on GitHub Actions, in every project. Global rule plus deny rules in settings.json.
- 2027-01-01: Instructions checked against the official Opus 5.6 and Claude Code guidance: project notes split into path-scoped `.claude/rules/`, knowledge rule loads skills only when needed.
- 2026-12-27: Branch protection on main, OK'd by Jonathan: three required checks, admins included, no force push or delete. PLAN edits go through a PR too.
- 2026-12-24: the Dec 24 reset emptied the autostart list; #284 was only a guard. The list is now written beside itself and synced before the rename, and restore reads it before the network wait. Root cause inferred, not reproduced.
- 2026-11-16: Default model is Opus (settings.json), Fable via /model or Agent model only when Opus is not enough; the task breakdown is shown and work starts without waiting; PLAN.md stays the only task list (not the claude-mem list). Master CLAUDE.md replaced by Fable's reviewed version; "ask first" tools (DNS, mail, OVH, X posts) now need approval each time.
- 2026-11-16: Queue: all the time, maximum usage, self-merge on green CI, stop only for a direct question or the hard-stop list.
- 2026-11-16: Jonathan: go with every open task, but iOS is paused (he uses Android only).
- 2026-11-16: Model rule: lead orchestrator, cheapest model that is reliable per task, Opus for every top-tier task, Fable 5.2 only when Opus is not enough. This plan lists a model for each open task.
- 2026-11-16: PLAN refreshed from GitHub, not from memory. Finished work is one line below, not re-listed.
- 2026-11-04: Gemini worker signs in with a Google account (Google's link, code pasted in the app) and stops fast on quota/overload errors (#227); Grok worker kind and account sign-in (#224-#226): image requests go to the Grok worker (`delegate(role="images")`). Grok video is blocked by ZDR; R2 test credentials were revoked and removed.
- 2026-10-28: Home-screen widgets (#212), notes (#213). 2026-10-24: repo audit, all 20 findings fixed (#210); left by design: tail/keys/attach don't ask the chat PIN, Git LFS worker commits are full files.
- 2026-10-21 to 10-23: UI refresh finished on all screens (#196-#206); adaptive layout (#170), DataStore, MainViewModel split (#172), toolchain AGP 9 + R8 (#167).
- 2026-10-14 to 10-16: Push alerts on the new Firebase project (#185-#187), natural voice Kokoro (#179-#189, #194), OVHcloud service (#192), update bar progress (#193), per-chat Permissions screen (#178).
- 2026-10: In-app migrate wizard and fixes (#120-#123), Drive backup (#136), Hosts (#132-#158), Codex and Gemini workers (#124-#129), knowledge pack 37 skills with U.S. law skills (#169, #174), add-server by password (#215), server purpose (#216), chat upgrades (#209, #217-#219, #222).
- 2026-10-01/03: Plugin lights, cluster design (workers per chat, branch per task, detached runs, hand-back at 95%, role routing, sandbox via bubblewrap); push = Claude hooks to FCM; iOS port in `ios/` (SwiftUI, macOS CI, unsigned IPA).
- 2026-10-01: Busy screens use pill tabs; status dots amber needs you, green working, grey idle; chat PIN "don't ask again" tied to boot count; Claude's folder slug maps every non-alphanumeric to `-`; `api_ok` pipes JSON (argv limit 128 KB); the usage endpoint rate-limits, so lookups share one file cache.
- Details for each shipped feature live in CLAUDE.md "Project notes" and in docs/.

## Known issues
- Draft lost after >30 s in a file picker (app re-locks); env/credentials files have no cross-process lock (writes are atomic); `login-claude-code` can report success when a running session refreshes its token.
- Worker run that hits a usage limit mid-task fails (re-delegate by role); the app's usage bars and the server share one rate-limited endpoint.
- Plugin-provided MCP servers can only be removed by disabling their plugin; project-scope MCP servers can't be signed in from the app (use /mcp in that project).
- Codex can't make images; Gemini on a free key hits the daily quota.
- Notifications on the phone: vibrate-without-showing was addressed by the `alerts` channel (#79); confirm once on the phone. Session alerts only fire while the phone is unlocked (owner's choice).
