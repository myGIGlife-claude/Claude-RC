# Activity view design (parity P4): tool cards, todo list, diffs

Designed 2026-12-19 (Opus). Goal: match the official Claude Code mobile app.

## Current flow
- `chat_transcript` (server/claude-setup.sh) picks the newest `~/.claude/projects/<slug>/*.jsonl`.
- `chat_history_json`: token, screen/mode/waiting/busy, `ask` (tail 400), `model` (tail 300); pass 1 `tail -n 1500 | jq -c` emits one object per item; every non-text `tool_use` becomes `{id:uuid-toolid, role:"tool", text:"<Name>: <desc|command|file_path|path|pattern|url|query>[0:160]"}`; `tool_result` items are dropped. Pass 2 (`jq -sc`) keeps from the 60th-last non-tool message.
- `chat-watch` reruns `chat_history_json` on token change (full list each time).
- App: `LauncherApi.chatHistory/chatWatch` -> `ChatData`/`ChatMessage` (api/Models.kt), `ChatController` (ui/vm/Chat.kt), `ChatScreen.rows()` folds runs of `role=="tool"` into `Row0.Steps` ("› N steps"). Unknown roles render as assistant bubbles: NEVER add new message roles.

## Protocol (SCRIPT_API 59; MIN_SCRIPT_API stays 56)
1. `role:"tool"` messages get an optional `tool` object; `text` stays byte-for-byte the same:
   `tool:{name, input:{…whitelisted…}, result?:{text, cut:bool, error:bool, lines:int}}`
   - input whitelist: command, description, file_path, notebook_path, path, pattern, glob, url, query, subagent_type, prompt, old_string, new_string, content, replace_all, edits. Caps: prompt 500; old_string/new_string/content 2000; others 500; edits max 5 items, old/new 1000 each.
   - Results: pass 1 also emits `{role:"tool_result", rid:tool_use_id, out, err:is_error}`; pass 2 joins by tool id and drops tool_result/helper ids BEFORE the 60-message window.
   - result.text only for Bash, Grep, Glob, Task/Agent (first 1000 chars, `cut` if truncated). Every other tool (Read, MCP, WebFetch…) gets only `error` and `lines` (privacy: file contents and MCP data never leave via chat).
   - Only the last 50 tool rows carry `tool`; older rows keep `text` only.
   - No clean Bash exit code in the transcript: show `error` as "failed".
2. ChatData top-level `todos`: `[{content≤200, status:pending|in_progress|completed, active≤200}]` or null, max 30; from the newest TodoWrite in the WHOLE file (`grep -F '"name":"TodoWrite"' "$f" | tail -n 1 | jq`). Task* tools (TaskCreate/TaskUpdate) are unverified: fold create (append subject) / update (status by taskId) only if seen.
3. New read-only action `chat-changes <session>` (stdin = PIN line): add to the stdin-reader list, the dispatch case, and `server/claude-launcher-api` KNOWN + session-arg case. Answer:
   `{session, dir, git:bool, branch, stat, files:[{path, added, removed, binary, hidden, patch, cut}], untracked:[names≤50], cut_total:bool}`
   - `t 20 git -C "$dir" -c core.fsmonitor= -c core.hooksPath=/dev/null diff HEAD --no-color --no-ext-diff --no-textconv` (`--numstat` first), `</dev/null`, no pager. No HEAD: diff against the empty tree. Not a repo: `{git:false}`.
   - Caps: 30 files; patch ≤ 20 KB/file; 200 KB total; over cap = stat only + `cut`.
   - Paths matching `(^|/)\.env|\.pem$|\.key$|id_[rd]sa|credentials|secret` -> `hidden:true`, no patch. Untracked: names only. Never writes.
   - Add to app `COALESCED` (read-only); never to the watch.

Compatibility: old app ignores new fields; new app on old server sees null `tool`/`todos` and falls back to Steps rows. Changes button gated on `CHANGES_MIN_SCRIPT_API = 59` (api/Queue.kt, like `CHAT_WATCH_MIN_SCRIPT_API`).

## Tasks
- T1 Server: claude-setup.sh (`chat_history_json`, `do_chat_changes`, dispatch, SCRIPT_API=59), claude-launcher-api, tests/test-api.sh, CLAUDE.md note.
- T2 App model: api/Models.kt (`ToolInfo`, `ToolResult`, `TodoItem`, `ChatChanges`, `ChangedFile`; `ChatMessage.tool`, `ChatData.todos`), api/LauncherApi.kt (`chatChanges()`, COALESCED), api/Queue.kt const, new ui/vm/ToolCards.kt (pure `toolSummary`, `lineDiff` LCS with plain -/+ fallback over 400 lines, `editHunks`, patch-line classifier) + tests.
- T3 App UI (after T2): ChatScreen.kt `rows()` renders items with `tool` as `ToolCard`; new ToolCard.kt (collapsed one line, expand = command+output / red-green diff "as Claude edited" / pattern, truncated note); new TodoSheet.kt (chip "3/7 tasks" -> checklist sheet).
- T4 Changes sheet (after T2): new ChangesSheet.kt, ui/vm/Chat.kt (`changes`, `loadChanges()`, cleared in `clearServerState`), ChatControlsSheet.kt "Changes" entry gated on 59.

## Risks
Payload growth (caps matter; measure a 1500-line transcript), jq time on 10 MB transcripts, unverified Task* shapes, secrets in Bash output (whitelist + cap; chat data never in widgets/push), git config executing commands (flags above), card diff = Edit input not current file.
