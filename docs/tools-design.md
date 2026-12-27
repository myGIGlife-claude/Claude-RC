# Files, search, briefing, live progress, preview (contract, SCRIPT_API 62)

One API bump for all five. Each app feature is hidden below `TOOLS_MIN_SCRIPT_API = 62`; `Updates.MIN_SCRIPT_API` stays.
New actions take no PIN line. Free text and paths travel as ONE JSON line on stdin, never in argv. All answers use
`api_ok` / `api_err`. Every action needs its arity/regex rule in `claude-launcher-api` and tests in `test-api.sh`.

## Files (`<project>` = a folder name directly under the projects folder, PROJECT_RE)
| action | stdin | data |
|---|---|---|
| `files-list <project>` | `{"path":"src"}` ("" = root) | `{path, entries:[{name,dir,size,mtime,secret}], cut}` folders first, max 1000 |
| `files-read <project>` | `{"path"}` | `{path,size,sha,text,binary,cut}` text max 512 KB; `sha` = sha256 of the whole file; binary: text "" |
| `files-write <project>` | `{"path","sha","text"}` | `{path,size,sha}` |
| `files-search <project>` | `{"q","kind":"name"\|"text"}` | `{hits:[{path,line,text}], cut}` max 200, literal match, 15 s cap |

- Paths are relative; resolve with `realpath` and refuse (`forbidden`) anything outside the project, including through links.
  `.git` is hidden and refused. Secret-looking files (reuse the rule `chat-changes` uses) are listed with `secret:true`
  but never read, written or searched.
- Write: existing regular text files only, max 512 KB, refused with `changed` if the file's sha is not the one sent;
  temp file in the same folder + rename, mode kept. A `cut` file can't be saved. No create, delete or rename.

## Search all chats
`chats-search` stdin `{"q"}` (2-200 chars) -> `{hits:[{session,general,title,role,ts,snippet}], cut}`. Literal, ignoring case,
only user/assistant text (no tool input or output), newest first, max 50, max 3 per conversation, 20 s cap.
Only conversations of current code sessions and general chats, so every hit can be opened. `general` = the chat id or null.

## Briefing
`briefing` and `briefing --seen`, `briefing-schedule <HH:MM|off> [tz]` as in `ultimate-design.md` section 2, plus
`briefing-schedule` with no arguments -> `{time, tz}` (null when off). The headline also counts waiting chats.
The daily push has kind `briefing`. Off until the owner picks a time. PR and build pushes are NOT part of this.

## Live progress
`progress-push [on|off]` -> `{on}`; off by default. When on, `claude-push` sends data messages with `kind:"progress"` and
`state` start (UserPromptSubmit), update (PostToolUse of TodoWrite only, at most one per 20 s per session, normal priority) or
end (Stop, always, whatever the finished switch says). Fields `done`, `total` (counts, strings), `started` (epoch). Never
prompt, todo or tool text. Hooks must return at once: the send runs detached. An app that doesn't know the kind must not be
sent it, so `progress-push on` is only ever called by an app that does.

## Web preview
`preview-ports` -> `{ports:[{port,process,project}]}`: TCP listeners on loopback or any address, owned by this user, whose process
runs in a folder under the projects folder. `preview-connect <port>`: re-checks that same rule, then carries raw bytes
between stdin/stdout and 127.0.0.1:<port> (or ::1). The runner `exec`s it like `chat-watch`; no `authorized_keys` change
(the key stays `restrict`). The app gives it its own SSH connection, never the shared pool's channels.
