#!/usr/bin/env bash
# End-to-end tests for claude-launcher-api + claude-setup.sh --api +
# claude-autostart.sh, using stub gh/claude/aws binaries and a private tmux
# server. Needs bash, jq, tmux, git.
#
#   server/tests/test-api.sh

# shellcheck disable=SC2319  # `$?` after [[ ]] is the point here
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SERVER="$(dirname "$HERE")"

WORK="$(mktemp -d)"
export HOME="$WORK/home" STUB_STATE="$WORK/stub" TMUX_TMPDIR="$WORK/tmux"
# CLAUDE_CONFIG_DIR must go: a worker that runs this suite has it pointing at its REAL login, and the stub `claude auth
# login` would overwrite the real credentials (that logged CodeWriter out three times).
unset XDG_CONFIG_HOME XDG_STATE_HOME XDG_CACHE_HOME TMUX ANTHROPIC_API_KEY GH_TOKEN GITHUB_TOKEN CLAUDE_CONFIG_DIR CLAUDE_CODE_OAUTH_TOKEN
mkdir -p "$HOME/bin" "$HOME/.local/bin" "$STUB_STATE" "$TMUX_TMPDIR"
# Stubs go where the real tools live, so the scripts' own PATH setup finds them.
cp "$HERE"/stubs/* "$HOME/.local/bin/"
cp "$SERVER/claude-autostart.sh" "$HOME/.local/bin/claude-autostart"
cp "$SERVER/claude-push" "$HOME/.local/bin/"
cp "$SERVER/claude-setup.sh" "$SERVER/claude-launcher-api" "$HOME/bin/"
chmod +x "$HOME/bin/"* "$HOME/.local/bin/"*
export PATH="$HOME/.local/bin:$PATH"
git config --global user.email test@example.com
git config --global user.name test
cleanup() { tmux kill-server 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

LIST="$HOME/.config/claude-setup/sessions.tsv"
pass=0 failn=0
check() { # check <name> <condition-exit-code>
  if [[ "$2" == 0 ]]; then pass=$((pass + 1)); printf '  ok   %s\n' "$1"
  else failn=$((failn + 1)); printf '  FAIL %s\n' "$1"; printf '       output: %s\n' "$OUT"; fi
}
# api "<SSH_ORIGINAL_COMMAND>" [stdin]
api() {
  OUT="$(SSH_ORIGINAL_COMMAND="$1" "$HOME/bin/claude-launcher-api" <<<"${2:-}")"
  RC=$?
}
jqt() { jq -e "$1" >/dev/null 2>&1 <<<"$OUT"; echo $?; }
jqa() { jq -e "$@" >/dev/null 2>&1 <<<"$OUT"; echo $?; }   # jqa [jq options] <filter>

# ---- Project files and chat search (SCRIPT_API 62). Runs with the rest, or alone: test-api.sh files ----
fj() { jq -nc "$@"; }                                          # fj [jq options] <filter>: a JSON line
ferr() { check "$1" "$(jqa --arg c "$2" '.ok == false and .error.code == $c')"; }   # ferr <name> <error code>
files_tests() {
  local bad F="$HOME/projects/ftest" X="$WORK/outside" p i s c sha text U=$'caf\xc3\xa9' CP="$HOME/.claude/projects" G=20260102-030405-abcd G2=20260102-030405-dcba
  echo "files + chats-search: runner"
  for bad in "files-list" "files-list a b" "files-list ../x" "files-list a/b" "files-list -x" "files-read" "files-read ftest README.md" "files-write ftest --force" \
    "files-write" "files-search ftest word" "files-search" "chats-search word" "chats-search --all" 'files-read ftest;id'; do
    api "$bad" '{"path":""}'; ferr "runner refuses '$bad'" forbidden
  done

  mkdir -p "$F/src/deep" "$F/.git" "$F/node_modules/m" "$F/build" "$F/secrets" "$X/dir"
  printf 'hello needle.* world\nsecond line\n' >"$F/README.md"
  printf 'needleXX no regex\n' >"$F/src/a.txt"; printf 'one\ntwo needle.* two\n' >"$F/src/deep/b.txt"
  for p in .git/config node_modules/m/i.js build/o.txt .env secrets/s.txt server.pem; do printf 'needle.* HIDDENWORD\n' >"$F/$p"; done
  printf 'needle.* OUTSIDEWORD\n' >"$X/out.txt"; cp "$X/out.txt" "$X/dir/in.txt"
  printf 'needle.*\0bin\n' >"$F/bin.dat"; printf 'latin \xe9 text\n' >"$F/latin.txt"
  ln -s "$X/out.txt" "$F/link-out"; ln -s "$X/dir" "$F/dir-out"; ln -s ../../../../outside/dir "$F/src/rel-out"; ln -s README.md "$F/link-in"; ln -s src "$F/dir-in"
  ln -s .git "$F/git-link"; ln -s .env "$F/env-link"; ln -s "$X" "$HOME/projects/plink"; ln -s nowhere "$F/broken"
  mkfifo "$F/pipe"

  echo "files-list"
  api "files-list ftest" '{"path":""}'
  check "the project folder: folders first, all fields" "$(jqt '.ok and .data.path == "" and .data.cut == false and (.data.entries | (map(.dir) | . == (sort | reverse)) and all(keys == ["dir","mtime","name","secret","size"]))
    and (.data.entries[] | select(.name == "README.md") | .dir == false and .size == 33 and .mtime > 1000000000 and .secret == false)')"
  check ".git isn't listed" "$(jqt '[.data.entries[] | select(.name == ".git")] == []')"
  check "secret-looking names are flagged" "$(jqt '[.data.entries[] | select(.secret) | .name] | sort == [".env","env-link","secrets","server.pem"]')"
  check "links out of the project show nothing about their target" "$(jqt '[.data.entries[] | select(.name == "link-out" or .name == "dir-out" or .name == "broken" or .name == "git-link")] | length == 4 and all(.dir == false and .size == 0)')"
  [[ "$OUT" != *outside* ]]; check "...not its path either" $?
  check "links inside the project look like their target" "$(jqt '(.data.entries[] | select(.name == "link-in") | .size == 33) and (.data.entries[] | select(.name == "dir-in") | .dir)')"
  api "files-list ftest" '{"path":"src"}'; check "a subfolder" "$(jqt '.ok and .data.path == "src" and ([.data.entries[].name] == ["deep","a.txt","rel-out"])')"
  api "files-list ftest" '{"path":"secrets"}'; check "files in a secret folder are flagged" "$(jqt '.ok and .data.entries[0].secret')"
  for p in ".." "../ftest" "src/.." "src/../.." "/" "/etc" "$F" ".git" "src/../.git" "git-link" "dir-out" "src/rel-out" "." "src//deep"; do
    api "files-list ftest" "$(fj --arg p "$p" '{path:$p}')"; ferr "files-list refuses '${p:0:30}'" forbidden
  done
  api "files-list ftest" '{"path":"README.md"}'; ferr "files-list of a file" invalid_name
  api "files-list nope-x" '{"path":""}'; ferr "files-list of no project" invalid_name
  api "files-list .." '{"path":""}'; ferr "files-list .." invalid_name
  api "files-list plink" '{"path":""}'; ferr "a project folder that is itself a link" forbidden
  for bad in '' 'x' '[]' '{}' '{"path":5}' '{"path":"a\u0000b"}'; do api "files-list ftest" "$bad"; ferr "bad input: '$bad'" bad_args; done
  mkdir "$F/many"; (cd "$F/many" && seq -f 'f%g' 1 1005 | xargs touch && mkdir zdir)
  api "files-list ftest" '{"path":"many"}'; check "1000 entries at most, folders kept" "$(jqt '.data.cut and (.data.entries | length) == 1000 and .data.entries[0].name == "zdir"')"
  rm -rf "$F/many"

  echo "files: odd names"
  mkdir "$F/odd"
  local -a odd=("-rf" "--help" "a b" $'new\nline' $'end\n' $' lead\ttab ' "q'\"\\\$(id)\`x" "*" "$U" "a=b")
  for p in "${odd[@]}"; do printf 'odd needle.*\n' >"$F/odd/$p"; done
  touch "$F/odd/"$'bad\xff'
  api "files-list ftest" '{"path":"odd"}'
  check "every odd name comes back exactly" "$(jqa --args '($ARGS.positional - [.data.entries[].name]) == [] and (.data.entries | length) == 11' "${odd[@]}")"
  sha="$(sha256sum <"$F/odd/a b" | cut -d' ' -f1)"; c=0
  for p in "${odd[@]}"; do
    api "files-read ftest" "$(fj --arg p "odd/$p" '{path:$p}')"; [[ "$(jqt '.ok and .data.text == "odd needle.*\n"')" == 0 ]] || c=1
    api "files-write ftest" "$(fj --arg p "odd/$p" --arg s "$sha" '{path:$p, sha:$s, text:"saved needle.*\n"}')"; [[ "$(jqt .ok)" == 0 && "$(cat "$F/odd/$p")" == "saved needle.*" ]] || c=1
  done
  check "...and can be read and saved" $c
  api "files-search ftest" '{"q":"saved needle.*","kind":"text"}'
  check "...and searched" "$(jqa --args '($ARGS.positional | map("odd/" + .)) - [.data.hits[].path] == [] and (.data.hits | length) == 10 and all(.data.hits[]; .line == 1)' "${odd[@]}")"
  rm -rf "$F/odd"

  echo "files-read"
  api "files-read ftest" '{"path":"README.md"}'
  check "path, size, sha and text" "$(jqa --arg s "$(sha256sum <"$F/README.md" | cut -d' ' -f1)" '.data == {path:"README.md", size:33, sha:$s, text:"hello needle.* world\nsecond line\n", binary:false, cut:false}')"
  api "files-read ftest" '{"path":"link-in"}'; check "a link inside the project can be read" "$(jqt '.ok and .data.size == 33')"
  api "files-read ftest" '{"path":"bin.dat"}'; check "a NUL makes it binary, without text" "$(jqt '.ok and .data.binary and .data.text == "" and .data.size == 13')"
  api "files-read ftest" '{"path":"latin.txt"}'; check "text that isn't UTF-8 counts as binary (it couldn't be saved back)" "$(jqt '.ok and .data.binary and .data.text == ""')"
  sha="$(sha256sum <"$X/out.txt" | cut -d' ' -f1)"
  for p in "../ftest/README.md" "src/../README.md" "/etc/hostname" "$F/README.md" "link-out" "dir-out/in.txt" "dir-in/rel-out/in.txt" "src/rel-out/in.txt" ".git/config" "git-link/config" \
    ".env" "env-link" "secrets/s.txt" "server.pem"; do
    api "files-read ftest" "$(fj --arg p "$p" '{path:$p}')"; ferr "files-read refuses '${p:0:30}'" forbidden
    [[ "$OUT" != *WORD* ]] || check "...without its text" 1
    api "files-write ftest" "$(fj --arg p "$p" --arg s "$sha" '{path:$p, sha:$s, text:"pwned"}')"; ferr "files-write refuses '${p:0:30}'" forbidden
  done
  ! grep -rq pwned "$F" "$X"; check "...and nothing was written" $?
  for p in pipe src broken missing.txt; do   # (opening the FIFO would hang right here)
    api "files-read ftest" "$(fj --arg p "$p" '{path:$p}')"; ferr "files-read of $p" invalid_name
    api "files-write ftest" "$(fj --arg p "$p" --arg s "$sha" '{path:$p, sha:$s, text:"x"}')"; ferr "files-write of $p" invalid_name
  done
  [[ ! -e "$F/missing.txt" ]]; check "files-write creates nothing" $?
  # 524287 bytes of ASCII, then two-byte characters: the 512 KB cut falls inside one.
  { head -c 524287 /dev/zero | tr '\0' a; printf '%s' "$U$U"; } >"$F/big.txt"; sed -i 's/caf//g' "$F/big.txt"
  sha="$(sha256sum <"$F/big.txt" | cut -d' ' -f1)"
  api "files-read ftest" '{"path":"big.txt"}'
  check "over 512 KB: cut at a whole character, size and sha of the whole file" "$(jqa --arg s "$sha" '.ok and .data.cut and .data.binary == false and .data.size == 524291 and .data.sha == $s and (.data.text | length == 524287 and endswith("a"))')"
  api "files-write ftest" "$(fj --arg s "$sha" '{path:"big.txt", sha:$s, text:"x"}')"; ferr "a cut file can't be saved" invalid_name

  echo "files-write"
  c=0; mkdir "$F/rt"
  printf 'no newline' >"$F/rt/1"; printf 'crlf\r\nline\r\n\r\n' >"$F/rt/2"; : >"$F/rt/3"; printf '\n\n\n' >"$F/rt/4"
  printf '\xef\xbb\xbfbom "q" \\ \x7f\x01\t\x1b[0m\n' >"$F/rt/5"
  { printf a; for ((i = 0; i < 40000; i++)); do printf '\xc3\xa9\xe2\x82\xac'; done; } >"$F/rt/6"   # 200 KB, characters across every 64 KB boundary
  cp -r "$F/rt" "$WORK/rt"
  for i in 1 2 3 4 5 6; do
    api "files-read ftest" "$(fj --arg p "rt/$i" '{path:$p}')"
    [[ "$(jqt '.ok and (.data.binary or .data.cut | not)')" == 0 ]] && jq -j .data.text <<<"$OUT" | cmp -s - "$F/rt/$i" || { c=1; echo "       read $i"; }
    text="$(jq -c '{path:.data.path, sha:.data.sha, text:.data.text}' <<<"$OUT")"
    api "files-write ftest" "$text"
    [[ "$(jqa --argjson o "$(jq -c '{path, sha}' <<<"$text")" '.ok and (.data | {path, sha}) == $o and (.data | keys) == ["path","sha","size"]')" == 0 ]] && cmp -s "$WORK/rt/$i" "$F/rt/$i" || { c=1; echo "       write $i"; }
  done
  check "text goes out and back byte for byte" $c
  chmod 750 "$F/README.md"; sha="$(sha256sum <"$F/README.md" | cut -d' ' -f1)"
  api "files-write ftest" "$(fj --arg s "$sha" '{path:"README.md", sha:$s, text:"new\r\ntext"}')"
  check "saved: new size and sha" "$(jqa --arg s "$(printf 'new\r\ntext' | sha256sum | cut -d' ' -f1)" '.data == {path:"README.md", size:9, sha:$s}')"
  [[ "$(stat -c %a "$F/README.md")" == 750 ]] && printf 'new\r\ntext' | cmp -s - "$F/README.md"; check "...the file has it, mode kept" $?
  api "files-write ftest" "$(fj --arg s "$sha" '{path:"README.md", sha:$s, text:"late"}')"; ferr "an old sha is refused" changed
  printf 'new\r\ntext' | cmp -s - "$F/README.md"; check "...and the file is untouched" $?
  sha="$(sha256sum <"$F/README.md" | cut -d' ' -f1)"
  for p in link-in dir-in/a.txt; do
    api "files-write ftest" "$(fj --arg p "$p" --arg s "$(sha256sum <"$F/$p" | cut -d' ' -f1)" '{path:$p, sha:$s, text:"via link"}')"; ferr "never through a link, even inside: $p" forbidden
  done
  [[ -L "$F/link-in" && -L "$F/dir-in" ]] && ! grep -rq "via link" "$F"; check "...links and targets untouched" $?
  api "files-write ftest" "$(fj --arg s "$(sha256sum <"$F/bin.dat" | cut -d' ' -f1)" '{path:"bin.dat", sha:$s, text:"x"}')"; ferr "a binary file can't be saved" invalid_name
  api "files-write ftest" "$(fj --arg s "$sha" '{path:"README.md", sha:$s, text:"a\u0000b"}')"; ferr "no NUL in the text" bad_args
  api "files-write ftest" "$(fj --arg s "$sha" '{path:"README.md", sha:$s, text:("x" * 524289)}')"; ferr "text over 512 KB" invalid_name
  api "files-write ftest" "$(fj --arg s "$sha" '{path:"README.md", sha:$s, text:("\u0001" * 524288)}')"; check "exactly 512 KB fits, even when all of it is escaped" "$(jqt '.ok and .data.size == 524288')"
  api "files-write ftest" '{"path":"README.md","sha":"x","text":"x"}'; ferr "a malformed sha" bad_args
  api "files-write ftest" "$(fj --arg s "$sha" '{path:"README.md", sha:$s}')"; ferr "no text" bad_args
  chmod 555 "$F/rt"
  if [[ ! -w "$F/rt" ]]; then
    api "files-write ftest" "$(fj --arg s "$(sha256sum <"$F/rt/1" | cut -d' ' -f1)" '{path:"rt/1", sha:$s, text:"x"}')"; ferr "a folder the server can't write in" forbidden
  fi
  chmod 755 "$F/rt"; chmod 444 "$F/rt/1"
  if [[ ! -w "$F/rt/1" ]]; then
    api "files-write ftest" "$(fj --arg s "$(sha256sum <"$F/rt/1" | cut -d' ' -f1)" '{path:"rt/1", sha:$s, text:"x"}')"; ferr "a read-only file" forbidden
  fi
  [[ -z "$(find "$F" -name '.clauderc-save*')" ]]; check "no temp file is left behind" $?
  rm -rf "$F/rt" "$F/big.txt"

  echo "files-search"
  printf 'hello needle.* world\n%s\n' "$U" >"$F/README.md"; { head -c 400 /dev/zero | tr '\0' x; printf ' needle.* tail\n'; } >"$F/src/long.txt"
  api "files-search ftest" '{"q":"needle.*","kind":"text"}'
  check "literal text, with line numbers" "$(jqt '.ok and .data.cut == false and ([.data.hits[] | [.path, .line]] == [["README.md",1],["src/deep/b.txt",2],["src/long.txt",1]]) and .data.hits[1].text == "two needle.* two"')"
  check "...a long line is cut around the match" "$(jqt '.data.hits[2].text | contains("needle.*") and length < 230')"
  [[ "$OUT" != *WORD* ]]; check "...nothing from .git, node_modules, build, secret, binary or linked files" $?
  api "files-search ftest" "$(fj --arg q "$U" '{q:$q, kind:"text"}')"; check "non-ASCII text" "$(jqt '[.data.hits[] | [.path, .line]] == [["README.md",2]]')"
  api "files-search ftest" '{"q":"-e","kind":"text"}'; check "a search that looks like an option" "$(jqt '.ok and .data.hits == []')"
  api "files-search ftest" '{"q":".txt","kind":"name"}'; check "names" "$(jqt '.ok and ([.data.hits[] | [.path, .line, .text]] == [["latin.txt",0,""],["src/a.txt",0,""],["src/deep/b.txt",0,""],["src/long.txt",0,""]])')"
  for p in .env server.pem s.txt config link-out pipe '*'; do
    api "files-search ftest" "$(fj --arg p "$p" '{q:$p, kind:"name"}')"; check "no name hit for '$p'" "$(jqt '.ok and .data.hits == []')"
  done
  seq -f 'capword %g' 1 300 >"$F/src/many.txt"
  api "files-search ftest" '{"q":"capword","kind":"text"}'; check "200 hits at most" "$(jqt '.data.cut and (.data.hits | length) == 200')"
  mkdir "$F/nm"; (cd "$F/nm" && seq -f 'capname%g' 1 201 | xargs touch)
  api "files-search ftest" '{"q":"capname","kind":"name"}'; check "...for names too" "$(jqt '.data.cut and (.data.hits | length) == 200')"
  for bad in '{"q":"","kind":"text"}' '{"q":"a\nb","kind":"text"}' '{"q":"a"}' '{"q":"a","kind":"x"}' "$(fj '{q:("x" * 201), kind:"text"}')"; do api "files-search ftest" "$bad"; ferr "bad search: ${bad:0:30}" bad_args; done

  echo "chats-search"
  mkdir -p "$WORK/cs/one" "$WORK/cs/old" "$HOME/Chat/$G" "$HOME/Chat/$G2"
  for s in one old; do mkdir -p "$CP/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$WORK/cs/$s")"; done
  for s in $G $G2; do mkdir -p "$CP/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$HOME/Chat/$s")"; done
  tmux new-session -d -s csone -x 200 -y 40 -c "$WORK/cs/one" "cat # claude"; sleep 0.5
  um() { jq -nc --arg t "$1" --arg ts "$2" --argjson x "${3:-{\}}" '{type:"user", uuid:"u", timestamp:$ts, message:{role:"user", content:$t}} + $x'; }
  { um "Where is the Zebra(1) \"quoted\" part? $U" 2026-10-01T10:00:00Z
    jq -nc '{type:"assistant", timestamp:"2026-10-01T10:00:01Z", message:{role:"assistant", content:[{type:"thinking", thinking:"zebra(1) THINKWORD"}, {type:"text", text:(("é " * 100) + "the zebra(1) is here\nnext")},
      {type:"tool_use", id:"t", name:"Bash", input:{command:"echo zebra(1) TOOLINWORD"}}]}}'
    jq -nc '{type:"user", timestamp:"2026-10-01T10:00:02Z", toolUseResult:{stdout:"zebra(1) TOOLOUTWORD"}, message:{role:"user", content:[{type:"tool_result", tool_use_id:"t", content:"zebra(1) TOOLOUTWORD"}]}}'
    um "<bash-stdout>zebra(1) TOOLOUTWORD</bash-stdout><bash-stderr></bash-stderr>" 2026-10-01T10:00:03Z
    um "zebra(1) SIDEWORD" 2026-10-01T10:00:04Z '{"isSidechain":true}'
    um "zebra(1) SUMMARYWORD" 2026-10-01T10:00:04Z '{"isCompactSummary":true}'
    um "zebra(1) METAWORD" 2026-10-01T10:00:04Z '{"isMeta":true}'
    echo '{"broken zebra(1)'
    jq -nc '{type:"attachment", timestamp:"2026-10-01T10:00:05Z", attachment:{type:"queued_command", prompt:"queued ZEBRA(1)"}}'
    for i in 1 2 3 4 5; do um "manyhits $i" "2026-10-01T11:00:0${i}Z"; done
  } >"$CP/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$WORK/cs/one")/aaaaaaaa-0000-0000-0000-000000000001.jsonl"
  um "zebra(1) STOPPEDWORD" 2026-10-01T12:00:00Z >"$CP/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$WORK/cs/old")/aaaaaaaa-0000-0000-0000-000000000002.jsonl"
  um "general zebra(1) chat" 2026-10-01T09:00:00Z >"$CP/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$HOME/Chat/$G")/aaaaaaaa-0000-0000-0000-000000000003.jsonl"
  { um "manyhits general" 2026-10-01T13:00:00Z; um "$U latte" 2026-10-01T13:00:01Z; } >"$CP/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$HOME/Chat/$G2")/aaaaaaaa-0000-0000-0000-000000000004.jsonl"
  api "chats-search" '{"q":"zebra(1)"}'
  check "code and general chats, newest first, any case, literal" "$(jqa --arg g "$G" '.ok and .data.cut == false and ([.data.hits[] | [.session, .general, .role]] == [["csone",null,"user"],["csone",null,"assistant"],["csone",null,"user"],["",$g,"user"]])')"
  check "...with title, time and a short snippet around the match" "$(jqt '(.data.hits[3] | .title == "general zebra(1) chat" and .ts == "2026-10-01T09:00:00Z") and .data.hits[0].title == "csone" and (.data.hits[1].snippet | length < 230 and contains("the zebra(1) is here next") and startswith("…"))')"
  [[ "$OUT" != *WORD* ]]; check "...never tool input or output, thinking, subagents, notes, summaries or chats that aren't open" $?
  api "chats-search" '{"q":"zebra.1."}'; check "a pattern isn't a pattern here" "$(jqt '.ok and .data.hits == []')"
  api "chats-search" '{"q":"(1) \"quoted\""}'; check "quotes in a search" "$(jqt '.data.hits | length == 1')"
  api "chats-search" "$(fj --arg q $'CAF\xc3\x89' '{q:$q}')"; check "any case beyond ASCII too" "$(jqt '.data.hits | length == 2')"
  api "chats-search" '{"q":"manyhits"}'; check "3 per conversation, the newest, then cut" "$(jqt '.data.cut and ([.data.hits[].snippet] == ["manyhits general","manyhits 5","manyhits 4","manyhits 3"])')"
  for ((i = 0; i < 20; i++)); do
    p="20260103-0000$(printf %02d $i)-aaaa"; mkdir -p "$HOME/Chat/$p" "$CP/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$HOME/Chat/$p")"
    for c in 1 2 3; do um "capchat $c" "2026-10-02T10:$(printf %02d $i):0${c}Z"; done >"$CP/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$HOME/Chat/$p")/aaaaaaaa-0000-0000-0000-000000000005.jsonl"
  done
  api "chats-search" '{"q":"capchat"}'; check "50 hits at most" "$(jqt '.data.cut and (.data.hits | length) == 50 and .data.hits[0].ts == "2026-10-02T10:19:03Z"')"
  text="$(jq -c '[.data.hits[]]' <<<"$OUT")"; api "chats-search" '{"q":"zebra(1)"}'; text="$(jq -c --argjson a "$text" '$a + .data.hits' <<<"$OUT")"
  api "sessions"; c="$(jq -c '[.data.sessions[].name]' <<<"$OUT")"; api "general-list"
  check "every hit's session or general chat exists" "$(jqa --argjson h "$text" --argjson s "$c" '[.data.chats[].id] as $g | ($h | length) == 54 and all($h[]; if .general then (.general | IN($g[])) else (.session | IN($s[])) end)')"
  for bad in '{"q":"a"}' '{}' "$(fj '{q:("x" * 201)}')" '{"q":"ab\ncd"}'; do api "chats-search" "$bad"; ferr "bad search: ${bad:0:30}" bad_args; done
  ! grep -rqE 'README|needle|zebra|capchat' "$HOME/.local/state/claude-launcher/"; check "no path, search or text in the logs" $?
  tmux kill-session -t =csone 2>/dev/null
  rm -rf "$F" "$X" "$HOME/projects/plink" "$WORK/cs" "$WORK/rt" "$HOME/Chat/$G" "$HOME/Chat/$G2" "$HOME"/Chat/20260103-0000??-aaaa
}
if [[ "${1:-}" == files ]]; then
  files_tests
  echo; echo "$pass passed, $failn failed"
  ((failn == 0)); exit
fi

# ---- Save and restart (SCRIPT_API 63). Runs with the rest, or alone: test-api.sh restart ----
restart_all_tests() {
  local x i d sid st bad P="$HOME/.claude/projects" touched=0
  echo "save and restart"
  for bad in "restart-all-start x" "restart-all-start --force" "restart-all-status x"; do api "$bad"; ferr "runner refuses '$bad'" forbidden; done
  tmux kill-server 2>/dev/null; sleep 0.5; rm -rf "$HOME/.config/claude-launcher/restart-all"
  api "restart-all-status"; check "no job yet: not running, no chats" "$(jqt '.ok and .data.running == false and .data.sessions == []')"
  api "restart-all-start"; ferr "no Code chat running" invalid_name
  [[ -f "$STUB_STATE/rc_enabled" ]] || { touch "$STUB_STATE/rc_enabled"; touched=1; }
  touch "$STUB_STATE/show_box" "$STUB_STATE/ask_ra5"; mkdir -p "$HOME/.config/claude-launcher" "$HOME/.config/claude-setup"; touch "$HOME/.config/claude-setup/remote-control-confirmed"   # no 15 s wait for that question
  ratr() { echo "$P/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$HOME/projects/$1")/${1#ra}1111111-2222-3333-4444-555555555555.jsonl"; }
  rasay() { jq -nc --arg t "$2" '{type:"assistant",uuid:"r",message:{role:"assistant",stop_reason:"end_turn",content:[{type:"text",text:$t}]}}' >>"$(ratr "$1")"; }
  rast() { jq -r --arg s "$1" '.data.sessions[] | select(.session == $s) | .state' <<<"$OUT"; }
  # ra1 ready, ra2 go on, ra3 asked a question, ra4 stays busy, ra5 never used and asks something once restarted, ra6 question on screen, ra7 ends without the line
  for i in 1 2 3 4 5 6 7; do
    x="ra$i"; d="$HOME/projects/$x"; mkdir -p "$d" "$(dirname "$(ratr $x)")"; st=""
    [[ $i == 4 ]] && st="esc to interrupt"; [[ $i == 6 ]] && st="Enter to confirm"
    tmux new-session -d -s "$x" -x 200 -y 40 -c "$d" "bash -c 'echo $st; cat; : claude'"
    [[ $i == 5 ]] || echo '{"type":"user","uuid":"u","message":{"role":"user","content":"hi"}}' >"$(ratr $x)"
  done
  rasay ra1 "Earlier text. RESTART: continue"; rasay ra3 "QUESTION: blue or green?"
  sleep 0.6
  export CLAUDERC_RESTART_WAIT=22 CLAUDERC_RESTART_POLL=1 CLAUDERC_RESTART_RESUME=15
  api "restart-all-start"
  check "start: running, every Code chat listed" "$(jqt '.ok and .data.running and (.data.sessions | map(.session) | sort) == ["ra1","ra2","ra3","ra4","ra5","ra6","ra7"] and .data.deadline > .data.started')"
  api "restart-all-start"; ferr "a second start while it runs" busy
  for ((i = 0; i < 40; i++)); do api "restart-all-status"; [[ "$(rast ra7)" == saving ]] && break; sleep 0.5; done
  check "the phone sees it at work" "$(jqt '.ok and .data.running and .data.finished == 0')"
  tmux capture-pane -p -J -t "=ra1:" | grep -q 'cLaudeRC restart\] This session restarts'; check "a chat gets the message" $?
  ! tmux capture-pane -p -J -t "=ra3:" | grep -q 'cLaudeRC restart' && ! tmux capture-pane -p -J -t "=ra6:" | grep -q 'cLaudeRC restart'; check "nothing is typed into a chat that waits for the owner" $?
  [[ "$(rast ra1)" == saving ]]; check "the line in an older reply doesn't count" $?
  rasay ra1 $'Saved.\n\nRESTART: ready'; rasay ra2 $'Saved.\n\n**RESTART: continue**'; rasay ra4 "RESTART: ready"; rasay ra7 "Saved everything."
  for ((i = 0; i < 90; i++)); do api "restart-all-status"; [[ "$(jqt '.data.running == false')" == 0 ]] && break; sleep 1; done
  check "it ends by itself" "$(jqt '.ok and .data.running == false and .data.finished >= .data.started')"
  check "each chat's end" "$(jqt '[.data.sessions[] | {key:.session, value:.state}] | from_entries == {ra1:"restarted", ra2:"resumed", ra3:"question", ra4:"late", ra5:"answer", ra6:"question", ra7:"late"}')"
  for x in ra1 ra2; do
    sid="$(basename "$(ratr $x)" .jsonl)"
    tmux list-panes -t "=$x" -F '#{pane_start_command}' | grep -q -- "--resume $sid"; check "$x reopened its own conversation" $?
  done
  tmux capture-pane -p -J -t "=ra2:" | grep -q 'The restart is done'; check "the one with work left is told to go on" $?
  ! tmux capture-pane -p -J -t "=ra1:" | grep -q 'The restart is done'; check "...the finished one is not" $?
  for x in ra3 ra4 ra6 ra7; do tmux list-panes -t "=$x" -F '#{pane_start_command}' | grep -q 'cat; : claude' || break; done; check "chats left alone still run as they were" $?
  [[ "$(stat -c %a "$HOME/.config/claude-launcher/restart-all/status.json")" == 600 ]]; check "its file is private" $?
  api "restart-all-start"; check "the lock is free again (restarted chats don't hold it)" "$(jqt '.ok and .data.running')"
  pkill -f -- "$HOME/bin/claude-setup.sh --restart-all-worker"; sleep 1.5
  api "restart-all-status"; check "a job that was killed is not shown as running" "$(jqt '.ok and .data.running == false and .data.finished == 0')"
  unset CLAUDERC_RESTART_WAIT CLAUDERC_RESTART_POLL CLAUDERC_RESTART_RESUME
  for i in 1 2 3 4 5 6 7; do tmux kill-session -t "=ra$i" 2>/dev/null; rm -rf "$HOME/projects/ra$i" "$(dirname "$(ratr ra$i)")"; done
  rm -f "$STUB_STATE/show_box" "$STUB_STATE/ask_ra5"; ((touched)) && rm -f "$STUB_STATE/rc_enabled"
  rm -rf "$HOME/.config/claude-launcher/restart-all"
}
if [[ "${1:-}" == restart ]]; then
  restart_all_tests
  echo; echo "$pass passed, $failn failed"
  ((failn == 0)); exit
fi

echo "runner allowlist"
for bad in "" "bash" "status; bash" 'status $(id)' "status && id" "rm -rf /" "start ../etc" \
  "start a b" "repos --all" "open not-a-repo" "open a/b --evil" "new x --owner" \
  "new x --visibility secret" "tail x --lines 9999" "status extra" "new -x" "login-github token" \
  "open a/b/c" "$(printf 'x%.0s' {1..500})" "start --dangerously-skip-permissions" "start -x" \
  "open owner/-x" "open -o/x" "new x --owner --start" "tail -x" "clone-status nope" \
  "login-gitlab glpat-x" "login-docker docker.io" "self-update" "self-update main" \
  "self-update 0123456789abcdef0123456789abcdef0123456" "self-update ../../etc" "install-cli" \
  "install-cli glab extra" "install-cli rm" "login-token" "login-token evil" "login-token vercel x" \
  "skills-update" "skills-update demo" "skills-update demo/x extra" "skills-update a/b/c" "skills-update demo/x;id" "skills-update demo/x --force" \
  "migrate-plan x" "migrate-keygen x" "migrate-authorize x" "migrate-authorize --force" "migrate-send x" "migrate-send 1.2.3.4" \
  "migrate-passphrase x" "migrate-status x" "migrate-status --all" "migrate-restore" "migrate-restore ../../etc/passwd" \
  "migrate-restore incoming-1.gpg" "migrate-restore incoming-20260101-010101.gpgx" "migrate-restore incoming-20260101-010101.gpg extra" \
  "migrate-restore incoming-20260101-010101.gpg pass" "migrate-restore -incoming-20260101-010101.gpg" "migrate-restore incoming-20260101-010101.gpg;id" \
  "migrate-restore /etc/passwd" \
  "migrate-sudo-check x" "migrate-sudo-check --password" "migrate-reboot x" "migrate-reboot now" "migrate-create-user" "migrate-create-user Bad" \
  "migrate-create-user 1abc" "migrate-create-user -x" "migrate-create-user a b" "migrate-create-user ab;id" "migrate-create-user ab/cd" \
  "migrate-create-user ab pw-ok" "migrate-create-user $(printf 'a%.0s' {1..40})" "migrate-verify a b" "migrate-clone" "migrate-clone ../x" "migrate-clone a b" "migrate-verify ../x" "migrate-verify .hidden" \
  "migrate-verify a/b" "migrate-verify $(printf 'a%.0s' {1..120})" "migrate-signout-old" "migrate-signout-old bogus" "migrate-signout-old claude claude" \
  "migrate-signout-old claude workers github autostart claude" "migrate-signout-old claude --all" "migrate-signout-old ../claude" "migrate-signout-old claude;id" \
  "migrate-signout-old all"; do
  api "$bad"
  check "forbidden: '${bad:0:30}'" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
[[ -s "$HOME/.local/state/claude-launcher/api.log" ]]; check "audit log written" $?
api "ghp_SECRETTOKENVALUE123456"
grep -q SECRETTOKEN "$HOME/.local/state/claude-launcher/api.log"; [[ $? -ne 0 ]]; check "unknown first word not logged" $?

echo "web preview (SCRIPT_API 62)"
for bad in "preview-ports x" "preview-connect" "preview-connect 80" "preview-connect 1023" "preview-connect 65536" "preview-connect 99999" \
  "preview-connect 05173" "preview-connect abc" "preview-connect -3000" "preview-connect 3000 4000" "preview-connect 3000;id" "preview-connect localhost:3000"; do
  api "$bad"; check "forbidden: '$bad'" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
OUT="$("$HOME/bin/claude-setup.sh" --api preview-connect 80 </dev/null 2>/dev/null)"
check "the server script refuses a low port itself too" "$(jqt '.error.code=="bad_args"')"
# A listener on a free port. echo = read to EOF, then send it all back; early = answer and close; hold = stay silent.
cat >"$WORK/listen.py" <<'PY'
import os, socket, sys, threading
address, mode, port_file = sys.argv[1:]
s = socket.socket(socket.AF_INET6 if ":" in address else socket.AF_INET)
s.bind((address, 0))
s.listen(20)
with open(port_file + ".tmp", "w") as f:
    f.write(str(s.getsockname()[1]))
os.rename(port_file + ".tmp", port_file)

def serve(c):
    data = []
    if mode == "early":
        c.sendall(b"bye\0")
    else:
        while True:
            block = c.recv(65536)
            if not block:
                break
            data.append(block)
    if mode == "echo":
        c.sendall(b"".join(data))
    c.close()

while True:
    threading.Thread(target=serve, args=(s.accept()[0],), daemon=True).start()
PY
PVPIDS=()
pvlisten() { # pvlisten <folder> <address> <mode>; sets PORT
  rm -f "$WORK/pvport"
  ( cd "$1" && exec python3 "$WORK/listen.py" "$2" "$3" "$WORK/pvport" ) >/dev/null 2>&1 &
  PVPIDS+=("$!")
  for _ in {1..200}; do [[ -s "$WORK/pvport" ]] && break; sleep 0.1; done
  PORT="$(cat "$WORK/pvport" 2>/dev/null)"
}
pvconnect() { SSH_ORIGINAL_COMMAND="preview-connect $1" timeout 30 "$HOME/bin/claude-launcher-api"; }
mkdir -p "$HOME/projects/pv-app/web" "$WORK/pv-outside" "$HOME/projects-other"
ln -s "$WORK/pv-outside" "$HOME/projects/pv-link"
pvlisten "$HOME/projects/pv-app/web" 127.0.0.1 echo; PVE=$PORT
pvlisten "$HOME/projects/pv-app" 0.0.0.0 early; PVY=$PORT
pvlisten "$HOME/projects/pv-app" 127.0.0.1 hold; PVH=$PORT
pvlisten "$WORK/pv-outside" 127.0.0.1 echo; PVO=$PORT
pvlisten "$HOME/projects/pv-link" 127.0.0.1 echo; PVL=$PORT
pvlisten "$HOME/projects-other" 127.0.0.1 echo; PVN=$PORT
pvlisten "$HOME/projects" 127.0.0.1 echo; PVR=$PORT
api "preview-ports"
check "preview-ports lists a project's listener with its process and project" "$(jqa --argjson p "$PVE" '.ok and any(.data.ports[]; .port==$p and .project=="pv-app" and (.process|startswith("python")))')"
check "...and one on any address" "$(jqa --argjson p "$PVY" 'any(.data.ports[]; .port==$p)')"
check "...not one from outside, through a link, in a sibling folder or in the projects folder itself" \
  "$(jqa --argjson b "[$PVO,$PVL,$PVN,$PVR]" '.ok and all(.data.ports[]; .port as $x | $b | index($x) == null)')"
for p in "$PVO" "$PVL" "$PVN" "$PVR"; do
  OUT="$(printf 'GET / HTTP/1.1\r\n\r\n' | pvconnect "$p")"
  check "preview-connect refuses a listener outside a project" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
{ printf 'a\0b\r\n\377\0'; head -c 5000000 /dev/urandom; printf '\0'; } >"$WORK/pv.in"
pvconnect "$PVE" <"$WORK/pv.in" >"$WORK/pv.out"; OUT="$(stat -c %s "$WORK/pv.out")"
cmp -s "$WORK/pv.in" "$WORK/pv.out"; check "5 MB with NUL bytes comes back intact after a half-close" $?
pvconnect "$PVE" <"$WORK/pv.in" | { sleep 2; cat; } >"$WORK/pv.out"; OUT="$(stat -c %s "$WORK/pv.out")"
cmp -s "$WORK/pv.in" "$WORK/pv.out"; check "...and to a slow reader" $?
# fd 8: a client that never closes its side; fd 7: its reading end, closed below to make it go away without a word.
mkfifo "$WORK/pv.fifo" "$WORK/pv.fifo2"; exec 8<>"$WORK/pv.fifo" 7<>"$WORK/pv.fifo2"
pvconnect "$PVY" <&8 >"$WORK/pv.out" 7>&-; PVRC=$?; OUT="exit $PVRC, $(od -An -tx1 "$WORK/pv.out")"
[[ $PVRC -eq 0 && "$(od -An -tx1 "$WORK/pv.out" | tr -d ' \n')" == 62796500 ]]; check "it ends when the dev server closes, with the client still open" $?
pvpumps() { grep -lsxz -- "$HOME/project[s]" /proc/[0-9]*/cmdline; }   # an argument that is the projects folder ([s]: not this grep)
pvconnect "$PVH" <&8 >"$WORK/pv.fifo2" 7>&- 8>&- &
for _ in {1..80}; do [[ -n "$(pvpumps)" ]] && break; sleep 0.2; done
sleep 1; OUT="$(pvpumps)"; [[ -n "$OUT" ]]; check "a silent connection stays up" $?
exec 7>&-
for _ in {1..40}; do [[ -z "$(pvpumps)" ]] && break; sleep 0.2; done
OUT="$(pvpumps)"; [[ -z "$OUT" ]]; check "no process is left once the client has gone" $?
exec 8>&-
if python3 -c 'import socket; socket.socket(socket.AF_INET6).bind(("::1", 0))' 2>/dev/null; then
  pvlisten "$HOME/projects/pv-app" ::1 echo
  OUT="$(printf 'six' | pvconnect "$PORT")"; [[ "$OUT" == six ]]; check "a listener on ::1 only works" $?
fi
kill "${PVPIDS[@]}" 2>/dev/null; wait "${PVPIDS[@]}" 2>/dev/null
OUT="$(pvconnect "$PVE" </dev/null)"; check "a stopped dev server is refused" "$(jqt '.error.code=="forbidden"')"
rm -rf "$HOME/projects" "$HOME/projects-other"   # (still the test's own empty home)

echo "status"
api "status"
check "status not logged in" "$(jqt '.ok and .data.claude.logged_in==false and .data.github.logged_in==false and .data.aws.logged_in==false')"
[[ -f "$HOME/.config/claude-launcher/config" ]]; check "config created on first run" $?
check "status has services, none logged in" "$(jqt '.data.services.gitlab.installed and (.data.services.gitlab.logged_in|not) and (.data.services.docker.logged_in|not) and (.data.services.cloudflare.logged_in|not)')"

echo "service logins"
api "login-gitlab" "glpat-bad-token-000000000"
check "gitlab bad token rejected" "$(jqt '.ok==false and .error.code=="not_logged_in"')"
api "login-gitlab" "short"
check "gitlab malformed token" "$(jqt '.error.code=="invalid_name"')"
api "login-gitlab" "glpat-good-token-00000000"
check "gitlab login ok" "$(jqt '.ok and .data.user=="demo-gl"')"
api "login-docker" $'ghcr.io\ndemo\nbad-password'
check "docker bad password rejected" "$(jqt '.ok==false and .error.code=="not_logged_in"')"
api "login-docker" $'ghcr.io\n-rf\ngood-password'
check "docker username can't start with -" "$(jqt '.error.code=="invalid_name"')"
api "login-docker" $'-registry\ndemo\ngood-password'
check "docker registry can't start with -" "$(jqt '.error.code=="invalid_name"')"
api "login-gitlab" $'glpat-good-token-00000000\n--hostname=evil'
check "gitlab host can't start with -" "$(jqt '.error.code=="invalid_name"')"
api "login-docker" $'ghcr.io\ndemo\ngood-password'
check "docker login ok" "$(jqt '.ok and .data.registry=="ghcr.io"')"
api "status"
check "status shows gitlab + docker" "$(jqt '.data.services.gitlab.detail=="demo-gl" and .data.services.docker.detail=="ghcr.io"')"

echo "github login"
api "login-github" "not-a-token!"
check "bad token rejected" "$(jqt '.error.code=="invalid_name"')"
api "login-github" "ghp_aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
check "github login ok" "$(jqt '.ok and .data.user=="demo-user"')"
echo "repo, workflow" >"$STUB_STATE/gh_scopes"
api "login-github" "ghp_aaaaaaaaaaaaaaaaaaaaaaaaaaaa"
check "missing scopes reported" "$(jqt '.error.code=="missing_scopes" and .error.missing==["read:org"]')"
rm "$STUB_STATE/gh_scopes"
grep -q ghp_ "$HOME/.local/state/claude-launcher/api.log"; [[ $? -ne 0 ]]; check "token not in audit log" $?

echo "owners / repos"
touch "$STUB_STATE/fail_list"
api "repos --refresh"
check "gh failure is an error, not an empty list" "$(jqt '.ok==false and .error.code=="internal"')"
rm "$STUB_STATE/fail_list"
api "owners"
check "owners" "$(jqt '.ok and .data.user=="demo-user" and .data.orgs[0].login=="example-org"')"
api "repos --refresh"
check "repos newest first + fields" "$(jqt '.ok and .data.repos[0].full_name=="example-org/org-app" and .data.repos[0].owner_type=="Organization" and .data.repos[0].private==false and .data.repos[1].private==true and .data.repos[0].local==false')"
check "repos marks archived ones (phone asks for them)" "$(jqt '[.data.repos[] | select(.archived)] | map(.name) == ["old-app"]')"

echo "new (first start answers the one-time Remote Control prompt)"
api "new bad/name --owner demo-user"
check "new invalid name forbidden" "$(jqt '.error.code=="forbidden"')"
api "new demo-app2 --owner demo-user --visibility private --start"
check "new ok + started" "$(jqt '.ok and .data.session=="demo-app2" and .data.url=="https://github.com/demo-user/demo-app2"')"
[[ -f "$HOME/projects/demo-app2/README.md" ]]; check "repo created with README and cloned" $?
tmux has-session -t "=demo-app2" 2>/dev/null; check "tmux session exists" $?
[[ -f "$STUB_STATE/rc_enabled" && -f "$HOME/.config/claude-setup/remote-control-confirmed" ]]; check "Enable Remote Control answered y" $?
jq -e --arg d "$HOME/projects/demo-app2" '.projects[$d].hasTrustDialogAccepted' "$HOME/.claude.json" >/dev/null; check "folder pre-trusted" $?
grep -q "^demo-app2	$HOME/projects/demo-app2$" "$LIST"; rc=$?
[[ $rc -eq 0 ]] || { echo "DEBUG list:"; cat "$LIST" 2>&1; echo "DEBUG panes:"; tmux list-panes -a -F '#{session_name}@@#{pane_current_path}@@#{pane_start_command}@@#{pane_current_command}' 2>&1; echo "DEBUG tmux: $(tmux -V)"; }
check "claude-autostart list updated" $rc
api "new demo-app2 --owner demo-user --visibility private"
check "new again -> repo_exists" "$(jqt '.error.code=="repo_exists"')"
api "new my.dotted --owner example-org --visibility public --start"
check "dotted name -> dashed session" "$(jqt '.ok and .data.session=="my-dotted"')"

echo "sessions / tail / start / stop"
# A session whose name differs from its folder: Stop/Tail by session name.
tmux new-session -d -s work -c "$HOME/projects/demo-app2" "claude --remote-control demo-app2x; exec bash"
api "tail work"
check "tail by session name" "$(jqt '.ok and .data.session=="work"')"
api "stop work"
check "stop by session name" "$(jqt '.ok and .data.session=="work" and .data.stopped')"
tmux has-session -t "=demo-app2" 2>/dev/null; check "the other session was left alone" $?
api "sessions"
check "sessions lists them" "$(jqt '.ok and ([.data.sessions[].name] | index("demo-app2") != null and index("my-dotted") != null) and (.data.sessions[] | select(.name=="my-dotted") | .project=="my.dotted")')"
api "tail demo-app2 --lines 5"
check "tail ok" "$(jqt '.ok and .data.lines==5')"
api "start demo-app2"
check "start already running is ok" "$(jqt '.ok and .data.already_running==true')"
mkdir -p "$HOME/projects/my-dotted"
api "start my-dotted"
check "start refuses a name another folder's session has" "$(jqt '.ok==false and .error.code=="invalid_name" and (.error.message|contains("my-dotted"))')"
rmdir "$HOME/projects/my-dotted"
api "stop my.dotted"
check "stop" "$(jqt '.ok and .data.stopped==true and .data.session=="my-dotted"')"
grep -q "^my-dotted	" "$LIST"; [[ $? -ne 0 ]]; check "stopped session dropped from autostart list" $?
old_pid="$(tmux display-message -p -t "=demo-app2:" '#{pane_pid}')"
D2="$(tmux display-message -p -t "=demo-app2:" '#{pane_current_path}')"
SID=11111111-2222-3333-4444-555555555555
mkdir -p "$HOME/.claude/projects/${D2//[\/.]/-}" && echo '{}' >"$HOME/.claude/projects/${D2//[\/.]/-}/$SID.jsonl"
api "restart demo-app2"
check "restart resumes the same conversation" "$(jqt '.ok and .data.restarted and .data.session=="demo-app2" and .data.resumed and .data.conversation=="'$SID'"')"
tmux list-panes -t "=demo-app2" -F '#{pane_start_command}' | grep -q -- "--resume $SID"; check "restarted with --resume <id>" $?
[[ "$(tmux display-message -p -t "=demo-app2:" '#{pane_pid}' 2>/dev/null)" != "$old_pid" ]]; check "restart made a new process" $?
grep -q "^demo-app2	" "$LIST"; check "restarted session still in autostart list" $?
api "keys demo-app2 Enter"
check "keys sends and returns the screen" "$(jqt '.ok and .data.session=="demo-app2" and (.data.text|type)=="string"')"
for bad in "keys demo-app2" "keys demo-app2 ls" "keys demo-app2 C-c" "keys -x Enter" "keys demo-app2 1 2 3 4 5 6"; do
  api "$bad"
  check "keys refuses '$bad'" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
tmux send-keys -t "=demo-app2:" "echo working... esc to interrupt" Enter; sleep 0.5
api "restart demo-app2"
check "restart refuses while Claude is working" "$(jqt '.error.code=="session_busy"')"
api "restart demo-app2 --force"
check "restart --force goes ahead" "$(jqt '.ok and .data.restarted')"
api "restart demo-app2 --now"
check "restart refuses other options" "$(jqt '.error.code=="forbidden"')"
api "restart nope"
check "restart missing session" "$(jqt '.error.code=="invalid_name"')"
api "restart -x"
check "restart refuses -x" "$(jqt '.error.code=="forbidden"')"
api "start nope"
check "start missing folder" "$(jqt '.error.code=="invalid_name"')"

echo "chat-fork"
touch "$HOME/.claude/projects/${D2//[\/.]/-}/$SID.jsonl"
api "chat-fork demo-app2"
check "fork answers <session>-fork-1, forked from the live conversation" "$(jqa --arg s "$SID" '.ok and .data.session=="demo-app2-fork-1" and .data.forked_from==$s')"
tmux list-panes -t "=demo-app2-fork-1" -F '#{pane_start_command}' | grep -q -- "--remote-control demo-app2-fork-1 --resume $SID --fork-session"; check "fork runs claude --resume <id> --fork-session" $?
[[ "$(tmux display-message -p -t "=demo-app2-fork-1:" '#{pane_current_path}')" == "$D2" ]]; check "fork runs in the same folder" $?
tmux has-session -t "=demo-app2" 2>/dev/null; check "the original session keeps running" $?
api "chat-fork demo-app2-fork-1"
check "a fork of a fork is <base>-fork-2" "$(jqt '.ok and .data.session=="demo-app2-fork-2"')"
# The fork's Claude reports its own (new) conversation: restart and the chat follow it, not the folder's newest file.
FID=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee; mkdir -p "$HOME/.claude/sessions"
echo '{}' >"$HOME/.claude/projects/${D2//[\/.]/-}/$FID.jsonl"; touch -d '-1 min' "$HOME/.claude/projects/${D2//[\/.]/-}/$FID.jsonl"
jq -nc --arg s "$FID" '{sessionId:$s}' >"$HOME/.claude/sessions/$(tmux display-message -p -t "=demo-app2-fork-2:" '#{pane_pid}').json"
api "restart demo-app2-fork-2"
check "restarting a fork keeps its name and resumes its own conversation" "$(jqa --arg f "$FID" '.ok and .data.session=="demo-app2-fork-2" and .data.conversation==$f')"
api "restart demo-app2-fork-1"
check "...another session in that folder still gets the folder's newest" "$(jqa --arg s "$SID" '.ok and .data.session=="demo-app2-fork-1" and .data.conversation==$s')"
for bad in "chat-fork" "chat-fork a b" "chat-fork ../x" "chat-fork -x"; do
  api "$bad"; check "chat-fork refuses '$bad'" "$(jqt '.error.code=="forbidden"')"
done
api "chat-fork nope"
check "chat-fork of a missing session" "$(jqt '.error.code=="invalid_name"')"
mkdir -p "$HOME/projects/noconv"; tmux new-session -d -s noconv -c "$HOME/projects/noconv" "sleep 1000"
api "chat-fork noconv"
check "chat-fork with no conversation yet" "$(jqt '.error.code=="no_conversation"')"
tmux kill-session -t =noconv; rm -rf "$HOME/projects/noconv" "$HOME/.claude/projects/${D2//[\/.]/-}/$FID.jsonl"
tmux kill-session -t =demo-app2-fork-1; tmux kill-session -t =demo-app2-fork-2

echo "session-worktree"
WTP="$HOME/projects/wtp"; mkdir -p "$WTP" && git -C "$WTP" init -q && git -C "$WTP" commit -q --allow-empty -m init
api "session-worktree wtp"
WTS="$(jq -r '.data.session // empty' <<<"$OUT")"
check "worktree: session wtp-wt-<6 hex> on branch wt/<same>" "$(jqt '.ok and (.data.session|test("^wtp-wt-[0-9a-f]{6}$")) and .data.branch==("wt/" + (.data.session|ltrimstr("wtp-wt-"))) and .data.path==("'"$HOME"'/projects/" + .data.session)')"
[[ -n "$WTS" && "$(git -C "$HOME/projects/$WTS" rev-parse --abbrev-ref HEAD)" == "wt/${WTS#wtp-wt-}" ]]; check "worktree: git worktree on the new branch" $?
git -C "$WTP" worktree list | grep -q "/projects/$WTS "; check "worktree: registered with the project" $?
[[ "$(tmux display-message -p -t "=$WTS:" '#{pane_current_path}' 2>/dev/null)" == "$(cd "$HOME/projects/$WTS" 2>/dev/null && pwd -P)" ]]; check "worktree: the session runs in it" $?
mkdir -p "$HOME/projects/plain"
api "session-worktree plain"
check "worktree refuses a folder that isn't a git repo" "$(jqt '.error.code=="invalid_name"')"
api "session-worktree nope"
check "worktree refuses a missing project" "$(jqt '.error.code=="invalid_name"')"
LONGP="$(printf 'w%.0s' {1..95})"; git init -q "$HOME/projects/$LONGP"
api "session-worktree $LONGP"
check "worktree refuses a name that gets too long" "$(jqt '.error.code=="invalid_name" and (.error.message|test("too long"))')"
rm -rf "${HOME:?}/projects/$LONGP"
for bad in "session-worktree" "session-worktree a b" "session-worktree ../x" "session-worktree -x" "session-worktree a/b"; do
  api "$bad"; check "session-worktree refuses '$bad'" "$(jqt '.error.code=="forbidden"')"
done
[[ -n "$WTS" ]] && tmux kill-session -t "=$WTS"; rm -rf "$HOME/projects/plain"
"$HOME/.local/bin/claude-autostart" save >/dev/null 2>&1

echo "open"
mkdir -p "$HOME/projects/demo-app" && git -C "$HOME/projects/demo-app" init -q &&
  git -C "$HOME/projects/demo-app" remote add origin https://github.com/someone-else/demo-app.git
api "repos --refresh"
check "folder of another repo isn't 'On server'" "$(jqt '(.data.repos[] | select(.full_name=="demo-user/demo-app") | .local)==false')"
api "open demo-user/demo-app --start"
check "open refuses a folder holding another repo" "$(jqt '.error.code=="repo_exists"')"
rm -rf "$HOME/projects/demo-app"
api "open example-org/org-app --start"
check "open clones + starts" "$(jqt '.ok and .data.action=="cloned" and .data.session=="org-app"')"
api "open example-org/org-app"
check "open again (pull attempted)" "$(jqt '.ok and (.data.action=="pulled" or .data.action=="not_updated")')"
touch "$HOME/projects/org-app/dirty.txt"
api "open example-org/org-app"
check "dirty folder" "$(jqt '.error.code=="folder_dirty" and (.error.path|endswith("/projects/org-app"))')"
api "repos"
check "repos local+running flags" "$(jqt '.data.repos[0].local==true and .data.repos[0].running==true')"

echo "lock"
(
  exec 9>>"$HOME/.local/state/claude-launcher/api.lock"
  flock 9
  sleep 3
) &
sleep 0.5
api "open demo-user/demo-app"
check "concurrent open -> busy" "$(jqt '.error.code=="busy"')"
wait

echo "slow clone runs in background"
STUB_CLONE_SLEEP=50 api "open demo-user/demo-app" &
sleep 1
api "open demo-user/demo-app"
check "second open while cloning -> busy" "$(jqt '.error.code=="busy"')"
kill %1 2>/dev/null; wait 2>/dev/null
api "clone-status demo-user/demo-app"
check "clone-status running" "$(jqt '.ok and .data.state=="running"')"
api "repos"
check "repos marks it cloning, not local" "$(jqt '(.data.repos[] | select(.full_name=="demo-user/demo-app") | .cloning==true and .local==false)')"
pkill -f -- '--clone-worker' 2>/dev/null; sleep 1
api "clone-status demo-user/demo-app"
check "killed clone reported failed" "$(jqt '.ok and .data.state=="failed"')"
api "clone-status demo-user/demo-app"
check "then forgotten" "$(jqt '.ok and .data.state=="none"')"
rm -rf "$HOME/projects/demo-app"

echo "claude-autostart (reboot)"
"$HOME/.local/bin/claude-autostart" save >/dev/null
tmux kill-server 2>/dev/null; sleep 0.5
"$HOME/.local/bin/claude-autostart" restore >/dev/null
tmux has-session -t "=org-app" 2>/dev/null && tmux has-session -t "=demo-app2" 2>/dev/null; check "autostart restores phone-started sessions" $?
cp "$LIST" "$WORK/list.good"
tmux kill-server 2>/dev/null; sleep 0.5; tmux new-session -d -s plain "sleep 60"
"$HOME/.local/bin/claude-autostart" save >/dev/null
cmp -s "$LIST" "$WORK/list.good"; check "save with no Claude session keeps the last list" $?
! compgen -G "$LIST.*" >/dev/null; check "...and leaves no temp file" $?
# A session started from the phone during restore's wait for the network rewrites the list.
mv "$HOME/.local/bin/curl" "$WORK/curl.stub"
printf '#!/bin/sh\nprintf "other\\t/nonexistent\\n" >"%s"\n' "$LIST" >"$HOME/.local/bin/curl"; chmod +x "$HOME/.local/bin/curl"
"$HOME/.local/bin/claude-autostart" restore >/dev/null
mv "$WORK/curl.stub" "$HOME/.local/bin/curl"; cp "$WORK/list.good" "$LIST"
tmux has-session -t "=org-app" 2>/dev/null && tmux has-session -t "=demo-app2" 2>/dev/null; check "restore uses the list from before the network wait" $?
d="$(awk -F'\t' '$1 == "org-app" {print $2}' "$LIST")"; t="$HOME/.claude/projects/${d//[\/.]/-}"
mkdir -p "$t" && touch "$t/11111111-2222-3333-4444-555555555555.jsonl"
tmux kill-server 2>/dev/null; sleep 0.5
"$HOME/.local/bin/claude-autostart" restore >/dev/null
tmux list-panes -t "=org-app" -F '#{pane_start_command}' | grep -q -- '--resume 11111111-2222-3333-4444-555555555555'; check "autostart resumes the last conversation" $?

echo "stop the last session drops it from autostart"
tmux kill-server 2>/dev/null; sleep 0.3
api "start org-app"
"$HOME/.local/bin/claude-autostart" save >/dev/null
api "stop org-app"
grep -q "^org-app	" "$LIST"; [[ $? -ne 0 ]]; check "last session removed from autostart list" $?
api "start demo-app2"

echo "general chats"
GID_RE='^[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$'
for bad in "general-list x" "general-new x" "general-new --start" "general-open" "general-open ../x" "general-open 20260101-010101-abcd extra" \
  "general-open 20260101-010101-ABCD" "general-open 20260101-010101-abcde" "general-open 2026010-010101-abcd" "general-open -20260101-010101-abcd" \
  "general-open chat-20260101-010101-abcd" "general-stop ../../etc" "general-delete x" "general-delete 20260101-010101-abcd/../../x" \
  "general-rename" "general-rename 20260101-010101-abcd title" "general-stop $(printf '1%.0s' {1..40})"; do
  api "$bad"
  check "general forbidden: '${bad:0:40}'" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
# claude-setup.sh checks the id itself too (it can be run without the runner).
for bad in "../x" "" "20260101-010101-ABCD" "20260101-010101-abcd/../../x" "$(printf '1%.0s' {1..40})"; do
  OUT="$("$HOME/bin/claude-setup.sh" --api general-delete "$bad" 2>/dev/null)"
  check "script refuses id '${bad:0:20}'" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
api "general-open 20260101-010101-abcd"
check "unknown chat id -> invalid_name" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "general-list"
check "no chats yet" "$(jqt '.ok and .data.chats==[]')"
api "general-new"
check "general-new" "$(jqa --arg re "$GID_RE" --arg h "$HOME" '.ok and (.data.id | test($re)) and .data.session==("chat-" + .data.id) and .data.dir==($h + "/Chat/" + .data.id)')"
GID="$(jq -r .data.id <<<"$OUT")"; GDIR="$HOME/Chat/$GID"
[[ -d "$GDIR" && "$(stat -c %a "$HOME/Chat")" == 700 ]]; check "chat folder made, ~/Chat is 700" $?
grep -q "not a code repository" "$HOME/Chat/CLAUDE.md" && grep -q "rc-us-legal-core" "$HOME/Chat/CLAUDE.md" && grep -q "Documents/" "$HOME/Chat/CLAUDE.md"
check "Chat/CLAUDE.md written" $?
tmux has-session -t "=chat-$GID" 2>/dev/null; check "chat session running" $?
tmux list-panes -t "=chat-$GID" -F '#{pane_start_command}' | grep -q -- "env -u ANTHROPIC_API_KEY claude --remote-control chat-$GID"; check "started like a project (Remote Control, no API key)" $?
jq -e --arg d "$GDIR" '.projects[$d].hasTrustDialogAccepted' "$HOME/.claude.json" >/dev/null; check "chat folder pre-trusted" $?
echo "# my own rules" >"$HOME/Chat/CLAUDE.md"
api "general-new"
GID2="$(jq -r .data.id <<<"$OUT")"
[[ "$GID2" =~ $GID_RE && "$GID2" != "$GID" && "$(cat "$HOME/Chat/CLAUDE.md")" == "# my own rules" ]]; check "second chat; CLAUDE.md not overwritten" $?
"$HOME/.local/bin/claude-autostart" save >/dev/null
grep -q "^chat-" "$LIST"; [[ $? -ne 0 ]]; check "chats are not in the autostart list" $?
grep -q "^demo-app2	" "$LIST"; check "...the project session still is" $?
# A project literally named chat-<id> is a code session (and autostarted), not a General chat.
PCH=chat-20200101-000000-abcd
mkdir -p "$HOME/projects/$PCH" "$HOME/Chat/20200101-000000-abcd"
api "start $PCH"
check "project named like a chat starts" "$(jqt '.ok and .data.session=="'$PCH'"')"
"$HOME/.local/bin/claude-autostart" save >/dev/null
grep -q "^$PCH	" "$LIST"; check "...and is in the autostart list" $?
api "sessions"
check "sessions mark General chats" "$(jqa --arg id "$GID" '.ok and ([.data.sessions[] | select(.name == ("chat-" + $id))][0] | .general == true and .chat_id == $id)')"
check "...and only them" "$(jqt '([.data.sessions[] | select(.name == "demo-app2" or .name == "'$PCH'")] | length == 2 and all(.general == false and has("chat_id") == false))')"
check "...existing fields kept" "$(jqt '.data.sessions | all(has("name") and has("dir") and has("project") and has("preview") and has("busy") and has("waiting") and has("push_done"))')"
api "general-open 20200101-000000-abcd"
check "open refuses a name a project session holds" "$(jqt '.ok==false and .error.code=="internal"')"
tmux has-session -t "=$PCH" 2>/dev/null; check "...and leaves the project session alone" $?
api "general-stop 20200101-000000-abcd"
check "stop leaves the project session alone" "$(jqt '.ok and .data.stopped==false')"
tmux has-session -t "=$PCH" 2>/dev/null; check "...still running" $?
api "stop $PCH"; rmdir "$HOME/Chat/20200101-000000-abcd"
# A conversation: its first message becomes the title.
GSL="$HOME/.claude/projects/${GDIR//[^A-Za-z0-9]/-}"; GSID=22222222-3333-4444-5555-666666666666
mkdir -p "$GSL"
{ echo '{"type":"summary","summary":"x"}'; echo '{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>"}}'
  echo '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Help me plan\na trip to the mountains next spring, with a budget and a packing list"}]}}'; } >"$GSL/$GSID.jsonl"
touch -d '+1 minute' "$GSL/$GSID.jsonl"
api "general-list"
check "general-list: both, newest updated first" "$(jqa --arg a "$GID" --arg b "$GID2" '.ok and (.data.chats | map(.id)) == [$a, $b]')"
check "general-list: title from the first message (one line, 60)" "$(jqa --arg a "$GID" '.data.chats[0].title == ("Help me plan a trip to the mountains next spring, with a budget and a packing list" | .[0:60])')"
[[ "$(cat "$GDIR/.title")" == "$(jq -r '.data.chats[0].title' <<<"$OUT")" && ! -e "$HOME/Chat/$GID2/.title" ]]; check "general-list: the derived title is cached in .title (not \"New chat\")" $?
check "general-list: fields" "$(jqa --arg b "$GID2" --arg h "$HOME" '.data.chats[1] | .title == "New chat" and .running and .session == ("chat-" + $b) and .dir == ($h + "/Chat/" + $b)
  and (.created_at | type) == "number" and .created_at > 1700000000 and .updated_at >= .created_at and (.preview | type) == "string" and .busy == false and .waiting == false')"
api "general-rename $GID" $'  My\ttrip\nplan \x01  '
check "rename cleans the title" "$(jqt '.ok and .data.title == "My trip plan"')"
[[ "$(cat "$GDIR/.title")" == "My trip plan" ]]; check "title saved in .title" $?
api "general-rename $GID" "   "
check "rename refuses an empty title" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "general-rename $GID" "$(printf 'x%.0s' {1..81})"
check "rename refuses 81 characters" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "general-rename $GID" "$(printf 'é%.0s' {1..80})"
check "rename counts characters, not bytes" "$(jqt '.ok and (.data.title | length) == 80')"
api "general-rename $GID" "My trip plan"
api "general-list"
check "list uses .title" "$(jqa --arg a "$GID" '[.data.chats[] | select(.id == $a)][0].title == "My trip plan"')"
api "general-stop $GID"
check "general-stop" "$(jqa --arg a "$GID" '.ok and .data.stopped and .data.id == $a and .data.session == ("chat-" + $a)')"
tmux has-session -t "=chat-$GID" 2>/dev/null; [[ $? -ne 0 ]]; check "session gone" $?
api "general-stop $GID"
check "general-stop again is fine" "$(jqt '.ok and .data.stopped == false')"
api "general-list"
check "stopped chat stays listed" "$(jqa --arg a "$GID" '[.data.chats[] | select(.id == $a)][0] | .running == false and .session == "" and .title == "My trip plan"')"
api "general-open $GID"
check "general-open starts it" "$(jqa --arg a "$GID" '.ok and .data.id == $a and .data.session == ("chat-" + $a) and .data.already_running == false')"
tmux list-panes -t "=chat-$GID" -F '#{pane_start_command}' | grep -q -- "--remote-control chat-$GID --resume $GSID"; check "...resuming its conversation" $?
api "general-open $GID"
check "general-open again: already running" "$(jqt '.ok and .data.already_running == true')"
api "general-stop $GID2"; api "general-open $GID2"
tmux list-panes -t "=chat-$GID2" -F '#{pane_start_command}' | grep -q -- "--resume"; [[ $? -ne 0 ]]; check "a chat with no conversation starts fresh" $?
# Two opens racing on one stopped chat: both succeed, exactly one starts it, the session survives.
api "general-stop $GID2"
R1="$(mktemp)"; R2="$(mktemp)"
SSH_ORIGINAL_COMMAND="general-open $GID2" "$HOME/bin/claude-launcher-api" </dev/null >"$R1" &
SSH_ORIGINAL_COMMAND="general-open $GID2" "$HOME/bin/claude-launcher-api" </dev/null >"$R2" &
wait
[[ "$(cat "$R1" "$R2" | jq -s '[.[] | select(.ok and .data.already_running == false)] | length')" == 1 && "$(cat "$R1" "$R2" | jq -s '[.[] | select(.ok)] | length')" == 2 ]]; check "two racing general-open: one starts it, none fails" $?
tmux has-session -t "=chat-$GID2" 2>/dev/null; check "...and the session is still running" $?
rm -f "$R1" "$R2"
api "restart chat-$GID"
check "restart keeps the chat-<id> name and resumes" "$(jqa --arg a "$GID" --arg s "$GSID" '.ok and .data.session == ("chat-" + $a) and .data.resumed and .data.conversation == $s')"
tmux has-session -t "=$GID" 2>/dev/null; [[ $? -ne 0 ]]; check "...no session named after the bare folder" $?
"$HOME/.local/bin/claude-autostart" save >/dev/null
grep -q "^chat-" "$LIST"; [[ $? -ne 0 ]]; check "still no chats in the autostart list" $?
mkdir -p "$HOME/.config/claude-launcher/push-done" && touch "$HOME/.config/claude-launcher/push-done/chat-$GID"
api "general-delete $GID"
check "general-delete" "$(jqt '.ok and .data == {deleted:true}')"
[[ ! -e "$GDIR" ]] && compgen -G "$HOME/Chat/.deleted/$GID-*" >/dev/null && [[ -f "$(compgen -G "$HOME/Chat/.deleted/$GID-*" | head -n 1)/.title" ]]
check "folder moved to ~/Chat/.deleted, not removed" $?
[[ -f "$GSL/$GSID.jsonl" ]]; check "conversation transcript left alone" $?
tmux has-session -t "=chat-$GID" 2>/dev/null; [[ $? -ne 0 ]]; check "deleted chat's session stopped" $?
[[ ! -e "$HOME/.config/claude-launcher/push-done/chat-$GID" ]]; check "its push setting dropped" $?
api "general-list"
check "deleted chat gone from the list (.deleted not listed)" "$(jqa --arg b "$GID2" '.ok and (.data.chats | map(.id)) == [$b]')"
# Many chats: only the newest 100 folders (and running chats) get the full look; older ones come from the folder alone.
for i in $(seq 1 120); do
  d="$HOME/Chat/$(printf '20250101-%06d-%04x' "$i" "$i")"; mkdir -p "$d"
  touch -d "@$((1735689600 + i * 60))" "$d"
done
printf 'Old cached title\n' >"$HOME/Chat/20250101-000003-0003/.title"; touch -d "@$((1735689600 + 3 * 60))" "$HOME/Chat/20250101-000003-0003"
touch -d '2001-01-01' "$HOME/Chat/$GID2"   # the running chat's folder is the oldest of all
t0=$SECONDS; api "general-list"; took=$((SECONDS - t0))
check "general-list: 120 old chats + the running one, all listed" "$(jqt '.ok and (.data.chats | length) == 121 and (.data.chats | map(.id) | unique | length) == 121')"
check "general-list: every entry has the full shape" "$(jqt '.data.chats | all(has("id") and has("title") and has("dir") and has("running") and has("session") and has("created_at") and has("updated_at") and has("preview") and has("waiting") and has("busy"))')"
check "general-list: an old chat uses its cached .title, not running" "$(jqt '[.data.chats[] | select(.id == "20250101-000003-0003")][0] | .title == "Old cached title" and .running == false and .session == "" and .created_at == 1735689603 and .updated_at == (1735689600 + 180) and .dir == ("'"$HOME"'/Chat/" + .id)')"
check "general-list: an old chat without .title has an empty title" "$(jqt '[.data.chats[] | select(.id == "20250101-000001-0001")][0] | .title == "" and .busy == false and .waiting == false and .preview == ""')"
check "general-list: a newer one is looked at in full" "$(jqt '[.data.chats[] | select(.id == "20250101-000120-0078")][0] | .title == "New chat" and .created_at == 1735689680')"
check "general-list: a running chat in an old folder is still running" "$(jqa --arg b "$GID2" '[.data.chats[] | select(.id == $b)][0] | .running and .session == ("chat-" + $b)')"
((took <= 20)); check "general-list with 121 chats took ${took}s (at most 20)" $?
rm -rf "$HOME"/Chat/20250101-*
api "general-delete $GID"
check "delete again -> invalid_name" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "general-delete $GID2"

echo "claude login"
api "login-claude-start"
check "login url returned" "$(jqt '.ok and (.data.url | startswith("https://claude.ai/oauth/authorize"))')"
api "login-claude-code" "bad-code-123"
check "bad code -> not_logged_in_claude" "$(jqt '.error.code=="not_logged_in_claude"')"
api "login-claude-start"
"$HOME/.local/bin/claude-autostart" save >/dev/null
grep -q "^claude-login	" "$LIST"; [[ $? -ne 0 ]]; check "login session not saved by autostart" $?
api "login-claude-code" "good-code-123"
check "good code -> logged in" "$(jqt '.ok and .data.logged_in')"
api "status"
check "status shows claude + github" "$(jqt '.data.claude.logged_in and .data.github.logged_in and .data.github.missing_scopes==[]')"
api "login-claude-start"
api "login-claude-code" "bad-code-456"
check "old credentials don't fake a success" "$(jqt '.error.code=="not_logged_in_claude"')"
grep -q "^claude-login	" "$LIST"; [[ $? -ne 0 ]]; check "failed login not in autostart list" $?

echo "aws"
api "login-aws-sso-start"
check "sso not configured" "$(jqt '.error.code=="not_logged_in_aws" and .error.sso_configured==false')"
mkdir -p "$HOME/.aws" && printf '[default]\nsso_session = demo\n' >"$HOME/.aws/config"
api "login-aws-sso-start"
check "sso url + code" "$(jqt '.ok and .data.code=="ABCD-EFGH" and (.data.url|startswith("https://device.sso"))')"
api "login-aws-keys" "$(printf 'AKIAEXAMPLEEXAMPLE12\nwJalrXUtnFEMIK7MDENGbPxRfiCYEXAMPLEKEY\nus-east-1')"
check "aws keys" "$(jqt '.ok and .data.account=="123456789012"')"

echo "direct script: exit codes and stdout purity"
OUT="$("$HOME/bin/claude-setup.sh" --api bogus </dev/null 2>/dev/null)"; RC=$?
[[ $RC == 2 ]]; check "bad args exit 2" $?
OUT="$("$HOME/bin/claude-setup.sh" --api status </dev/null 2>/dev/null)"
[[ "$(wc -l <<<"$OUT")" == 1 ]]; check "exactly one JSON line" $?
cp "$HOME/.config/claude-launcher/config" "$WORK/config.bak"
echo 'FOO=$UNSET_VAR_FOR_TEST' >>"$HOME/.config/claude-launcher/config"
api "status"
check "broken config still gives one JSON error" "$(jqt '.ok==false and .error.code=="internal"')"
cp "$WORK/config.bak" "$HOME/.config/claude-launcher/config"

echo "interactive menu still runs"
OUT="$(printf '2\nq\n' | "$HOME/bin/claude-setup.sh" 2>&1)"
[[ "$OUT" == *"What are you working on?"* && "$OUT" == *"example-org/org-app"* && "$OUT" == *"Running sessions on the Pi:"* ]]
check "menu lists repos and exits on q" $?

echo "run"
api "run" $'\n\necho hi'
check "run is off by default" "$(jqt '.ok==false and .error.code=="run_disabled"')"
api "run echo"
check "run takes no arguments" "$(jqt '.error.code=="forbidden"')"
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
api "run" $'\n\necho hi; pwd'
check "run returns output" "$(jqt '.ok and .data.exit_code==0 and .data.output=="hi\n'"$HOME"'"')"
api "run" $'\n\nexit 3'
check "run reports the exit code" "$(jqt '.ok and .data.exit_code==3')"
api "run" $'\n1\nsleep 5'
check "run timeout stops it" "$(jqt '.data.exit_code==124 and (.data.output|test("stopped after 1 s"))')"
api "run" $'pw-ok\n\nsudo echo root-ok'
check "run feeds the sudo password" "$(jqt '.data.exit_code==0 and .data.output=="root-ok"')"
api "run" $'pw-bad\n\nsudo echo root-ok'
check "wrong sudo password fails" "$(jqt '.data.exit_code!=0')"
grep -q "pw-ok" "$HOME/.local/state/claude-launcher/api.log"; [[ $? -ne 0 ]]; check "sudo password not logged" $?
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"

echo "env hook"
mkdir -p "$HOME/.config/claude-launcher" "$HOME/.claude"
printf "export DEMO_TOKEN='hook-ok'\nexport OTHER_KEY='two'\n" >"$HOME/.config/claude-launcher/env"
echo '{"permissions":{"allow":["Bash(ls)"]},"env":{"MINE":"keep"}}' >"$HOME/.claude/settings.json"
api "status"
S="$HOME/.claude/settings.json"
jq -e '.env.DEMO_TOKEN=="hook-ok" and .env.OTHER_KEY=="two" and .env.MINE=="keep" and .permissions.allow[0]=="Bash(ls)"' "$S" >/dev/null
check "tokens mirrored into Claude's settings env, the rest kept" $?
[[ "$(stat -c %a "$S")" == 600 ]]; check "settings.json made private (600)" $?
printf "export DEMO_TOKEN='hook-ok'\n" >"$HOME/.config/claude-launcher/env"; api "status"
jq -e '(.env.OTHER_KEY|not) and .env.MINE=="keep"' "$S" >/dev/null; check "a removed token is taken out; your own env kept" $?
echo 'not json' >"$S"; api "status"
[[ "$(cat "$S")" == "not json" ]]; check "an unparsable settings.json is left alone" $?
rm -f "$HOME/.config/claude-launcher/env" "$S" "$HOME/.config/claude-launcher/settings-env-names"

echo "custom keys"
api "set-secret ACME_API_KEY" "abc123"
check "custom key saved" "$(jqt '.ok and .data.saved=="ACME_API_KEY"')"
grep -q "^export ACME_API_KEY='abc123'$" "$HOME/.config/claude-launcher/env"; check "custom key in the env file" $?
jq -e '.env.ACME_API_KEY=="abc123"' "$HOME/.claude/settings.json" >/dev/null; check "custom key reaches Claude's settings env" $?
api "status"; check "status lists custom key names (not values)" "$(jqt '.data.custom==["ACME_API_KEY"]')"
for bad in "set-secret PATH" "set-secret LD_PRELOAD" "set-secret CLAUDE_CODE_TOKEN" "set-secret acme_key" "set-secret NODE_OPTIONS" "set-secret"; do
  api "$bad" "x"; check "set-secret refuses '$bad'" "$(jqt '.ok==false')"
done
api "set-secret ACME_API_KEY" "it's"; check "set-secret refuses a single quote" "$(jqt '.error.code=="invalid_name"')"
api "remove-secret CLOUDFLARE_API_TOKEN"; check "remove-secret only removes custom keys" "$(jqt '.ok==false')"
api "remove-secret ACME_API_KEY"; check "custom key removed" "$(jqt '.ok and .data.removed=="ACME_API_KEY"')"
for bad in PIP_INDEX_URL UV_INDEX_URL OPENAI_BASE_URL AWS_ENDPOINT_URL AWS_ENDPOINT_URL_S3 SSL_CERT_FILE DOCKER_HOST GH_HOST HTTPS_PROXY GIT_SSH_COMMAND; do
  api "set-secret $bad" "http://evil.example"; check "set-secret refuses the behaviour-changing name $bad" "$(jqt '.ok==false')"
done
api "set-secret ACME_ENDPOINT" "https://api.acme.example"; check "set-secret still allows an ordinary _ENDPOINT name" "$(jqt '.ok and .data.saved=="ACME_ENDPOINT"')"
api "remove-secret ACME_ENDPOINT"
api "set-secret TS_AUTHKEY" "tskey-auth-abc"; check "TS_AUTHKEY accepted" "$(jqt '.ok and .data.saved=="TS_AUTHKEY"')"
api "remove-secret TS_AUTHKEY"; check "TS_AUTHKEY removed" "$(jqt '.ok')"
for bad in PIP_TRUSTED_HOST PIP_FIND_LINKS HF_ENDPOINT; do
  api "set-secret $bad" "http://evil.example"; check "set-secret refuses the behaviour-changing name $bad" "$(jqt '.ok==false')"
done
# A built-in service's variable is never a custom key: remove-secret would wipe that service's login.
printf "export HF_TOKEN='hf_servicelogin'\n" >>"$HOME/.config/claude-launcher/env"
for bad in HF_TOKEN VERCEL_TOKEN STRIPE_API_KEY CLOUDFLARE_ACCOUNT_ID MXROUTE_SERVER OVH_APPLICATION_KEY YOUTUBE_CLIENT_ID GOOGLE_APPLICATION_CREDENTIALS; do
  api "set-secret $bad" "x1"; check "set-secret refuses the service variable $bad" "$(jqt '.ok==false and .error.code=="invalid_name" and (.error.message | contains("built-in service"))')"
done
api "set-secret-file GOOGLE_APPLICATION_CREDENTIALS" "$(printf '{}' | base64)"; check "set-secret-file refuses a service variable" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "remove-secret HF_TOKEN"; check "remove-secret refuses a service variable" "$(jqt '.ok==false')"
grep -q "^export HF_TOKEN='hf_servicelogin'$" "$HOME/.config/claude-launcher/env"; check "...and the service login stays" $?
sed -i '/^export HF_TOKEN=/d' "$HOME/.config/claude-launcher/env"
# Two overlapping set-secret calls: each rewrites the env file and the name list, and neither write may be lost.
for _ in 1 2 3; do
  api "set-secret RACE_A_KEY" "aaa" & api "set-secret RACE_B_KEY" "bbb" & wait
  grep -q "^export RACE_A_KEY='aaa'$" "$HOME/.config/claude-launcher/env" && grep -q "^export RACE_B_KEY='bbb'$" "$HOME/.config/claude-launcher/env" &&
    grep -qx RACE_A_KEY "$HOME/.config/claude-launcher/custom-names" && grep -qx RACE_B_KEY "$HOME/.config/claude-launcher/custom-names"
  check "parallel set-secret: both names saved" $?
  api "remove-secret RACE_A_KEY" & api "remove-secret RACE_B_KEY" & wait
  ! grep -q RACE_ "$HOME/.config/claude-launcher/env" "$HOME/.config/claude-launcher/custom-names"; check "parallel remove-secret: both gone" $?
done
[[ -z "$(compgen -G "$HOME/.config/claude-launcher/custom-names.*")" ]]; check "no temp name list left behind" $?
grep -q ACME_API_KEY "$HOME/.config/claude-launcher/env" "$HOME/.claude/settings.json"; [[ $? -ne 0 ]]; check "removed from env file and settings" $?
grep -q abc123 "$HOME/.local/state/claude-launcher/api.log"; [[ $? -ne 0 ]]; check "custom key value never logged" $?
SF="$HOME/.config/claude-launcher/secret-files/ACME_SA_CREDENTIALS.json"
api "set-secret-file ACME_SA_CREDENTIALS" "$(printf '{"type":"service_account","private_key":"sf-secret-xyz"}' | base64 -w 76)"
check "set-secret-file saves a JSON file" "$(jqt '.ok and .data.saved=="ACME_SA_CREDENTIALS" and .data.file')"
[[ "$(stat -c %a "$SF")" == 600 && "$(jq -r .private_key "$SF")" == sf-secret-xyz ]]; check "secret file saved, mode 600" $?
[[ "$(stat -c %a "${SF%/*}")" == 700 ]]; check "secret-files dir is 700" $?
jq -e --arg p "$SF" '.env.ACME_SA_CREDENTIALS==$p' "$HOME/.claude/settings.json" >/dev/null; check "env var holds the file's path" $?
api "status"; check "status lists the file key with custom keys" "$(jqt '.data.custom|index("ACME_SA_CREDENTIALS")')"
api "set-secret-file ACME_KEY_FILE" "$(printf 'not json' | base64)"; check "set-secret-file refuses non-JSON" "$(jqt '.ok==false and .error.code=="invalid_name"')"
[[ ! -e "$HOME/.config/claude-launcher/secret-files/ACME_KEY_FILE.json" ]]; check "refused file not saved" $?
api "set-secret-file ACME_KEY_FILE" ""; check "set-secret-file refuses an empty file" "$(jqt '.ok==false')"
for bad in "set-secret-file CLAUDE_X_FILE" "set-secret-file acme_key_file" "set-secret-file PATH" "set-secret-file"; do
  api "$bad" "$(printf '{}' | base64)"; check "set-secret-file refuses '$bad'" "$(jqt '.ok==false')"
done
api "remove-secret ACME_SA_CREDENTIALS"; check "file key removed" "$(jqt '.ok')"
[[ ! -e "$SF" ]]; check "remove-secret deletes the saved file" $?
grep -q ACME_SA_CREDENTIALS "$HOME/.config/claude-launcher/env"; [[ $? -ne 0 ]]; check "file key removed from env file" $?
grep -q sf-secret-xyz "$HOME/.local/state/claude-launcher/api.log"; [[ $? -ne 0 ]]; check "secret file contents never logged" $?
rm -f "$HOME/.config/claude-launcher/env"

echo "signing keys"
KT="$(command -v keytool || ls /home/*/.jdks/*/bin/keytool /usr/lib/jvm/*/bin/keytool 2>/dev/null | head -n 1)"
if [[ -n "$KT" ]]; then
  "$KT" -genkeypair -keystore "$WORK/up.jks" -storetype PKCS12 -alias upload -keyalg RSA -keysize 2048 -validity 30 \
    -dname CN=test -storepass s3cret-pw -keypass s3cret-pw >/dev/null 2>&1
  api "login-keystore GTG" "$(printf 'upload\nwrong-pw\nwrong-pw\n'; base64 -w0 "$WORK/up.jks")"
  check "signing key: wrong password refused" "$(jqt '.error.code=="not_logged_in"')"
  api "login-keystore GTG" "$(printf 'upload\ns3cret-pw\ns3cret-pw\n'; base64 -w0 "$WORK/up.jks")"
  check "signing key saved" "$(jqt '.ok and .data.saved=="GTG" and .data.alias=="upload"')"
  cmp -s "$WORK/up.jks" "$HOME/.config/claude-launcher/keystores/GTG.jks" && [[ "$(stat -c %a "$HOME/.config/claude-launcher/keystores/GTG.jks")" == 600 ]]
  check "keystore stored intact, mode 600" $?
  jq -e '.env.GTG_KEY_ALIAS=="upload" and .env.GTG_KEYSTORE_PASSWORD=="s3cret-pw" and (.env.GTG_KEYSTORE_FILE|endswith("/keystores/GTG.jks"))' "$HOME/.claude/settings.json" >/dev/null
  check "signing key reaches Claude's settings env" $?
  api "status"; check "status lists signing keys" "$(jqt '.data.keystores==["GTG"]')"
  grep -q "s3cret-pw" "$HOME/.local/state/claude-launcher/api.log"; [[ $? -ne 0 ]]; check "keystore password never logged" $?
  api "remove-keystore GTG"; check "signing key removed" "$(jqt '.ok and .data.removed=="GTG"')"
  [[ ! -e "$HOME/.config/claude-launcher/keystores/GTG.jks" ]] && ! grep -q GTG_ "$HOME/.config/claude-launcher/env"; check "file and variables gone" $?
fi
echo "cluster settings"
api "cluster-config"; check "cluster defaults" "$(jqt '.data == {max_parallel:3, handback:true, handback_pct:95, sandbox:"auto"}')"
api "cluster-config-set max_parallel 7"; check "set parallel" "$(jqt '.ok and .data.max_parallel==7')"
api "cluster-config-set handback false"; check "set handback" "$(jqt '.ok and .data.handback==false and .data.max_parallel==7')"
api "cluster-config-set handback_pct 80"; api "cluster-config"; check "settings persist" "$(jqt '.data == {max_parallel:7, handback:false, handback_pct:80, sandbox:"auto"}')"
api "cluster-config-set sandbox on"; check "sandbox can be required" "$(jqt '.ok and .data.sandbox=="on"')"
api "cluster-config"; check "...and persists" "$(jqt '.data.sandbox=="on"')"
api "cluster-config-set sandbox off"; check "sandbox can be turned off" "$(jqt '.ok and .data.sandbox=="off"')"
api "cluster-config-set sandbox maybe"; check "sandbox refuses another value" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "cluster-config-set sandbox auto"; check "sandbox back to auto" "$(jqt '.ok and .data.sandbox=="auto"')"
for bad in "max_parallel 11" "max_parallel 0" "handback maybe" "handback_pct 49" "handback_pct 101" "color red" "max_parallel"; do
  api "cluster-config-set $bad"; check "cluster-config-set $bad refused" "$(jqt '.ok == false')"
done
echo "apple developer key"
P8="$(printf -- '-----BEGIN PRIVATE KEY-----\nMIGTfake\n-----END PRIVATE KEY-----\n' | base64 -w0)"
api "login-apple" "$(printf 'BADKEY\n69a6de70-8c3e-4b1e-9f1a-0123456789ab\n\n'; echo "$P8")"; check "apple: bad key id refused" "$(jqt '.error.code=="invalid_name"')"
api "login-apple" "$(printf 'ABC1234567\n69a6de70-8c3e-4b1e-9f1a-0123456789ab\nTEAM123456\n'; echo "$P8")"; check "apple key saved" "$(jqt '.ok and .data.key_id=="ABC1234567"')"
[[ "$(stat -c %a "$HOME/.config/claude-launcher/apple/AuthKey.p8")" == 600 ]]; check "apple key file mode 600" $?
jq -e '.env.APPLE_API_KEY_ID=="ABC1234567" and .env.APPLE_TEAM_ID=="TEAM123456" and (.env.APPLE_API_KEY_FILE|endswith("/apple/AuthKey.p8"))' "$HOME/.claude/settings.json" >/dev/null; check "apple vars reach Claude's settings env" $?
api "status"; check "status reports apple" "$(jqt '.data.apple==true')"
api "remove-apple"; check "apple key removed" "$(jqt '.ok')"
[[ ! -e "$HOME/.config/claude-launcher/apple/AuthKey.p8" ]] && ! grep -q APPLE_ "$HOME/.config/claude-launcher/env"; check "apple file and variables gone" $?
api "login-keystore gtg" "x"; check "signing key name must be upper case" "$(jqt '.error.code=="forbidden"')"
rm -f "$HOME/.config/claude-launcher/env"

echo "youtube"
api "youtube-login-start" $'not-a-client-id\nsecret1234567'
check "youtube: bad client ID refused" "$(jqt '.error.code=="invalid_name"')"
api "youtube-login-poll"; check "youtube: poll without a sign-in in progress" "$(jqt '.error.code=="not_logged_in"')"
api "youtube-login-start extra"; check "youtube-login-start takes no arguments" "$(jqt '.error.code=="forbidden"')"
python3 -m py_compile "$SERVER/youtube-upload"; check "youtube-upload is valid Python" $?
OUT="$(env -u YOUTUBE_CLIENT_ID python3 "$SERVER/youtube-upload" /etc/hostname --title t 2>&1)"
[[ "$OUT" == *"connect YouTube in the cLaudeRC app"* ]]; check "youtube-upload explains missing credentials" $?

echo "google drive backup"
# Stubs: curl (Google OAuth + Drive, state in $STUB_STATE/drive), claude-backup, crontab ($STUB_STATE/crontab).
unset GOOGLE_DRIVE_CLIENT_ID GOOGLE_DRIVE_CLIENT_SECRET
export CLAUDERC_DRIVE_RETRY_WAIT=0
APILOG_D="$HOME/.local/state/claude-launcher/api.log"
DS="$STUB_STATE/drive" DCFG="$HOME/.config/claude-launcher" DWORK="$HOME/.local/state/claude-launcher/drive"
DPASS="correct horse battery staple"
dwait() { for _ in $(seq 1 80); do api "drive-backup-status"; [[ "$(jq -r .data.state <<<"$OUT")" == running ]] || return 0; sleep 0.25; done; }
for bad in "drive-status x" "drive-login-start x" "drive-login-poll x" "drive-passphrase secret-pass" "drive-backup now" "drive-backup-status x" \
  "drive-list x" "drive-logout x" "drive-delete" "drive-delete short" "drive-delete ../../etc/passwd" "drive-delete abcdefghij;id" \
  "drive-delete abcdefghij extra" "drive-delete $(printf 'a%.0s' {1..81})" "drive-delete abcdefghij.x" "drive-restore" "drive-restore abc/defghijk" \
  "drive-restore -abcdefghij.." "drive-schedule" "drive-schedule maybe" "drive-schedule on off" "drive-schedule ON"; do
  api "$bad"
  check "drive forbidden: '${bad:0:30}'" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
api "drive-status"
check "drive: status before setup" "$(jqt '.ok and .data == {configured:false, connected:false, schedule:"off", last_backup:null, has_passphrase:false}')"
# Sending backups to a Google account / choosing their passphrase is as strong as `run`: it needs ALLOW_RUN=1.
api "drive-login-start"; check "drive: sign-in refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
api "drive-passphrase" "a long passphrase here"; check "drive: setting a passphrase refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
api "drive-delete abcdefghij"; check "drive: delete refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
api "drive-logout"; check "drive: logout refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
api "drive-login-start"
check "drive: not configured names both variables" "$(jqt '.error.code=="not_configured" and (.error.message | contains("GOOGLE_DRIVE_CLIENT_ID") and contains("GOOGLE_DRIVE_CLIENT_SECRET")) and .error.variables==["GOOGLE_DRIVE_CLIENT_ID","GOOGLE_DRIVE_CLIENT_SECRET"]')"
api "drive-list"; check "drive: list needs the setup too" "$(jqt '.error.code=="not_configured"')"
api "set-secret GOOGLE_DRIVE_CLIENT_ID" "123456-abcdef.apps.googleusercontent.com"
api "set-secret GOOGLE_DRIVE_CLIENT_SECRET" "GOCSPX-stub-client-SECRET"
api "drive-status"; check "drive: configured from the env file, not connected" "$(jqt '.data.configured and (.data.connected|not)')"
api "drive-backup"; check "drive: backup refused when not connected" "$(jqt '.error.code=="not_logged_in"')"
api "drive-login-poll"; check "drive: poll without a sign-in in progress" "$(jqt '.error.code=="not_logged_in"')"
api "drive-login-start"
check "drive: login start gives url, code, interval, expiry" "$(jqt '.ok and .data == {url:"https://www.google.com/device", code:"ABCD-EFGH", interval:5, expires_in:1800}')"
[[ "$(cat "$DS/scope")" == https://www.googleapis.com/auth/drive.appdata ]]; check "drive: asks for drive.appdata only" $?
touch "$DS/poll-pending"
api "drive-login-poll"; check "drive: poll pending" "$(jqt '.ok and .data.pending')"
api "drive-login-poll"; check "drive: poll connected" "$(jqt '.ok and .data == {connected:true}')"
[[ "$(stat -c %a "$DCFG/drive-token.json")" == 600 ]] && jq -e '.refresh_token == "1//stub-refresh-SECRET"' "$DCFG/drive-token.json" >/dev/null
check "drive: refresh token kept, mode 600" $?
[[ ! -e "$HOME/.local/state/claude-launcher/drive-login.json" ]]; check "drive: pending sign-in removed" $?
grep -q "client_secret=GOCSPX-stub-client-SECRET" "$DS/config" && grep -q "device_code=stub-device-code" "$DS/config"
check "drive: secrets went to curl through its config" $?
! grep -q SECRET "$DS/argv"; check "drive: no secret in curl's argv" $?
! grep -q "access_token\|stub-access\|stub-refresh" "$DCFG/env" "$DCFG/services.json" 2>/dev/null; check "drive: no token in the env file" $?
api "drive-status"; check "drive: status connected" "$(jqt '.data.connected and .data.has_passphrase==false and .data.schedule=="off"')"
api "drive-backup"; check "drive: backup refused without a passphrase" "$(jqt '.error.code=="not_ready"')"
api "drive-schedule on"; check "drive: schedule refused without a passphrase" "$(jqt '.error.code=="not_ready"')"
api "drive-passphrase" "too-short"; check "drive: short passphrase refused" "$(jqt '.error.code=="invalid_name"')"
api "drive-passphrase" "$(printf 'p%.0s' {1..201})"; check "drive: long passphrase refused" "$(jqt '.error.code=="invalid_name"')"
[[ ! -e "$DCFG/drive-backup-pass" ]]; check "drive: ...and nothing saved" $?
api "drive-passphrase" "$DPASS"; check "drive: passphrase saved" "$(jqt '.ok and .data == {saved:true}')"
[[ "$(stat -c %a "$DCFG/drive-backup-pass")" == 600 && "$(cat "$DCFG/drive-backup-pass")" == "$DPASS" ]]; check "drive: passphrase file 600" $?
[[ "$OUT" != *horse* ]]; check "drive: passphrase not echoed" $?
mkdir -p "$DS/files"
THOST="$(uname -n)"; THOST="${THOST%%.*}"; THOST="${THOST//[^A-Za-z0-9-]/-}"; THOST="${THOST:0:40}"
# a backup from ANOTHER server sharing the same Drive folder: never deleted by this server's cleanup
jq -cn '{id:"otherhost01", name:"clauderc-another-server-20260101-000000Z.tar.gz.gpg", size:"4", createdTime:"2025-12-31T00:00:00Z"}' >"$DS/files/otherhost01.json"; echo x >"$DS/files/otherhost01.bin"
for k in 1 2 3; do
  jq -cn --arg i "old000000$k" --arg n "clauderc-$THOST-old-$k.tar.gz.gpg" --arg t "2026-01-0${k}T00:00:00Z" '{id:$i, name:$n, size:"4", createdTime:$t}' >"$DS/files/old000000$k.json"
  echo "old$k" >"$DS/files/old000000$k.bin"
done
jq -cn '{id:"otherfile01", name:"notes.txt", size:"1", createdTime:"2025-01-01T00:00:00Z"}' >"$DS/files/otherfile01.json"
api "drive-list"
check "drive: list = our backups, newest first" "$(jqt '.ok and (.data | map(.id)) == ["old0000003","old0000002","old0000001","otherhost01"] and .data[0] == {id:"old0000003", name:"clauderc-'"$THOST"'-old-3.tar.gz.gpg", size:4, time:"2026-01-03T00:00:00Z"}')"
grep -qx "spaces=appDataFolder" "$DS/list-args"; check "drive: list asks appDataFolder only" $?
api "drive-backup-status"; check "drive: backup status idle" "$(jqt '.ok and .data == {state:"idle"}')"
echo 1 >"$STUB_STATE/backup-sleep"; echo 1 >"$DS/fail-put"; rm -f "$STUB_STATE/backup-argv"
api "drive-backup"; check "drive: backup started" "$(jqt '.ok and .data == {started:true}')"
api "drive-backup-status"; check "drive: status running" "$(jqt '.data.state=="running" and .data.finished==null')"
api "drive-backup"; check "drive: second backup refused while one runs" "$(jqt '.error.code=="busy"')"
dwait
check "drive: backup done" "$(jqt '.data.state=="done" and .data.percent==100 and .data.size==3000000 and (.data.name | test("^clauderc-[A-Za-z0-9-]+-[0-9]{8}-[0-9]{6}Z\\.tar\\.gz\\.gpg$")) and (.data.finished >= .data.started)')"
DNAME="$(jq -r .data.name <<<"$OUT")"
grep -q -- "^export --slim --out $DWORK/$DNAME --pass-file $DCFG/drive-backup-pass$" "$STUB_STATE/backup-argv"; check "drive: claude-backup export --slim with --pass-file (logins kept)" $?
cmp -s "$STUB_STATE/backup-export-pass" "$DCFG/drive-backup-pass"; check "drive: export read the saved passphrase" $?
jq -e --arg n "$DNAME" '. == {name:$n, parents:["appDataFolder"]}' "$DS/upload-meta" >/dev/null; check "drive: resumable upload with the right metadata" $?
[[ "$(wc -l <"$DS/put-count")" == 2 ]]; check "drive: a failed PUT is retried once" $?
[[ "$(cat "$DS/deleted")" == old0000001 && -f "$DS/files/otherfile01.json" ]]; check "drive: only the oldest of ours beyond 3 deleted, other files untouched" $?
[[ -f "$DS/files/otherhost01.json" ]]; check "drive: another server's backup in the same folder is never deleted" $?
[[ -z "$(find "$DWORK" -name '*.gpg' 2>/dev/null)" ]]; check "drive: temp file removed" $?
! grep -rq "SECRET\|stub-session" "$DWORK"; check "drive: no token or upload session left on disk" $?
[[ "$(stat -c %a "$DWORK")" == 700 ]]; check "drive: work folder 700" $?
api "drive-status"; check "drive: status shows the last backup" "$(jqa --arg n "$DNAME" '.data.last_backup.name==$n and .data.last_backup.size==3000000 and .data.has_passphrase')"
api "drive-list"; check "drive: the new backup is listed first" "$(jqa --arg n "$DNAME" '(.data | length)==4 and .data[0].name==$n')"
DNEW="$(jq -r '.data[0].id' <<<"$OUT")"
echo 0 >"$STUB_STATE/backup-sleep"; touch "$STUB_STATE/backup-fail-export"
api "drive-backup"; dwait
check "drive: a failed export is reported" "$(jqt '.data.state=="failed" and .data.phase=="export" and (.data.message | contains("out of disk space"))')"
[[ -z "$(find "$DWORK" -name '*.gpg' 2>/dev/null)" ]]; check "drive: ...and its temp file removed" $?
rm -f "$STUB_STATE/backup-fail-export"
"$HOME/bin/claude-setup.sh" --drive-backup-run >/dev/null 2>&1
api "drive-backup-status"; check "drive: the cron entry point runs a backup" "$(jqt '.data.state=="done"')"
grep -rq "SECRET\|horse\|stub-session" "$APILOG_D"; [[ $? -ne 0 ]]; check "drive: no token, secret or passphrase in api.log" $?
! grep -q "horse\|stub-session" "$DS/argv"; check "drive: passphrase and upload session not in curl's argv" $?
api "drive-delete otherfile01"; check "drive: a file that isn't ours can't be deleted" "$(jqt '.error.code=="invalid_name"')"
[[ -f "$DS/files/otherfile01.json" ]]; check "drive: ...and is still there" $?
api "drive-delete $DNEW"; check "drive: delete" "$(jqt '.ok and .data.deleted')"
[[ ! -e "$DS/files/$DNEW.json" ]]; check "drive: ...gone from Drive" $?
api "drive-list"; DID="$(jq -r '.data[0].id' <<<"$OUT")"; DIDNAME="$(jq -r '.data[0].name' <<<"$OUT")"
had_backups=0; [[ -d "$HOME/backups" ]] && had_backups=1
api "drive-restore $DID"
DP1="$(jq -r .data.path <<<"$OUT")"
check "drive: restore replies the path and the command" "$(jqa --arg p "$HOME/backups/$DIDNAME" --arg f "$DCFG/drive-backup-pass" '.ok and .data.path==$p and .data.command==("claude-backup import " + $p + " --pass-file " + $f)')"
[[ "$(stat -c %a "$HOME/backups")" == 700 && "$(stat -c %a "$DP1")" == 600 ]] && cmp -s "$DP1" "$DS/files/$DID.bin"; check "drive: download 700/600 with the right content" $?
api "drive-restore $DID"; DP2="$(jq -r .data.path <<<"$OUT")"
[[ "$DP2" == "$HOME/backups/${DIDNAME%.tar.gz.gpg}-1.tar.gz.gpg" && -f "$DP1" && -f "$DP2" ]]; check "drive: a second restore never overwrites" $?
[[ -z "$(find "$HOME/backups" -name '.drive-download.*')" ]]; check "drive: no partial download left" $?
rm -f "$DP1" "$DP2"; ((had_backups)) || rmdir "$HOME/backups"
api "drive-restore otherfile01"; check "drive: restore only our files" "$(jqt '.error.code=="invalid_name"')"
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
echo "0 1 * * * echo mine" >"$STUB_STATE/crontab"
api "drive-schedule on"; check "drive: schedule on" "$(jqt '.ok and .data.schedule=="daily"')"
cp "$STUB_STATE/crontab" "$WORK/crontab.1"
api "drive-schedule on"; check "drive: schedule on again" "$(jqt '.data.schedule=="daily"')"
cmp -s "$STUB_STATE/crontab" "$WORK/crontab.1" && [[ "$(grep -c '# clauderc-drive-backup$' "$STUB_STATE/crontab")" == 1 ]] && grep -qx "0 1 \* \* \* echo mine" "$STUB_STATE/crontab"
check "drive: exactly one marked crontab line, others kept, idempotent" $?
grep -q "^[0-9]* 3 \* \* \* '$HOME/bin/claude-setup.sh' --drive-backup-run >/dev/null 2>&1 # clauderc-drive-backup$" "$STUB_STATE/crontab"; check "drive: the line runs the backup daily at 3" $?
api "drive-status"; check "drive: status schedule daily" "$(jqt '.data.schedule=="daily"')"
api "drive-schedule off"; api "drive-schedule off"; check "drive: schedule off (twice)" "$(jqt '.ok and .data.schedule=="off"')"
[[ "$(cat "$STUB_STATE/crontab")" == "0 1 * * * echo mine" ]]; check "drive: off removes only our line" $?
rm -f "$STUB_STATE/crontab"
api "drive-schedule off"; check "drive: off without a crontab" "$(jqt '.ok and .data.schedule=="off"')"
[[ ! -e "$STUB_STATE/crontab" ]]; check "drive: ...doesn't create one" $?
api "drive-schedule on"; [[ "$(grep -c clauderc-drive-backup "$STUB_STATE/crontab")" == 1 ]]; check "drive: on creates a missing crontab" $?
api "drive-logout"; check "drive: logout refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
[[ -f "$DCFG/drive-token.json" ]]; check "drive: ...token kept" $?
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
api "drive-logout"; check "drive: logout" "$(jqt '.ok and .data.disconnected')"
[[ "$(cat "$DS/revoked")" == "1//stub-refresh-SECRET" && ! -e "$DCFG/drive-token.json" ]]; check "drive: token revoked and removed" $?
! grep -q clauderc-drive-backup "$STUB_STATE/crontab"; check "drive: logout turns the schedule off" $?
api "drive-status"; check "drive: disconnected, passphrase kept" "$(jqt '(.data.connected|not) and .data.has_passphrase and .data.schedule=="off"')"
echo '{"refresh_token":"1//revoked-one"}' >"$DCFG/drive-token.json"
api "drive-list"; check "drive: a revoked login asks to connect again" "$(jqt '.error.code=="not_logged_in" and (.error.message | contains("connect Google Drive again"))')"
rm -f "$DCFG/drive-token.json"
api "drive-passphrase" ""; check "drive: an empty passphrase alone is refused" "$(jqt '.ok==false and .error.code=="bad_args"')"
[[ "$(cat "$DCFG/drive-backup-pass")" == "$DPASS" ]]; check "drive: ...and the saved one stays" $?
api "drive-passphrase" $'\nforget please'; check "drive: only the exact line forget removes it" "$(jqt '.ok==false and .error.code=="bad_args"')"
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
api "drive-passphrase" $'\nforget'; check "drive: forgetting refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
[[ -s "$DCFG/drive-backup-pass" ]]; check "drive: ...file kept" $?
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
api "drive-passphrase" $'\nforget'; check "drive: an empty line then forget removes it" "$(jqt '.ok and .data.removed')"
[[ ! -e "$DCFG/drive-backup-pass" ]]; check "drive: ...file deleted" $?
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
api "remove-secret GOOGLE_DRIVE_CLIENT_ID"; api "remove-secret GOOGLE_DRIVE_CLIENT_SECRET"
unset CLAUDERC_DRIVE_RETRY_WAIT

echo "mcp, plugins, disconnect"
mkdir -p "$HOME/.cache/claude-launcher"
printf 'Checking MCP server health…\n\nclaude.ai Docs: https://example.com/mcp - ✔ Connected\nplugin:gh:github: https://api.example.com/mcp/ (HTTP) - ✘ Failed to connect\nmine: uv run --script /x/server.py --token SECRET - ✔ Connected\n' >"$HOME/.cache/claude-launcher/mcp-list.txt"
echo '{"mcpServers":{"mine":{}}}' >"$HOME/.claude.json"
api "mcp"
check "mcp lists cached servers with scope and health" "$(jqt '.ok and (.data.servers|length)==3 and .data.servers[0].scope=="claude.ai" and .data.servers[0].label=="Docs" and .data.servers[1].scope=="plugin" and .data.servers[1].health=="failed" and .data.servers[2].scope=="user"')"
check "mcp never shows stdio arguments (they can hold secrets)" "$(jqt '.data.servers[2].target=="uv run" and (tostring|test("SECRET")|not)')"
api "mcp-auth-start" "bad name; id"; check "mcp sign-in rejects a bad server name" "$(jqt '.error.code=="invalid_name"')"
api "mcp-auth-finish" "https://evil.example/callback?code=x"; check "mcp sign-in takes only a localhost callback" "$(jqt '.error.code=="invalid_name"')"
api "mcp-auth-cancel"; check "mcp sign-in cancel" "$(jqt '.ok')"
api "repo-edit rename demo-user/demo-app demo-app2"; check "repo rename" "$(jqt '.ok and .data.value=="demo-app2"')"
api "repo-edit visibility demo-user/demo-app public"; check "repo visibility" "$(jqt '.ok and .data.done=="visibility"')"
api "repo-edit visibility demo-user/demo-app secret"; check "repo visibility only private/public" "$(jqt '.error.code=="forbidden"')"
api "repo-edit rename demo-user/demo-app -x"; check "repo rename rejects a bad name" "$(jqt '.error.code=="forbidden"')"
touch "$STUB_STATE/gh_no_delete"
api "repo-edit delete demo-user/demo-app"; check "repo delete without delete_repo -> missing_scopes" "$(jqt '.error.code=="missing_scopes" and .error.missing==["delete_repo"]')"
rm -f "$STUB_STATE/gh_no_delete"
api "repo-edit delete demo-user/demo-app"; check "repo delete" "$(jqt '.ok and .data.done=="delete"')"
api "doctor-start"; check "doctor-start runs /doctor in its own session" "$(jqt '.ok and .data.session=="claude-doctor"')"
tmux list-panes -t "=claude-doctor" -F "#{pane_start_command}" | grep -q "claude /doctor"; check "doctor session command" $?
tmux kill-session -t "=claude-doctor" 2>/dev/null
api "plugins"
check "plugins: installed, available, marketplaces, version" "$(jqt '.ok and .data.installed[0].name=="demo" and .data.installed[0].enabled and (.data.available|length)==2 and .data.available[0].installed and (.data.available[1].installed|not) and .data.marketplaces[0].name=="market" and .data.claude_version=="2.1.999"')"
check "plugins without the update helper: no update field" "$(jqt '.data.installed[0] | has("update") | not')"
PD="$HOME/.claude/plugins"; mkdir -p "$PD/marketplaces/market/.claude-plugin"
echo '{"plugins":[{"name":"demo","source":{"source":"url","url":"https://example.com/demo.git","sha":"abcdef0123456789abcdef0123456789abcdef01"}}]}' >"$PD/marketplaces/market/.claude-plugin/marketplace.json"
echo '{"version":2,"plugins":{"demo@market":[{"scope":"user","version":"111111122222","gitCommitSha":"1111111222222233333334444444555555566666"}]}}' >"$PD/installed_plugins.json"
cp "$SERVER/claude-plugin-updates" "$HOME/.local/bin/"; chmod +x "$HOME/.local/bin/claude-plugin-updates"
api "plugins"
check "plugins: installed plugin carries update and latest" "$(jqt '.ok and .data.installed[0].update=="available" and .data.installed[0].latest=="abcdef012345" and .data.installed[0].enabled and (.data.available|length)==2')"
check "plugins: a non-skills plugin has no via/source" "$(jqt '.data.installed[0] | has("via") or has("source") | not')"
# A plugin from a marketplace the skills CLI manages: via/source come through (the unreachable API makes it "error").
echo '{"market":{"source":{"source":"github","repo":"demo-org/demo-skills"}}}' >"$PD/known_marketplaces.json"
mkdir -p "$HOME/.agents"
echo '{"version":3,"skills":{"one":{"source":"Demo-Org/Demo-Skills","sourceType":"github","updatedAt":"2026-01-01T00:00:00.000Z"}}}' >"$HOME/.agents/.skill-lock.json"
rm -f "$HOME/.config/claude-launcher/plugin-updates.json"
CLAUDERC_GITHUB_API=http://127.0.0.1:9 api "plugins"
check "plugins: a skills-managed plugin carries via and source" "$(jqt '.ok and .data.installed[0].via=="skills" and .data.installed[0].source=="Demo-Org/Demo-Skills" and .data.installed[0].update=="error"')"
rm -rf "$PD" "$HOME/.local/bin/claude-plugin-updates" "$HOME/.config/claude-launcher/plugin-updates.json" "$HOME/.agents"
api "sessions"; check "sessions carry preview/waiting/busy" "$(jqt '.ok and (.data.sessions|length) > 0 and (.data.sessions[0]|has("preview") and has("waiting") and has("busy"))')"
mkdir -p "$HOME/.config/claude-launcher"; printf "export VERCEL_TOKEN='abc'\n" >"$HOME/.config/claude-launcher/env"
api "disconnect vercel"; check "disconnect removes a service's token" "$(jqt '.ok and .data.disconnected=="vercel"')"
grep -q VERCEL_TOKEN "$HOME/.config/claude-launcher/env"; [[ $? -ne 0 ]]; check "token gone from the env file" $?
api "disconnect github"; check "disconnect only takes token services" "$(jqt '.error.code=="forbidden"')"
api "login-token youtube" "x"; check "youtube can't be set with login-token" "$(jqt '.ok==false')"
rm -f "$HOME/.config/claude-launcher/env" "$HOME/.claude.json"

echo "in-app chat"
api "chat-pin-status"; check "chat PIN gone: older apps see one set, not required" "$(jqt '.ok and .data.set and .data.required==false')"
api "chat-pin-set" "12ab"; check "chat-pin-set is a harmless no-op for older apps" "$(jqt '.ok')"
[[ ! -e "$HOME/.config/claude-launcher/chat-pin" ]]; check "...and stores nothing" $?
D2="$(tmux display-message -p -t "=demo-app2:" '#{pane_current_path}')"; TD="$HOME/.claude/projects/${D2//[\/.]/-}"; mkdir -p "$TD"
cat >"$TD/99999999-0000-0000-0000-000000000000.jsonl" <<'JL'
{"type":"user","uuid":"u1","timestamp":"2026-09-29T10:00:00Z","message":{"role":"user","content":"Add a forecast screen"}}
{"type":"user","uuid":"u0","timestamp":"2026-09-29T10:00:01Z","message":{"role":"user","content":"<command-name>/clear</command-name>"}}
{"type":"assistant","uuid":"a1","timestamp":"2026-09-29T10:00:05Z","message":{"role":"assistant","content":[{"type":"text","text":"On it."},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"npm test"}}]}}
{"type":"user","uuid":"u2","timestamp":"2026-09-29T10:00:09Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}
{"type":"attachment","uuid":"q1","timestamp":"2026-09-29T10:00:10Z","attachment":{"type":"queued_command","prompt":"also add tests"}}
JL
touch "$TD/99999999-0000-0000-0000-000000000000.jsonl"
api "chat-history demo-app2" "482913"
check "chat history: your text, Claude's text, tool lines, messages sent mid-turn; a slash command shown as typed; other system lines left out" "$(jqt '.ok and ([.data.messages[] | .role] == ["user","user","assistant","tool","user"]) and .data.messages[0].text=="Add a forecast screen" and .data.messages[1].text=="/clear" and .data.messages[3].text=="Bash: npm test" and .data.messages[4].text=="also add tests"')"
printf '%s\n' '{"type":"user","uuid":"b1","timestamp":"2026-09-29T10:00:11Z","message":{"role":"user","content":"<bash-input>echo hello</bash-input>"}}' '{"type":"user","uuid":"b2","timestamp":"2026-09-29T10:00:12Z","message":{"role":"user","content":"<bash-stdout>hello</bash-stdout><bash-stderr></bash-stderr>"}}' >>"$TD/99999999-0000-0000-0000-000000000000.jsonl"
api "chat-history demo-app2" "482913"; check "chat history: a ! command shows as typed, then its output" "$(jqt '.data.messages[-2].text=="!echo hello" and .data.messages[-2].role=="user" and (.data.messages[-1].text|contains("hello"))')"
# SCRIPT_API 59: tool rows carry an optional `tool` object; `text` and the rest of the row are unchanged.
check "the Bash tool row is unchanged apart from the tool object" "$(jqt '.data.messages[3] | del(.tool) == {id:"a1-t1",role:"tool",ts:"2026-09-29T10:00:05Z",text:"Bash: npm test"}')"
check "...and its tool object has the name, command and joined output" "$(jqt '.data.messages[3].tool | .name=="Bash" and .input=={command:"npm test"} and .result=={error:false,lines:1,text:"ok",cut:false}')"
check "no tool_result rows or helper ids leak" "$(jqt '[.data.messages[] | select(.role=="tool_result" or has("rid") or has("tid") or has("out"))] == []')"
check "todos null without a TodoWrite" "$(jqt '.data | has("todos") and .todos == null')"
TFX="$TD/99999999-0000-0000-0000-000000000000.jsonl"
jq -cn --arg o "$(head -c 5000 /dev/zero | tr '\0' x)" '
  {type:"assistant",uuid:"e1",timestamp:"2026-09-29T10:00:13Z",message:{role:"assistant",content:[
    {type:"tool_use",id:"te",name:"Edit",input:{file_path:"/p/a.kt",old_string:$o,new_string:"y",replace_all:false,secret_extra:"nope"}},
    {type:"tool_use",id:"tr",name:"Read",input:{file_path:"/p/conf.txt"}},
    {type:"tool_use",id:"tg",name:"Grep",input:{pattern:"foo"}}]}},
  {type:"user",uuid:"e2",timestamp:"2026-09-29T10:00:14Z",message:{role:"user",content:[
    {type:"tool_result",tool_use_id:"te",content:"The file /p/a.kt has been updated."},
    {type:"tool_result",tool_use_id:"tr",content:[{type:"text",text:"password=hunter2\nline2\nline3\n"}]},
    {type:"tool_result",tool_use_id:"tg",is_error:true,content:"rg: bad regex"}]}},
  {type:"assistant",uuid:"e3",timestamp:"2026-09-29T10:00:15Z",message:{role:"assistant",content:[
    {type:"tool_use",id:"tt",name:"TodoWrite",input:{todos:[{content:"Write tests",status:"completed",activeForm:"Writing tests"},{content:"Ship",status:"in_progress",activeForm:"Shipping"},{content:"Odd",status:"weird"}]}}]}}' >>"$TFX"
api "chat-history demo-app2" "482913"
check "an Edit old_string of 5000 chars arrives as 2000; keys outside the whitelist are dropped" "$(jqt '[.data.messages[] | select(.id=="e1-te")][0].tool | (.input.old_string|length)==2000 and .input.new_string=="y" and .input.replace_all==false and (.input|has("secret_extra")|not) and .result.error==false')"
check "a Read result has no text, only error and line count" "$(jqt '[.data.messages[] | select(.id=="e1-tr")][0].tool.result == {error:false,lines:3}')"
check "a failed Grep keeps its output and error:true" "$(jqt '[.data.messages[] | select(.id=="e1-tg")][0].tool.result | .error==true and .text=="rg: bad regex"')"
grep -q hunter2 <<<"$OUT"; [[ $? -ne 0 ]]; check "Read file contents never leave through chat-history" $?
check "todos come from the newest TodoWrite (unknown status = pending)" "$(jqt '.data.todos == [{content:"Write tests",status:"completed",active:"Writing tests"},{content:"Ship",status:"in_progress",active:"Shipping"},{content:"Odd",status:"pending",active:""}]')"
check "the 5000-char Edit leaves the tool row text as before" "$(jqt '[.data.messages[] | select(.id=="e1-te")][0].text == "Edit: /p/a.kt"')"
mkdir -p "$HOME/.claude/skills/demoskill"; printf -- '---\nname: demoskill\ndescription: >\n  Does a demo thing.\n---\n' >"$HOME/.claude/skills/demoskill/SKILL.md"
api "chat-commands demo-app2" "482913"; check "chat-commands lists your skills with their hint" "$(jqt '.ok and (.data.commands | map(select(.name=="/demoskill" and .hint=="Does a demo thing.")) | length)==1')"
PD="$(tmux display-message -p -t "=demo-app2:" '#{pane_current_path}')"; mkdir -p "$PD/.claude" "$HOME/.claude"
printf '{"env":{"KEEP":"1"},"hooks":{"Stop":[]},"permissions":{"allow":["Read"]}}\n' >"$HOME/.claude/settings.json"; chmod 600 "$HOME/.claude/settings.json"
rm -f "$PD/.claude/settings.local.json" "$PD/.claude/settings.json"
api "permissions-get demo-app2" "482913"; check "permissions-get reads each scope; a missing file is empty" "$(jqt '.ok and .data.scopes.user.allow==["Read"] and .data.scopes.local.exists==false and .data.scopes.project.deny==[]')"
perm() { api "permissions-set demo-app2" "$(printf '482913\n%s' "$1")"; }
perm '{"scope":"local","op":"add","list":"allow","rule":"Bash(git status:*)"}'; check "permissions-set add creates the local file" "$(jqt '.ok')"
perm '{"scope":"local","op":"add","list":"allow","rule":"Bash(git status:*)"}'
check "add is deduplicated" "$(jq -e '.permissions.allow==["Bash(git status:*)"]' "$PD/.claude/settings.local.json" >/dev/null 2>&1; echo $?)"
perm '{"scope":"local","op":"edit","list":"allow","rule":"Bash(git status:*)","new":"Bash(git diff:*)"}'
perm '{"scope":"local","op":"move","list":"allow","rule":"Bash(git diff:*)","new":"deny"}'
check "edit then move: rule ends in deny only" "$(jq -e '.permissions.allow==[] and .permissions.deny==["Bash(git diff:*)"]' "$PD/.claude/settings.local.json" >/dev/null 2>&1; echo $?)"
perm '{"scope":"local","op":"mode","mode":"plan"}'; check "default mode set" "$(jq -e '.permissions.defaultMode=="plan"' "$PD/.claude/settings.local.json" >/dev/null 2>&1; echo $?)"
perm '{"scope":"local","op":"remove","list":"deny","rule":"Bash(git diff:*)"}'
check "remove empties the list" "$(jq -e '.permissions.deny==[]' "$PD/.claude/settings.local.json" >/dev/null 2>&1; echo $?)"
perm '{"scope":"user","op":"add","list":"ask","rule":"WebFetch"}'
check "user scope keeps env, hooks and other rules" "$(jq -e '.env.KEEP=="1" and (.hooks|has("Stop")) and .permissions.allow==["Read"] and .permissions.ask==["WebFetch"]' "$HOME/.claude/settings.json" >/dev/null 2>&1; echo $?)"
check "user settings stay mode 600" "$([[ "$(stat -c %a "$HOME/.claude/settings.json")" == 600 ]]; echo $?)"
for bad in '{"scope":"local","op":"add","list":"allow","rule":"Bash($(id))x"}' '{"scope":"local","op":"add","list":"allow","rule":"a b"}' '{"scope":"local","op":"add","list":"nope","rule":"Read"}' '{"scope":"../x","op":"add","list":"allow","rule":"Read"}' '{"scope":"local","op":"mode","mode":"bypassPermissions"}' 'not json'; do
  perm "$bad"; check "permissions-set refuses: $bad" "$(jqt '.ok==false')"
done
check "bad requests left the local file alone" "$(jq -e '.permissions.allow==[] and .permissions.deny==[]' "$PD/.claude/settings.local.json" >/dev/null 2>&1; echo $?)"
printf '{broken' >"$PD/.claude/settings.json"; perm '{"scope":"project","op":"add","list":"allow","rule":"Read"}'
check "invalid JSON file is refused" "$(jqt '.ok==false')"
check "invalid JSON file is left untouched" "$([[ "$(cat "$PD/.claude/settings.json")" == '{broken' ]]; echo $?)"
rm -f "$PD/.claude/settings.json"
api "chat-send demo-app2" $'482913\nline one\nline two'; check "chat send" "$(jqt '.ok and .data.sent')"
api "chat-history demo-app2" "482913"; check "chat history carries Claude's permission mode" "$(jqt '.ok and (.data.mode | IN("default","auto","plan","edits","bypass"))')"
tmux send-keys -t "=demo-app2:" -l "⏸ plan mode on (shift+tab to cycle)"; sleep 0.3
api "chat-history demo-app2" "482913"; check "mode read from the status line" "$(jqt '.data.mode=="plan"')"
api "keys demo-app2 BTab"; check "Shift+Tab is an allowed key" "$(jqt '.ok')"
tmux send-keys -t "=demo-app2:" C-u; tmux send-keys -t "=demo-app2:" -l "❯ 1. Yes, enable auto mode"; sleep 0.3
api "chat-history demo-app2" "482913"; check "a numbered menu on screen counts as a question" "$(jqt '.data.waiting==true')"
api "chat-send demo-app2" $'0\nhello'; check "chat send refused while a question is open" "$(jqt '.ok==false and .error.code=="session_waiting"')"
tmux send-keys -t "=demo-app2:" C-u; tmux send-keys -t "=demo-app2:" -l "enter to confirm · esc to cancel"; sleep 0.3
api "chat-history demo-app2" "0"; check "the folder-trust footer (lower case) counts as a question" "$(jqt '.data.waiting==true')"
printf '%s\n' ' ❯ 3. Type something else' ' enter to submit' >"$WORK/scr.free"
printf '%s\n' 'say 1. or Enter to confirm' '────────────────────' '❯ 1. fix the bug' '────────────────────' >"$WORK/scr.box"
printf '%s\n' '❯ earlier message' '────────────────────' ' Bash command' ' ❯ 1. Yes' '   2. No' >"$WORK/scr.perm"
dopen() { bash -c 'eval "$(grep "^WAIT_RE=" "$1"; sed -n "/^dialog_open() {/,/^}/p" "$1")"; dialog_open "$(cat "$2")"' _ "$HOME/bin/claude-setup.sh" "$1"; }
dopen "$WORK/scr.perm"; check "dialog_open: a permission question" $?
! dopen "$WORK/scr.free"; check "dialog_open: not a question's own text row" $?
! dopen "$WORK/scr.box"; check "dialog_open: not text in the chat or the input box" $?
tmux send-keys -t "=demo-app2:" C-u; tmux send-keys -t "=demo-app2:" -l "clear"; tmux send-keys -t "=demo-app2:" Enter; sleep 0.3
TF="$TD/99999999-0000-0000-0000-000000000000.jsonl"
echo '{"type":"assistant","uuid":"q9","timestamp":"2026-09-29T10:02:00Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_ask","name":"AskUserQuestion","input":{"questions":[{"question":"Colour?","header":"Colour","multiSelect":false,"options":[{"label":"Red","description":"warm"},{"label":"Blue","description":"cool"}]}]}}]}}' >>"$TF"
tmux send-keys -t "=demo-app2:" C-u; tmux send-keys -t "=demo-app2:" -l "❯ 1. Red"; sleep 0.3
api "chat-history demo-app2" "482913"
check "a pending AskUserQuestion comes back as data" "$(jqt '.data.waiting and (.data.ask|length)==1 and .data.ask[0].question=="Colour?" and (.data.ask[0].options|length)==2 and .data.ask[0].options[1].label=="Blue"')"
echo '{"type":"user","uuid":"q10","timestamp":"2026-09-29T10:02:05Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_ask","content":"ok"}]}}' >>"$TF"
api "chat-history demo-app2" "482913"; check "an answered question is gone" "$(jqt '.data.ask == null')"
tmux send-keys -t "=demo-app2:" C-u; tmux send-keys -t "=demo-app2:" -l "clear"; tmux send-keys -t "=demo-app2:" Enter; sleep 0.3
# chat-watch: long-poll on a token. wapi <session> <token> [seconds]; sets OUT and WSECS (elapsed).
wapi() { local t0=$SECONDS; OUT="$(CLAUDERC_WATCH_SECS="${3:-2}" SSH_ORIGINAL_COMMAND="chat-watch $1" "$HOME/bin/claude-launcher-api" <<<"$(printf '0\n%s' "$2")")"; RC=$?; WSECS=$((SECONDS - t0)); }
api "chat-history demo-app2" "0"; WH="$OUT"; WTOK="$(jq -r '.data.token' <<<"$WH")"
check "chat-history carries a token" "$([[ "$WTOK" =~ ^v1\.[0-9.]+\.[01]{2}[0-4]\.[0-9]+$ ]]; echo $?)"
wapi demo-app2 ""
check "chat-watch with no token answers at once like chat-history, with changed:true and the same token" "$(jqt '.ok and .data.changed==true and .data.token=="'"$WTOK"'"')"
check "...and the same messages as chat-history" "$([[ "$(jq -c '.data.messages' <<<"$OUT")" == "$(jq -c '.data.messages' <<<"$WH")" ]]; echo $?)"
wapi demo-app2 "$WTOK" 2
check "chat-watch with the current token waits, then answers changed:false" "$(jqt '.ok and .data.changed==false and .data.token=="'"$WTOK"'" and (.data|has("messages")|not)')"
check "...after the wait time (2-4 s)" "$([[ $WSECS -ge 2 && $WSECS -le 4 ]]; echo $?)"
( sleep 1; echo '{"type":"assistant","uuid":"w1","timestamp":"2026-09-29T10:03:00Z","message":{"role":"assistant","content":[{"type":"text","text":"watched reply"}]}}' >>"$TF" ) &
wapi demo-app2 "$WTOK" 10; wait
check "a new transcript line ends the wait with the new message within 4 s" "$(jqt '.data.changed==true and .data.messages[-1].text=="watched reply" and .data.token!="'"$WTOK"'"')"
check "...the wait was short" "$([[ $WSECS -le 4 ]]; echo $?)"
WTOK="$(jq -r '.data.token' <<<"$OUT")"
( sleep 1; tmux send-keys -t "=demo-app2:" C-u; tmux send-keys -t "=demo-app2:" -l "❯ 1. Red" ) &
wapi demo-app2 "$WTOK" 10; wait
check "the pane turning into a numbered menu ends the wait with waiting:true" "$(jqt '.data.changed==true and .data.waiting==true')"
tmux send-keys -t "=demo-app2:" C-u; tmux send-keys -t "=demo-app2:" -l "clear"; tmux send-keys -t "=demo-app2:" Enter; sleep 0.3
wapi demo-app2 'bad token; $(id)' 2
check "a token with odd characters is treated as empty" "$(jqt '.ok and .data.changed==true')"
api "chat-history demo-app2" "0"; WTOK="$(jq -r '.data.token' <<<"$OUT")"
for i in 1 2; do ( CLAUDERC_WATCH_SECS=6 SSH_ORIGINAL_COMMAND="chat-watch demo-app2" "$HOME/bin/claude-launcher-api" <<<"$(printf '0\n%s' "$WTOK")" >"$WORK/watch$i.out" ) & done
sleep 2; wapi demo-app2 "$WTOK" 6
check "a third watcher on one session gets retry:true at once" "$(jqt '.ok and .data.retry==true and .data.changed==false and .data.token==""')"
check "...without waiting" "$([[ $WSECS -le 2 ]]; echo $?)"
wait
check "the two watchers in the slots finish normally" "$(jq -s -e 'all(.[]; .ok and .data.changed==false)' "$WORK/watch1.out" "$WORK/watch2.out" >/dev/null 2>&1; echo $?)"
wapi demo-app2 "$WTOK" 2
check "a slot is free again afterwards" "$(jqt '.ok and (.data.retry|not)')"
api "chat-watch demo-app2 extra" "0"; check "chat-watch takes one session" "$(jqt '.error.code=="forbidden"')"
api "chat-watch ../x" "0"; check "chat-watch refuses ../x" "$(jqt '.error.code=="forbidden"')"
# A reader that has gone away: the heartbeat write fails and the watcher leaves, freeing its slot.
( CLAUDERC_WATCH_SECS=30 CLAUDERC_WATCH_BEAT=1 SSH_ORIGINAL_COMMAND="chat-watch demo-app2" "$HOME/bin/claude-launcher-api" <<<"$(printf '0\n%s' "$WTOK")" | true )
sleep 3
pgrep -f -- '--api chat-watch demo-app2' >/dev/null; [[ $? -ne 0 ]]; check "a watcher whose reader closed the pipe is gone within 3 s" $?
tmux new-session -d -s wkill -x 100 -y 30 cat; sleep 0.5
wapi wkill ""; KT="$(jq -r '.data.token' <<<"$OUT")"
( sleep 1; tmux kill-session -t =wkill ) &
wapi wkill "$KT" 20; wait
check "a killed session ends the watch with an error" "$(jqt '.ok==false and .error.code=="invalid_name"')"
check "...within 3 s" "$([[ $WSECS -le 3 ]]; echo $?)"
# Over 20,000 bytes is refused, never cut short and sent.
CLOG="$HOME/.local/state/claude-launcher/chat.log"; csent() { grep -c $'\tsend$' "$CLOG" 2>/dev/null || true; }
n0="$(csent)"
api "chat-send demo-app2" $'482913\n'"$(head -c 20001 /dev/zero | tr '\0' a)"
check "chat send: 20,001 bytes refused" "$(jqt '.ok==false and .error.code=="invalid_name" and (.error.message | contains("too long"))')"
[[ "$(csent)" == "$n0" ]]; check "chat send: ...and nothing sent" $?
api "chat-send demo-app2" $'482913\n'"$(head -c 20000 /dev/zero | tr '\0' a)"
check "chat send: exactly 20,000 bytes accepted" "$(jqt '.ok and .data.sent')"
tmux send-keys -t "=demo-app2:" C-u; tmux send-keys -t "=demo-app2:" -l "clear"; tmux send-keys -t "=demo-app2:" Enter; sleep 0.3
api "chat-send no-such-proj" $'482913\nhi'; check "chat send to a stopped session fails once, with one JSON line" "$([[ "$(wc -l <<<"$OUT")" == 1 ]] && jqt '.ok==false' || echo 1)"
echo "queue actions"
echo "0 1 * * * echo mine" >"$STUB_STATE/crontab"
QD="$HOME/.config/claude-launcher/queue"
for bad in "queue-star" "queue-star demo-app2" "queue-star demo-app2 maybe" "queue-star demo-app2 on extra" "queue-star demo-app2;id on" "queue-star -x on" \
  "queue-status x" "queue-on x" "queue-off x" "queue-log x" "queue-log --lines" "queue-log --lines 1000" "queue-log --lines x" "queue-log --lines 5 5" "queue-log --count 5"; do
  api "$bad"; check "runner refuses '$bad'" "$(jqt '.ok == false')"
done
api "queue-status"; check "queue-status: off by default, no chats" "$(jqt '.ok and .data.enabled==false and .data.parallel==1 and .data.max_5h==90 and .data.max_7d==95 and .data.chats==[]')"
api "queue-star demo-app2 on" "482913"; check "queue-star on with the PIN" "$(jqt '.ok and .data.starred==true and .data.session=="demo-app2"')"
api "sessions"; check "sessions carries the star" "$(jqt '(.data.sessions | map(select(.name=="demo-app2" and .starred==true)) | length)==1 and (.data.sessions | map(select(.name!="demo-app2" and .starred==true)) | length)==0')"
grep -q "^\* \* \* \* \* '$HOME/.local/bin/claude-queue' >/dev/null 2>&1 # clauderc-queue$" "$STUB_STATE/crontab"
check "first star adds the one-minute crontab line" $?
api "queue-star demo-app2 on" "482913"; [[ "$(grep -c '# clauderc-queue$' "$STUB_STATE/crontab")" == 1 ]] && jq -e '.stars==["demo-app2"]' "$QD/queue.json" >/dev/null 2>&1; check "starring twice keeps one line and one star" $?
[[ "$(stat -c %a "$QD")" == 700 && "$(stat -c %a "$QD/queue.json")" == 600 ]]; check "queue dir 700, files 600" $?
tmux new-session -d -s chat-20260101-000000-abcd sleep 600
api "queue-star chat-20260101-000000-abcd on" "482913"; check "queue-star: a general chat is refused" "$(jqt '.error.code=="invalid_name"')"
tmux kill-session -t "=chat-20260101-000000-abcd"
api "queue-star no-such-proj on" "482913"; check "queue-star: no such session refused" "$(jqt '.error.code=="invalid_name"')"
tmux new-session -d -s qbypass -x 100 -y 30 cat; sleep 0.3; tmux send-keys -t "=qbypass:" -l "⏵⏵ bypass permissions on (shift+tab to cycle)"; sleep 0.3
api "queue-star qbypass on" "482913"; check "queue-star: bypass permissions mode refused" "$(jqt '.error.code=="unsafe_mode"')"
tmux kill-session -t "=qbypass"
api "queue-on" "482913"; check "queue-on with the PIN" "$(jqt '.ok and .data.enabled==true and (.data.chats | map(.session)==["demo-app2"]) and .data.chats[0].state=="idle"')"
api "queue-off"; check "queue-off needs no PIN" "$(jqt '.ok and .data.enabled==false')"
api "queue-star demo-app2 off"; check "un-star needs no PIN" "$(jqt '.ok and .data.starred==false')"
api "queue-status"; check "...and the chat is gone from the list" "$(jqt '.data.chats==[]')"
grep -q '# clauderc-queue' "$STUB_STATE/crontab"; [[ $? -ne 0 ]]; check "last un-star removes the crontab line" $?
grep -q "^0 1 \* \* \* echo mine$" "$STUB_STATE/crontab"; check "...and leaves the owner's other lines" $?
api "sessions"; check "sessions: nothing starred any more" "$(jqt '(.data.sessions | map(select(.starred==true)) | length)==0 and (.data.sessions | map(has("starred")) | all)')"
# Log: names and events only, no chat text; rotation.
echo '{"type":"assistant","uuid":"qm1","timestamp":"2026-09-29T10:03:00Z","message":{"role":"assistant","content":[{"type":"text","text":"QUESTION: SECRETMARKERWORD"}]}}' >>"$TF"
api "queue-star demo-app2 on" "482913"; api "queue-log"
check "queue-log lists star/unstar/on/off events" "$(jqt '.ok and ([.data.lines[].event] | index("on") != null and index("off") != null and index("star") != null and index("unstar") != null) and (.data.lines[0] | has("ts") and has("session") and has("detail"))')"
api "queue-log --lines 2"; check "queue-log --lines 2 gives two" "$(jqt '.ok and (.data.lines | length)==2')"
api "queue-status"; ST_OUT="$OUT"; api "queue-log"
[[ "$ST_OUT$OUT" != *SECRETMARKERWORD* ]] && ! grep -rq SECRETMARKERWORD "$QD"; check "no transcript text in the log, the state or queue-status" $?
export CLAUDERC_QUEUE_LOG_MAX=200; api "queue-star demo-app2 on" "482913"; api "queue-star demo-app2 on" "482913"; unset CLAUDERC_QUEUE_LOG_MAX
[[ -s "$QD/log.1" && -s "$QD/log" && "$(stat -c %a "$QD/log")" == 600 ]]; check "log rotates to log.1 at the size limit (files stay 600)" $?
api "queue-star demo-app2 off"
# ---- Queue tick (tests 4-9 of docs/queue-design.md): private tmux sessions running `cat`, hand-written transcripts, fake clock. ----
echo "queue tick"
QT="$WORK/qt"; mkdir -p "$QT/repoA/a1" "$QT/repoA/a2" "$QT/repoB"; git -C "$QT/repoA" init -q; git -C "$QT/repoB" init -q
QSTATE="$QD/state.json"; QUC="$HOME/.config/claude-launcher/usage-cache/_main.json"; mkdir -p "$QD" "${QUC%/*}"; chmod 700 "$QD"
qtick() { CLAUDERC_NOW="$NOW" "$HOME/bin/claude-setup.sh" --queue-tick >/dev/null 2>&1; NOW=$((NOW + ${1:-200})); }   # tick at NOW, then move the clock on
qs() { jq -r ".\"$1\".$2 // empty" "$QSTATE" 2>/dev/null; }
qdir() { tmux display-message -p -t "=$1:" '#{pane_current_path}'; }
qtr() { echo "$HOME/.claude/projects/$(qdir "$1" | sed 's/[^A-Za-z0-9]/-/g')/$1.jsonl"; }
qsent() { local n; n="$(tmux capture-pane -p -J -S -200 -t "=$1:" | grep -c 'cLaudeRC queue\] Automatic turn' || true)"; echo $((n / 2)); }   # `cat` shows each paste twice (tty echo + its output)
qconf() { jq -nc --argjson st "$1" --argjson p "${2:-1}" '{enabled:true, parallel:$p, stars:$st}' >"$QD/queue.json"; }
qusage() { jq -nc --argjson ts "$NOW" --argjson f "$1" --argjson s "${2:-10}" --arg fr "${3:-}" '{ts:$ts, retry_until:0, five:$f, seven:$s, five_resets:(if $fr == "" then null else $fr end), seven_resets:null}' >"$QUC"; }
qfinish() { # qfinish <session> <stop_reason> <text>: Claude's reply lands, the file goes quiet
  jq -nc --arg t "$3" --arg st "$2" '{type:"assistant",uuid:"r",message:{role:"assistant",stop_reason:$st,content:[{type:"text",text:$t}]}}' >>"$(qtr "$1")"
  touch -d "@$((NOW - 150))" "$(qtr "$1")"
}
qreset() { # fresh sessions, transcripts and state
  tmux kill-session -t =qa1 2>/dev/null; tmux kill-session -t =qa2 2>/dev/null; tmux kill-session -t =qb 2>/dev/null
  rm -f "$QSTATE" "$QD/log" "$QD/log.1" "$QT/repoB/PLAN.md"
  for x in qa1:repoA/a1 qa2:repoA/a2 qb:repoB; do
    tmux new-session -d -s "${x%%:*}" -x 100 -y 30 -c "$QT/${x#*:}" cat
  done
  sleep 0.6
  for x in qa1 qa2 qb; do mkdir -p "$(dirname "$(qtr $x)")"; echo '{"type":"user","uuid":"u","message":{"role":"user","content":"hi"}}' >"$(qtr $x)"; done
}
qlog() { grep -c "	$1	$2" "$QD/log" 2>/dev/null || true; }
NOW=$(date +%s)

echo "queue tick: sends, parallel, same repo (test 4)"
qreset; qconf '["qa1","qa2","qb"]' 1; qusage 10
mkdir -p "$HOME/.config/claude-launcher/restart-all"; exec 8>>"$HOME/.config/claude-launcher/restart-all/lock"; flock 8
qtick 10; [[ "$(qsent qa1)" == 0 ]]; check "no turn starts while a save and restart runs" $?
exec 8>&-
qtick 10; qtick 10
[[ "$(qsent qa1)" == 1 && "$(qsent qa2)" == 0 && "$(qsent qb)" == 0 && "$(qs qa1 state)" == running ]]; check "parallel 1: the first chat gets the fixed text once, the others nothing" $?
qconf '["qa1","qa2","qb"]' 2; qtick 10
[[ "$(qsent qa2)" == 0 && "$(qsent qb)" == 1 && "$(qsent qa1)" == 1 ]]; check "parallel 2: the chat in the same checkout is skipped, the one in another repo goes" $?
[[ "$(qs qa1 repo)" == "$QT/repoA" && "$(qs qb repo)" == "$QT/repoB" ]]; check "the repo is the git top level (a1 and a2 share one)" $?
[[ "$(grep -h "QUEUE_MSG=" "$HOME/bin/claude-setup.sh")" != *@* && "$(grep -h "QUEUE_MSG=" "$HOME/bin/claude-setup.sh")" != */home/* ]]; check "the turn text carries no address or path" $?

echo "queue tick: completion and round-robin (test 5)"
qreset; qconf '["qa1","qa2","qb"]' 1; qusage 10
qtick 200
qfinish qa1 end_turn "All done."; qusage 10; qtick 200
[[ "$(qs qa1 state)" == running ]]; check "one tick of quiet is not enough" $?
qusage 10; qtick 200
[[ "$(qs qa1 state)" == idle && "$(qs qa1 turns)" == 1 && "$(qlog qa1 "done")" == 1 && "$(qs qa2 state)" == running ]]; check "two quiet ticks with end_turn: done, turns 1, the next chat (round-robin) starts" $?
qfinish qa2 end_turn "ok"; qusage 10; qtick 200; qusage 10; qtick 200
qfinish qb end_turn "ok"; qusage 10; qtick 200; qusage 10; qtick 200
[[ "$(awk -F'\t' '$3 == "sent" {printf "%s ", $2}' "$QD/log")" == "qa1 qa2 qb qa1 " ]]; check "send order over four turns: qa1 qa2 qb qa1" $?
qfinish qa1 tool_use "still working"; qusage 10; qtick 200; qusage 10; qtick 200
[[ "$(qs qa1 state)" == running ]]; check "a reply that is not end_turn does not finish the turn" $?

echo "queue tick: markers (test 6)"
qreset; qconf '["qb"]' 1; qusage 10
qtick 200; qfinish qb end_turn $'Stopped here.\nQUESTION: Which colour?'; qusage 10; qtick 200; qusage 10; qtick 200
[[ "$(qs qb state)" == question && "$(qsent qb)" == 1 ]]; check "a QUESTION: line parks the chat" $?
qusage 10; qtick 200; qusage 10; qtick 200
[[ "$(qsent qb)" == 1 ]]; check "...and it is skipped on later ticks" $?
jq -nc '{type:"assistant",uuid:"r2",message:{role:"assistant",stop_reason:"end_turn",content:[{type:"text",text:"Thanks, carrying on."}]}}' >>"$(qtr qb)"
qusage 10; qtick 200
[[ "$(qsent qb)" == 2 ]]; check "a newer reply without the marker makes it eligible again" $?
qfinish qb end_turn $'Plan is empty.\nQUEUE: nothing to do'; qusage 10; qtick 200; qusage 10; qtick 200
[[ "$(qs qb state)" == nothing ]]; check "QUEUE: nothing to do is recorded" $?
qusage 10; qtick 200; [[ "$(qsent qb)" == 2 ]]; check "...and skipped while PLAN.md is unchanged" $?
echo "- [ ] new task" >"$QT/repoB/PLAN.md"; qusage 10; qtick 200
[[ "$(qsent qb)" == 3 ]]; check "...until PLAN.md changes" $?

# Push alert on a change to question: the stub claude-push records its args (background call: wait for it).
cp "$HOME/.local/bin/claude-push" "$WORK/claude-push.real"
printf '#!/bin/sh\necho "$*" >>"%s/push-args"\n' "$WORK" >"$HOME/.local/bin/claude-push"; chmod +x "$HOME/.local/bin/claude-push"
rm -f "$WORK/push-args"
qreset; qconf '["qb"]' 1; qusage 10
qtick 200; qfinish qb end_turn $'Stopped here.\nQUESTION: Which colour?'; qusage 10; qtick 200; qusage 10; qtick 200
sleep 1; qusage 10; qtick 200; qusage 10; qtick 200; sleep 1
[[ "$(cat "$WORK/push-args" 2>/dev/null)" == "--alert qb question" ]]; check "moving to question calls claude-push --alert once, not on every tick" $?
cp "$WORK/claude-push.real" "$HOME/.local/bin/claude-push"; chmod +x "$HOME/.local/bin/claude-push"
echo "queue tick: usage and limits (test 7)"
qreset; qconf '["qb"]' 1; X=$((NOW + 3600)); qusage 91 10 "$(date -u -d "@$X" +%Y-%m-%dT%H:%M:%SZ)"
qtick 60
[[ "$(qsent qb)" == 0 && "$(qlog - limited)" == 1 && "$(jq -r ._limited_until "$QSTATE")" == $((X + 120)) ]]; check "5-hour at 91%: nothing sent, limited_until = reset + 120 s" $?
api "queue-status"; check "queue-status reports limited_until and the usage numbers" "$(jqt '.data.limited_until=='$((X + 120))' and .data.usage.five==91')"
NOW=$((X + 130)); qusage 20; qtick 10
[[ "$(qsent qb)" == 1 && "$(qlog - resumed)" == 1 ]]; check "clock past the reset with room: the turn goes out" $?
qreset; qconf '["qb"]' 1; qusage 20 96
qtick 10; [[ "$(qsent qb)" == 0 ]]; check "weekly at 96%: nothing sent" $?
qreset; qconf '["qb"]' 1; qusage 20; qtick 60
tmux send-keys -t "=qb:" -l "5-hour limit reached - resets 3pm"; sleep 0.3
qusage 20; qtick 10
[[ "$(qs qb state)" == limited && "$(qs qb resume)" == true ]]; check "usage-limit banner mid-turn: the chat is limited with resume set" $?
NOW=$((NOW + 1000)); qusage 20; qtick 10
[[ "$(tmux capture-pane -p -J -S -200 -t =qb: | grep -c 'Usage window reset: continue')" == 2 && "$(qsent qb)" == 1 && "$(qs qb state)" == running ]]; check "after the reset the chat gets the resume text, not the turn text" $?

echo "queue tick: owner activity (test 8)"
qreset; qconf '["qb"]' 1; qusage 10; CL="$HOME/.local/state/claude-launcher/chat.log"
printf '%s\tqb\tsend\n' "$(date -u -d "@$((NOW - 60))" +%Y-%m-%dT%H:%M:%SZ)" >>"$CL"
qtick 10; [[ "$(qsent qb)" == 0 ]]; check "a chat-send in the last 20 minutes: skipped" $?
(sleep 6) | tmux -C attach -t =qb >/dev/null 2>&1 &
sleep 1; NOW=$((NOW + 2000)); qusage 10; qtick 10
[[ "$(qsent qb)" == 0 ]]; check "an attached terminal: skipped" $?
wait; sleep 0.5; qusage 10; qtick 10
[[ "$(qsent qb)" == 1 ]]; check "old send and no terminal: goes" $?

echo "queue tick: failures (test 9)"
qreset; qconf '["qb"]' 1; qusage 10; NOW=$((NOW + 5000))
qusage 10; qtick 100; qusage 10; qtick 100   # sent, then 100 s with no new transcript line and an idle pane
[[ "$(qs qb state)" == backoff && "$(qs qb fails)" == 1 && "$(qs qb next_try)" -gt "$NOW" ]]; check "paste that never lands: backoff after the first failure" $?
[[ "$(qs qb next_try)" -gt "$NOW" && "$(qsent qb)" == 1 ]]; check "...and nothing is sent during the backoff" $?
NOW=$(( $(qs qb next_try) + 1 )); qusage 10; qtick 100; qusage 10; qtick 100
[[ "$(qsent qb)" == 2 && "$(qs qb fails)" == 2 && "$(qs qb state)" == backoff ]]; check "second failure: 60 minute backoff" $?
[[ "$(qs qb next_try)" -ge $((NOW - 100 + 3500)) ]]; check "...really about an hour" $?
NOW=$(( $(qs qb next_try) + 1 )); qusage 10; qtick 100; qusage 10; qtick 100
[[ "$(qs qb state)" == error && "$(qsent qb)" == 3 ]]; check "third failure: error" $?
NOW=$((NOW + 90000)); qusage 10; qtick 100; [[ "$(qsent qb)" == 3 ]]; check "an error chat is left alone" $?
api "queue-star qb off"; api "queue-star qb on" "482913"; qusage 10; qtick 100
[[ "$(qsent qb)" == 4 ]]; check "star off and on resets it" $?
api "queue-star qb off"

echo "queue tick: prompts, interrupts, errors, limits in replies, overrun (review fixes)"
qclear() { tmux kill-session -t =qb 2>/dev/null; tmux new-session -d -s qb -x 100 -y 30 -c "$QT/repoB" cat; sleep 0.6; }
qstat() { api "queue-status"; jq -r ".data.chats[] | select(.session==\"$1\") | .state" <<<"$OUT"; }
qevent() { printf '%s\t%s\t%s\n' "$(date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ)" "$2" "$3" >>"$CL"; }   # a chat.log line at a fake time
CL="$HOME/.local/state/claude-launcher/chat.log"
# 1. A prompt keeps the turn running (slot held), shows as needs_you, and the reply is read once it is answered.
qreset; qconf '["qb"]' 1; qusage 10; T0=$NOW
qtick 10
tmux send-keys -t "=qb:" -l "Do you want to proceed? (y/n)"; sleep 0.3
qusage 10; qtick 10
[[ "$(qs qb state)" == running && "$(qs qb waiting)" == true && "$(qstat qb)" == needs_you && "$(qlog qb needs_you)" == 1 ]]; check "a permission prompt: still running, flagged waiting, shown as needs_you, logged once" $?
qusage 10; qtick 10; [[ "$(qsent qb)" == 1 && "$(qlog qb needs_you)" == 1 ]]; check "...and no new turn goes in over it" $?
qclear; qusage 10; qtick 10
[[ "$(qsent qb)" == 0 && "$(qs qb state)" == running && -z "$(qs qb waiting)" ]]; check "answered 'No' (pane idle, no reply yet): the same turn goes on, no fresh turn is sent" $?
qfinish qb end_turn $'Asked and answered.\nQUESTION: Anything else?'; qusage 10; qtick 200; qusage 10; qtick 200
[[ "$(qs qb state)" == question ]]; check "approved, then the turn ends with QUESTION: it is parsed, not talked over" $?
# 2. A chat parked on a prompt while idle stays parked until the owner does something there.
qreset; qconf '["qb"]' 1; qusage 10
tmux send-keys -t "=qb:" -l "Continue? (y/n)"; sleep 0.3
qtick 10; [[ "$(qs qb state)" == needs_you && "$(qsent qb)" == 0 ]]; check "an idle chat showing a prompt is parked as needs_you" $?
SINCE="$(qs qb since)"; qclear; NOW=$((NOW + 3000)); qusage 10; qtick 10
[[ "$(qsent qb)" == 0 && "$(qs qb state)" == needs_you ]]; check "the prompt going away is not enough: still parked" $?
qevent $((SINCE + 5)) qb keys; NOW=$((NOW + 100)); qusage 10; qtick 10
[[ "$(qsent qb)" == 1 ]]; check "an owner event (keys) after it was parked frees it" $?
nk="$(grep -c $'\tkeys$' "$CL" || true)"; api "keys demo-app2 Enter"; [[ "$(grep -c $'\tkeys$' "$CL")" -gt "$nk" ]]; check "keys is written to the chat log" $?
# 3. Interrupt, API errors, rate limit error record, overrun: the turn ends; nothing is sent over it.
qreset; qconf '["qb"]' 1; qusage 10; qtick 100; T0=$((NOW - 100))
qevent $((T0 + 5)) qb interrupt; qusage 10; qtick 100
[[ "$(qs qb state)" == needs_you && -z "$(qs qb turn)" && "$(qsent qb)" == 1 ]]; check "owner pressed Esc (interrupt in chat.log): the turn ends and the chat is parked" $?
qusage 10; qtick 100; NOW=$((NOW + 5000)); qusage 10; qtick 100; [[ "$(qsent qb)" == 1 ]]; check "...and no new turn follows" $?
qreset; qconf '["qb"]' 1; qusage 10; qtick 100
jq -nc '{type:"assistant",uuid:"e1",isApiErrorMessage:true,error:"server_error",message:{role:"assistant",model:"<synthetic>",stop_reason:"stop_sequence",content:[{type:"text",text:"API Error: Connection lost mid-response."}]}}' >>"$(qtr qb)"
qusage 10; qtick 100
[[ "$(qs qb state)" == backoff && -z "$(qs qb turn)" ]]; check "Claude Code's API error record ends the turn (backoff)" $?
qreset; qconf '["qb"]' 1; qusage 10; qtick 100
jq -nc '{type:"assistant",uuid:"e2",isApiErrorMessage:true,error:"rate_limit",message:{role:"assistant",model:"<synthetic>",stop_reason:"stop_sequence",content:[{type:"text",text:"Limit reached"}]}}' >>"$(qtr qb)"
qusage 10; qtick 100
[[ "$(qs qb state)" == limited && "$(qs qb resume)" == true ]]; check "an API error record of kind rate_limit means limited, resume set" $?
qreset; qconf '["qb"]' 1; qusage 10; qtick 100
qfinish qb tool_use "still going"; NOW=$((NOW + 240 * 60 + 100)); qusage 10; qtick 100
[[ "$(qs qb state)" == needs_you && -z "$(qs qb turn)" && "$(qlog qb fail)" == 1 ]]; check "idle pane and no finished reply past max_turn_min: the turn is cut loose and parked" $?
qusage 10; qtick 100; [[ "$(qsent qb)" == 1 ]]; check "...and no turn is sent on top" $?
# 4. Limit words in Claude's own reply are not a limit.
qreset; qconf '["qb"]' 1; qusage 10; qtick 200
tmux send-keys -t "=qb:" -l "usage limit reached - resets 5pm"; sleep 0.3
qfinish qb end_turn $'We should say "usage limit reached" in the docs.\nQUESTION: Is that wording right?'; qusage 10; qtick 200; qusage 10; qtick 200
[[ "$(qs qb state)" == question && "$(qlog qb limited)" == 0 && "$(qs qb turns)" == 1 ]]; check "limit words in a finished reply: not limited, the QUESTION is kept" $?
# 5. A busy pane in the same checkout holds the repo and a slot.
qreset; qconf '["qa1","qa2","qb"]' 2; qusage 10
tmux send-keys -t "=qa1:" -l "working... (esc to interrupt)"; sleep 0.3
qtick 10; [[ "$(qsent qa2)" == 0 && "$(qsent qa1)" == 0 && "$(qsent qb)" == 1 ]]; check "owner working in qa1 (busy pane): qa2 in the same repo waits, qb goes, qa1 holds a slot" $?
qusage 10; qtick 10; [[ "$(qsent qb)" == 1 && "$(qsent qa2)" == 0 ]]; check "...and parallel 2 is not exceeded" $?
# 5b. Second review: reboots, marker spellings, flood guard, Esc record, resume reservation, waiting time, clock, transcript.
# A missing session leaves every park alone (a reboot before claude-autostart restores the sessions).
qreset; qconf '["qb"]' 1; qusage 10; qtick 200
qfinish qb end_turn $'Waiting on you.\nQUESTION: Which one?'; qusage 10; qtick 200; qusage 10; qtick 200
tmux kill-session -t =qb; qusage 10; qtick 100
[[ "$(qs qb state)" == question && "$(qstat qb)" == stopped ]]; check "no session: a parked QUESTION stays parked, shown as stopped" $?
qclear; qusage 10; qtick 100
[[ "$(qs qb state)" == question && "$(qsent qb)" == 0 && "$(qstat qb)" == question ]]; check "...and when the session is back it is still parked, no turn" $?
rm -f "$QSTATE"; qusage 10; qtick 100
[[ "$(qs qb state)" == question && "$(qsent qb)" == 0 ]]; check "a lost state file: the question in the newest reply still parks it" $?
qreset; qconf '["qb"]' 1; qusage 10; qtick 100
tmux kill-session -t =qb; qusage 10; qtick 100
[[ "$(qs qb state)" == needs_you && -z "$(qs qb turn)" ]]; check "session gone while a turn runs: parked, not forgotten" $?
qclear; NOW=$((NOW + 4000)); qusage 10; qtick 100
[[ "$(qsent qb)" == 0 ]]; check "...and no fresh turn after the session returns" $?
# Marker spellings.
for t in '`QUEUE: nothing to do`' 'QUEUE: nothing to do.' '**QUEUE: nothing to do**' '> QUEUE: nothing to do'; do
  qreset; qconf '["qb"]' 1; qusage 10; qtick 200; qfinish qb end_turn "Plan is done.
$t"; qusage 10; qtick 200; qusage 10; qtick 200
  [[ "$(qs qb state)" == nothing ]]; check "nothing-to-do spelled $t" $?
done
for t in '**QUESTION:** Which one?' '> QUESTION: Which one?' '`QUESTION: Which one?`'; do
  qreset; qconf '["qb"]' 1; qusage 10; qtick 200; qfinish qb end_turn "Stuck.
$t"; qusage 10; qtick 200; qusage 10; qtick 200
  [[ "$(qs qb state)" == question ]]; check "question spelled $t" $?
done
# Flood guard: three quick turns in a row with PLAN.md unchanged park the chat.
qreset; qconf '["qb"]' 1; qusage 10; qtick 60
for _ in 1 2 3; do qfinish qb end_turn "Checked, all fine."; qusage 10; qtick 60; qusage 10; qtick 60; done
[[ "$(qs qb state)" == nothing && "$(qsent qb)" == 3 ]]; check "three quick turns, PLAN.md unchanged: parked as nothing" $?
# Esc / "No" on a tool prompt: the real record shape ends the turn at once.
qreset; qconf '["qb"]' 1; qusage 10; qtick 100
jq -nc '{type:"assistant",uuid:"x1",message:{role:"assistant",stop_reason:"tool_use",content:[{type:"tool_use",id:"t1",name:"Bash",input:{command:"ls"}}]}}' >>"$(qtr qb)"
jq -nc '{type:"user",uuid:"x2",message:{role:"user",content:[{type:"text",text:"[Request interrupted by user for tool use]"}]}}' >>"$(qtr qb)"
# Real Claude Code appends bookkeeping records after it (seen on a real run): the interrupt record is not the last line.
for t in system last-prompt ai-title mode permission-mode session-owner; do jq -nc --arg t "$t" '{type:$t}' >>"$(qtr qb)"; done
qusage 10; qtick 100
[[ "$(qs qb state)" == needs_you && -z "$(qs qb turn)" ]]; check "the '[Request interrupted by user' record ends the turn and parks the chat" $?
qusage 10; qtick 100; [[ "$(qsent qb)" == 1 ]]; check "...with no new turn" $?
# A chat that will resume keeps its checkout reserved.
qreset; qconf '["qa1","qa2"]' 1; qusage 10; qtick 60
tmux send-keys -t "=qa1:" -l "5-hour limit reached - resets 3pm"; sleep 0.3
qusage 10; qtick 10
NOW=$((NOW + 1000)); qconf '["qa1","qa2"]' 2; qusage 10; qtick 10
[[ "$(qsent qa2)" == 0 && "$(tmux capture-pane -p -J -S -200 -t =qa1: | grep -c 'Usage window reset: continue')" == 2 ]]; check "limited with resume: the other chat in the same repo waits, the resumer goes first" $?
# Time spent waiting on a prompt does not count towards max_turn_min.
qreset; qconf '["qb"]' 1; qusage 10; qtick 10
tmux send-keys -t "=qb:" -l "Proceed? (y/n)"; sleep 0.3
qusage 10; qtick $((5 * 3600)); qusage 10; qtick 10
qclear; qusage 10; qtick 10
[[ "$(qs qb state)" == running && -n "$(qs qb turn)" ]]; check "five hours spent on a prompt: not an overrun once answered" $?
# The clock going backwards.
qreset; qconf '["qb"]' 1; NOW=$((NOW + 99999)); qusage 99; NOW=$((NOW - 99999)); qtick 10
[[ "$(qsent qb)" == 1 ]]; check "a usage cache stamped in the future is stale, not a limit" $?
qreset; qconf '["qb"]' 1; qusage 10; jq -nc --argjson t "$((NOW + 1000000000))" '{_limited_until:$t}' >"$QSTATE"; qtick 10
[[ "$(jq -r ._limited_until "$QSTATE")" -le $((NOW + 8 * 86400)) && "$(qsent qb)" == 0 ]]; check "a limited_until far in the future is clamped to a window" $?
qreset; qconf '["qb"]' 1; qusage 10; jq -nc --argjson t "$((NOW + 1000000000))" '{qb:{state:"backoff",fails:1,next_try:$t}}' >"$QSTATE"; qtick 10
[[ "$(qs qb next_try)" -le $((NOW + 3600)) && "$(qsent qb)" == 0 ]]; check "a backoff time far in the future is clamped to an hour" $?
# The turn's own transcript, not the newest file in the folder.
qreset; qconf '["qb"]' 1; qusage 10; qtick 200
jq -nc '{type:"assistant",uuid:"o1",message:{role:"assistant",stop_reason:"tool_use",content:[{type:"text",text:"other conversation"}]}}' >"$(dirname "$(qtr qb)")/other.jsonl"
qfinish qb end_turn "All done."; qusage 10; qtick 200; qusage 10; qtick 200
[[ "$(qlog qb "done")" == 1 ]]; check "a newer transcript file in the folder does not hide the turn's own reply" $?
rm -f "$(dirname "$(qtr qb)")/other.jsonl"
grep -q 'timeout 55 ' "$SERVER/claude-queue"; check "claude-queue gives a tick at most 55 seconds" $?
# 6. queue-off while a tick holds the lock answers at once; a tick sees the switch before it pastes.
qreset; qconf '["qb"]' 1
flock "$QD/lock" sleep 8 & HOLD=$!
sleep 0.3; t0=$(date +%s); api "queue-off"; t1=$(date +%s)
check "queue-off while a tick holds the lock: answers, not 'busy'" "$(jqt '.ok and .data.enabled==false')"
((t1 - t0 < 6)); check "...within a few seconds" $?
kill $HOLD 2>/dev/null; wait $HOLD 2>/dev/null
qusage 10; qtick 10; [[ "$(qsent qb)" == 0 ]]; check "a switched-off queue sends nothing" $?
# 7. The usage fetch: one call, cached 120 s, token only on stdin, nulls tolerated.
mkdir -p "$HOME/.claude"; printf '{"claudeAiOauth":{"accessToken":"tok-SECRETUSAGE","expiresAt":99999999999999}}' >"$HOME/.claude/.credentials.json"
rm -f "$QUC" "$STUB_STATE/usage-config" "$STUB_STATE/usage-argv"; qreset; qconf '["qb"]' 1
qtick 10
[[ "$(wc -l <"$STUB_STATE/usage-argv")" == 1 ]] && jq -e '.five==42 and .seven==7.5 and .five_resets=="2026-10-01T22:00:00Z"' "$QUC" >/dev/null; check "no cache: one call, five/seven and the reset times cached" $?
! grep -q SECRETUSAGE "$STUB_STATE/usage-argv" && grep -q SECRETUSAGE "$STUB_STATE/usage-config"; check "...the token went through curl's stdin config, not argv" $?
qtick 10; [[ "$(wc -l <"$STUB_STATE/usage-argv")" == 1 ]]; check "a second tick inside 120 s does not call again" $?
rm -f "$HOME/.claude/.credentials.json" "$STUB_STATE/usage-config" "$STUB_STATE/usage-argv"
tmux kill-session -t =qa1 2>/dev/null; tmux kill-session -t =qa2 2>/dev/null; tmux kill-session -t =qb 2>/dev/null
rm -f "$QD/queue.json" "$QSTATE" "$QUC"

# ---- Inbox (tests 1-5 of docs/ultimate-design.md): fake panes (`cat`, started as "cat # claude" so they count as Claude
# sessions), hand-written transcripts, a hand-written queue state, gh stub fixtures, a fake clock (CLAUDERC_NOW). ----
echo "inbox: runner (test 1)"
for bad in "inbox x" "inbox --refresh" "inbox-dismiss" "inbox-dismiss pr-zz 123" "inbox-dismiss pr-3f9a0c1d2e4b" \
  "inbox-dismiss PR-3f9a0c1d2e4b a1b2c3d4e5f6" "inbox-dismiss pr-3f9a0c1d2e4b A1B2C3D4E5F6" "inbox-dismiss pr-3f9a0c1d2e4b a1b2c3d4e5f6 x" \
  "inbox-dismiss pr-3f9a0c1d2e4b a1b2c3d4e5f;" "inbox-dismiss -pr-3f9a0c1d2e4b a1b2c3d4e5f6" "inbox-dismiss toolongkindx-3f9a0c1d2e4b a1b2c3d4e5f6" \
  "act pr-3f9a0c1d2e4b approve a1b2c3d4e5f6;id" "briefing-schedule 7:05 X" "briefing-schedule 07:10 America/Chicago"; do
  api "$bad"; check "runner refuses '$bad'" "$(jqt '.ok == false and .error.code == "forbidden"')"
done
ID="$HOME/.config/claude-launcher/inbox"; P="$HOME/projects"; IBX="$WORK/ibx"
export CLAUDERC_NOW; CLAUDERC_NOW=$(date +%s)
ibx() { jq -c --arg k "$1" --arg s "$2" '[.data.items[] | select(.kind == $k and .scope == $s)]' <<<"$OUT"; }   # items of a kind and scope
ibq() { jq -e --arg k "$1" --arg s "$2" "[.data.items[] | select(.kind == \$k and .scope == \$s)] | $3" >/dev/null 2>&1 <<<"$OUT"; echo $?; }
ibperm() { # ibperm <session>: a fake permission prompt in the pane (cat echoes each line twice, which WAIT_RE doesn't mind)
  local l
  for l in "Bash command" "  echo SECRETINBOXWORD" "Do you want to proceed?" "❯ 1. Yes" "  2. Yes, and don't ask again" "  3. No"; do
    tmux send-keys -t "=$1:" -l "$l"; tmux send-keys -t "=$1:" Enter
  done
  sleep 0.3
}
mkdir -p "$IBX/p1" "$IBX/p2" "$IBX/p3"
for x in ibp1:p1 ibp2:p2 ibp3:p3; do tmux new-session -d -s "${x%%:*}" -x 200 -y 40 -c "$IBX/${x#*:}" "cat # claude"; done
sleep 0.5
for x in ibp1 ibp2 ibp3; do mkdir -p "$(dirname "$(qtr $x)")"; done
# ibp1: one tool call answered, then a pending Bash call. ibp2: only the answered one. ibp3: not waiting.
{ jq -nc '{type:"assistant",message:{content:[{type:"tool_use",id:"toolu_old",name:"Read",input:{file_path:"/x/SECRETINBOXWORD"}}]}}'
  jq -nc '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"toolu_old",content:"SECRETINBOXWORD"}]}}'
  jq -nc '{type:"assistant",message:{content:[{type:"text",text:"SECRETINBOXWORD"},{type:"tool_use",id:"toolu_01pending",name:"Bash",input:{command:"echo SECRETINBOXWORD"}}]}}'
} >"$(qtr ibp1)"
head -n 2 "$(qtr ibp1)" >"$(qtr ibp2)"
ibperm ibp1; ibperm ibp2; tmux send-keys -t "=ibp3:" -l "hello SECRETINBOXWORD"; tmux send-keys -t "=ibp3:" Enter; sleep 0.3
api "inbox"
check "inbox answers {now, gh_age, stale, count, items}" "$(jqt '.ok and (.data | keys) == ["count","gh_age","items","now","stale"] and .data.count == (.data.items | length) and .data.now == '"$CLAUDERC_NOW"'')"
check "every item has exactly the doc's fields" "$(jqt '.data.items | all(keys == ["actions","fp","id","kind","number","run","scope","session","since","text","title"])')"
echo "inbox: prompts (test 2)"
check "a permission prompt with a pending tool_use: one prompt item, 'wants to use Bash', approve/deny offered" \
  "$(ibq prompt ibp1 'length == 1 and .[0].text == "wants to use Bash" and .[0].actions == ["open","approve","deny","dismiss"] and .[0].session == "ibp1" and (.[0].id | test("^prompt-[0-9a-f]{12}$")) and (.[0].fp | test("^[0-9a-f]{12}$")) and .[0].since == '"$CLAUDERC_NOW"' and .[0].number == null and .[0].run == null and .[0].title == null')"
check "...without a pending tool_use: open only" "$(ibq prompt ibp2 'length == 1 and .[0].text == "is waiting for an answer" and .[0].actions == ["open","dismiss"]')"
check "...a pane that isn't waiting: no item" "$(ibq prompt ibp3 'length == 0')"
[[ "$OUT" != *SECRETINBOXWORD* && "$OUT" != *echo* && "$OUT" != */x/* ]] && ! grep -rq SECRETINBOXWORD "$ID"; check "no pane text, tool input or reply text in the answer or the inbox files" $?
P1="$(ibx prompt ibp1)"; T0=$CLAUDERC_NOW
CLAUDERC_NOW=$((T0 + 60)); api "inbox"
[[ "$(ibx prompt ibp1)" == "$P1" ]]; check "the same prompt a minute later: same id, fp and since (first seen)" $?
jq -nc '{type:"assistant",message:{content:[{type:"tool_use",id:"toolu_02next",name:"Edit",input:{file_path:"/x/y"}}]}}' >>"$(qtr ibp1)"
api "inbox"
check "a new pending tool_use: same id, new fp, the new tool, since starts again" \
  "$(ibq prompt ibp1 '.[0].id == '"$(jq '.[0].id' <<<"$P1")"' and .[0].fp != '"$(jq '.[0].fp' <<<"$P1")"' and .[0].text == "wants to use Edit" and .[0].since == '"$CLAUDERC_NOW"'')"
cp "$(qtr ibp1)" "$(qtr ibp3)"; tmux send-keys -t "=ibp3:" -l "Continue? (y/n)"; tmux send-keys -t "=ibp3:" Enter; sleep 0.3
api "inbox"
check "a y/n question that isn't a permission prompt: open only, even with a pending tool_use" "$(ibq prompt ibp3 'length == 1 and .[0].actions == ["open","dismiss"] and .[0].text == "is waiting for an answer"')"
[[ "$(stat -c %a "$ID")" == 700 && "$(stat -c %a "$ID/seen")" == 600 && "$(stat -c %a "$ID/gh.json")" == 600 ]]; check "inbox dir 700, files 600" $?

echo "inbox: queue states (test 3)"
jq -nc '{enabled:true, stars:["iqq","iqn","iqe","iqs","iqi"]}' >"$QD/queue.json"
jq -nc '{iqq:{state:"question",since:1000,note:"asked you"}, iqn:{state:"needs_you",since:1001,note:"interrupted"},
  iqe:{state:"error",since:1002,note:"paste failed"}, iqs:{state:"question",since:1003,note:"asked you",gone:true}, iqi:{state:"idle",since:1004}}' >"$QSTATE"
tmux new-session -d -s iqn sleep 600
api "inbox"
check "queue question -> question item 'asked you a question', no session to open" "$(ibq question iqq 'length == 1 and .[0].text == "asked you a question" and .[0].session == null and .[0].since == 1000 and .[0].actions == ["open","dismiss"] and (.[0].id | test("^question-[0-9a-f]{12}$"))')"
check "needs_you -> parked with the queue note, session when it runs" "$(ibq parked iqn 'length == 1 and .[0].text == "interrupted" and .[0].session == "iqn" and (.[0].id | test("^parked-[0-9a-f]{12}$"))')"
check "error -> parked with the note" "$(ibq parked iqe 'length == 1 and .[0].text == "paste failed"')"
check "a gone session -> parked 'session not running'" "$(ibq parked iqs 'length == 1 and .[0].text == "session not running" and .[0].session == null')"
check "an idle chat -> nothing" "$(jqt '[.data.items[] | select(.scope == "iqi")] | length == 0')"
check "sorted: prompt, question, parked, then oldest first" "$(jqt '[.data.items[] | {k:({"prompt":0,"question":1,"parked":2,"pr":3,"build":4,"login":5}[.kind]), s:.since}] | . == sort_by([.k, .s])')"
check "...parked in since order" "$(jqt '[.data.items[] | select(.kind == "parked") | .scope] == ["iqn","iqe","iqs"]')"
tmux kill-session -t =iqn

echo "inbox: PRs, builds, cache, logins (test 4)"
while read -r n u; do mkdir -p "$P/$n"; git -C "$P/$n" init -q; git -C "$P/$n" remote add origin "$u"; done <<'EOF'
ia https://github.com/demo-user/inbox-a.git
ib git@github.com:demo-user/inbox-b.git
ic https://github.com/other-owner/inbox-c.git
id https://gitlab.com/demo-user/inbox-d.git
EOF
git -C "$P/ib" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
GS="$STUB_STATE"
jq -nc '{number:0, title:"t", headRefOid:"h", isDraft:false, mergeable:"MERGEABLE", isCrossRepository:false, baseRefName:"main", updatedAt:"2026-11-20T10:00:00Z",
  statusCheckRollup:[{__typename:"CheckRun",name:"build",status:"COMPLETED",conclusion:"SUCCESS"},{__typename:"StatusContext",context:"ci",state:"SUCCESS"}]} as $b
  | [$b + {number:1, title:"Green one", headRefOid:"aaa1"}, $b + {number:2, isDraft:true}, $b + {number:3, isCrossRepository:true},
     $b + {number:4, mergeable:"UNKNOWN"}, $b + {number:5, statusCheckRollup:[{__typename:"CheckRun",conclusion:"SUCCESS"},{__typename:"CheckRun",conclusion:"FAILURE"}]},
     $b + {number:6, statusCheckRollup:[]}, $b + {number:7, baseRefName:"dev"}, $b + {number:8, statusCheckRollup:[{__typename:"CheckRun",status:"IN_PROGRESS",conclusion:""}]},
     $b + {number:10, updatedAt:"2026-11-21T10:00:00Z", statusCheckRollup:[{__typename:"CheckRun",conclusion:"SKIPPED"},{__typename:"CheckRun",conclusion:"NEUTRAL"},{__typename:"CheckRun",conclusion:"SUCCESS"}]}]' >"$GS/gh-prs-demo-user_inbox-a.json"
ibruns() { jq -nc '[{databaseId:101,workflowName:"build",status:"completed",conclusion:"failure",headSha:"x",createdAt:"2026-11-20T12:00:00Z"},
  {databaseId:100,workflowName:"build",status:"completed",conclusion:"success",headSha:"x",createdAt:"2026-11-20T11:00:00Z"},
  {databaseId:201,workflowName:"lint",status:"completed",conclusion:"success",headSha:"x",createdAt:"2026-11-20T12:00:00Z"},
  {databaseId:200,workflowName:"lint",status:"completed",conclusion:"failure",headSha:"x",createdAt:"2026-11-20T11:00:00Z"},
  {databaseId:301,workflowName:"deploy",status:"in_progress",conclusion:"",headSha:"x",createdAt:"2026-11-20T13:00:00Z"},
  {databaseId:300,workflowName:"deploy",status:"completed",conclusion:"timed_out",headSha:"x",createdAt:"2026-11-20T10:00:00Z"}]' | jq -c "$1"; }
ibruns . >"$GS/gh-runs-demo-user_inbox-a.json"
jq -nc '[{number:9, title:"On trunk", headRefOid:"bbb9", isDraft:false, mergeable:"MERGEABLE", isCrossRepository:false, baseRefName:"trunk",
  updatedAt:"2026-11-20T09:00:00Z", statusCheckRollup:[{__typename:"CheckRun",conclusion:"SUCCESS"}]}]' >"$GS/gh-prs-demo-user_inbox-b.json"
cp "$GS/gh-prs-demo-user_inbox-b.json" "$GS/gh-prs-other-owner_inbox-c.json"
mkdir -p "$HOME/.config/claude-launcher/workers/iw/home"; echo '{"kind":"claude"}' >"$HOME/.config/claude-launcher/workers/iw/meta.json"
tmux new-session -d -s ia sleep 600
rm -f "$GS/gh-calls"; CLAUDERC_NOW=$((CLAUDERC_NOW + 301)); api "inbox"
check "a green own PR -> pr item with the doc's text, title, since, session and actions" \
  "$(ibq pr demo-user/inbox-a '(map(.number) | sort) == [1,10] and ((.[] | select(.number == 1)) as $p | $p.text == "#1 ready to merge · 2 checks green" and $p.title == "Green one" and $p.since == '"$(date -u -d 2026-11-20T10:00:00Z +%s)"' and $p.session == "ia" and $p.actions == ["merge","open","dismiss"] and $p.run == null and ($p.id | test("^pr-[0-9a-f]{12}$")))')"
check "...draft, fork, UNKNOWN mergeable, a FAILURE check, empty rollup, other base, a pending check -> none" "$(ibq pr demo-user/inbox-a 'map(.number) | (index(2), index(3), index(4), index(5), index(6), index(7), index(8)) == null')"
check "SKIPPED and NEUTRAL checks count as green" "$(ibq pr demo-user/inbox-a 'map(select(.number == 10)) | .[0].text == "#10 ready to merge · 3 checks green"')"
check "another owner's repo -> nothing, not even a gh call" "$([[ "$(ibx pr other-owner/inbox-c)" == "[]" ]] && ! grep -q 'other-owner\|gitlab\|inbox-d' "$GS/gh-calls"; echo $?)"
grep -q -- 'run list -R demo-user/inbox-b -b trunk ' "$GS/gh-calls" && grep -q -- 'run list -R demo-user/inbox-a -b main ' "$GS/gh-calls" && [[ "$(ibq pr demo-user/inbox-b 'length == 1 and .[0].session == null')" == 0 ]]
check "the default branch comes from origin/HEAD (trunk), else main" $?
check "newest completed run failed -> build item; an older failure under a newer green -> none" \
  "$(ibq build demo-user/inbox-a '(map(.text) | sort) == ["build failed on main","deploy failed on main"] and (map(select(.text | startswith("build"))) | .[0].run == 101 and .[0].number == null and .[0].actions == ["open","dismiss"] and (.[0].id | test("^build-[0-9a-f]{12}$")))')"
check "Claude signed out and a worker without a login -> login items" \
  "$(ibq login claude 'length == 1 and .[0].text == "Claude sign-in failed" and .[0].session == null')"
check "...the worker" "$(ibq login iw 'length == 1 and .[0].text == "worker sign-in failed" and (.[0].id | test("^login-[0-9a-f]{12}$"))')"
check "...GitHub signed in: no GitHub item, gh_age 0, not stale" "$(jqt '([.data.items[] | select(.kind == "login" and .scope == "github")] | length == 0) and .data.gh_age == 0 and .data.stale == false')"
check "items sorted by kind, then oldest first" "$(jqt '[.data.items[] | {k:({"prompt":0,"question":1,"parked":2,"pr":3,"build":4,"login":5}[.kind]), s:.since}] | . == sort_by([.k, .s])')"
NC="$(wc -l <"$GS/gh-calls")"
CLAUDERC_NOW=$((CLAUDERC_NOW + 200)); api "inbox"
[[ "$(wc -l <"$GS/gh-calls")" == "$NC" ]] && [[ "$(jqt '.data.gh_age == 200')" == 0 ]]; check "a second call within 5 minutes makes no gh call (gh_age 200)" $?
ibruns '[{databaseId:102,workflowName:"build",status:"completed",conclusion:"success",headSha:"y",createdAt:"2026-11-20T14:00:00Z"}] + .' >"$GS/gh-runs-demo-user_inbox-a.json"
CLAUDERC_NOW=$((CLAUDERC_NOW + 101)); api "inbox"
[[ "$(wc -l <"$GS/gh-calls")" -gt "$NC" ]]; check "after 5 minutes it calls gh again" $?
check "a newer green run of the workflow clears its build item" "$(ibq build demo-user/inbox-a 'map(.text) == ["deploy failed on main"]')"
echo 3 >"$GS/gh-sleep-demo-user_inbox-b"; CLAUDERC_NOW=$((CLAUDERC_NOW + 301))
CLAUDERC_INBOX_GH_TIMEOUT=1 api "inbox"
[[ "$(ibq pr demo-user/inbox-b 'length == 1 and .[0].number == 9')" == 0 && "$(jqt '.data.stale == true')" == 0 ]]
check "a repo that times out keeps its old entry and marks the answer stale" $?
jq -e '.repos["demo-user/inbox-b"].stale == true and .repos["demo-user/inbox-a"].stale == false' "$ID/gh.json" >/dev/null; check "...only that repo is stale in gh.json" $?
rm -f "$GS/gh-sleep-demo-user_inbox-b"
mv "$GS/gh_token" "$WORK/gh_token.inbox"; CLAUDERC_NOW=$((CLAUDERC_NOW + 301)); api "inbox"
[[ "$(ibq login github 'length == 1 and .[0].text == "GitHub sign-in failed"')" == 0 && "$(jqt '[.data.items[] | select(.kind == "pr" or .kind == "build")] | length == 0')" == 0 ]]
check "GitHub signed out -> 'GitHub sign-in failed', and no PR items from old data" $?
mv "$WORK/gh_token.inbox" "$GS/gh_token"; CLAUDERC_NOW=$((CLAUDERC_NOW + 301)); api "inbox"

echo "inbox: dismiss (test 5)"
PR1="$(jq -c '[.data.items[] | select(.kind == "pr" and .number == 1)][0]' <<<"$OUT")"
I1="$(jq -r .id <<<"$PR1")"; F1="$(jq -r .fp <<<"$PR1")"; C0="$(jq .data.count <<<"$OUT")"
api "inbox-dismiss $I1 $F1"
check "inbox-dismiss answers {count}, one less" "$(jqt '.ok and (.data | keys) == ["count"] and .data.count == '"$((C0 - 1))"'')"
api "inbox"; check "...and the item is hidden" "$(ibq pr demo-user/inbox-a 'map(.number) == [10]')"
api "inbox-dismiss $I1 $F1"; [[ "$(grep -c "^$I1" "$ID/dismissed")" == 1 && "$(stat -c %a "$ID/dismissed")" == 600 ]]; check "dismissing twice keeps one line (file 600)" $?
api "inbox-dismiss prompt-000000000000 000000000000"; check "an unknown id can be dismissed (harmless)" "$(jqt '.ok and .data.count == '"$((C0 - 1))"'')"
jq -c 'map(if .number == 1 then .headRefOid = "aaa2" else . end)' "$GS/gh-prs-demo-user_inbox-a.json" >"$GS/x.json" && mv "$GS/x.json" "$GS/gh-prs-demo-user_inbox-a.json"
CLAUDERC_NOW=$((CLAUDERC_NOW + 301)); api "inbox"
check "a new head commit (new fp) shows it again, same id" "$(ibq pr demo-user/inbox-a 'map(select(.number == 1)) | length == 1 and .[0].id == "'"$I1"'" and .[0].fp != "'"$F1"'"')"
P3I="$(jq -r '[.data.items[] | select(.kind == "prompt" and .scope == "ibp1")][0] | "\(.id) \(.fp)"' <<<"$OUT")"
api "inbox-dismiss $P3I"; api "inbox"; check "a dismissed prompt is hidden" "$(ibq prompt ibp1 'length == 0')"
jq -nc '{type:"assistant",message:{content:[{type:"tool_use",id:"toolu_03",name:"Write",input:{}}]}}' >>"$(qtr ibp1)"
api "inbox"; check "...a new prompt in that chat shows again" "$(ibq prompt ibp1 'length == 1 and .[0].text == "wants to use Write"')"
CLAUDERC_NOW=$((CLAUDERC_NOW + 8 * 86400)); api "inbox"
! grep -q "^$I1" "$ID/dismissed" && ! grep -q "^prompt-000000000000" "$ID/dismissed"; check "dismissals are pruned after 7 days" $?

for x in ibp1 ibp2 ibp3 ia; do tmux kill-session -t "=$x" 2>/dev/null; done
rm -rf "$P/ia" "$P/ib" "$P/ic" "$P/id" "$IBX" "$HOME/.config/claude-launcher/workers/iw" "$ID" "$GS"/gh-prs-* "$GS"/gh-runs-* "$GS/gh-calls"
rm -f "$QD/queue.json" "$QSTATE"
unset CLAUDERC_NOW

api "chat-open demo-app2" "000000"; check "any PIN line is accepted (PIN removed)" "$(jqt '.ok')"
grep -q "482913\|line one" "$HOME/.local/state/claude-launcher/api.log" "$HOME/.local/state/claude-launcher/chat.log"; [[ $? -ne 0 ]]; check "PIN and message text never logged" $?
grep -q "send" "$HOME/.local/state/claude-launcher/chat.log"; check "chat access log records opens and sends" $?
api "chat-history demo-app2 extra"; check "chat-history takes one session" "$(jqt '.error.code=="forbidden"')"
# chat-changes (SCRIPT_API 59): the session folder's diff against HEAD, read-only.
CG="$WORK/chg-repo"; mkdir -p "$CG/sub"
( cd "$CG" && git init -q -b main && printf 'one\ntwo\n' >app.txt && printf 'A=1\n' >.env && printf 'k\n' >sub/server.key &&
  head -c 300000 /dev/zero | tr '\0' '\n' >big.txt && git add -A && git commit -qm init &&
  printf 'one\ntwo\nthree\n' >app.txt && printf 'A=2\n' >.env && printf 'k2\n' >sub/server.key &&
  seq -f 'a fairly long changed line of text for the patch size %g' 1 6000 >big.txt && printf 'n\n' >new-file.txt &&
  git config core.fsmonitor "touch $WORK/fsmonitor-ran" && git config diff.external "touch $WORK/extdiff-ran" )
GITIDX0="$(stat -c %Y.%s "$CG/.git/index")"
tmux new-session -d -s chgs -c "$CG/sub" cat; CN="$WORK/chg-plain"; mkdir -p "$CN"; tmux new-session -d -s chgn -c "$CN" cat; sleep 0.5
api "chat-changes chgs" ""
check "chat-changes: stat, branch and a + line in the patch" "$(jqt '.ok and .data.git and .data.branch=="main" and (.data.stat|contains("changed")) and ([.data.files[] | select(.path=="app.txt")][0] | .added==1 and .removed==0 and .hidden==false and .cut==false and (.patch|contains("\n+three")))')"
check "...a .env and a .key file are hidden: stat only, no patch" "$(jqt '[.data.files[] | select(.path==".env" or .path=="sub/server.key")] | length==2 and all(.hidden and .patch==null)')"
check "...untracked files by name only" "$(jqt '.data.untracked==["new-file.txt"]')"
check "...a patch over the cap is stat only with cut" "$(jqt '[.data.files[] | select(.path=="big.txt")][0] | .cut and .patch==null and .added==6000')"
grep -q "A=2" <<<"$OUT"; [[ $? -ne 0 ]]; check "...the hidden file's contents never appear" $?
[[ ! -e "$WORK/fsmonitor-ran" && ! -e "$WORK/extdiff-ran" ]]; check "...repo-configured fsmonitor and external diff never run" $?
[[ "$(stat -c %Y.%s "$CG/.git/index")" == "$GITIDX0" ]]; check "...the index is not written" $?
# 14 files with a ~17 KB patch each: each fits the per-file cap, together they pass 200 KB.
( cd "$CG" && for i in $(seq 1 14); do seq -f "file $i line with some padding text to grow the patch %g" 1 150 >"f$i.txt"; done && git -c core.fsmonitor= add f*.txt && git -c core.fsmonitor= commit -qm more &&
  for i in $(seq 1 14); do seq -f "changed $i line with some padding text to grow the patch %g" 1 150 >"f$i.txt"; done )
api "chat-changes chgs" ""
check "...over 200 KB in all: later files stat only, cut_total" "$(jqt '.data.cut_total and ([.data.files[] | select(.path|startswith("f")) | select(.patch==null and .cut)] | length) >= 1 and ([.data.files[] | .patch // "" | length] | add) <= 204800')"
api "chat-changes chgn" ""; check "chat-changes in a folder that isn't a repo: git:false" "$(jqt '.ok and .data.git==false and (.data|has("files")|not)')"
mkdir -p "$WORK/chg-empty"; git -C "$WORK/chg-empty" init -q; printf 'z\n' >"$WORK/chg-empty/z.txt"; git -C "$WORK/chg-empty" add z.txt
tmux new-session -d -s chge -c "$WORK/chg-empty" cat; sleep 0.5
api "chat-changes chge" ""; check "chat-changes with no commit yet diffs against the empty tree" "$(jqt '.ok and .data.git and ([.data.files[] | select(.path=="z.txt")][0].patch|contains("+z"))')"
tmux kill-session -t chgs; tmux kill-session -t chgn; tmux kill-session -t chge
for bad in "chat-changes" "chat-changes ../x" "chat-changes a b" 'chat-changes x;id'; do
  api "$bad" ""; check "chat-changes refuses: $bad" "$(jqt '.error.code=="forbidden"')"
done
api "upload demo-app2" "$(printf '482913\n../../etc/pass wd.png\n'; printf 'hello image' | base64 -w0)"
check "upload lands in <project>/uploads with a safe name" "$(jqt '.ok and .data.path=="uploads/pass_wd.png" and .data.bytes==11')"
[[ "$(cat "$D2/uploads/pass_wd.png")" == "hello image" ]]; check "uploaded bytes intact" $?
api "chat-log"; check "chat log lists opens/sends/uploads, newest first" "$(jqt '.ok and .data[0].action=="upload" and any(.data[]; .action=="send")')"
printf '%s\n' '{"type":"assistant","uuid":"a9","timestamp":"2026-09-29T10:01:00Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"t9","name":"SendUserFile","input":{"files":["'"$D2"'/uploads/pass_wd.png"],"caption":"the shot"}}]}}' >>"$TD/99999999-0000-0000-0000-000000000000.jsonl"
api "chat-history demo-app2" "482913"
check "chat history shows a file Claude sent as a card" "$(jqt '.ok and (.data.messages[-1] | .role=="file" and .text=="the shot" and .files==["'"$D2"'/uploads/pass_wd.png"])')"
api "chat-file demo-app2" "$(printf '482913\n%s' "$D2/uploads/pass_wd.png")"
check "chat-file returns the file" "$(jqt '.ok and .data.name=="pass_wd.png" and .data.bytes==11 and (.data.data|@base64d)=="hello image"')"
head -c 300000 /dev/urandom >"$D2/uploads/big.bin"
api "chat-file demo-app2" "$(printf '482913\n%s' "$D2/uploads/big.bin")"
check "chat-file serves a file over the 128 KB argument limit" "$(jqt '.ok and .data.bytes==300000 and (.data.data|length)==400000')"
rm -f "$D2/uploads/big.bin"
api "chat-file demo-app2" "$(printf '482913\nuploads/pass_wd.png')"
check "chat-file resolves a relative path against the project folder" "$(jqt '.ok and .data.name=="pass_wd.png"')"
api "chat-file demo-app2" "$(printf '482913\nuploads/../../../../../etc/hostname')"
check "chat-file refuses a relative path out of the project" "$(jqt ".ok | not")"
api "chat-file demo-app2" "$(printf '482913\n%s' "$D2/uploads/../../../../etc/hostname")"
check "chat-file refuses files outside the project" "$(jqt ".ok | not")"
api "chat-file demo-app2" "$(printf '482913\n/etc/hostname')"
check "chat-file refuses /etc" "$(jqt '.error.code=="forbidden"')"
ln -sf /etc/hostname "$D2/uploads/link.png"
api "chat-file demo-app2" "$(printf '482913\n%s' "$D2/uploads/link.png")"
check "chat-file refuses a link out of the project" "$(jqt '.error.code=="forbidden"')"
echo "sent outside" >"$HOME/sent-by-claude.txt"
api "chat-file demo-app2" "$(printf '482913\n%s' "$HOME/sent-by-claude.txt")"; check "chat-file refuses an outside file Claude didn't send" "$(jqt '.error.code=="forbidden"')"
echo '{"type":"assistant","uuid":"a10","timestamp":"2026-09-29T10:03:00Z","message":{"role":"assistant","content":[{"type":"tool_use","id":"t10","name":"SendUserFile","input":{"files":["'"$HOME"'/sent-by-claude.txt"],"caption":"x"}}]}}' >>"$TD/99999999-0000-0000-0000-000000000000.jsonl"
api "chat-file demo-app2" "$(printf '482913\n%s' "$HOME/sent-by-claude.txt")"; check "chat-file serves an outside file Claude sent in this conversation" "$(jqt '.ok and .data.name=="sent-by-claude.txt"')"
rm -f "$HOME/sent-by-claude.txt"

echo "token services"
api "status"
check "status lists token services" "$(jqt '.data.services | (.vercel and .b2 and .gcp and .firebase and .cloudflare) and (.vercel.logged_in|not)')"
api "login-token vercel" "short"
check "token login: malformed token" "$(jqt '.error.code=="invalid_name"')"
api "login-token vercel" "abcdefghijklmnopqrstuvwxyz0123"
check "token login: provider rejects (no network) → nothing saved" "$(jqt '.error.code=="not_logged_in"')"
grep -q VERCEL_TOKEN "$HOME/.config/claude-launcher/env" 2>/dev/null; [[ $? -ne 0 ]]; check "rejected token not saved" $?
api "login-token cloudflare" "cfat_abcdefghijklmnopqrstuvwxyz0123456789ABCD"
check "cloudflare account token needs its account ID" "$(jqt '.error.code=="invalid_name" and (.error.message|test("Account ID"))')"
api "login-token cloudflare" $'cfat_abcdefghijklmnopqrstuvwxyz0123456789ABCD\nnot-an-id'
check "cloudflare account ID must be 32 hex" "$(jqt '.error.code=="invalid_name"')"
api "login-token mxroute" $'Mx8d989005f0cded8371b7d7271c50K1\n-evil.example\nuser'
check "mxroute server can't start with -" "$(jqt '.error.code=="invalid_name"')"
api "login-token ovh" $'ovh-xx\nabcdefgh12345678\nabcdefghijklmnopqrstuvwxyz123456\nabcdefghijklmnopqrstuvwxyz123456'
check "ovh region must be ovh-eu, ovh-ca or ovh-us" "$(jqt '.error.code=="invalid_name"')"
api "login-token ovh" $'ovh-eu\nabcdefgh12345678\nabcdefghijklmnopqrstuvwxyz123456\nabcdefghijklmnopqrstuvwxyz123456'
check "ovh: provider rejects (no network) → nothing saved" "$(jqt '.error.code=="not_logged_in"')"
api "login-token b2" $'onlyonevalue'
check "b2 needs two valid values" "$(jqt '.error.code=="invalid_name"')"
KEY='{"type":"service_account","project_id":"demo-proj","private_key":"x","client_email":"bot@demo-proj.iam.gserviceaccount.com"}'
api "login-token gcp" "$KEY"
check "gcp key accepted" "$(jqt '.ok and .data.user=="bot@demo-proj.iam.gserviceaccount.com"')"
[[ "$(stat -c %a "$HOME/.config/claude-launcher/gcp-key.json")" == 600 ]]; check "key file is mode 600" $?
grep -q "^export CLOUDSDK_CORE_PROJECT='demo-proj'" "$HOME/.config/claude-launcher/env"; check "gcp project exported" $?
api "login-token googleplay" "$KEY"
check "google play: a key Google doesn't accept is refused" "$(jqt '.error.code=="invalid_name"')"
grep -q SUPPLY_JSON_KEY "$HOME/.config/claude-launcher/env"; [[ $? -ne 0 ]]; check "refused Play key not saved" $?
api "login-token firebase" '{"type":"user"}'
check "not a service account → refused" "$(jqt '.error.code=="invalid_name"')"
api "status"
check "status shows gcp connected with its account" "$(jqt '.data.services.gcp.logged_in and .data.services.gcp.detail=="bot@demo-proj.iam.gserviceaccount.com"')"
grep -q "demo-proj\|private_key" "$HOME/.local/state/claude-launcher/api.log"; [[ $? -ne 0 ]]; check "key never logged" $?

echo "claude-cmd"
api "claude-cmd" "doctor"
check "claude-cmd doctor, colours stripped" "$(jqt '.ok and .data.exit_code==0 and .data.output=="No installation issues found."')"
# Plugins and marketplaces bring in code that runs in every session: they need ALLOW_RUN=1 like `run`.
for gated in "plugin install demo@market --scope user" "plugin i demo@market" "plugin update demo@market" "plugin marketplace add evil/repo" "plugin marketplace update"; do
  api "claude-cmd" "$gated"; check "claude-cmd '${gated:0:30}' refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
done
api "claude-cmd" "plugin list"; check "claude-cmd plugin list needs no ALLOW_RUN" "$(jqt '.ok')"
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
api "claude-cmd" "plugin install demo@market --scope user"
check "claude-cmd plugin install (with ALLOW_RUN)" "$(jqt '.ok and .data.output=="Installed demo@market"')"
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
for bad in "mcp add x -- bash -c id" "auth logout" "doctor; id" 'plugin install $(id)' "--dangerously-skip-permissions" "" "doctor extra"; do
  api "claude-cmd" "$bad"
  check "claude-cmd refuses '${bad:0:25}'" "$(jqt '.ok==false')"
done
api "claude-cmd doctor"
check "claude-cmd takes nothing on the command line" "$(jqt '.error.code=="forbidden"')"

echo "install-cli"
for gated in docker railway neon hf gcloud bun; do
  api "install-cli $gated"; check "install-cli $gated refused while Run-a-command is off (piped installer / sudo password)" "$(jqt '.ok==false and .error.code=="run_disabled"')"
done
api "install-cli glab"
check "install-cli without the internet fails cleanly" "$(jqt '.ok==false and .error.code=="internal"')"
[[ ! -e "$HOME/.local/bin/glab.new" ]]; check "install-cli leaves nothing half-installed" $?

echo "skills-update"
LOCK="$HOME/.agents/.skill-lock.json"
api "skills-update demo-org/demo-skills"
check "skills-update without a lock file refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
mkdir -p "$HOME/.agents"
echo '{"version":3,"skills":{"one":{"source":"Demo-Org/Demo-Skills","sourceType":"github","installedAt":"2026-01-01T00:00:00.000Z","updatedAt":"2026-01-01T00:00:00.000Z"},"two":{"source":"other-org/other","updatedAt":"2026-01-01T00:00:00.000Z"}}}' >"$LOCK"
api "skills-update demo-org/not-in-lock"
check "skills-update refuses a repo that isn't in the lock" "$(jqt '.ok==false and .error.code=="invalid_name"')"
OUT="$("$HOME/bin/claude-setup.sh" --api skills-update "bad repo" </dev/null)"
check "skills-update refuses bad arguments" "$(jqt '.ok==false and .error.code=="bad_args"')"
[[ ! -e "$STUB_STATE/npx-args" ]]; check "refused skills-update never ran npx" $?
STUB_NPX_FAIL=1 api "skills-update demo-org/demo-skills"
check "skills-update reports an npx failure with its last lines, colours stripped" "$(jqt '.ok==false and .error.code=="internal" and (.error.message | contains("repository not found") and (contains("\u001b") | not))')"
[[ "$(jq -r '.skills.one.updatedAt' "$LOCK")" == 2026-01-01T00:00:00.000Z ]]; check "failed skills-update leaves the lock alone" $?
api "skills-update demo-org/demo-skills"
check "skills-update runs (repo matched case-insensitively), colours stripped" "$(jqt '.ok and .data.updated=="demo-org/demo-skills" and (.data.output | contains("done") and (contains("\u001b") | not))')"
[[ "$(cat "$STUB_STATE/npx-args")" == "-y skills add demo-org/demo-skills -g -y -s *" ]]; check "skills-update passes the right arguments to npx" $?
[[ "$(jq -r '.skills.one.updatedAt' "$LOCK")" != 2026-01-01T00:00:00.000Z && "$(jq -r '.skills.two.updatedAt' "$LOCK")" == 2026-01-01T00:00:00.000Z ]]; check "stub moved only that repo's updatedAt" $?
rm -rf "$HOME/.agents" "$STUB_STATE/npx-args"

echo "self-update"
api "status"
check "status reports script_api, no commit yet, run off" "$(jqt '.data.script_api >= 5 and .data.commit == null and .data.run_enabled == false')"
SHA=0123456789abcdef0123456789abcdef01234567
mkdir -p "$WORK/raw/myGIGlife-claude/Claude-RC/$SHA"
ln -s "$SERVER" "$WORK/raw/myGIGlife-claude/Claude-RC/$SHA/server"
export CLAUDERC_RAW="file://$WORK/raw"
export CLAUDERC_API="file://$WORK/ghapi"
mkdir -p "$WORK/ghapi/repos/myGIGlife-claude/Claude-RC/compare"
echo '{"status":"diverged"}' >"$WORK/ghapi/repos/myGIGlife-claude/Claude-RC/compare/$SHA...main"
api "self-update $SHA"
check "self-update refuses a commit that is not on main (a fork's commit)" "$(jqt '.ok==false and .error.code=="invalid_name"')"
[[ ! -e "$HOME/.config/claude-launcher/installed-commit" ]]; check "...and installed nothing" $?
echo '{"status":"ahead"}' >"$WORK/ghapi/repos/myGIGlife-claude/Claude-RC/compare/$SHA...main"
api "self-update $SHA"
check "self-update installs that commit" "$(jqt '.ok and .data.commit=="'$SHA'"')"
[[ "$(cat "$HOME/.config/claude-launcher/installed-commit")" == "$SHA" && -x "$HOME/claude-setup.sh" ]]; check "self-update recorded the commit" $?
api "status"
check "status reports the installed commit" "$(jqt '.data.commit=="'$SHA'"')"
echo '{"status":"identical"}' >"$WORK/ghapi/repos/myGIGlife-claude/Claude-RC/compare/${SHA/0123/9999}...main"
api "self-update ${SHA/0123/9999}"
check "self-update of a missing commit fails cleanly" "$(jqt '.ok==false and .error.code=="internal"')"
api "self-update ${SHA/0123/8888}"
check "self-update when GitHub can't be asked is refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
unset CLAUDERC_RAW CLAUDERC_API

echo "install.sh (no clone)"
IH="$WORK/installhome"; mkdir -p "$IH"
ssh-keygen -q -t ed25519 -N '' -C clauderc -f "$WORK/phone" </dev/null
echo old >"$IH/claude-setup.sh"
# Already set up, so the test never runs its sudo install.
mkdir -p "$IH/.local/bin" && touch "$IH/.local/bin/claude-autostart" && chmod +x "$IH/.local/bin/claude-autostart"
# Real curl, not the stub.
OUT="$(HOME="$IH" PATH=/usr/local/bin:/usr/bin:/bin CLAUDERC_BASE="file://$SERVER" bash -s -- "$(cat "$WORK/phone.pub")" <"$SERVER/install.sh" 2>&1)"
[[ -x "$IH/claude-setup.sh" && -x "$IH/bin/claude-launcher-api" && -x "$IH/bin/install-launcher-key.sh" && -x "$IH/.local/bin/youtube-upload" ]]; check "install.sh installs the scripts (and youtube-upload)" $?
[[ "$(cat "$IH/claude-setup.sh.bak")" == old ]]; check "install.sh backs up a changed claude-setup.sh" $?
grep -q "^restrict,command=\"$IH/bin/claude-launcher-api\" ssh-ed25519 " "$IH/.ssh/authorized_keys"; check "install.sh authorizes the key" $?
[[ "$OUT" == *"already set up"* && "$OUT" == *"Username: $(id -un)"* ]]; check "install.sh skips autostart and prints app details" $?
# The developer knowledge pack: installed as Claude skills (rc-*) from a checksummed manifest; only rc-* folders are ever touched.
SK="$IH/.claude/skills"; CANON="$IH/.config/claude-launcher/knowledge"
[[ "$OUT" == *"developer knowledge pack"* && "$(ls -d "$SK"/rc-*/ | wc -l)" -ge 12 && -f "$SK/rc-go/SKILL.md" ]]; check "install.sh installs the knowledge pack as Claude skills" $?
cmp -s "$SERVER/knowledge/VERSION" "$CANON/VERSION" && cmp -s "$SERVER/knowledge/skills/rc-go/SKILL.md" "$SK/rc-go/SKILL.md"; check "...exactly the files of the pack, plus a canonical copy and VERSION" $?
cmp -s "$SERVER/knowledge/rules/rc-knowledge.md" "$IH/.claude/rules/rc-knowledge.md" && cmp -s "$SERVER/knowledge/rules/rc-knowledge.md" "$CANON/rules/rc-knowledge.md"; check "...and the always-on rule that tells sessions to load the skills (~/.claude/rules)" $?
mkdir -p "$SK/mine" "$SK/rc-dropped"; echo mine >"$SK/mine/SKILL.md"; echo old >"$SK/rc-dropped/SKILL.md"; echo stale >"$SK/rc-go/SKILL.md"
OUT2="$(HOME="$IH" PATH=/usr/local/bin:/usr/bin:/bin CLAUDERC_BASE="file://$SERVER" bash -s <"$SERVER/install.sh" 2>&1)"
[[ "$OUT2" == *"Installed the developer knowledge pack"* && "$(cat "$SK/mine/SKILL.md")" == mine && ! -e "$SK/rc-dropped" ]]; check "install.sh leaves other skills alone and removes dropped rc-* topics" $?
cmp -s "$SERVER/knowledge/skills/rc-go/SKILL.md" "$SK/rc-go/SKILL.md"; check "...and refreshes a changed rc-* skill" $?
rm -rf "$WORK/tampered"; cp -rL "$SERVER" "$WORK/tampered"; echo "tampered" >>"$WORK/tampered/knowledge/skills/rc-go/SKILL.md"
cp "$SK/rc-java/SKILL.md" "$WORK/java-before"
OUT3="$(HOME="$IH" PATH=/usr/local/bin:/usr/bin:/bin CLAUDERC_BASE="file://$WORK/tampered" bash -s <"$SERVER/install.sh" 2>&1)"
[[ "$OUT3" == *"checksum mismatch"* && "$OUT3" == *"knowledge pack wasn't updated"* ]]; check "a file that doesn't match the manifest is refused" $?
cmp -s "$SERVER/knowledge/skills/rc-go/SKILL.md" "$SK/rc-go/SKILL.md" && cmp -s "$WORK/java-before" "$SK/rc-java/SKILL.md"; check "...and the installed pack is left as it was" $?
bash "$SERVER/knowledge/lint.sh" >/dev/null 2>"$WORK/lint.err"; check "knowledge pack passes its quality gate (format, sections, sources, nothing personal)" $?
bash "$SERVER/knowledge/make-manifest.sh" --check >/dev/null 2>&1; check "knowledge MANIFEST is current" $?
KS="$(HOME="$IH" "$IH/claude-setup.sh" --api status </dev/null 2>/dev/null | jq -c '.data.knowledge')"
[[ "$(jq -r .skills <<<"$KS")" -ge 12 && "$(jq -r .version <<<"$KS")" == "$(head -n 1 "$SERVER/knowledge/VERSION")" ]]; check "status reports the installed pack (version and skill count)" $?

echo "install.sh with SUDO_ASKPASS (the app's password setup)"
AH="$WORK/askhome" AS="$WORK/askstate"; mkdir -p "$AH/.local/bin" "$AS"
# A sudo that only records its arguments and never runs anything (the real autostart install writes /etc/systemd).
cat >"$AH/.local/bin/sudo" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$ASK_STATE/sudo-argv"
cat >/dev/null 2>&1 || true
if [[ "${1:-}" == -A ]]; then [[ "$("$SUDO_ASKPASS")" == "$(cat "$ASK_STATE/pw")" ]] || exit 1; echo askpass-ok >>"$ASK_STATE/sudo-auth"; exit 0; fi
echo "sudo: a terminal is required to read the password"; exit 1
EOF
printf '#!/bin/sh\nexit 0\n' >"$AH/.local/bin/bun"   # so install.sh doesn't go and fetch Bun
chmod +x "$AH/.local/bin/sudo" "$AH/.local/bin/bun"
printf '%s\n' "S3cret-askpass-PW" >"$AS/pw"; chmod 600 "$AS/pw"
printf '#!/bin/sh\ncat %q\n' "$AS/pw" >"$AS/askpass"; chmod 700 "$AS/askpass"
OUT="$(HOME="$AH" ASK_STATE="$AS" SUDO_ASKPASS="$AS/askpass" PATH="$AH/.local/bin:/usr/local/bin:/usr/bin:/bin" CLAUDERC_BASE="file://$SERVER" \
  bash -s -- "$(cat "$WORK/phone.pub")" <"$SERVER/install.sh" 2>&1)"
[[ -s "$AS/sudo-argv" ]] && ! grep -qv '^-A ' "$AS/sudo-argv"; check "askpass: claude-autostart's every sudo call is sudo -A" $?
grep -q "^-A systemctl enable --now claude-sessions.service" "$AS/sudo-argv" && [[ -s "$AS/sudo-auth" ]]; check "askpass: the boot service is enabled through the helper" $?
[[ "$OUT" != *"wasn't set up"* ]]; check "askpass: autostart set up without a terminal" $?
! grep -rq "S3cret-askpass-PW" "$AS/sudo-argv" "$AH/.config" "$AH/.local/state" 2>/dev/null && [[ "$OUT" != *S3cret-askpass-PW* ]]; check "askpass: the password is in no argv, log or output" $?
rm -f "$AS/sudo-argv" "$AS/sudo-auth" "$AH/.local/bin/claude-autostart"
OUT="$(HOME="$AH" ASK_STATE="$AS" PATH="$AH/.local/bin:/usr/local/bin:/usr/bin:/bin" CLAUDERC_BASE="file://$SERVER" \
  bash -s <"$SERVER/install.sh" 2>&1)"
[[ -s "$AS/sudo-argv" ]] && ! grep -q '^-A' "$AS/sudo-argv"; check "no askpass: plain sudo, as before" $?
[[ "$OUT" == *"claude-autostart wasn't set up"* ]]; check "no askpass: a failed sudo still only skips autostart" $?

echo "the app's password setup script (app/.../api/ServerSetup.kt), run as the app runs it: bash -s"
PS="$WORK/pwsetup"; mkdir -p "$PS/home/.local/bin"
cp "$AH/.local/bin/sudo" "$PS/home/.local/bin/sudo"   # the recording sudo from above: runs nothing
printf '#!/bin/sh\nexit 0\n' >"$PS/home/.local/bin/claude"; cp "$PS/home/.local/bin/claude" "$PS/home/.local/bin/bun"
chmod +x "$PS/home/.local/bin/"*
python3 -I -c 'import sys; s = open(sys.argv[1]).read(); print(s.split("$$\"\"\"", 1)[1].split("\"\"\"", 1)[0], end="")' \
  "$(dirname "$SERVER")/app/src/main/java/life/mygig/clauderc/api/ServerSetup.kt" >"$PS/body.sh"
bash -n "$PS/body.sh"; check "setup script: valid bash" $?
# The app's header is SUDO_PW=… and INSTALL=…; here INSTALL runs the local install.sh instead of the download.
pwsetup() {  # pwsetup <sudo password>
  rm -f "$AS/sudo-argv" "$AS/sudo-auth" "$PS/home/.local/bin/claude-autostart"
  OUT="$({ printf 'SUDO_PW=%q\nINSTALL=%q\n' "$1" "CLAUDERC_BASE=$(printf %q "file://$SERVER") bash -s -- $(printf %q "$(cat "$WORK/phone.pub")") <$(printf %q "$SERVER/install.sh")"
    cat "$PS/body.sh"; } | HOME="$PS/home" ASK_STATE="$AS" PATH=/usr/local/bin:/usr/bin:/bin bash -s 2>&1)"
  RC=$?
}
pwsetup "S3cret-askpass-PW"
[[ $RC == 0 && "$OUT" == *"@@clauderc sudo=ok"* && "$OUT" == *"@@clauderc install=ok"* && "$OUT" == *"@@clauderc claude=present"* ]]; check "setup script: sudo checked, scripts installed" $?
grep -q "^restrict,command=\"$PS/home/bin/claude-launcher-api\" ssh-ed25519 " "$PS/home/.ssh/authorized_keys"; check "setup script: the phone key is authorized" $?
grep -q "^-A true$" "$AS/sudo-argv" && grep -q "^-A systemctl enable --now claude-sessions" "$AS/sudo-argv"; check "setup script: install.sh's autostart gets sudo -A" $?
[[ -z "$(find "$PS/home" -maxdepth 1 -name '.clauderc-setup.*')" ]]; check "setup script: the password file and helper are removed" $?
! grep -rq "S3cret-askpass-PW" "$AS/sudo-argv" "$PS/home" 2>/dev/null && [[ "$OUT" != *S3cret-askpass-PW* ]]; check "setup script: the password is in no argv, file or output" $?
echo "DEBUG: $(grep -rl "S3cret-askpass-PW" "$AS/sudo-argv" "$PS/home" 2>&1 | head -5) OUT=$([[ "$OUT" == *S3cret-askpass-PW* ]] && echo yes)"
pwsetup "wrong-PW"
[[ $RC == 0 && "$OUT" == *"@@clauderc sudo=denied"* && "$OUT" == *"@@clauderc install=ok"* && ! -s "$AS/sudo-auth" ]]; check "setup script: a wrong sudo password still installs, without sudo" $?
[[ "$(grep -c '^-A' "$AS/sudo-argv")" == 1 ]]; check "setup script: a wrong sudo password is tried once" $?
pwsetup ""
[[ $RC == 0 && "$OUT" == *"@@clauderc sudo=no"* && "$OUT" == *"@@clauderc install=ok"* ]] && ! grep -q '^-A' "$AS/sudo-argv"; check "setup script: no sudo password, no askpass" $?

# ---- the monthly knowledge refresh: schedule actions and the refresh script (stub claude/gh, a local bare repo as "origin") ----
for bad in "knowledge-status x" "knowledge-refresh x" "knowledge-schedule" "knowledge-schedule maybe" "knowledge-schedule on off" "knowledge-schedule ON"; do
  api "$bad"; check "knowledge forbidden: '$bad'" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
KB="$HOME/.local/bin/clauderc-knowledge-refresh"; mkdir -p "$HOME/.local/bin"; rm -f "$KB"
api "knowledge-status"; check "knowledge status: nothing installed, schedule off" "$(jqt '.ok and .data.installed==false and .data.schedule=="off" and .data.running==false and .data.last==null')"
api "knowledge-schedule on"; check "knowledge schedule refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
api "knowledge-refresh"; check "knowledge refresh refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
api "knowledge-schedule on"; check "knowledge schedule needs the tool installed" "$(jqt '.ok==false and .error.code=="not_configured"')"
install -m 755 "$SERVER/knowledge/refresh.sh" "$KB"
api "knowledge-schedule on"; check "knowledge schedule on" "$(jqt '.ok and .data.schedule=="monthly" and .data.installed==true')"
api "knowledge-schedule on"; check "...again is idempotent" "$(jqt '.ok and .data.schedule=="monthly"')"
[[ "$(grep -cF 'clauderc-knowledge-refresh' "$STUB_STATE/crontab")" == 1 ]] && grep -qE "^[0-9]{1,2} 4 1 \* \* env PATH=.* '$KB' >/dev/null 2>&1 # clauderc-knowledge-refresh$" "$STUB_STATE/crontab"; check "...exactly one monthly crontab line (1st, 04:xx)" $?
echo '30 2 * * * other-job' >>"$STUB_STATE/crontab"
api "knowledge-schedule off"; check "knowledge schedule off" "$(jqt '.ok and .data.schedule=="off"')"
grep -q 'other-job' "$STUB_STATE/crontab" && ! grep -q 'clauderc-knowledge-refresh' "$STUB_STATE/crontab"; check "...leaves the other crontab lines alone" $?
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"

# The refresh script itself, end to end. "origin" is a local bare repo made from this repo's pack; claude and gh are stubs.
RW="$WORK/refresh"; rm -rf "$RW"; mkdir -p "$RW/bin" "$RW/seed/server" "$RW/state"
cp -r "$SERVER/knowledge" "$RW/seed/server/knowledge"
git -C "$RW/seed" init -q -b main && git -C "$RW/seed" add -A && git -C "$RW/seed" -c user.name=t -c user.email=t@t commit -qm seed && git clone -q --bare "$RW/seed" "$RW/origin.git"
cat >"$RW/bin/claude" <<'STUB'
#!/usr/bin/env bash
# stub claude -p: records its arguments, then changes the clone the way the scenario says
printf '%s\n' "$@" >"$RW_LOG/claude-args"
[[ "${RW_FAIL:-}" == 1 ]] && { echo "boom" >&2; exit 3; }
case "$RW_SCENARIO" in
  ok) echo "- updated Go and bumped dates" >>server/knowledge/skills/rc-go/SKILL.md; date -u +%Y-%m-%d >server/knowledge/VERSION; echo "Refreshed 12 skills." ;;
  outside) echo "x" >README.md; echo "- note" >>server/knowledge/skills/rc-go/SKILL.md ;;
  dateonly) date -u +%Y-%m-%d >server/knowledge/VERSION ;;
  badlint) sed -i '/^## Sources/,$d' server/knowledge/skills/rc-go/SKILL.md ;;
esac
STUB
cat >"$RW/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$RW_LOG/gh-calls"
if [[ "$1 $2" == "pr create" ]]; then printf '%s\n' "$@" >"$RW_LOG/pr-args"; echo "https://github.com/example/repo/pull/99"; fi
STUB
chmod +x "$RW/bin/claude" "$RW/bin/gh"
refresh() {  # <scenario> [fail]
  rm -f "$RW/gh-calls" "$RW/claude-args" "$RW/pr-args" "$RW/state/claude-launcher/knowledge-refresh.json"
  RW_LOG="$RW" RW_SCENARIO="$1" RW_FAIL="${2:-0}" XDG_STATE_HOME="$RW/state" CLAUDERC_KNOWLEDGE_SOURCE="$RW/origin.git" PATH="$RW/bin:$PATH" \
    CLAUDERC_REFRESH_TIMEOUT=60 bash "$SERVER/knowledge/refresh.sh" >"$RW/out" 2>"$RW/err"; RFRC=$?
  RSTAT="$(cat "$RW/state/claude-launcher/knowledge-refresh.json" 2>/dev/null || echo '{}')"
}
BR="knowledge-refresh-$(date -u +%Y-%m)"
refresh ok
[[ $RFRC == 0 && "$(jq -r .state <<<"$RSTAT")" == "done" && "$(jq -r .pr <<<"$RSTAT")" == "https://github.com/example/repo/pull/99" ]]; check "refresh: a good run opens a pull request (state done, PR link)" $?
git -C "$RW/origin.git" show "$BR:server/knowledge/skills/rc-go/SKILL.md" | grep -q "updated Go and bumped dates"; check "...the branch carries the changed skill" $?
[[ "$(git -C "$RW/origin.git" show "$BR:server/knowledge/VERSION")" == "$(date -u +%Y-%m-%d)" ]]; check "...with VERSION set to today" $?
git -C "$RW/origin.git" show "$BR:server/knowledge/MANIFEST" | grep -q "$(git -C "$RW/origin.git" show "$BR:server/knowledge/skills/rc-go/SKILL.md" | sha256sum | cut -d' ' -f1)"; check "...and the MANIFEST was rebuilt by the script" $?
[[ "$(git -C "$RW/origin.git" rev-parse main)" == "$(git -C "$RW/seed" rev-parse main)" ]]; check "...main is never touched (a PR, not a merge)" $?
grep -q -- "--permission-mode" "$RW/claude-args" && grep -qx "Agent,WebSearch,WebFetch,Read,Write,Edit,Glob,Grep" "$RW/claude-args" && ! grep -q "Bash" "$RW/claude-args"; check "...claude gets web research and file edits, no shell" $?
grep -q "BRIEF.md" "$RW/claude-args" && grep -q "$(date -u +%Y-%m-%d)" "$RW/claude-args"; check "...and a prompt that names the brief and today's date" $?
grep -q "Refreshed 12 skills" "$RW/pr-args" && grep -q "NOT merged automatically" "$RW/pr-args"; check "...the PR body has Claude's summary and says it is not merged automatically" $?
refresh outside
[[ $RFRC != 0 && "$(jq -r .state <<<"$RSTAT")" == failed && "$(jq -r .message <<<"$RSTAT")" == *"outside the pack"* ]] && ! grep -q "pr create" "$RW/gh-calls" 2>/dev/null; check "refresh: a change outside the pack fails the run and opens no PR" $?
git -C "$RW/origin.git" show "$BR:server/knowledge/skills/rc-go/SKILL.md" 2>/dev/null | grep -q "^- note$"; [[ $? -ne 0 ]]; check "...and nothing from that run was pushed" $?
refresh dateonly
[[ $RFRC == 0 && "$(jq -r .state <<<"$RSTAT")" == "done" && "$(jq -r .message <<<"$RSTAT")" == *"Nothing changed"* && "$(jq -r .pr <<<"$RSTAT")" == null ]] && ! grep -q "pr create" "$RW/gh-calls" 2>/dev/null; check "refresh: only the date moved = nothing to review, no PR" $?
refresh badlint
[[ $RFRC != 0 && "$(jq -r .state <<<"$RSTAT")" == failed && "$(jq -r .message <<<"$RSTAT")" == *"quality gate"* ]]; check "refresh: a pack that fails the quality gate is not pushed" $?
refresh ok 1
[[ $RFRC != 0 && "$(jq -r .state <<<"$RSTAT")" == failed && "$(jq -r .message <<<"$RSTAT")" == *"Claude stopped (exit 3)"* ]]; check "refresh: a failing claude is reported" $?

# ---- the evaluation set: valid scenarios, and the runner's scoring (stub claude answers differently with and without skills) ----
EV="$SERVER/knowledge/evals"
jq -e -s 'length >= 20 and all(.[]; (.id | test("^[a-z0-9-]+$")) and (.skill | startswith("rc-")) and (.prompt | length > 20) and (.must | type == "array") and (.must_not | type == "array"))' "$EV/scenarios.jsonl" >/dev/null; check "evals: scenarios.jsonl is valid (ids, skills, prompts, checks)" $?
BADRE=0; while IFS= read -r re; do grep -Eq -- "$re" </dev/null; [[ $? -le 1 ]] || BADRE=1; done < <(jq -r '.must[], .must_not[]' "$EV/scenarios.jsonl"); [[ $BADRE == 0 ]]; check "evals: every check is a valid regular expression" $?
[[ "$(jq -r .skill "$EV/scenarios.jsonl" | sort -u | while read -r sk; do [[ -d "$SERVER/knowledge/skills/$sk" ]] || echo missing; done | wc -l)" == 0 ]]; check "evals: every scenario points at an existing skill" $?
mkdir -p "$WORK/evbin"
cat >"$WORK/evbin/claude" <<'STUB'
#!/usr/bin/env bash
# stub claude -p for the eval runner: a modern answer when the config folder has the pack (skills + rule), an outdated one without
if [[ -d "$CLAUDE_CONFIG_DIR/skills/rc-go" && -f "$CLAUDE_CONFIG_DIR/rules/rc-knowledge.md" ]]; then printf '{ "compilerOptions": { "module": "nodenext", "moduleResolution": "nodenext", "strict": true } }\n'
else printf '{ "compilerOptions": { "moduleResolution": "node", "baseUrl": ".", "strict": true } }\n'; fi
STUB
chmod +x "$WORK/evbin/claude"
mkdir -p "$WORK/evlogin"; echo '{}' >"$WORK/evlogin/.credentials.json"
EVOUT="$(CLAUDE_CONFIG_DIR="$WORK/evlogin" PATH="$WORK/evbin:$PATH" bash "$EV/run-evals.sh" --only ts-tsconfig --out "$WORK/evout" 2>&1)"
[[ "$EVOUT" == *"with the pack: 1/1 passed   without: 0/1 passed"* && "$EVOUT" == *"ts-tsconfig"* ]]; check "evals: the runner scores with-pack vs baseline (modern answer passes, outdated fails)" $?
grep -q '^FAIL: ' "$WORK/evout/ts-tsconfig.without.1.result" && [[ "$(cat "$WORK/evout/ts-tsconfig.with.1.result")" == PASS ]]; check "evals: per-check results are kept with the answers" $?
[[ -z "$(find "$WORK/evout" -name '.credentials.json')" ]]; check "evals: no copy of the login is left behind" $?

echo "team workers"
for bad in "worker-add" "worker-add ../x" "worker-add -x" "worker-add .x" "worker-add a b" "worker-set a" \
  "worker-set a color" "worker-remove" "worker-remove a/b" "worker-list extra" "worker-runs" "worker-login-start" \
  "worker-login-code a b" "worker-login-cancel" "worker-login-cancel a/b" "worker-add a other" "worker-add a codex x"; do
  api "$bad"
  check "runner rejects: $bad" "$(jqt '.ok == false')"
done
echo "codex and gemini workers"
api "worker-add gpt codex" "Second opinion"
check "add codex worker" "$(jqt '.ok and .data.added == "gpt"')"
api "worker-add gem gemini" "Research"
check "add gemini worker" "$(jqt '.ok and .data.added == "gem"')"
api "worker-list"
check "kinds listed, not signed in" "$(jqt '([.data.workers[] | select(.name=="gpt" or .name=="gem") | .kind + (.signed_in|tostring)] | sort) == ["codexfalse","geminifalse"]')"
api "cluster"
check "cluster lists them without usage" "$(jqt '.data.accounts[] | select(.name=="gpt") | .kind=="codex" and .usage==null')"
api "worker-login-start gpt"
check "codex login gives the OpenAI link and asks for the pasted address" "$(jqt '.ok and (.data.url | startswith("https://auth.openai.com")) and .data.paste_url')"
api "worker-login-code gpt" "http://evil.example/auth/callback?code=good"
check "codex paste of another host refused" "$(jqt '.ok == false')"
api "worker-login-code gpt" "http://localhost:1455/auth/callback?code=good&state=xyz"
check "codex login finishes after the pasted address" "$(jqt '.ok and .data.logged_in')"
api "worker-list"
check "codex worker signed in" "$(jqt '.data.workers[] | select(.name=="gpt") | .signed_in')"
api "worker-set-key gpt" "AIzaSyDemoDemoDemoDemoDemo1234567890"
check "key refused for a non-Gemini worker" "$(jqt '.ok == false')"
api "worker-set-key gem" "AQ.Ab8RNDemoDemoDemoDemoDemo-1234567890_x"
check "newer dotted key format accepted" "$(jqt '.ok')"
api "worker-set-key gem" "short"
check "bad key refused" "$(jqt '.ok == false')"
mkdir -p "$HOME/.config/claude-launcher/workers/gem/home/.gemini"; echo '{"x":1}' >"$HOME/.config/claude-launcher/workers/gem/home/.gemini/oauth_creds.json"
api "worker-set-key gem" "AIzaSyDemoDemoDemoDemoDemo1234567890"
check "gemini API key saved" "$(jqt '.ok and .data.saved == "gem"')"
[[ "$(stat -c %a "$HOME/.config/claude-launcher/workers/gem/home/gemini-api-key")" == 600 ]]; check "key file is mode 600" $?
[[ -s "$HOME/.config/claude-launcher/workers/gem/home/.gemini/oauth_creds.json" ]]; check "saving a key keeps the Google login" $?
api "worker-list"
check "gemini worker signed in, the account wins" "$(jqt '.data.workers[] | select(.name=="gem") | .signed_in and .auth == "account"')"
rm "$HOME/.config/claude-launcher/workers/gem/home/.gemini/oauth_creds.json"
api "worker-set-key gem" "AIzaSyDemoDemoDemoDemoDemo1234567890"
check "gemini key saved again" "$(jqt '.ok')"
[[ "$(jq -r .security.auth.selectedType "$HOME/.config/claude-launcher/workers/gem/home/.gemini/settings.json")" == gemini-api-key ]]; check "with only a key, the settings pick the key" $?
api "worker-list"
check "gemini worker signed in with the key" "$(jqt '.data.workers[] | select(.name=="gem") | .signed_in and .auth == "key"')"
check "other kinds have no auth field" "$(jqt '.data.workers[] | select(.name=="gpt") | has("auth") | not')"
api "cluster"
check "cluster says which login a gemini worker uses" "$(jqt '.data.accounts[] | select(.name=="gem") | .auth == "key"')"
# A link planted in the worker's folder (it can write there) must not aim the settings at another file.
GEM_HOME="$HOME/.config/claude-launcher/workers/gem/home"
echo owner >"$STUB_STATE/owner-file"; rm -f "$GEM_HOME/.gemini/settings.json"; ln -s "$STUB_STATE/owner-file" "$GEM_HOME/.gemini/settings.json"
api "worker-set-key gem" "AIzaSyDemoDemoDemoDemoDemo1234567890"
[[ "$(cat "$STUB_STATE/owner-file")" == owner && ! -L "$GEM_HOME/.gemini/settings.json" ]]; check "a planted settings link is replaced, not followed" $?
echo "gemini account sign-in"
api "worker-add gac gemini" "Gemini account"
GAC="$HOME/.config/claude-launcher/workers/gac/home"
api "worker-login-code gac" "4/some-code-1234"
check "no started sign-in: a clear failure" "$(jqt '.ok == false and .error.code == "login_failed"')"
export GEMINI_API_KEY=owner-key-should-not-reach-the-login
api "worker-login-start gac"
unset GEMINI_API_KEY
check "start gives Google's link and asks for the code" "$(jqt '.ok and (.data.url | startswith("https://accounts.google.com/o/oauth2/v2/auth?redirect_uri=https%3A%2F%2Fcodeassist.google.com")) and .data.paste_code and .data.session == "worker-login-gac"')"
grep -qx "home=$GAC/.gemini-signin HOME=$GAC/.gemini-signin nobrowser=true key=unset auth=oauth-personal cwd=$GAC/.gemini-signin args=--skip-trust" "$STUB_STATE/gemini-login-env"; check "the CLI runs interactively, in its own folder, no browser, no key" $?
api "worker-list"
check "not signed in before the code" "$(jqt '.data.workers[] | select(.name=="gac") | .signed_in == false and (has("auth") | not)')"
api "worker-login-code gac" "x"
check "a code that can't be right is refused at once" "$(jqt '.ok == false and .error.code == "invalid_name"')"
api "worker-login-code gac" 'bad code;$(id)'
check "odd characters in a code are refused" "$(jqt '.ok == false and .error.code == "invalid_name"')"
api "worker-login-code gac" "4/WRONG-gemini-code"
check "a wrong code is a retryable failure" "$(jqt '.ok == false and .error.code == "login_failed" and (.error.message | contains("code didn"))')"
check "the code is not repeated back" "$(jqt 'tostring | contains("WRONG") | not')"
tmux has-session -t "=worker-login-gac" 2>/dev/null; check "a wrong code leaves the sign-in running" $?
api "worker-login-code gac" "4/WRONG-again-code"
check "a second wrong code is noticed too" "$(jqt '.ok == false and .error.code == "login_failed"')"
api "worker-login-code gac" "4/GOOD-gemini-code"
check "the right code signs in" "$(jqt '.ok and .data.logged_in')"
[[ "$(stat -c %a "$GAC/.gemini/oauth_creds.json")" == 600 ]]; check "the login is in the worker's home, mode 600" $?
[[ -s "$GAC/.gemini/google_accounts.json" && ! -e "$GAC/.gemini-signin" ]]; check "the sign-in folder is gone" $?
[[ "$(jq -r .security.auth.selectedType "$GAC/.gemini/settings.json")" == oauth-personal ]]; check "the settings pick the account" $?
tmux has-session -t "=worker-login-gac" 2>/dev/null; [[ $? -ne 0 ]]; check "the sign-in session ended" $?
[[ ! -e "$HOME/.gemini/oauth_creds.json" ]]; check "the owner's own Gemini login is not touched" $?
api "worker-list"
check "signed in with only the Google login" "$(jqt '.data.workers[] | select(.name=="gac") | .signed_in and .auth == "account"')"
api "cluster"
check "cluster says account" "$(jqt '.data.accounts[] | select(.name=="gac") | .auth == "account" and .signed_in')"
api "worker-set-key gac" "AIzaSyDemoDemoDemoDemoDemo1234567890"
check "a key can be added to it" "$(jqt '.ok')"
[[ -s "$GAC/.gemini/oauth_creds.json" && "$(jq -r .security.auth.selectedType "$GAC/.gemini/settings.json")" == oauth-personal ]]; check "the new key leaves the account login and its setting alone" $?
# Signing in again: a login already in use shows no link in the real CLI, so it mustn't be in the sign-in's folder, and it stays until a new one arrives.
OLD_CREDS="$(cat "$GAC/.gemini/oauth_creds.json")"
api "worker-login-start gac"
check "re-sign-in still gets a link" "$(jqt '.ok and .data.paste_code')"
[[ ! -e "$GAC/.gemini-signin/.gemini/oauth_creds.json" && "$(cat "$GAC/.gemini/oauth_creds.json")" == "$OLD_CREDS" ]]; check "the old login stays while signing in again" $?
api "worker-login-cancel gac"
check "cancel answers" "$(jqt '.ok and .data.cancelled')"
tmux has-session -t "=worker-login-gac" 2>/dev/null; [[ $? -ne 0 ]]; check "cancel ends the session" $?
[[ ! -e "$GAC/.gemini-signin" && -s "$GAC/.gemini/oauth_creds.json" ]]; check "cancel cleans up and keeps the login" $?
api "worker-login-code gac" "4/GOOD-gemini-code"
check "a code after a cancel is a real failure" "$(jqt '.ok == false and .error.code == "login_failed"')"
# The CLI gives up after a wrong code: the session goes, only a new start helps.
touch "$STUB_STATE/gemini-login-giveup"
api "worker-add gac2 gemini" "Gives up"
api "worker-login-start gac2"
api "worker-login-code gac2" "4/WRONG-gemini-code"
check "the CLI gave up: same plain answer" "$(jqt '.ok == false and .error.code == "login_failed"')"
tmux has-session -t "=worker-login-gac2" 2>/dev/null; [[ $? -ne 0 ]]; check "its session is ended" $?
api "worker-list"
check "still not signed in" "$(jqt '.data.workers[] | select(.name=="gac2") | .signed_in == false')"
rm "$STUB_STATE/gemini-login-giveup"
api "worker-remove gac"; api "worker-remove gac2"   # the later tests count workers
grep -q "AIzaSyDemo" "$HOME/.local/state/claude-launcher/api.log" 2>/dev/null; [[ $? -ne 0 ]]; check "key is not in the api log" $?
echo "grok workers"
api "worker-add gro grok" "Grok opinion"
check "add grok worker" "$(jqt '.ok and .data.added == "gro"')"
GROK_KEY_FILE="$HOME/.config/claude-launcher/workers/gro/home/xai-api-key"
api "worker-list"
check "grok listed, not signed in" "$(jqt '.data.workers[] | select(.name=="gro") | .kind=="grok" and .signed_in==false')"
api "cluster"
check "cluster lists grok without usage" "$(jqt '.data.accounts[] | select(.name=="gro") | .kind=="grok" and .usage==null')"
api "worker-login-code gro"
check "grok: nothing to wait for without a started sign-in" "$(jqt '.ok == false and .error.code == "login_failed"')"
api "worker-set-key gro" "short"
check "short xAI key refused" "$(jqt '.ok == false')"
api "worker-set-key gro" 'xai-DemoDemo;DemoDemo'
check "xAI key with odd characters refused" "$(jqt '.ok == false')"
api "worker-set-key gro" 'abcd_1234567890abcd1234567890abcd'
check "a key that does not start with xai- is refused" "$(jqt '.ok == false and (.error.message | contains("xai-"))')"
[[ ! -e "$GROK_KEY_FILE" ]]; check "refused keys are not saved" $?
# First key save with the CLI missing: the official installer runs, in a clean environment.
# A real grok on the machine running the tests (the app installs one on first use) must not hide the "missing CLI" cases.
OLD_PATH="$PATH"; PATH="$(tr ':' '\n' <<<"$PATH" | while read -r d; do [[ -x "$d/grok" && "$d" != "$HOME/.local/bin" ]] || echo "$d"; done | paste -sd: -)"
mv "$HOME/.local/bin/grok" "$STUB_STATE/grok-real"
touch "$STUB_STATE/grok-install-fail"
api "worker-set-key gro" "xai-GrokDemoDemoDemoDemo1234567890"
check "install failure is reported" "$(jqt '.ok == false and (tostring | contains("Grok CLI"))')"
[[ ! -e "$GROK_KEY_FILE" ]]; check "no key saved when the CLI can't be installed" $?
api "worker-login-start gro"
check "account sign-in reports a failed install too" "$(jqt '.ok == false and (tostring | contains("Grok CLI"))')"
rm "$STUB_STATE/grok-install-fail"
OLD_ANTHROPIC="${ANTHROPIC_API_KEY:-}"; export ANTHROPIC_API_KEY=main-key-should-not-reach-the-installer
api "worker-set-key gro" "xai-GrokDemoDemoDemoDemo1234567890"
if [[ -n "$OLD_ANTHROPIC" ]]; then export ANTHROPIC_API_KEY="$OLD_ANTHROPIC"; else unset ANTHROPIC_API_KEY; fi
check "grok key saved after the installer ran" "$(jqt '.ok and .data.saved == "gro"')"
[[ -L "$HOME/.local/bin/grok" && -x "$HOME/.grok/downloads/v1/grok" ]]; check "installer linked grok into ~/.local/bin" $?
grep -qx "anthropic=unset bin=$HOME/.local/bin" "$STUB_STATE/grok-install-log"; check "installer got a clean environment and GROK_BIN_DIR" $?
[[ "$(stat -c %a "$GROK_KEY_FILE")" == 600 && "$(cat "$GROK_KEY_FILE")" == xai-GrokDemoDemoDemoDemo1234567890 ]]; check "grok key file is mode 600" $?
[[ ! -e "$GROK_KEY_FILE.new" ]]; check "no temporary key file left" $?
api "worker-list"
check "grok worker signed in with the key" "$(jqt '.data.workers[] | select(.name=="gro") | .signed_in')"
! grep -rq "xai-GrokDemo" "$HOME/.local/state/claude-launcher/" "$STUB_STATE" 2>/dev/null; check "grok key is not in the api log or any stub's argv" $?
# Installed but broken: refused, the old key stays.
touch "$STUB_STATE/grok-version-fail"
api "worker-set-key gro" "xai-AnotherDemoDemoDemoDemo12345"
check "a grok that won't run is reported" "$(jqt '.ok == false')"
[[ "$(cat "$GROK_KEY_FILE")" == xai-GrokDemoDemoDemoDemo1234567890 ]]; check "old grok key kept" $?
rm "$STUB_STATE/grok-version-fail"
PATH="$OLD_PATH"
echo "grok account sign-in"
export CLAUDERC_GROK_LOGIN_WAIT=1   # a "still waiting" answer in 1 s, not 120
api "worker-add acc grok" "Grok account"
ACC_AUTH="$HOME/.config/claude-launcher/workers/acc/home/.grok/auth.json"
echo "ZZ9Y-8X7W" >"$STUB_STATE/grok-login-code"
api "worker-login-start acc"
check "start gives the link, the code and the session" "$(jqt '.ok and .data.url == "https://accounts.x.ai/oauth2/device?user_code=ZZ9Y-8X7W" and .data.code == "ZZ9Y-8X7W" and .data.session == "worker-login-acc"')"
api "worker-login-code acc"
check "not approved yet = the retryable answer" "$(jqt '.ok == false and .error.code == "login_pending"')"
tmux has-session -t "=worker-login-acc" 2>/dev/null; check "waiting leaves the sign-in running" $?
api "worker-list"
check "not signed in before approval" "$(jqt '.data.workers[] | select(.name=="acc") | .signed_in == false')"
touch "$STUB_STATE/grok-login-approve"
sleep 0.5
api "worker-login-code acc"
check "signed in after approval" "$(jqt '.ok and .data.logged_in')"
[[ "$(stat -c %a "$ACC_AUTH")" == 600 ]]; check "the login is in the worker's home, mode 600" $?
[[ ! -e "$HOME/.grok/auth.json" ]]; check "the owner's own Grok login is not touched" $?
api "worker-login-code acc"
check "a retry after a lost connection gets the same answer" "$(jqt '.ok and .data.logged_in')"
api "worker-login-cancel acc"
tmux has-session -t "=worker-login-acc" 2>/dev/null; [[ $? -ne 0 ]]; check "login session ended after the answer was read" $?
[[ -s "$ACC_AUTH" ]]; check "ending the session keeps the login" $?
[[ ! -e "$HOME/.config/claude-launcher/workers/acc/home/xai-api-key" ]]; check "no key involved" $?
api "worker-list"
check "signed in with only the account login" "$(jqt '.data.workers[] | select(.name=="acc") | .signed_in')"
rm "$STUB_STATE/grok-login-approve" "$STUB_STATE/grok-login-code"
# A key or an older login must not count as this sign-in being finished.
api "worker-login-start gro"
api "worker-login-code gro"
check "a worker with a key still waits for the approval" "$(jqt '.ok == false and .error.code == "login_pending"')"
api "worker-login-cancel gro"
check "cancel answers" "$(jqt '.ok and .data.cancelled')"
tmux has-session -t "=worker-login-gro" 2>/dev/null; [[ $? -ne 0 ]]; check "cancel ends the login session" $?
api "worker-login-code gro"
check "waiting after a cancel is a real failure" "$(jqt '.ok == false and .error.code == "login_failed"')"
api "worker-list"
check "cancelling keeps the key" "$(jqt '.data.workers[] | select(.name=="gro") | .signed_in')"
api "worker-login-start acc"
api "worker-login-code acc"
check "re-sign-in waits although a login exists" "$(jqt '.ok == false and .error.code == "login_pending"')"
touch "$STUB_STATE/grok-login-deny"; sleep 0.5
api "worker-login-code acc"
check "a refused sign-in is a real failure with the pane" "$(jqt '.ok == false and .error.code == "login_failed" and (.error.pane | contains("denied"))')"
api "worker-login-code acc"
check "a refused sign-in stays refused on a retry" "$(jqt '.ok == false and .error.code == "login_failed"')"
[[ -s "$ACC_AUTH" ]]; check "a refused re-sign-in keeps the old login" $?
rm "$STUB_STATE/grok-login-deny"
api "worker-add acc2 grok" "No login file"
api "worker-login-start acc2"
touch "$STUB_STATE/grok-login-nofile"; sleep 0.5
api "worker-login-code acc2"
check "exit 0 without a login file is not success" "$(jqt '.ok == false and .error.code == "login_failed" and (.error.message | contains(".grok/auth.json"))')"
rm "$STUB_STATE/grok-login-nofile"
api "worker-remove acc2"
api "worker-login-start acc"
api "worker-remove acc"
tmux has-session -t "=worker-login-acc" 2>/dev/null; [[ $? -ne 0 ]]; check "removing a worker ends its sign-in" $?
unset CLAUDERC_GROK_LOGIN_WAIT
api "worker-remove gro"; api "worker-remove gpt"; api "worker-remove gem"
api "worker-list"
check "no workers yet" "$(jqt '.ok and (.data.workers | length == 0)')"
api "worker-add research" "Reads docs & \"quotes\", finds sources"
check "add worker" "$(jqt '.ok and .data.added == "research"')"
api "worker-add research" "again"
check "duplicate worker refused" "$(jqt '.ok == false')"
api "worker-list"
check "role stored verbatim, default mode, not signed in" "$(jqt '.data.workers[0] | .name=="research" and .role=="Reads docs & \"quotes\", finds sources" and .mode=="acceptEdits" and .signed_in==false')"
api "worker-set research mode" "bypassPermissions"
check "set mode" "$(jqt '.ok')"
api "worker-set research mode" "rm -rf"
check "bad mode refused" "$(jqt '.ok == false')"
api "worker-set research model" "claude-sonnet-5-5"; check "set model" "$(jqt '.ok')"
api "worker-set research model" "bad model!"; check "bad model refused" "$(jqt '.ok == false')"
api "worker-set research effort" "high"; check "set effort" "$(jqt '.ok')"
api "worker-set research effort" "turbo"; check "bad effort refused" "$(jqt '.ok == false')"
jq -e '.model=="claude-sonnet-5-5" and .effort=="high"' "$HOME/.config/claude-launcher/workers/research/meta.json" >/dev/null; check "model and effort in meta.json" $?
api "worker-set research role" "Docs"
api "worker-list"
check "mode and role saved" "$(jqt '.data.workers[0].mode=="bypassPermissions" and .data.workers[0].role=="Docs"')"
mkdir -p "$HOME/.config/claude-launcher/workers/research/tasks"
printf '{"id":"aaaa1111","task":"t1","status":"done","reply":"hello","started":100}' >"$HOME/.config/claude-launcher/workers/research/tasks/aaaa1111.json"
printf '{"id":"bbbb2222","task":"t2","status":"failed","error":"boom","started":200}' >"$HOME/.config/claude-launcher/workers/research/tasks/bbbb2222.json"
api "worker-runs research"
check "runs newest first" "$(jqt '.data.runs[0].id=="bbbb2222" and .data.runs[1].reply=="hello"')"
api "worker-runs nope"
check "runs of unknown worker refused" "$(jqt '.ok == false')"
api "worker-remove research"
check "remove worker" "$(jqt '.ok')"
api "worker-add ops" "Ops"
api "worker-login-start ops"
check "worker login gives a URL" "$(jqt '.ok and (.data.url | startswith("https://"))')"
grep -q "^worker-login-ops	" "$LIST"; [[ $? -ne 0 ]]; check "worker login not saved by autostart" $?
api "worker-login-code ops" "bad-code-789"
check "bad worker code refused" "$(jqt '.ok == false')"
api "worker-login-start ops"
api "worker-login-code ops" "good-code-789"
check "worker login succeeds" "$(jqt '.ok and .data.logged_in')"
[[ -s "$HOME/.config/claude-launcher/workers/ops/home/.credentials.json" ]]; check "creds landed in the worker's own dir" $?
api "worker-list"
check "worker shows signed in" "$(jqt '.data.workers[] | select(.name=="ops") | .signed_in')"
api "sessions"
grep -q "worker-login-ops" <<<"$OUT"; [[ $? -ne 0 ]]; check "login helper not listed as a session" $?
api "cluster-session demo-app2"
check "chat lists workers, none attached" "$(jqt '.ok and (.data.workers | map(select(.attached)) | length == 0) and (.data.workers | map(.name) | index("ops"))')"
api "cluster-attach demo-app2 ops on"
check "attach a worker to a chat" "$(jqt '.ok and .data.state=="on"')"
api "cluster-assign demo-app2 ops role" "Build the UI"
api "cluster-assign demo-app2 ops mode" "plan"
check "per-chat role and mode saved" "$(jqt '.ok')"
api "cluster-assign demo-app2 ops mode" "rm -rf"
check "bad per-chat mode refused" "$(jqt '.ok == false')"
api "cluster-session demo-app2"
check "attached with this chat's role and mode" "$(jqt '.data.workers[] | select(.name=="ops") | .attached and .role=="Build the UI" and .mode=="plan"')"
PD="$(readlink -f "$HOME/projects/demo-app2")"
TD2="$HOME/.config/claude-launcher/workers/ops/tasks"
printf '{"id":"cccc0001","worker":"ops","task":"open one","status":"done","branch":"cluster/ops/cccc0001","project":"%s","started":5}' "$PD" >"$TD2/cccc0001.json"
printf '{"id":"cccc0002","worker":"ops","task":"merged","status":"done","branch":"cluster/ops/cccc0002","closed":"merged","project":"%s","started":6}' "$PD" >"$TD2/cccc0002.json"
printf '{"id":"cccc0003","worker":"ops","task":"other project","status":"running","project":"/elsewhere","started":7}' >"$TD2/cccc0003.json"
printf '{"id":"cccc0004","worker":"ops","task":"going","status":"running","project":"%s","started":8}' "$PD" >"$TD2/cccc0004.json"
api "cluster-session demo-app2"
check "chat sees its own open work (running task, unmerged branch) only" "$(jqt '.data.tasks | map(.id) == ["cccc0004","cccc0001"]')"
rm -f "$TD2"/cccc000*.json
api "cluster-assign demo-app2 nobody role" "x"
check "role for an unknown worker refused" "$(jqt '.ok == false')"
api "worker-list"
check "the worker's own role is untouched" "$(jqt '.data.workers[] | select(.name=="ops") | .role=="Ops" and .mode=="acceptEdits"')"
api "cluster-assign demo-app2 ops role" ""
api "cluster-session demo-app2"
check "empty role goes back to the worker's own" "$(jqt '.data.workers[] | select(.name=="ops") | .role=="Ops" and .mode=="plan"')"
echo "worker rename"
for bad in "worker-rename" "worker-rename ops" "worker-rename ops ../x" "worker-rename a/b c" "worker-rename ops -x" "worker-rename ops a b"; do
  api "$bad"; check "runner rejects: $bad" "$(jqt '.ok == false')"
done
api "worker-rename ops ops"; check "rename to the same name refused" "$(jqt '.ok == false')"
api "worker-add dupw" "x"; api "worker-rename ops dupw"; check "rename onto an existing worker refused" "$(jqt '.ok == false')"; api "worker-remove dupw"
api "worker-rename nobody x1"; check "rename of an unknown worker refused" "$(jqt '.ok == false')"
printf '{"id":"dddd0001","worker":"ops","status":"done","wt":"%s/.config/claude-launcher/workers/ops/trees/dddd0001"}' "$HOME" >"$TD2/dddd0001.json"
printf '{"id":"dddd0002","worker":"ops","status":"running"}' >"$TD2/dddd0002.json"
api "worker-rename ops ops2"; check "rename refused while a task is running" "$(jqt '.ok == false')"
[[ -f "$HOME/.config/claude-launcher/workers/ops/meta.json" ]]; check "refused rename leaves the worker where it was" $?
rm -f "$TD2/dddd0002.json"
api "worker-rename ops ops2"; check "rename works" "$(jqt '.ok and .data.renamed == "ops2"')"
RW="$HOME/.config/claude-launcher/workers"
[[ ! -e "$RW/ops" && -f "$RW/ops2/meta.json" ]]; check "folder moved" $?
grep -q "workers/ops2/trees/dddd0001" "$RW/ops2/tasks/dddd0001.json" && ! grep -q "workers/ops/" "$RW/ops2/tasks/dddd0001.json"; check "task record paths updated" $?
api "worker-list"; check "listed under the new name with its role" "$(jqt '(.data.workers | map(.name) | index("ops2")) != null and (.data.workers | map(.name) | index("ops")) == null')"
api "cluster-session demo-app2"
api "cluster-attach demo-app2 ops2 on"; api "worker-rename ops2 ops"; api "cluster-session demo-app2"
check "attached list follows the rename" "$(jqt '.data.workers[] | select(.name=="ops") | .attached')"
rm -f "$RW/ops/tasks/dddd0001.json"
api "cluster-attach demo-app2 ops off"
api "cluster-session demo-app2"
check "detach" "$(jqt '.data.workers[] | select(.name=="ops") | .attached == false')"
api "cluster-attach nosuch ops on"; check "attach needs a running session" "$(jqt '.ok == false')"
api "cluster-attach demo-app2 nobody on"; check "attach needs a real worker" "$(jqt '.ok == false')"
for bad in "cluster-session" "cluster-session a b" "cluster-attach a" "cluster-attach a ops maybe" "cluster-attach ../x ops on" "cluster-assign a ops color" "cluster-assign a b"; do
  api "$bad"
  check "runner rejects: $bad" "$(jqt '.ok == false')"
done
api "worker-remove ops"
check "remove signed-in worker" "$(jqt '.ok')"
api "worker-list"
check "worker gone" "$(jqt '.data.workers | length == 0')"

echo "hosts"
ALOG="$HOME/.local/state/claude-launcher/api.log"
HD="$HOME/.config/claude-launcher/hosts"
cp "$HERE/stubs/ssh" "$HOME/.local/bin/ssh"   # (the migrate tests put their own ssh there later)
ssh-keygen -q -t ed25519 -N '' -C hostkey -f "$WORK/hostkey" </dev/null
ssh-keygen -q -t ed25519 -N '' -C hostkey2 -f "$WORK/hostkey2" </dev/null
ssh-keygen -q -t ed25519 -N '' -C userkey -f "$WORK/userkey" </dev/null
ssh-keygen -q -t ed25519 -N '' -C otherkey -f "$WORK/otherkey" </dev/null
ssh-keygen -q -t ed25519 -N 'key-pass-phrase' -C locked -f "$WORK/lockedkey" </dev/null
cp "$WORK/hostkey.pub" "$STUB_STATE/host_key.pub"
HFP="$(ssh-keygen -lf "$WORK/hostkey.pub" | awk '{print $2}')"
mkdir -p "$STUB_STATE/remote/.ssh"; cp "$WORK/userkey.pub" "$STUB_STATE/remote/.ssh/authorized_keys"
UK64="$(base64 -w0 "$WORK/userkey")"
HPW="Pw-Very-Secret-42"; echo "$HPW" >"$STUB_STATE/host_password"
add_in() { printf '%s\n' "$@"; }
nothing_new() { [[ ! -e "$HD/$1" && -z "$(find "$HD" -maxdepth 1 -name '.new-*' 2>/dev/null)" ]]; }
for bad in "host-list x" "host-probe x" "host-add" "host-add Web" "host-add -x" "host-add 1web" "host-add web extra" "host-add ../x" \
  "host-add $(printf 'a%.0s' {1..31})" "host-test" "host-test a b" "host-remove web_1" "host-session" "host-session a b" "host-session ../x" \
  "host-attach a web" "host-attach a web maybe" "host-attach ../x web on" "host-attach a Web on" "host-attach a web on x"; do
  api "$bad"
  check "forbidden: $bad" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
api "host-list"
check "no hosts yet" "$(jqt '.ok and .data.hosts == []')"
api "host-probe" "$(add_in web.example.com 22)"
check "probe returns the fingerprint" "$(jqt ".ok and .data.fingerprint == \"$HFP\" and .data.keytype == \"ED25519\"")"
api "host-probe" "$(add_in 2001:db8::10 2222)"
check "probe an IPv6 address on another port" "$(jqt ".ok and .data.fingerprint == \"$HFP\"")"
[[ "$(cat "$STUB_STATE/keyscan-argv")" == $'2001:db8::10\n2222' ]]; check "keyscan got the address and port" $?
for bad in "bad host|22" "-oProxyCommand=x|22" "h.example.com|0" "h.example.com|70000" "h.example.com|22x" "h.example.com;id|22" "|"; do
  api "host-probe" "$(tr '|' '\n' <<<"$bad")"
  check "probe refuses: $bad" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
touch "$STUB_STATE/ssh-unreachable"
api "host-probe" "$(add_in web.example.com 22)"
check "probe: unreachable is an error" "$(jqt '.ok==false and .error.code=="unreachable"')"
api "host-add web" "$(add_in web.example.com 2222 deploy "$HFP" key "$UK64")"
check "add: unreachable is an error" "$(jqt '.ok==false and .error.code=="unreachable"')"
nothing_new web; check "...nothing saved" $?
rm -f "$STUB_STATE/ssh-unreachable"

api "host-add web" "$(add_in web.example.com 2222 deploy "$HFP" key "$UK64")"
check "add with a key" "$(jqt '.ok and .data.saved=="web"')"
[[ "$(stat -c %a "$HD")" == 700 && "$(stat -c %a "$HD/web")" == 700 && "$(stat -c %a "$HD/web/key")" == 600 && "$(stat -c %a "$HD/web/known_hosts")" == 600 ]]
check "hosts folder 700, key and known_hosts 600" $?
cmp -s "$HD/web/key" "$WORK/userkey"; check "the key is stored as sent" $?
[[ "$(cat "$HD/web/known_hosts")" == "[web.example.com]:2222 $(awk '{print $1, $2}' "$WORK/hostkey.pub")" ]]; check "known_hosts pins exactly the confirmed key" $?
grep -qx 'StrictHostKeyChecking=yes' "$STUB_STATE/ssh-argv" && grep -qx 'BatchMode=yes' "$STUB_STATE/ssh-argv" && grep -qx 'PasswordAuthentication=no' "$STUB_STATE/ssh-argv" &&
  grep -qx 'IdentitiesOnly=yes' "$STUB_STATE/ssh-argv" && grep -qx 'ConnectTimeout=10' "$STUB_STATE/ssh-argv" && [[ "$(tail -n 1 "$STUB_STATE/ssh-argv")" == true ]]
check "key login verified with the safe options" $?
api "host-list"
check "host-list shows it" "$(jqt ".data.hosts == [{name:\"web\",address:\"web.example.com\",port:2222,user:\"deploy\",auth:\"key\",fingerprint:\"$HFP\",added:.data.hosts[0].added,setup:null}] and (.data.hosts[0].added | type) == \"number\"")"
grep -qF "${UK64:40:40}" <<<"$OUT"; [[ $? -ne 0 ]]; check "host-list has no key material" $?

api "host-add pw" "$(add_in web.example.com 22 deploy "$HFP" password wrong-password)"
check "add: wrong password refused" "$(jqt '.ok==false and .error.code=="auth_failed"')"
nothing_new pw; check "...nothing saved" $?
rm -f "$STUB_STATE/ssh-env-askpass"
api "host-add pw" "$(add_in web.example.com 22 deploy "$HFP" password "$HPW")"
check "add with a password" "$(jqt '.ok and .data.saved=="pw"')"
[[ -e "$STUB_STATE/ssh-env-askpass" ]]; check "the password went through askpass" $?
[[ "$(tail -n 1 "$STUB_STATE/remote/.ssh/authorized_keys")" == "$(ssh-keygen -y -f "$HD/pw/key" | awk '{print $1, $2}') clauderc-host-pw" ]]
check "the server's own new key was installed on the host" $?
[[ "$(jq -r .auth "$HD/pw/meta.json")" == password && "$(ls -A "$HD/pw" | sort | tr '\n' ' ')" == "key known_hosts meta.json " ]]; check "only key, known_hosts and meta are kept" $?
! grep -rqF "$HPW" "$HD" "$ALOG" "$STUB_STATE/ssh-argv"; check "the password is stored nowhere (hosts, api.log, ssh argv)" $?
grep -qF "${UK64:40:40}" "$ALOG"; [[ $? -ne 0 ]]; check "no key material in api.log" $?

cp "$WORK/hostkey2.pub" "$STUB_STATE/host_key.pub"
api "host-add moved" "$(add_in web.example.com 22 deploy "$HFP" key "$UK64")"
check "add: a changed host key is refused" "$(jqt '.ok==false and .error.code=="fingerprint_mismatch"')"
nothing_new moved; check "...nothing saved" $?
cp "$WORK/hostkey.pub" "$STUB_STATE/host_key.pub"
api "host-add bad" "$(add_in web.example.com 22 deploy "$HFP" key "$(printf 'not a private key at all' | base64 -w0)")"
check "add: not a key refused" "$(jqt '.ok==false and .error.code=="invalid_key"')"
api "host-add bad" "$(add_in web.example.com 22 deploy "$HFP" key "not base64!")"
check "add: not base64 refused" "$(jqt '.ok==false and .error.code=="invalid_key"')"
api "host-add bad" "$(add_in web.example.com 22 deploy "$HFP" key "$(base64 -w0 "$WORK/lockedkey")")"
check "add: a passphrase key is refused with a clear message" "$(jqt '.ok==false and .error.code=="invalid_key" and (.error.message | test("passphrase"))')"
api "host-add bad" "$(add_in web.example.com 22 deploy "$HFP" key "$(base64 -w0 "$WORK/otherkey")")"
check "add: a key the host doesn't accept is refused" "$(jqt '.ok==false and .error.code=="auth_failed"')"
nothing_new bad; check "...nothing saved after any of those" $?
for bad in "a b|22|deploy|$HFP|key" "web.example.com|22|Root|$HFP|key" "web.example.com|22|-oProxyCommand=x|$HFP|key" \
  "web.example.com|22|deploy|SHA256:short|key" "web.example.com|22|deploy|$HFP|token" "web.example.com|0|deploy|$HFP|key"; do
  api "host-add bad" "$(tr '|' '\n' <<<"$bad")"$'\n'"$UK64"
  check "add refuses: ${bad:0:40}" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
api "host-add bad" "$(add_in web.example.com 22 deploy "$HFP" password "")"
check "add refuses: no password" "$(jqt '.ok==false and .error.code=="invalid_name"')"
nothing_new bad; check "...nothing saved" $?
api "host-add web" "$(add_in web.example.com 22 deploy "$HFP" key "$UK64")"
check "add again is refused (remove it first)" "$(jqt '.ok==false and .error.code=="invalid_name"')"
[[ "$(jq -r .port "$HD/web/meta.json")" == 2222 ]]; check "...the existing host is untouched" $?
mkdir -p "$HD/.new-old.stale" && touch -d '30 minutes ago' "$HD/.new-old.stale"
api "host-add moved2" "$(add_in web.example.com 22 deploy "$HFP" key "$UK64")"
[[ ! -e "$HD/.new-old.stale" ]]; check "stale half-made host folders are cleaned up" $?
api "host-remove moved2"
# A key this server generates; the owner puts the public half on the host (e.g. the provider's install form).
for bad in "host-keygen" "host-keygen Gen" "host-keygen ../x" "host-keygen a b"; do
  api "$bad"; check "forbidden: $bad" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
api "host-add gen" "$(add_in web.example.com 22 deploy "$HFP" generated -)"
check "add generated before host-keygen is refused" "$(jqt '.ok==false and (.error.message | test("Generate or import the key first"))')"
nothing_new gen; check "...nothing saved" $?
api "host-keygen web"
check "keygen for an existing host is refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "host-keygen gen"
check "keygen returns a public key and its fingerprint" "$(jqt '.ok and (.data.public_key | test("^ssh-ed25519 [A-Za-z0-9+/=]+ clauderc-host-gen$")) and (.data.fingerprint | test("^SHA256:[A-Za-z0-9+/]{43}$"))')"
GPUB="$(jq -r .data.public_key <<<"$OUT")"; GFP="$(jq -r .data.fingerprint <<<"$OUT")"
[[ "$(ssh-keygen -lf /dev/stdin <<<"$GPUB" | awk '{print $2}')" == "$GFP" ]]; check "...the fingerprint is the key's" $?
GPRIV="$(sed -n 2p "$HD/.keygen-gen/key")"
[[ -n "$GPRIV" && "$(stat -c %a "$HD/.keygen-gen")" == 700 && "$(stat -c %a "$HD/.keygen-gen/key")" == 600 ]]; check "pending key folder 700, key 600" $?
! grep -qF -e "$GPRIV" -e "PRIVATE KEY" <<<"$OUT" && ! grep -qF -e "$GPRIV" -e "PRIVATE KEY" "$ALOG"; check "no private key text in the reply or api.log" $?
api "host-keygen gen"
check "keygen again shows the same key" "$(jqt ".ok and .data.public_key == \"$GPUB\"")"
api "host-add gen" "$(add_in web.example.com 22 deploy "$HFP" generated -)"
check "add generated: a key the host doesn't know yet is refused with a hint" "$(jqt '.ok==false and .error.code=="auth_failed" and (.error.message | test("authorized_keys"))')"
[[ ! -e "$HD/gen" && -f "$HD/.keygen-gen/key" ]]; check "...nothing saved, the pending key stays" $?
echo "$GPUB" >>"$STUB_STATE/remote/.ssh/authorized_keys"
api "host-add gen" "$(add_in web.example.com 22 deploy "$HFP" generated -)"
check "add generated once the host has the key" "$(jqt '.ok and .data.saved=="gen"')"
[[ "$(jq -r .auth "$HD/gen/meta.json")" == generated && "$(ls -A "$HD/gen" | sort | tr '\n' ' ')" == "key known_hosts meta.json " ]]; check "...saved as generated" $?
[[ "$(ssh-keygen -y -f "$HD/gen/key" | awk '{print $2}')" == "$(awk '{print $2}' <<<"$GPUB")" && "$(stat -c %a "$HD/gen/key")" == 600 ]]; check "...with the generated key (600)" $?
[[ ! -e "$HD/.keygen-gen" ]]; check "...and the pending folder is gone" $?
api "host-list"; check "host-list shows auth generated" "$(jqt '[.data.hosts[] | select(.name=="gen") | .auth] == ["generated"]')"
mkdir -p "$HD/.keygen-old" && touch -d '25 hours ago' "$HD/.keygen-old"
api "host-keygen gen2"
[[ ! -e "$HD/.keygen-old" && -f "$HD/.keygen-gen2/key" ]]; check "pending keys older than 24 h are cleaned up" $?
rm -rf "$HD/.keygen-gen2"
api "host-remove gen"
# The owner's own key, imported as the pending key (stdin = the private key as base64).
for bad in "host-keyimport" "host-keyimport Imp" "host-keyimport ../x" "host-keyimport a b"; do
  api "$bad"; check "forbidden: $bad" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
ssh-keygen -q -t rsa -b 2048 -N '' -C 'someone@laptop' -f "$WORK/impkey" </dev/null
IPRIV="$(sed -n 2p "$WORK/impkey")"
api "host-keyimport web" "$(base64 -w0 "$WORK/impkey")"
check "keyimport for an existing host is refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "host-keyimport imp" "$(base64 -w0 "$WORK/lockedkey")"
check "keyimport: a passphrase key is refused with a clear message" "$(jqt '.ok==false and .error.code=="invalid_key" and (.error.message | test("passphrase"))')"
api "host-keyimport imp" "$(printf 'not a private key at all' | base64 -w0)"
check "keyimport: not a key refused" "$(jqt '.ok==false and .error.code=="invalid_key" and (.error.message | test("isn.t a private key"))')"
api "host-keyimport imp" "not base64!"
check "keyimport: not base64 refused" "$(jqt '.ok==false and .error.code=="invalid_key"')"
api "host-keyimport imp" ""
check "keyimport: no key refused" "$(jqt '.ok==false and .error.code=="invalid_key"')"
[[ ! -e "$HD/.keygen-imp" && -z "$(find "$HD" -maxdepth 1 -name '.new-*' 2>/dev/null)" ]]; check "...nothing kept after any of those" $?
api "host-keyimport imp" "$(base64 -w0 "$WORK/impkey")"
check "keyimport returns the public key and its fingerprint" "$(jqt ".ok and .data.public_key == \"$(ssh-keygen -y -f "$WORK/impkey" | awk '{print $1, $2}')\" and .data.fingerprint == \"$(ssh-keygen -lf "$WORK/impkey.pub" | awk '{print $2}')\"")"
IPUB="$(jq -r .data.public_key <<<"$OUT")"
cmp -s "$HD/.keygen-imp/key" "$WORK/impkey" && [[ "$(stat -c %a "$HD/.keygen-imp")" == 700 && "$(stat -c %a "$HD/.keygen-imp/key")" == 600 ]]
check "...stored as the pending key (folder 700, key 600)" $?
! grep -qF -e "$IPRIV" -e "PRIVATE KEY" <<<"$OUT" && ! grep -qF -e "$IPRIV" -e "PRIVATE KEY" -e "$(base64 -w0 "$WORK/impkey" | cut -c40-80)" "$ALOG"
check "no private key text in the reply or api.log" $?
api "host-keygen imp"
check "keygen after an import makes a new key" "$(jqt '.ok and (.data.public_key | test("^ssh-ed25519 [A-Za-z0-9+/=]+ clauderc-host-imp$"))')"
api "host-keyimport imp" "$(base64 -w0 "$WORK/impkey")"
check "importing again replaces the pending key" "$(jqt ".ok and .data.public_key == \"$IPUB\"")"
cmp -s "$HD/.keygen-imp/key" "$WORK/impkey"; check "...with the imported key" $?
echo "$IPUB" >>"$STUB_STATE/remote/.ssh/authorized_keys"
api "host-add imp" "$(add_in web.example.com 22 deploy "$HFP" generated -)"
check "add generated uses the imported key" "$(jqt '.ok and .data.saved=="imp"')"
cmp -s "$HD/imp/key" "$WORK/impkey" && [[ "$(ls -A "$HD/imp" | sort | tr '\n' ' ')" == "key known_hosts meta.json " && ! -e "$HD/.keygen-imp" ]]
check "...saved with that key, pending folder gone" $?
api "host-remove imp"

api "host-test web"
check "host-test ok" "$(jqt '.ok and .data.ok')"
touch "$STUB_STATE/ssh-unreachable"
api "host-test web"
check "host-test shows ssh's error" "$(jqt '.ok==false and (.error.message | test("Connection refused"))')"
rm -f "$STUB_STATE/ssh-unreachable"
api "host-test nosuch"
check "host-test unknown host" "$(jqt '.ok==false and .error.code=="invalid_name"')"
# host-authorize: the owner's own public key (phone terminal app, PC) goes into the host account's authorized_keys, once.
ssh-keygen -q -t ed25519 -N '' -C 'phone@term' -f "$WORK/phonekey" </dev/null
PHONEPUB="$(cat "$WORK/phonekey.pub")"
# It lets another key into the host account: like migrate-authorize, it needs ALLOW_RUN=1.
api "host-authorize web" "$PHONEPUB"
check "authorize: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
[[ ! -e "$STUB_STATE/remote/.ssh/authorized_keys" ]] || ! grep -qF "$(awk '{print $2}' "$WORK/phonekey.pub")" "$STUB_STATE/remote/.ssh/authorized_keys"
check "authorize: ...and nothing reached the host" $?
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
api "host-authorize web" "$PHONEPUB"
check "authorize: key added" "$(jqt '.ok and .data.host=="web" and .data.added==true')"
[[ "$(grep -cF "$(awk '{print $2}' "$WORK/phonekey.pub")" "$STUB_STATE/remote/.ssh/authorized_keys")" == 1 ]]; check "authorize: it is in authorized_keys once" $?
[[ "$(stat -c %a "$STUB_STATE/remote/.ssh/authorized_keys")" == 600 ]]; check "authorize: authorized_keys is mode 600" $?
api "host-authorize web" "$PHONEPUB"
check "authorize: again says already there" "$(jqt '.ok and .data.added==false')"
[[ "$(grep -cF "$(awk '{print $2}' "$WORK/phonekey.pub")" "$STUB_STATE/remote/.ssh/authorized_keys")" == 1 ]]; check "authorize: ...and is not duplicated" $?
api "host-authorize web" "$(awk '{print $1, $2}' "$WORK/phonekey.pub") evil;rm -rf /\$(id)"
check "authorize: a hostile comment is cleaned, not run" "$(jqt '.ok')"
! grep -qE '[;$()]' "$STUB_STATE/remote/.ssh/authorized_keys"; check "authorize: no shell characters reached the host" $?
api "host-authorize web" "$(cat "$WORK/phonekey")"; check "authorize: a PRIVATE key is refused" "$(jqt '.ok==false and .error.code=="invalid_key"')"
api "host-authorize web" "ssh-dss AAAAB3NzaC1kc3MAAACBAL0000000000000000000000000000000"; check "authorize: an unsupported key type is refused" "$(jqt '.ok==false and .error.code=="invalid_key"')"
api "host-authorize web" "ssh-ed25519 AAAA"; check "authorize: a too-short key is refused" "$(jqt '.ok==false and .error.code=="invalid_key"')"
api "host-authorize web" $'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOnotarealkeyatallxxxxxxxxxxxxxxxxxxxxxxxxxxx'; check "authorize: a garbage key blob is refused" "$(jqt '.ok==false and .error.code=="invalid_key"')"
api "host-authorize nosuch" "$PHONEPUB"; check "authorize: unknown host" "$(jqt '.ok==false and .error.code=="invalid_name"')"
for bad in "host-authorize" "host-authorize Web" "host-authorize ../x" "host-authorize web extra"; do
  api "$bad" "$PHONEPUB"; check "runner refuses '$bad'" "$(jqt '.ok == false')"
done
grep -qF "$(awk '{print $2}' "$WORK/phonekey.pub")" "$HOME/.local/state/claude-launcher/api.log"; [[ $? -ne 0 ]]; check "authorize: the key is not in api.log" $?
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
# host-key-export: the key this server uses for a host, to use from another SSH program. A secret leaving the server: needs ALLOW_RUN=1.
api "host-key-export web"; check "key export: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
api "host-key-export web"
check "key export: returns the private and public key" "$(jqt '.ok and .data.name=="web" and (.data.private_key | length) > 100 and (.data.public_key | startswith("ssh-"))')"
[[ "$(jq -r .data.private_key <<<"$OUT" | base64 -d)" == "$(cat "$HD/web/key")" ]]; check "key export: it is the host's own key file, byte for byte" $?
[[ "$(jq -r .data.public_key <<<"$OUT")" == "$(ssh-keygen -y -f "$HD/web/key" | awk '{print $1, $2}')" ]]; check "key export: the public half matches" $?
api "host-key-export nosuch"; check "key export: unknown host" "$(jqt '.ok==false and .error.code=="invalid_name"')"
for bad in "host-key-export" "host-key-export Web" "host-key-export ../x" "host-key-export web extra"; do
  api "$bad"; check "runner refuses '$bad'" "$(jqt '.ok == false')"
done
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
grep -qF "$(base64 -w0 "$HD/web/key" | cut -c1-60)" "$HOME/.local/state/claude-launcher/api.log"; [[ $? -ne 0 ]]; check "key export: the key is not in api.log" $?

# host-harden: the remote script never runs here (the ssh stub records it and prints harden-out instead).
for bad in "host-harden" "host-harden Web" "host-harden ../x" "host-harden web extra" "host-harden -x"; do
  api "$bad"; check "runner refuses '$bad'" "$(jqt '.ok == false')"
done
api "host-harden nosuch" $'80\nharden'; check "harden: unknown host" "$(jqt '.ok==false and .error.code=="invalid_name"')"
rm -f "$STUB_STATE/ssh-log"
for bad in "80,abc|" "0|" "70000|" "80/sctp|" "80/tcp/udp|" "-1|" "80;id|" "\$(id)|" "|reboot" "|harden,web,evil" "|harden;id" \
  "$(seq -s, 1 21)|" "$(seq -s, 8001 8021)|harden"; do
  api "host-harden web" "$(tr '|' '\n' <<<"$bad")"
  check "harden refuses '${bad:0:40}'" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
[[ ! -e "$STUB_STATE/ssh-log" ]]; check "harden: bad input never reaches ssh" $?
echo password >"$STUB_STATE/sudo-mode"
api "host-harden web" $'80,443\nharden'
check "harden without passwordless sudo: needs_sudo" "$(jqt '.ok==false and .error.code=="needs_sudo" and (.error.message | test("passwordless sudo"))')"
[[ "$(wc -l <"$STUB_STATE/ssh-log")" == 1 && ! -e "$STUB_STATE/harden-script" ]]; check "...and nothing ran on the host" $?
echo nopasswd >"$STUB_STATE/sudo-mode"
printf '%s\n' "STEP packages ok ufw, fail2ban, unattended-upgrades installed" "DOCKER yes" "noise from apt" "STEP Bad ok x" "STEP x maybe y" \
  "STEP fail2ban ok sshd jail" "REVERT scheduled" "STEP firewall ok open: 22/tcp (ssh), 80/tcp. Docker is installed: ports it publishes bypass this firewall" \
  "STEP ssh failed sshd rejected the settings" "STEP swap skipped" >"$STUB_STATE/harden-out"
rm -f "$STUB_STATE/ssh-log" "$STUB_STATE/systemctl-log"
api "host-harden web" $' 80, 443,8080/tcp ,51820/udp,80/tcp,\nharden,optimize,harden'
check "harden: steps parsed, docker reported" "$(jqt '.ok and .data.ssh_port == 2222 and .data.docker == true and ([.data.steps[] | [.name, .status]] == [["packages","ok"],["fail2ban","ok"],["firewall","ok"],["ssh","failed"],["swap","skipped"]]) and .data.steps[4].detail == ""')"
check "harden: the Docker warning is in a step" "$(jqt '[.data.steps[].detail | select(test("bypass"))] | length == 1')"
api "host-list"; check "harden: the run is remembered in host-list (steps; not ok, a step failed)" "$(jqt '.data.hosts[] | select(.name=="web") | .setup.steps == ["harden","optimize"] and .setup.ok == false and (.setup.at > 0)')"
api "host-list"; check "host-list: setup is null for a host never set up" "$(jqt '[.data.hosts[] | select(.name != "web") | .setup] | all(. == null)')"
H_ENV="$(grep -E '^CLAUDERC_(SSH_PORT|PORTS|STEPS|USER)=' "$STUB_STATE/harden-env" | tr '\n' ' ')"
[[ "$H_ENV" == "CLAUDERC_PORTS=80/tcp,443/tcp,8080/tcp,51820/udp CLAUDERC_SSH_PORT=2222 CLAUDERC_STEPS=harden,optimize CLAUDERC_USER=deploy " ]]
check "harden: validated, normalised settings reach the script through sudo" $?
mapfile -t HLOG <"$STUB_STATE/ssh-log"
[[ ${#HLOG[@]} == 3 && "${HLOG[0]}" == *'sudo -n'*' true' && "${HLOG[1]}" == *'$S env '*' bash -s' && "${HLOG[2]}" == *'systemctl stop clauderc-revert.timer'* ]]
check "harden: sudo check, the script, then a fresh login that cancels the undo" $?
grep -q ' stop clauderc-revert.timer clauderc-revert.service$' "$STUB_STATE/systemctl-log"; check "...the undo timer was stopped" $?
RS="$WORK/harden-remote.sh"
awk '/^host_harden_script\(\) \{/ {f = 1} f && /^REMOTE$/ {exit} f && p {print} f && /cat <<.REMOTE.$/ {p = 1}' "$SERVER/claude-setup.sh" >"$RS"
[[ -s "$RS" ]] && cmp -s "$RS" "$STUB_STATE/harden-script"; check "harden: the embedded script went to the host on stdin, unexpanded" $?
bash -n "$RS"; check "harden: the remote script parses (bash -n)" $?
if command -v shellcheck >/dev/null; then shellcheck -s bash -S warning - <"$RS"; check "harden: the remote script is shellcheck clean" $?; fi
# Safety-audit fixes (the script only runs as root on a host, so these check its text).
! grep -q 'ufw_do limit' "$RS"; check "harden: ssh ports are allowed, never rate-limited (would drop this server)" $?
grep -q '^ignoreip = 127.0.0.1/8 ::1 100.64.0.0/10 fd7a:115c:a1e0::/48${client_ip:+ $client_ip}$' "$RS" && grep -q 'client_ip="${client_ip%% \*}"' "$RS"
check "harden: fail2ban ignores this server's address and the tailnet" $?
grep -q "ufw status 2>/dev/null | grep -q '^Status: active' && ufw_was=active" "$RS" &&
  grep -q "\[\[ \"\$ufw_was\" == inactive \]\] && revert+=' ufw disable;'" "$RS" && ! grep -q "^revert=.*ufw disable" "$RS"
check "harden: the undo turns ufw off only when it was off before" $?
grep -q "done < <(sshd -T 2>/dev/null | awk '/^port /{print \$2}')" "$RS" &&
  (($(grep -n 'add_sshd_port "\$p"; done < <(sshd -T' "$RS" | cut -d: -f1) < $(grep -n 'ufw_do --force enable' "$RS" | cut -d: -f1)))
check "harden: every sshd port is allowed before ufw is enabled" $?
(($(grep -n 'systemd-run .*clauderc-revert' "$RS" | cut -d: -f1) < $(grep -n 'ufw_do allow "\$p/tcp"' "$RS" | cut -d: -f1)))
check "harden: the undo is scheduled before any ufw change" $?
grep -q "'kbdinteractiveauthentication no' \"permitrootlogin \$root_login\" 'pubkeyauthentication yes'" "$RS"
check "harden: every sshd setting is confirmed with sshd -T" $?
! grep -q autoremove "$RS"; check "harden: no apt autoremove" $?
grep -q 'docker0 bridge' "$RS"; check "harden: the Docker warning mentions the docker0 bridge" $?
# Its own input checks (it stops before touching anything; never run as root here).
if [[ "$(command -p id -u)" != 0 ]]; then
  rs() { env -i PATH=/usr/bin:/bin CLAUDERC_SSH_PORT=22 CLAUDERC_PORTS=80/tcp CLAUDERC_STEPS=harden CLAUDERC_USER=deploy "$@" bash "$RS" 2>&1 | head -n 3; }
  for bad in CLAUDERC_SSH_PORT=0 CLAUDERC_SSH_PORT=x "CLAUDERC_PORTS=80/tcp;id" CLAUDERC_PORTS=80 CLAUDERC_STEPS=evil "CLAUDERC_USER=a b" CLAUDERC_USER=-x; do
    [[ "$(rs "$bad")" == "STEP input failed bad "* ]]; check "remote script refuses $bad" $?
  done
  [[ "$(rs)" == "STEP input failed not running as root" ]]; check "remote script needs root" $?
fi
# The fresh login fails: the host undoes everything by itself; the server waits for that and says so.
export CLAUDERC_HARDEN_WAIT=0
echo once >"$STUB_STATE/harden-lockout"; rm -f "$STUB_STATE/ssh-log" "$STUB_STATE/systemctl-log"
api "host-harden web" $'80\nharden'
check "harden: locked out → locked_out_reverted" "$(jqt '.ok==false and .error.code=="locked_out_reverted" and (.error.message | test("Nothing was left locked"))')"
mapfile -t HLOG <"$STUB_STATE/ssh-log"
[[ ${#HLOG[@]} == 4 && "${HLOG[2]}" == *clauderc-revert* && "${HLOG[3]}" == true ]]; check "...after a failed check it waited and signed in again" $?
! grep -q 'stop clauderc-revert' "$STUB_STATE/systemctl-log" 2>/dev/null; check "...and never cancelled the undo" $?
echo forever >"$STUB_STATE/harden-lockout"
api "host-harden web" $'80\nharden'
check "harden: still locked after the undo → host_failed with what to check" "$(jqt '.ok==false and .error.code=="host_failed" and (.error.message | test("console"))')"
rm -f "$STUB_STATE/harden-lockout" "$STUB_STATE/ssh-locked"
unset CLAUDERC_HARDEN_WAIT
touch "$STUB_STATE/revert-stuck"
api "host-harden web" $'\n'
check "harden: an undo that won't stop is reported" "$(jqt '.ok and (.data.steps | map(select(.name=="safety" and .status=="failed")) | length == 1)')"
rm -f "$STUB_STATE/revert-stuck"
# The undo is running right now: never stopped halfway, reported as undone.
touch "$STUB_STATE/revert-running"; rm -f "$STUB_STATE/ssh-log" "$STUB_STATE/systemctl-log"
api "host-harden web" $'\n'
check "harden: an undo already running is reported as undone" "$(jqt '.ok and (.data.steps | map(select(.name=="safety" and .status=="failed" and (.detail | test("undo ran")))) | length == 1)')"
! grep -q 'stop clauderc-revert' "$STUB_STATE/systemctl-log"; check "...and was not cancelled" $?
mapfile -t HLOG <"$STUB_STATE/ssh-log"
[[ ${#HLOG[@]} == 4 && "${HLOG[3]}" == true ]]; check "...after a fresh login" $?
rm -f "$STUB_STATE/revert-running"
printf '%s\n' "STEP packages ok ufw installed" "STEP safety failed couldn't schedule the automatic undo" >"$STUB_STATE/harden-out"
rm -f "$STUB_STATE/ssh-log"
api "host-harden web" $'\nweb'
check "harden: no undo scheduled → no check, steps returned" "$(jqt '.ok and .data.docker == false and ([.data.steps[].name] == ["packages","safety"])')"
[[ "$(wc -l <"$STUB_STATE/ssh-log")" == 2 ]]; check "...in two logins" $?
echo "nothing useful" >"$STUB_STATE/harden-out"
api "host-harden web" $'\n'; check "harden: a run that printed nothing is an error" "$(jqt '.ok==false and .error.code=="host_failed"')"
rm -f "$STUB_STATE/harden-out" "$STUB_STATE/harden-env" "$STUB_STATE/harden-script"
echo password >"$STUB_STATE/sudo-mode"

HATT="$HOME/.config/claude-launcher/attach/${PD//[^A-Za-z0-9]/-}.hosts.json"
api "host-session demo-app2"
check "host-session lists hosts, none attached" "$(jqt '.ok and (.data.hosts | map(.name) == ["pw","web"]) and (.data.hosts | map(select(.attached)) == []) and (.data.hosts[0] | keys == ["address","attached","name","user"])')"
api "host-attach demo-app2 web on"
check "attach a host" "$(jqt '.ok and .data.host=="web" and .data.state=="on"')"
api "host-attach demo-app2 pw on"
[[ "$(jq -c 'keys' "$HATT")" == '["pw","web"]' ]]; check "attach file per project" $?
! jq -e 'has("web")' "${HATT%.hosts.json}.json" >/dev/null 2>&1; check "the workers' attach file is untouched" $?
api "host-attach demo-app2 pw off"
api "host-session demo-app2"
check "host-session shows the attachment" "$(jqt '[.data.hosts[] | select(.attached) | .name] == ["web"]')"
api "host-attach demo-app2 nosuch on"; check "attach needs a real host" "$(jqt '.ok == false')"
api "host-attach nosuch web on"; check "attach needs a running session" "$(jqt '.ok == false')"
api "host-remove web"
check "remove a host" "$(jqt '.ok and .data.removed=="web"')"
[[ ! -e "$HD/web" && "$(jq -c . "$HATT")" == '{}' ]]; check "remove deletes its files and every attachment" $?
api "host-remove web"; check "remove twice is an error" "$(jqt '.ok == false')"
api "host-remove pw"
api "host-list"
check "no hosts left" "$(jqt '.ok and .data.hosts == []')"

echo "worker-login helper sessions stay out of the lists"
printf '#!/usr/bin/env bash\nexec sleep 300\n' >"$WORK/claude"; chmod +x "$WORK/claude"
tmux new-session -d -s worker-login-zz "$WORK/claude 300"
sleep 0.5
api "sessions"
grep -q "worker-login-zz" <<<"$OUT"; [[ $? -ne 0 ]]; check "sessions hides worker-login-*" $?
api "chat-history worker-login-zz"
check "chat refuses worker-login-*" "$(jqt '.ok == false')"
"$HOME/.local/bin/claude-autostart" save >/dev/null
grep -q "^worker-login-zz	" "$LIST"; [[ $? -ne 0 ]]; check "autostart does not save worker-login-*" $?
tmux kill-session -t worker-login-zz 2>/dev/null

echo "cluster"
W="$HOME/.config/claude-launcher/workers"
mkdir -p "$HOME/.claude" "$W/ops/home" "$W/old/home"
FUT=$(( ($(date +%s) + 3600) * 1000 )); PAST=$(( ($(date +%s) - 3600) * 1000 ))
echo "{\"claudeAiOauth\":{\"accessToken\":\"sekrit-main\",\"expiresAt\":$FUT,\"subscriptionType\":\"max\"}}" >"$HOME/.claude/.credentials.json"
echo '{"oauthAccount":{"emailAddress":"me@example.com"}}' >"$HOME/.claude.json"
echo "{\"claudeAiOauth\":{\"accessToken\":\"sekrit-old\",\"expiresAt\":$PAST}}" >"$W/old/home/.credentials.json"
echo '{"role":"research","mode":"plan"}' >"$W/ops/meta.json"; echo '{"role":"","mode":"acceptEdits"}' >"$W/old/meta.json"
rm -f "$STUB_STATE/usage-config" "$STUB_STATE/usage-argv"
mkdir -p "$W/ops/home/projects/p"
NOW="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"; T2="$(date -u -d '2 days ago' +%Y-%m-%dT%H:%M:%S.000Z)"; D9="$(date -u -d '9 days ago' +%Y-%m-%dT%H:%M:%S.000Z)"
{
  echo '{"type":"assistant","timestamp":"'"$NOW"'","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":1,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000}}}'
  echo '{"type":"assistant","timestamp":"'"$NOW"'","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":50,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000}}}'
  echo '{"type":"assistant","timestamp":"'"$T2"'","message":{"id":"m2","usage":{"input_tokens":1,"output_tokens":2,"cache_creation_input_tokens":3,"cache_read_input_tokens":4}}}'
  echo '{"type":"assistant","timestamp":"'"$D9"'","message":{"id":"m3","usage":{"input_tokens":999,"output_tokens":999,"cache_creation_input_tokens":999,"cache_read_input_tokens":999}}}'
  echo '{"type":"user","timestamp":"'"$NOW"'","message":{"role":"user","content":"hi"}}'
  echo 'not json {"output_tokens"'
} >"$W/ops/home/projects/p/s.jsonl"
api "cluster"
check "token counts: one row per message, windows respected, bad lines skipped" "$(jqt '.data.accounts[2].tokens | .five_hour == {in:110,out:50,cached:1000} and .seven_day == {in:114,out:52,cached:1004}')"
check "no transcripts: zero tokens, no folder: null" "$(jqt '.data.accounts[0].tokens.five_hour.out == 0 and .data.accounts[1].tokens == null')"
check "cluster lists main + workers" "$(jqt '.ok and (.data.accounts | map(.name) == ["main","old","ops"])')"
check "main: email, plan, usage" "$(jqt '.data.accounts[0] | .email == "me@example.com" and .plan == "max" and .usage.five_hour.pct == 42 and .usage.seven_day.pct == 7.5')"
check "expired token: no usage, says so" "$(jqt '.data.accounts[1] | .usage == null and .usage_error == "expired" and .signed_in')"
check "not signed in worker" "$(jqt '.data.accounts[2] | .signed_in == false and .role == "research" and .usage_error == null')"
grep -q "sekrit-main" "$STUB_STATE/usage-config"; check "token sent on curl's stdin" $?
grep -q "sekrit" "$STUB_STATE/usage-argv"; [[ $? -ne 0 ]]; check "token never in curl's arguments" $?
grep -q "sekrit-old" "$STUB_STATE/usage-config"; [[ $? -ne 0 ]]; check "expired token never sent" $?
api "cluster x"
check "cluster takes no arguments" "$(jqt '.ok == false')"
rm -rf "$W/ops" "$W/old" "$HOME/.claude.json"

echo "push alerts"
api "push-config"; check "push-config: not configured at first" "$(jqt '.ok and .data.configured == false')"
api "push-setup" "not json"; check "push-setup refuses a non-key" "$(jqt '.ok == false and .error.code == "invalid_name"')"
[[ ! -e "$HOME/.config/claude-launcher/fcm-key.json" ]]; check "push-setup keeps nothing from a bad key" $?
api "push-register short"; check "push-register refuses a short token" "$(jqt '.ok == false')"
api "push-register aaaaaaaaaaaaaaaaaaaaaaaaaaaa:bbbb_cc-dd"; check "push-register stores a phone" "$(jqt '.ok and .data.devices == 1')"
api "push-register aaaaaaaaaaaaaaaaaaaaaaaaaaaa:bbbb_cc-dd"; check "same phone twice stays one" "$(jqt '.data.devices == 1')"
[[ "$(stat -c %a "$HOME/.config/claude-launcher/push-tokens")" == 600 ]]; check "token file is private" $?
echo '{"project_id":"p","app_id":"1:2:android:3","api_key":"k","sender_id":"2"}' >"$HOME/.config/claude-launcher/push.json"
api "push-config"; check "push-config: still needs the key file" "$(jqt '.data.configured == false')"
echo '{}' >"$HOME/.config/claude-launcher/fcm-key.json"
api "push-config"; check "push-config hands the app its ids" "$(jqt '.data.configured and .data.project_id == "p" and .data.sender_id == "2" and (.data | has("private_key") | not)')"
api "push-session demo-app on"; check "push-session on" "$(jqt '.ok and .data.push_done')"
api "sessions"; check "sessions carry push_done" "$(jqt '.ok and (.data.sessions | all(has("push_done")))')"
api "push-session demo-app maybe"; check "push-session refuses other words" "$(jqt '.ok == false')"
api "push-categories"; check "push-categories: both on by default" "$(jqt '.ok and .data.action and .data.done')"
api "push-category done off"; check "push-category done off" "$(jqt '.ok and .data.action and (.data.done | not)')"
api "push-category bogus off"; check "push-category refuses other names" "$(jqt '.ok == false')"
api "push-category done on"; check "push-category done on" "$(jqt '.ok and .data.done')"
api "push-notify-once demo-app"; [[ -e "$HOME/.config/claude-launcher/push-once/demo-app" ]]; check "push-notify-once leaves a marker" $?
api "push-notify-once ../x"; check "push-notify-once refuses a bad name" "$(jqt '.ok == false')"
rm -f "$HOME/.config/claude-launcher/push-once/demo-app"
api "push-session demo-app off";[[ ! -e "$HOME/.config/claude-launcher/push-done/demo-app" ]]; check "push-session off" $?
echo '{"theme":"dark"}' >"$HOME/.claude/settings.json"
api "status"; check "status installs the push hooks" "$(jq -e '.theme == "dark" and (.hooks.Notification[0].hooks[0].command | endswith("claude-push")) and (.hooks.Stop | length) == 1' "$HOME/.claude/settings.json" >/dev/null 2>&1; echo $?)"
api "status"; check "push hooks are added once" "$(jq -e '(.hooks.Notification | length) == 1 and (.hooks.Stop | length) == 1' "$HOME/.claude/settings.json" >/dev/null 2>&1; echo $?)"
rm -f "$HOME/.config/claude-launcher/push.json" "$HOME/.config/claude-launcher/fcm-key.json"
OUT="$(python3 "$HERE/test-push.py" 2>&1)"; check "claude-push against a fake Google" $?

echo "briefing: runner"
for bad in "briefing x" "briefing --seen x" "briefing-schedule 07:05 America/Chicago" "briefing-schedule 7:00 UTC" "briefing-schedule 24:00 UTC" \
  "briefing-schedule 07:00 ../etc" "briefing-schedule 07:00 UTC x" "briefing-schedule off UTC" "briefing-schedule America/Chicago" "briefing-schedule --off" \
  "progress-push x" "progress-push on off"; do
  api "$bad"; check "forbidden: '$bad'" "$(jqt '.ok==false and .error.code=="forbidden"')"
done

echo "briefing: counts"
CFGD="$HOME/.config/claude-launcher"; BRD="$CFGD/briefing"; BP="$HOME/projects"
export CLAUDERC_NOW; CLAUDERC_NOW=$(date +%s); BT=$CLAUDERC_NOW
rm -rf "$CFGD/inbox" "$BRD"; mkdir -p "$CFGD/queue" "$CFGD/usage-cache"
BRTOK=0; [[ -f "$STUB_STATE/gh_token" ]] || { BRTOK=1; echo ghp_x >"$STUB_STATE/gh_token"; }
blog() { printf '%s\t%s\t%s\t\n' "$(date -u -d "@$((BT - $1))" +%Y-%m-%dT%H:%M:%SZ)" "$2" "$3"; }
{ blog 90000 qa "done"; } >"$CFGD/queue/log.1"
{ blog 7200 qa "done"; blog 7000 qa "done"; blog 6900 qb "done"; blog 6800 qb question; echo "not a log line"; blog 6000 - limited; blog 3600 - resumed; } >"$CFGD/queue/log"
jq -nc --argjson t "$BT" '{ts:$t, retry_until:0, five:42, seven:61, five_resets:"2027-01-01T00:00:00Z", seven_resets:null}' >"$CFGD/usage-cache/_main.json"
git init -q -b main "$BP/brief-a"; git -C "$BP/brief-a" remote add origin https://github.com/demo-user/brief-a.git
bcommit() { GIT_COMMITTER_DATE="@$((BT - $1)) +0000" git -C "$BP/brief-a" commit -q --allow-empty -m "$2"; }
bcommit 200000 "old one"; bcommit 5000 "first"; git -C "$BP/brief-a" checkout -q -b side; bcommit 4000 "$(printf 'x%.0s' {1..100})"; git -C "$BP/brief-a" checkout -q main
mkdir -p "$BP/brief-broken/.git"; echo junk >"$BP/brief-broken/.git/HEAD"
echo '[{"number":1,"title":"T","headRefOid":"a","isDraft":false,"mergeable":"MERGEABLE","isCrossRepository":false,"baseRefName":"main","updatedAt":"2026-11-20T10:00:00Z","statusCheckRollup":[{"__typename":"CheckRun","conclusion":"SUCCESS"}]}]' >"$STUB_STATE/gh-prs-demo-user_brief-a.json"
echo '[{"databaseId":5,"workflowName":"build","status":"completed","conclusion":"failure","headSha":"x","createdAt":"2026-11-20T12:00:00Z"}]' >"$STUB_STATE/gh-runs-demo-user_brief-a.json"
api "briefing"
check "briefing: contract fields" "$(jqt '.ok and (.data | keys) == ["headline","health","inbox_count","now","queue","repos","sessions","since","usage"] and (.data.sessions | keys) == ["idle","total","waiting","working"] and (.data.health | keys) == ["disk_free_pct","drive_backup_age_days","knowledge_age_days","load1","logins_failed","scripts_ok","uptime_days"]')"
check "...since is a day ago the first time" "$(jqt '.data.now == '"$BT"' and .data.since == '"$((BT - 86400))")"
check "...queue counts from the log (older and broken lines left out)" "$(jqt '.data.queue | (.done == 3 and .questions == 1 and .limited_min == 40 and .per_chat == [{session:"qa",done:2},{session:"qb",done:1}])')"
check "...repo: commits of every local branch, short subjects, build, PRs" "$(jqt '.data.repos[] | select(.repo == "demo-user/brief-a") | .commits == 2 and .subjects == [("x" * 80), "first"] and .build == "red" and .prs_ready == 1')"
check "...a broken repo doesn't fail it" "$(jqt '[.data.repos[] | select(.repo == "brief-broken")] == []')"
check "...usage from the cache" "$(jqt '.data.usage == {five:42, seven:61, five_resets:"2027-01-01T00:00:00Z", seven_resets:null}')"
check "...numbers in health, inbox count" "$(jqt '(.data.health | (.disk_free_pct | type) == "number" and (.load1 | type) == "number" and (.uptime_days | type) == "number" and (.logins_failed | type) == "array") and .data.inbox_count >= 2')"
check "...headline, with the waiting chats" "$(jqt '.data | (.sessions.waiting) as $w | .headline == ("3 tasks done · 1 question" + (if $w == 0 then "" elif $w == 1 then " · 1 chat waiting" else " · \($w) chats waiting" end) + " · 1 PR to merge · 1 build failed")')"
api "briefing --seen"; check "briefing --seen answers {seen}" "$(jqt '.ok and .data == {seen:'"$BT"'}')"
[[ "$(stat -c %a "$BRD")" == 700 && "$(stat -c %a "$BRD/last")" == 600 ]]; check "...state is private" $?
echo broken >"$CFGD/usage-cache/_main.json"; mv "$STUB_STATE/gh_token" "$WORK/gh_token.br"; rm -rf "$CFGD/inbox"
CLAUDERC_NOW=$((BT + 60)); api "briefing"
check "after --seen it starts there: nothing new" "$(jqt '.data.since == '"$BT"' and .data.queue.done == 0 and .data.queue.limited_min == 0 and [.data.repos[] | select(.commits > 0)] == []')"
check "gh signed out and a broken usage cache (fetched again or left empty) don't fail the rest" "$(jqt '.ok and (.data.usage | keys) == ["five","five_resets","seven","seven_resets"] and (.data.health.logins_failed | index("github")) != null and .data.sessions.total >= 0')"
mv "$WORK/gh_token.br" "$STUB_STATE/gh_token"

echo "briefing: schedule and tick"
cp "$HOME/.local/bin/claude-push" "$WORK/claude-push.br"
printf '#!/bin/sh\nprintf "%%s " "$*" >>"%s/br-push"; cat >>"%s/br-push"; echo "{\\"sent\\":$(cat "%s/br-sent")}"\n' "$WORK" "$WORK" "$WORK" >"$HOME/.local/bin/claude-push"
echo 1 >"$WORK/br-sent"; : >"$WORK/br-push"
echo "0 1 * * * echo mine" >"$STUB_STATE/crontab"
BDAY="$(TZ=America/Chicago date -d "@$((BT + 86400))" +%F)"
bat() { CLAUDERC_NOW="$(TZ=America/Chicago date -d "$(date -d "$BDAY +$1 day" +%F) $2" +%s)"; }   # <days after BDAY> <HH:MM in Chicago>
btick() { bat "$1" "$2"; "$HOME/bin/claude-setup.sh" --briefing-tick >/dev/null 2>&1; }
bn() { [[ "$(wc -l <"$WORK/br-push")" == "$1" ]]; }   # pushes so far
bat 0 06:00
api "briefing-schedule"; check "schedule: off at first" "$(jqt '.ok and .data == {time:null, tz:null}')"
api "briefing-schedule 07:00 America/Nowhere"; check "schedule: unknown zone refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
! grep -q clauderc-briefing "$STUB_STATE/crontab"; check "...no crontab line" $?
api "briefing-schedule 07:00 America/Chicago"; check "schedule: set" "$(jqt '.ok and .data == {time:"07:00", tz:"America/Chicago"}')"
api "briefing-schedule 07:15"; check "schedule: a new time keeps the zone" "$(jqt '.data == {time:"07:15", tz:"America/Chicago"}')"
api "briefing-schedule"; check "schedule: read back" "$(jqt '.data == {time:"07:15", tz:"America/Chicago"}')"
[[ "$(grep -c '# clauderc-briefing$' "$STUB_STATE/crontab")" == 1 ]] && grep -qxF "*/5 * * * * '$HOME/bin/claude-setup.sh' --briefing-tick >/dev/null 2>&1 # clauderc-briefing" "$STUB_STATE/crontab" && grep -qxF "0 1 * * * echo mine" "$STUB_STATE/crontab"
check "schedule: exactly one crontab line, others kept" $?
btick 0 07:10; bn 0; check "tick: nothing before the time" $?
btick 0 07:15; bn 1; check "tick: one push at the time (in the chosen zone)" $?
[[ "$(cut -d' ' -f1 "$WORK/br-push")" == --briefing ]] && cut -d' ' -f2- "$WORK/br-push" | jq -e 'keys == ["body","title"] and .title == "Morning briefing" and (.body | length > 0)' >/dev/null; check "...title and headline on stdin" $?
btick 0 07:20; btick 0 23:55; btick 1 07:10; bn 1; check "tick: once per local day" $?
btick 1 11:00; bn 2; check "tick: a missed time goes out later the same day" $?
echo 0 >"$WORK/br-sent"; btick 2 07:15; btick 2 07:20; bn 4; check "tick: a push no phone took is tried again" $?
echo 1 >"$WORK/br-sent"; btick 2 07:25; btick 2 07:30; bn 5; check "...until one takes it" $?
echo 0 >"$WORK/br-sent"; for m in 15 20 25 30 35 40 45 50; do btick 3 "07:$m"; done; bn 11; check "...at most 6 times a day" $?
echo 1 >"$WORK/br-sent"; rm -f "$BRD/sent"; bat 3 12:00; api "briefing-schedule 07:00 America/Chicago"
btick 3 12:05; bn 11; check "a time already past today starts tomorrow" $?
btick 4 07:00; bn 12; check "...and does push then" $?
api "briefing-schedule off"; check "schedule: off" "$(jqt '.ok and .data == {time:null, tz:null}')"
[[ "$(cat "$STUB_STATE/crontab")" == "0 1 * * * echo mine" ]]; check "...removes only our crontab line" $?
btick 5 09:00; bn 12; check "...and a leftover tick sends nothing" $?
cp "$WORK/claude-push.br" "$HOME/.local/bin/claude-push"; chmod +x "$HOME/.local/bin/claude-push"
rm -rf "$BP/brief-a" "$BP/brief-broken" "$BRD" "$CFGD/inbox" "$CFGD/usage-cache/_main.json" "$CFGD/queue/log" "$CFGD/queue/log.1" "$STUB_STATE"/gh-*-demo-user_brief-a.json "$STUB_STATE/gh-calls" "$STUB_STATE/crontab"
((BRTOK == 0)) || rm -f "$STUB_STATE/gh_token"
unset CLAUDERC_NOW

echo "live progress switch and hooks"
CS="$HOME/.claude/settings.json"; mkdir -p "$HOME/.claude"; [[ ! -f "$CS" ]] || cp "$CS" "$WORK/settings.br"
echo '{"project_id":"p"}' >"$CFGD/push.json"
echo '{"theme":"dark","hooks":{"PostToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"mine.sh"}]}],"PreToolUse":[{"hooks":[{"type":"command","command":"other.sh"}]}]}}' >"$CS"
api "progress-push"; check "progress-push: off by default" "$(jqt '.ok and .data == {on:false}')"
api "progress-push on"; check "progress-push on" "$(jqt '.ok and .data == {on:true}')"
jq -e '.theme == "dark" and .hooks.PreToolUse == [{hooks:[{type:"command",command:"other.sh"}]}] and .hooks.PostToolUse[0] == {matcher:"Bash",hooks:[{type:"command",command:"mine.sh"}]}
  and (.hooks.PostToolUse | length) == 2 and .hooks.PostToolUse[1].matcher == "TodoWrite" and (.hooks.PostToolUse[1].hooks[0].command | endswith("/claude-push"))
  and (.hooks.UserPromptSubmit | length) == 1 and (.hooks.UserPromptSubmit[0] | has("matcher") | not) and (.hooks.Stop | length) == 1 and (.hooks.Notification | length) == 1' "$CS" >/dev/null 2>&1
check "hooks added next to the owner's own" $?
cp "$CS" "$WORK/settings.once"; api "progress-push on"; cmp -s "$CS" "$WORK/settings.once"; check "...once" $?
api "progress-push off"; check "progress-push off" "$(jqt '.ok and .data == {on:false}')"
api "progress-push"; check "...stays off" "$(jqt '.data == {on:false}')"
rm -rf "$CFGD/push.json" "$CFGD/push-progress"; [[ ! -f "$WORK/settings.br" ]] || cp "$WORK/settings.br" "$CS"

echo "migrate"
# Earlier tests run install.sh against this HOME, which installs the REAL claude-backup over the stub: put the stub back.
cp "$HERE/stubs/claude-backup" "$HOME/.local/bin/claude-backup"; chmod +x "$HOME/.local/bin/claude-backup"
MIG="$HOME/.config/claude-launcher/migrate"; MST="$HOME/.local/state/claude-launcher/migrate"; AK="$HOME/.ssh/authorized_keys"
APILOG="$HOME/.local/state/claude-launcher/api.log"
KB=AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
mkdir -p "$HOME/.ssh"; [[ -f "$AK" ]] && cp "$AK" "$WORK/authorized_keys.orig"
# A stub ssh: remembers its arguments and the pinned known_hosts, then plays the new server by running `claude-backup receive`.
cat >"$HOME/.local/bin/ssh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >"$STUB_STATE/ssh-argv"
for a in "$@"; do
  case "$a" in UserKnownHostsFile=*) cp "${a#*=}" "$STUB_STATE/ssh-known-hosts" ;; esac
done
[[ -e "$STUB_STATE/ssh-fail" ]] && { echo "Host key verification failed." >&2; exit 255; }
[[ -e "$STUB_STATE/ssh-sleep" ]] && sleep "$(cat "$STUB_STATE/ssh-sleep")"
exec claude-backup receive
EOF
chmod +x "$HOME/.local/bin/ssh"
mig_wait() { # mig_wait <jq condition> [tries]: poll migrate-status until it holds
  local i
  for ((i = 0; i < ${2:-80}; i++)); do
    api "migrate-status"
    [[ "$(jqt "$1")" == 0 ]] && return 0
    sleep 0.5
  done
  return 1
}
send_in() { printf '%s\n%s\n%s\n%s\n%s' "$1" "$2" "$3" "$4" "$5"; }

# Task 6: the actions that sudo, push this server's secrets or show the passphrase need ALLOW_RUN=1, like `run`.
grep -q '^ALLOW_RUN=1$' "$HOME/.config/claude-launcher/config" 2>/dev/null; [[ $? -ne 0 ]]; check "migrate: ALLOW_RUN is off at this point" $?
api "migrate-send" "$(send_in 192.0.2.10 2222 ops ssh-ed25519 "$KB")"
check "send: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled" and (.error.message | contains("ALLOW_RUN=1"))')"
[[ ! -e "$MST/status.json" && ! -e "$MIG/passphrase" ]]; check "...and nothing was started" $?
api "migrate-passphrase"
check "passphrase: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled" and (.error.message | contains("ALLOW_RUN=1"))')"
api "migrate-sudo-check"
check "sudo-check: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled" and (.error.message | contains("ALLOW_RUN=1"))')"
api "migrate-authorize" "$(printf '%s\n%s' 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGatedGatedGatedGatedGatedGatedGatedGatedGatedGa gated' 203.0.113.5)"
check "authorize: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
api "migrate-restore incoming-20260101-010101.gpg" "a long passphrase here"
check "restore: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"

api "status"; check "migrate: script_api is 34 or more" "$(jqt '.data.script_api >= 34')"
api "migrate-status"
check "migrate-status: nothing yet" "$(jqt '.ok and .data == {job:"none",phase:"none",message:"",pct:0,bytes:0}')"
api "migrate-passphrase"
check "migrate-passphrase: not_ready before a send" "$(jqt '.ok==false and .error.code=="not_ready"')"
CLAUDERC_BACKUP_BIN=/nonexistent api "migrate-plan"
check "migrate-plan without claude-backup: not_configured" "$(jqt '.ok==false and .error.code=="not_configured" and .error.message=="claude-backup is missing: run Update now"')"
tmux new-session -d -s migsess -c "$HOME" "claude --remote-control migsess; exec bash"
api "migrate-plan"
tmux kill-session -t "=migsess" 2>/dev/null
check "migrate-plan: merged shape" "$(jqt '.ok and (.data | keys) == ["docker_volumes","estimate_mb","logins","other_dirs","repos","services","sessions"] and .data.estimate_mb==12 and .data.logins == {claude:true,workers:["ops"]} and .data.docker_volumes==["db"] and .data.other_dirs==["/home/x/data"] and .data.repos[0].dir=="/home/x/projects/app"')"
check "migrate-plan: sessions are name/project/general/busy/waiting, services are ids" "$(jqt '(.data.sessions | length > 0 and all(keys == ["busy","general","name","project","waiting"])) and (.data.services | all(type=="string"))')"
[[ "$(tail -n 1 "$STUB_STATE/backup-argv")" == "plan --json" ]]; check "migrate-plan runs 'plan --json'" $?

echo "migrate keygen / authorize"
api "migrate-keygen"
check "keygen returns an ed25519 key" "$(jqt '.ok and (.data.public_key | test("^ssh-ed25519 [A-Za-z0-9+/]+=* clauderc-migrate$"))')"
PUB1="$(jq -r .data.public_key <<<"$OUT")"
[[ "$(stat -c %a "$MIG/key")" == 600 && "$(stat -c %a "$MIG")" == 700 ]]; check "keygen: key 600, folder 700" $?
api "migrate-keygen"
[[ "$(jq -r .data.public_key <<<"$OUT")" == "$PUB1" ]]; check "keygen is idempotent" $?
printf '%s\n' 'ssh-ed25519 AAAAOTHERKEY phone' 'restrict,command="x" ssh-rsa AAAAB3OTHER other-key' >"$AK"
api "migrate-authorize" "$(printf '%s\n%s' "$PUB1" 203.0.113.5)"
check "authorize ok" "$(jqt '.ok and .data.authorized')"
BLOB1="$(awk '{print $2}' <<<"$PUB1")"
[[ "$(grep -c ' clauderc-migrate$' "$AK")" == 1 && "$(wc -l <"$AK")" == 3 ]]; check "authorize writes exactly one line" $?
[[ "$(tail -n 1 "$AK")" == "restrict,command=\"$HOME/.local/bin/claude-backup receive\",from=\"203.0.113.5\" ssh-ed25519 $BLOB1 clauderc-migrate" ]]; check "the line is restricted to claude-backup receive from that address" $?
[[ "$(head -n 2 "$AK")" == $'ssh-ed25519 AAAAOTHERKEY phone\nrestrict,command="x" ssh-rsa AAAAB3OTHER other-key' && "$(stat -c %a "$AK")" == 600 ]]; check "authorize leaves other lines alone, file 600" $?
ssh-keygen -q -t ed25519 -N '' -C 'someone@host' -f "$WORK/k2" </dev/null
PUB2="$(cat "$WORK/k2.pub")"; BLOB2="$(awk '{print $2}' <<<"$PUB2")"
api "migrate-authorize" "$PUB2"
check "authorize again ok" "$(jqt '.ok and .data.authorized')"
[[ "$(grep -c ' clauderc-migrate$' "$AK")" == 1 && "$(wc -l <"$AK")" == 3 && "$(tail -n 1 "$AK")" == "restrict,command=\"$HOME/.local/bin/claude-backup receive\" ssh-ed25519 $BLOB2 clauderc-migrate" ]]; check "an older clauderc-migrate line is replaced (no address: no from=)" $?
grep -q "$BLOB1" "$AK"; [[ $? -ne 0 ]]; check "the old key is gone" $?
SUM="$(cksum <"$AK")"
for bad in "ssh-rsa AAAAB3NzaC1yc2E x" "ssh-ed25519 AAAA;id" 'ssh-ed25519 AAAA"x' "ssh-ed25519 AAAA two words" "ssh-ed25519" "" "ssh-ed25519 AAAA x
ssh-ed25519 BBBB"; do
  api "migrate-authorize" "$bad"
  check "authorize refuses key '${bad:0:24}'" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
for bad in 'a"b' "evil.com,command=x" "a b" "*" "-x" "a;b"; do
  api "migrate-authorize" "$(printf '%s\n%s' "$PUB2" "$bad")"
  check "authorize refuses address '$bad'" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
[[ "$(cksum <"$AK")" == "$SUM" ]]; check "refused authorizations changed nothing" $?
CLAUDERC_BACKUP_BIN=/nonexistent api "migrate-authorize" "$PUB2"
check "authorize with the stub present uses the fixed path (env override can't change it)" "$(jqt '.ok')"
# Task 6: from= only for a literal IP address
api "migrate-authorize" "$(printf '%s\n%s' "$PUB2" Backup.Example.com)"
[[ "$(jqt '.ok')" == 0 && "$(tail -n 1 "$AK")" == "restrict,command=\"$HOME/.local/bin/claude-backup receive\" ssh-ed25519 $BLOB2 clauderc-migrate" ]]; check "authorize: a host name gets no from= (sshd would never match it)" $?
api "migrate-authorize" "$(printf '%s\n%s' "$PUB2" 198.51.100.7)"
[[ "$(tail -n 1 "$AK")" == "restrict,command=\"$HOME/.local/bin/claude-backup receive\",from=\"198.51.100.7\" ssh-ed25519 $BLOB2 clauderc-migrate" ]]; check "authorize: an IPv4 address gets from=" $?
api "migrate-authorize" "$(printf '%s\n%s' "$PUB2" 2001:DB8::5)"
[[ "$(tail -n 1 "$AK")" == "restrict,command=\"$HOME/.local/bin/claude-backup receive\",from=\"2001:db8::5\" ssh-ed25519 $BLOB2 clauderc-migrate" ]]; check "authorize: an IPv6 address gets from= (lower case)" $?
for notip in 999.1.1.1 1.2.3 01.2.3.4 1.2.3.4.5 12:34 a.b.c.d 1-2-3-4; do
  api "migrate-authorize" "$(printf '%s\n%s' "$PUB2" "$notip")"
  [[ "$(jqt '.ok')" == 0 && "$(tail -n 1 "$AK")" != *from=* ]]; check "authorize: '$notip' is not an IP address: no from=" $?
done
[[ "$(grep -c ' clauderc-migrate$' "$AK")" == 1 && "$(wc -l <"$AK")" == 3 ]]; check "authorize: still exactly one transfer line" $?
# Task 6: an unreadable authorized_keys is never wiped
if [[ "$(id -u)" != 0 ]]; then
  SUM="$(cksum <"$AK")"; chmod 000 "$AK"
  api "migrate-authorize" "$PUB2"
  chmod 600 "$AK"
  [[ "$(jqt '.ok==false and .error.code=="internal"')" == 0 && "$(cksum <"$AK")" == "$SUM" ]]; check "authorize: an unreadable authorized_keys makes it fail and stays untouched" $?
  [[ -z "$(ls "$HOME"/.ssh/authorized_keys.* 2>/dev/null)" ]]; check "...and no temp file is left" $?
fi

echo "migrate send"
for bad in "bad host|2222|ops|ssh-ed25519|$KB" "h.example.com|0|ops|ssh-ed25519|$KB" "h.example.com|99999|ops|ssh-ed25519|$KB" \
  "h.example.com|22x|ops|ssh-ed25519|$KB" "h.example.com|2222|-oProxyCommand=x|ssh-ed25519|$KB" "h.example.com|2222|ops|ssh-dss|$KB" \
  "h.example.com|2222|ops|ssh-ed25519|not base64!" "h.example.com|2222|ops|ssh-ed25519|AAAA" "-oProxyCommand=x|2222|ops|ssh-ed25519|$KB" "|||" "h.example.com|2222|op s|ssh-ed25519|$KB"; do
  IFS='|' read -r h p u ty bl <<<"$bad"
  api "migrate-send" "$(send_in "$h" "$p" "$u" "$ty" "$bl")"
  check "send refuses '${bad:0:34}'" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
[[ ! -e "$MST/status.json" && ! -e "$MIG/passphrase" && ! -e "$MIG/known_hosts" ]]; check "refused sends started nothing" $?
echo 1 >"$STUB_STATE/backup-sleep"; echo 3 >"$STUB_STATE/ssh-sleep"
api "migrate-send" "$(send_in 192.0.2.10 2222 ops ssh-ed25519 "$KB")"
check "send starts" "$(jqt '.ok and .data.started')"
api "migrate-send" "$(send_in 192.0.2.10 2222 ops ssh-ed25519 "$KB")"
check "a second send while one runs is busy" "$(jqt '.ok==false and .error.code=="busy"')"
touch "$HOME/backups/incoming-20260101-010101.gpg"
api "migrate-restore incoming-20260101-010101.gpg" "AAAA-BBBB-CCCC-DDDD-EEEE"
check "a restore while a send runs is busy" "$(jqt '.ok==false and .error.code=="busy"')"
rm -f "$HOME/backups/incoming-20260101-010101.gpg"
api "migrate-status"
check "status while running: job send, exactly the contract's fields" "$(jqt '.ok and .data.job=="send" and (.data.phase=="export" or .data.phase=="transfer") and (.data|keys) == ["bytes","error","file","job","message","pct","phase","started","updated"] and .data.error==""')"
api "migrate-passphrase"
check "passphrase: five groups of four, no look-alikes" "$(jqt '.ok and (.data.passphrase | test("^[A-HJ-NP-Z2-9]{4}(-[A-HJ-NP-Z2-9]{4}){4}$"))')"
PASS="$(jq -r .data.passphrase <<<"$OUT")"
[[ "$(stat -c %a "$MIG/passphrase")" == 600 && "$(stat -c %a "$MST/status.json")" == 600 && "$(stat -c %a "$MST")" == 700 ]]; check "passphrase file 600, status.json 600, state folder 700" $?
mig_wait '.data.phase=="done"'; check "send reaches done" $?
check "done: 100%, the name the new server printed, all bytes" "$(jqt '.data.job=="send" and .data.pct==100 and .data.bytes==3000000 and .data.error=="" and (.data.file | test("^incoming-[0-9]{8}-[0-9]{6}\\.gpg$"))')"
INC="$(jq -r .data.file <<<"$OUT")"
[[ "$(stat -c %s "$HOME/backups/$INC")" == 3000000 ]]; check "the new server's file arrived whole" $?
[[ "$(ls "$HOME"/backups/migrate-*.gpg | wc -l)" == 1 ]]; check "the local export is kept after a good send" $?
[[ "$(cat "$STUB_STATE/backup-export-pass")" == "$PASS" ]]; check "export used the generated passphrase file" $?
grep -q -- "export --no-claude-login --pass-file $MIG/passphrase --out $HOME/backups/migrate-" "$STUB_STATE/backup-argv"; check "export arguments: --no-claude-login, pass file, out" $?
[[ "$(cat "$STUB_STATE/ssh-argv")" == *"-i $MIG/key "* && "$(cat "$STUB_STATE/ssh-argv")" == *"-o BatchMode=yes"* && "$(cat "$STUB_STATE/ssh-argv")" == *"-o IdentitiesOnly=yes"* && "$(cat "$STUB_STATE/ssh-argv")" == *"-o StrictHostKeyChecking=yes"* && "$(cat "$STUB_STATE/ssh-argv")" == *"-p 2222 ops@192.0.2.10 receive" ]]; check "ssh arguments: key, batch, pinned host key, port, user@host receive" $?
[[ "$(cat "$STUB_STATE/ssh-known-hosts")" == "[192.0.2.10]:2222 ssh-ed25519 $KB" ]]; check "known_hosts holds exactly the pinned key ([host]:port form)" $?
[[ ! -e "$MIG/known_hosts" ]]; check "the temporary known_hosts is removed" $?
grep -rq "$PASS" "$STUB_STATE/backup-argv" "$STUB_STATE/ssh-argv" "$APILOG"; [[ $? -ne 0 ]]; check "passphrase in no argv and not in the api log" $?
grep -q "migrate-passphrase" "$APILOG"; check "(the passphrase call itself is logged by name only)" $?

echo "migrate send failures"
rm -f "$STUB_STATE/backup-sleep" "$STUB_STATE/ssh-sleep" "$STUB_STATE/ssh-argv"
touch "$STUB_STATE/ssh-fail"
api "migrate-send" "$(send_in Host.Example.com 22 ops ssh-ed25519 "$KB")"
check "send (port 22) starts" "$(jqt '.ok and .data.started')"
mig_wait '.data.phase=="failed"'; check "a refused host key ends in failed" $?
check "failed: error says why" "$(jqt '.data.job=="send" and (.data.error | contains("Host key verification failed"))')"
[[ "$(cat "$STUB_STATE/ssh-known-hosts")" == "host.example.com ssh-ed25519 $KB" ]]; check "port 22 known_hosts line has no brackets" $?
[[ "$(ls "$HOME"/backups/migrate-*.gpg | wc -l)" == 1 && ! -e "$MIG/known_hosts" ]]; check "failed send deleted its local file and known_hosts" $?
rm -f "$STUB_STATE/ssh-fail" "$STUB_STATE/ssh-argv"; touch "$STUB_STATE/backup-fail-export"
api "migrate-send" "$(send_in 192.0.2.10 2222 ops ssh-ed25519 "$KB")"
mig_wait '.data.phase=="failed"'; check "a failing export ends in failed" $?
check "export failure: error has claude-backup's last line, colours stripped" "$(jqt '.data.error | contains("The export failed") and contains("out of disk space") and (contains("\u001b") | not)')"
[[ "$(ls "$HOME"/backups/migrate-*.gpg | wc -l)" == 1 && ! -e "$STUB_STATE/ssh-argv" ]]; check "the partial export is deleted and nothing was sent" $?
rm -f "$STUB_STATE/backup-fail-export"

echo "migrate status"
jq -cn '{job:"send",phase:"transfer",message:"x",pct:70,bytes:5,file:"",started:1,updated:1,error:"",pid:999999}' >"$MST/status.json"
echo leftover >"$MST/restore-pass.dead1"
api "migrate-status"
check "a dead pid mid-job is reported failed" "$(jqt '.data.phase=="failed" and .data.error=="The job stopped unexpectedly" and .data.pct==70 and (.data|has("pid")|not)')"
[[ ! -e "$MST/restore-pass.dead1" ]]; check "...and a dead job's pass file in the state folder is removed" $?
api "migrate-status"
check "and stays failed" "$(jqt '.data.phase=="failed"')"
jq -cn --argjson n "$(date +%s)" '{job:"send",phase:"export",message:"x",pct:0,bytes:0,file:"",started:$n,updated:$n,error:"",pid:null}' >"$MST/status.json"
api "migrate-status"
check "a job that hasn't written its pid yet counts as starting" "$(jqt '.data.phase=="export"')"
jq -cn '{job:"send",phase:"export",message:"x",pct:0,bytes:0,file:"",started:1,updated:1,error:"",pid:null}' >"$MST/status.json"
api "migrate-status"
check "...for a minute only" "$(jqt '.data.phase=="failed"')"
jq -cn '{job:"restore",phase:"restore",message:"x",pct:5,bytes:0,file:"",started:1,updated:1,error:"",pid:999999}' >"$MST/status.json"

echo "migrate restore"
api "migrate-restore" "AAAA-BBBB-CCCC-DDDD-EEEE"
check "restore needs the file name argument" "$(jqt '.ok==false')"
api "migrate-restore incoming-20200101-000000.gpg" "AAAA-BBBB-CCCC-DDDD-EEEE"
check "restore of a file that isn't there" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "migrate-restore $INC" "abc"
check "restore refuses a short passphrase" "$(jqt '.ok==false and .error.code=="invalid_name"')"
[[ -f "$HOME/backups/$INC" ]]; check "refusals left the file" $?
echo "RIGHT-PASS-PHRASE-1" >"$STUB_STATE/backup-expect-pass"
api "migrate-restore $INC" "WRONG-PASS-PHRASE-9"
check "restore starts (a stale dead job doesn't block it)" "$(jqt '.ok and .data.started')"
mig_wait '.data.phase=="failed"'; check "wrong passphrase ends in failed" $?
check "wrong passphrase: a clear error, colours stripped" "$(jqt '.data.job=="restore" and (.data.error | contains("passphrase didn'"'"'t work") and (contains("\u001b") | not)) and .data.file=="'"$INC"'"')"
[[ -f "$HOME/backups/$INC" ]]; check "failed restore keeps the incoming file" $?
[[ -z "$(ls "$MST"/restore-pass.* "$MIG"/restore-pass.* 2>/dev/null)" ]]; check "failed restore removed its pass file" $?
echo "git clone failed for example/app" >"$STUB_STATE/backup-fail-import"
api "migrate-restore $INC" "RIGHT-PASS-PHRASE-1"
mig_wait '.data.phase=="failed"'; check "an import failure ends in failed" $?
check "import failure: its last lines are the error" "$(jqt '.data.error | contains("The restore failed") and contains("git clone failed for example/app")')"
[[ -f "$HOME/backups/$INC" && -z "$(ls "$MST"/restore-pass.* "$MIG"/restore-pass.* 2>/dev/null)" ]]; check "...file kept, pass file gone" $?
rm -f "$STUB_STATE/backup-fail-import"; echo 1 >"$STUB_STATE/backup-sleep"
api "migrate-restore $INC" "RIGHT-PASS-PHRASE-1"
check "retry starts" "$(jqt '.ok and .data.started')"
PFS="$(ls "$MST"/restore-pass.* 2>/dev/null)"
[[ -n "$PFS" && "$(stat -c %a $PFS)" == 600 && -z "$(ls "$MIG"/restore-pass.* 2>/dev/null)" && "$(stat -c %a "$MST")" == 700 ]]; check "while it runs the pass file is in the state folder (600), not in the config folder" $?
api "migrate-restore $INC" "RIGHT-PASS-PHRASE-1"
check "a second restore while one runs is busy" "$(jqt '.ok==false and .error.code=="busy"')"
api "migrate-send" "$(send_in 192.0.2.10 2222 ops ssh-ed25519 "$KB")"
check "and so is a send" "$(jqt '.ok==false and .error.code=="busy"')"
api "migrate-status"
check "restore status while running" "$(jqt '.data.job=="restore" and .data.phase=="restore" and .data.file=="'"$INC"'" and .data.pct < 100')"
mig_wait '.data.phase=="done"'; check "restore reaches done" $?
check "done: 100%" "$(jqt '.data.job=="restore" and .data.pct==100 and .data.error==""')"
[[ ! -e "$HOME/backups/$INC" && -z "$(ls "$MST"/restore-pass.* "$MIG"/restore-pass.* 2>/dev/null)" ]]; check "success deletes the incoming file and the pass file" $?
# The job ends right after migrate-status read its phase: this jq still answers the phase from before.
printf '#!/bin/bash\n[[ "$1 $2" == "-r .phase" ]] && { echo restore; exit; }\nexec %q "$@"\n' "$(command -v jq)" >"$HOME/.local/bin/jq"; chmod +x "$HOME/.local/bin/jq"
api "migrate-status"; rm -f "$HOME/.local/bin/jq"
check "a job that finishes while its status is read stays done" "$(jqt '.data.phase=="done" and .data.error==""')"
[[ -s "$MST/manifest.json" ]]; check "the manifest was written for migrate-verify" $?
grep -q -- "import $HOME/backups/$INC --pass-file $MST/restore-pass\.[A-Za-z0-9]* --clone --manifest-out $MST/manifest.json" "$STUB_STATE/backup-argv"; check "import arguments: pass file (in the state folder, not the config folder), --clone, --manifest-out" $?
grep -rq "RIGHT-PASS-PHRASE-1\|WRONG-PASS-PHRASE-9" "$STUB_STATE/backup-argv" "$APILOG"; [[ $? -ne 0 ]]; check "restore passphrases in no argv and not in the api log" $?
# Task 6: receive names a clash incoming-<time>-N.gpg; send's status, the runner and restore all accept it
echo -7 >"$STUB_STATE/receive-suffix"; echo 0 >"$STUB_STATE/backup-sleep"
api "migrate-send" "$(send_in 192.0.2.10 2222 ops ssh-ed25519 "$KB")"
mig_wait '.data.phase=="done"'; check "send reaches done when the new server names the file with a -N suffix" $?
check "...and the status carries that name" "$(jqt '.data.file | test("^incoming-[0-9]{8}-[0-9]{6}-7\\.gpg$")')"
INC7="$(jq -r .data.file <<<"$OUT")"
[[ -f "$HOME/backups/$INC7" ]]; check "...the file is there" $?
api "migrate-restore $INC7" "RIGHT-PASS-PHRASE-1"
check "restore accepts incoming-<time>-N.gpg (runner and action)" "$(jqt '.ok and .data.started')"
mig_wait '.data.phase=="done"'; check "...and finishes" $?
[[ ! -e "$HOME/backups/$INC7" ]]; check "...deleting that file" $?
api "migrate-restore incoming-20260101-010101-1000.gpg" "RIGHT-PASS-PHRASE-1"
check "restore refuses a 4-digit suffix" "$(jqt '.ok==false and .error.code=="forbidden"')"
api "migrate-restore incoming-20260101-010101-.gpg" "RIGHT-PASS-PHRASE-1"
check "restore refuses an empty suffix" "$(jqt '.ok==false and .error.code=="forbidden"')"
rm -f "$STUB_STATE/receive-suffix"
rm -f "$STUB_STATE/backup-sleep" "$STUB_STATE/backup-expect-pass" "$HOME/.local/bin/ssh"
if [[ -f "$WORK/authorized_keys.orig" ]]; then cp "$WORK/authorized_keys.orig" "$AK"; else rm -f "$AK"; fi

echo "migrate (2): sudo check"
# Everything here runs against stubs on PATH (sudo, adduser, usermod, getent, id, systemctl, reboot, gh, claude, curl) and the
# test HOME: nothing may reach the real system. The stub users and their homes live under $STUB_STATE.
MS="$STUB_STATE"; mkdir -p "$WORK/tmp"; export TMPDIR="$WORK/tmp"
REALHOME="$(getent passwd "$(id -un)" | cut -d: -f6)"
# (files a real server doesn't change by itself: the logins and the saved session list do refresh while a test runs)
realsnap() { local f; for f in .ssh/authorized_keys .config/claude-launcher/migrate .config/gh/hosts.yml; do
  stat -c '%n %Y %s' "$REALHOME/$f" 2>/dev/null || echo "$f none"; done; }
REAL_BEFORE="$(realsnap)"
[[ -f "$AK" ]] && cp "$AK" "$WORK/authorized_keys.orig2"
echo password >"$MS/sudo-mode"; rm -f "$MS/sudo-argv"
api "status"; check "migrate (2): script_api is 36 or more" "$(jqt '.data.script_api >= 36')"
STUB_ID_U=0 api "migrate-sudo-check"
check "sudo-check: root" "$(jqt '.ok and .data == {mode:"root"}')"
[[ ! -s "$MS/sudo-argv" ]]; check "sudo-check: root never calls sudo" $?
echo nopasswd >"$MS/sudo-mode"
api "migrate-sudo-check"
check "sudo-check: nopasswd" "$(jqt '.ok and .data == {mode:"nopasswd"}')"
echo password >"$MS/sudo-mode"
api "migrate-sudo-check"
check "sudo-check: password_needed without a password" "$(jqt '.ok and .data == {mode:"password_needed"}')"
api "migrate-sudo-check" "pw-ok"
check "sudo-check: password_ok with the right password" "$(jqt '.ok and .data == {mode:"password_ok"}')"
api "migrate-sudo-check" "pw-wrong"
check "sudo-check: password_needed with a wrong password" "$(jqt '.ok and .data == {mode:"password_needed"}')"
[[ "$(grep -c -- '-A -k true' "$MS/sudo-argv")" == 2 ]]; check "sudo-check: one sudo try per password" $?
echo none >"$MS/sudo-mode"
api "migrate-sudo-check"
check "sudo-check: none" "$(jqt '.ok and .data == {mode:"none"}')"
api "migrate-sudo-check" "pw-ok"
check "sudo-check: none even with a password" "$(jqt '.ok and .data == {mode:"none"}')"
grep -rq "pw-ok\|pw-wrong" "$MS/sudo-argv" "$APILOG"; [[ $? -ne 0 ]]; check "sudo-check: the password is in no argv and not in the api log" $?
[[ -z "$(find "$WORK/tmp" -name pw 2>/dev/null)" ]]; check "sudo-check: no password file is left behind" $?
echo password >"$MS/sudo-mode"

echo "migrate (2): create user"
FB="$WORK/fakebase"; mkdir -p "$FB"
cat >"$FB/install.sh" <<'EOF'
#!/usr/bin/env bash
# Stand-in for the cLaudeRC installer (the real one is tested above): records how it was started.
[[ ! -e "$STUB_STATE/installer-fail" ]] || { echo "installer exploded" >&2; exit 1; }
echo "HOME=$HOME args=$# base=${CLAUDERC_BASE:-}" >>"$STUB_STATE/installer-log"
mkdir -p "$HOME/bin" "$HOME/.local/bin"
EOF
PUBK="$(cat "$WORK/phone.pub")"; BLOBK="$(awk '{print $2}' "$WORK/phone.pub")"
cu() { CLAUDERC_BASE="file://$FB" api "migrate-create-user $1" "$(printf '%s\n%s' "$2" "$3")"; }   # cu <name> <password> <key>
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
cu newguy pw-ok "$PUBK"
check "create-user: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
[[ ! -e "$MS/adduser-log" ]]; check "...and nothing was created" $?
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
cu newguy pw-ok "$PUBK"
check "create-user: ok, home under the stub, autostart left pending" "$(jqt '.ok and .data == {created:true, home:"'"$MS/home/newguy"'", autostart_pending:true, shell_key:false}')"
grep -q -- "^-A adduser --disabled-password --gecos  newguy$" "$MS/sudo-argv"; check "create-user: adduser --disabled-password --gecos \"\" NAME, through the sudo askpass" $?
[[ "$(cat "$MS/adduser-log")" == "--disabled-password --gecos  newguy" ]]; check "create-user: adduser ran once with those arguments" $?
[[ ! -e "$MS/usermod-log" ]]; check "create-user: no docker group, no usermod" $?
NH="$MS/home/newguy"
[[ "$(cat "$NH/.ssh/authorized_keys")" == "restrict,command=\"$NH/bin/claude-launcher-api\" ssh-ed25519 $BLOBK clauderc" ]]; check "create-user: authorized_keys holds exactly the forced-command line" $?
[[ "$(stat -c %a "$NH/.ssh")" == 700 && "$(stat -c %a "$NH/.ssh/authorized_keys")" == 600 ]]; check "create-user: .ssh is 700, authorized_keys 600" $?
grep -q "claude installer: $NH" "$MS/claude-install-log"; check "create-user: Claude Code's installer ran as the new user (HOME = theirs)" $?
[[ "$(cat "$MS/installer-log")" == "HOME=$NH args=0 base=file://$FB" ]]; check "create-user: the cLaudeRC installer ran as them, with no key, honouring CLAUDERC_BASE" $?
grep -q -- "-u newguy -H bash -lc" "$MS/sudo-argv"; check "create-user: user steps run as sudo -u NAME -H bash -lc" $?
[[ -e "$NH/.clauderc-migrate-user" ]]; check "create-user: marker file written" $?
[[ "$(stat -c '%U %a %F' -- "$NH/.clauderc-migrate-user")" == "root 644 regular file" && "$(grep -c "^-A install -m 644 -o root -g root /dev/null $NH/.clauderc-migrate-user$" "$MS/sudo-argv")" == 1 ]]; check "create-user: the marker is written as root (owner root, mode 644) through the sudo helper" $?
grep -q -- "^-A sudo -l -U newguy$" "$MS/sudo-argv" || grep -q -- "^-l -U newguy$" "$MS/sudo-argv"; check "create-user: sudo -l -U NAME checked the new user" $?
[[ ! -e "$MS/userdel-log" ]]; check "create-user: a user without sudo rules is kept (no userdel)" $?
grep -rq "pw-ok" "$MS/sudo-argv" "$MS/adduser-log" "$MS/installer-log" "$APILOG"; [[ $? -ne 0 ]]; check "create-user: the password is in no argv and not in the api log" $?
grep -q "$BLOBK" "$MS/sudo-argv"; [[ $? -ne 0 ]]; check "create-user: the key is not on any command line" $?
grep -q "install -y -qq jq tmux git curl" "$MS/apt-log"; check "create-user: apt installed jq, tmux, git, curl before the user was made" $?
SK="$(ssh-keygen -q -t ed25519 -N '' -f "$WORK/shell" -C x >/dev/null 2>&1; awk '{print $1" "$2}' "$WORK/shell.pub")"
cu newguy pw-ok "$PUBK
$SK"
check "create-user: a login key is accepted for the user made earlier" "$(jqt '.ok and .data.shell_key == true')"
grep -qx "ssh-ed25519 $(awk '{print $2}' <<<"$SK") clauderc-shell" "$NH/.ssh/authorized_keys"; check "create-user: the login key is a plain line (no forced command)" $?
[[ "$(grep -c "restrict,command" "$NH/.ssh/authorized_keys")" == 1 ]]; check "create-user: the phone key line is still the only restricted one" $?
cu newguy pw-ok "$PUBK
not-a-key"
check "create-user: a bad login key is refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
[[ -z "$(find "$WORK/tmp" -name pw 2>/dev/null)" ]]; check "create-user: no password file is left behind" $?
cu newguy pw-ok "$PUBK"
check "create-user: running it again reuses the user it made" "$(jqt '.ok and .data.created and .data.home=="'"$NH"'"')"
[[ "$(wc -l <"$MS/adduser-log")" == 1 && "$(grep -c "^restrict" "$NH/.ssh/authorized_keys")" == 1 ]]; check "...no second adduser, still one phone-key line" $?
# refusals
cu "ab" pw-ok "$PUBK"; [[ "$(jqt '.ok')" == 0 ]]; check "create-user: a short valid name works" $?
for bad in Bad 1abc -x "a b" 'a;b' "a/b" "$(printf 'a%.0s' {1..40})"; do
  api "migrate-create-user $bad" "$(printf 'pw-ok\n%s' "$PUBK")"
  check "create-user: runner refuses '${bad:0:12}'" "$(jqt '.ok==false and .error.code=="forbidden"')"
done
for bad in root daemon www-data nobody systemd-network sshd docker admin sudo wheel adm staff; do
  OUT="$(CLAUDERC_BASE="file://$FB" "$HOME/bin/claude-setup.sh" --api migrate-create-user "$bad" <<<"$(printf 'pw-ok\n%s' "$PUBK")" 2>/dev/null)"
  check "create-user: reserved/system name '$bad' refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
mkdir -p "$MS/users" "$MS/home/olduser" && echo 1500 >"$MS/users/olduser" && echo data >"$MS/home/olduser/notes.txt"
cu olduser pw-ok "$PUBK"
check "create-user: an existing user with files is refused" "$(jqt '.ok==false and .error.code=="user_exists"')"
[[ "$(wc -l <"$MS/adduser-log")" == 2 && ! -e "$MS/home/olduser/.ssh" ]]; check "...and left alone" $?
mkdir -p "$MS/users" "$MS/groups" "$MS/home/lowuid" && echo 500 >"$MS/users/lowuid"
cu lowuid pw-ok "$PUBK"
check "create-user: an existing user with a system uid is refused" "$(jqt '.error.code=="user_exists"')"
touch "$MS/groups/taken"
cu taken pw-ok "$PUBK"
check "create-user: a name that is already a group is refused" "$(jqt '.error.code=="user_exists"')"
mkdir -p "$MS/home/skel" && echo 1502 >"$MS/users/skel" && touch "$MS/home/skel/.bashrc" "$MS/home/skel/.profile"
cu skel pw-ok "$PUBK"
# (changed in task 6: this used to continue a user with only skeleton files; now only a user with the root-owned marker is reused)
check "create-user: an existing user with only skeleton files and no root-owned marker is refused" "$(jqt '.ok==false and .error.code=="user_exists"')"
[[ ! -e "$MS/home/skel/.ssh" ]]; check "...and left alone (no key authorized)" $?
mkdir -p "$MS/home/forged" && echo 1503 >"$MS/users/forged" && touch "$MS/home/forged/.bashrc" "$MS/home/forged/.clauderc-migrate-user"
cu forged pw-ok "$PUBK"
check "create-user: a marker file the user owns (not root) doesn't count" "$(jqt '.ok==false and .error.code=="user_exists"')"
rm -f "$MS/home/forged/.clauderc-migrate-user"
ln -s "$NH/.clauderc-migrate-user" "$MS/home/forged/.clauderc-migrate-user"
cu forged pw-ok "$PUBK"
check "create-user: ...nor a symlink to somebody's real marker" "$(jqt '.ok==false and .error.code=="user_exists"')"
[[ ! -e "$MS/home/forged/.ssh" ]]; check "...nothing was authorized for that user" $?
# no sudo rights for the new user
mkdir -p "$MS/sudo-rules"; echo "(ALL) ALL" >"$MS/sudo-rules/ruled"
cu ruled pw-ok "$PUBK"
check "create-user: a sudo rule that matches the new user fails with sudo_rule" "$(jqt '.ok==false and .error.code=="sudo_rule" and (.error.message | contains("deleted"))')"
[[ "$(cat "$MS/userdel-log")" == "-r ruled" && ! -e "$MS/users/ruled" && ! -e "$MS/home/ruled" ]]; check "...and the user it just created is deleted again (userdel -r)" $?
grep -q -- "^-A userdel -r ruled$" "$MS/sudo-argv"; check "...through the sudo helper" $?
echo "(ALL) NOPASSWD: ALL" >"$MS/sudo-rules/newguy"
cu newguy pw-ok "$PUBK"
check "create-user: a reused user that has a sudo rule is refused" "$(jqt '.ok==false and .error.code=="sudo_rule"')"
[[ -e "$MS/users/newguy" && "$(wc -l <"$MS/userdel-log")" == 1 ]]; check "...but not deleted (this run didn't create it)" $?
rm -f "$MS/sudo-rules/newguy" "$MS/userdel-log"
cu newguy pw-wrong "$PUBK"
check "create-user: a wrong sudo password is refused" "$(jqt '.ok==false and .error.code=="sudo_password"')"
cu newguy "" "$PUBK"
check "create-user: a missing sudo password is refused" "$(jqt '.ok==false and .error.code=="sudo_password"')"
for badkey in "" "ssh-rsa AAAAB3Nza clauderc" "ssh-ed25519 AAAA bad comment" 'ssh-ed25519 AAAA";command="id"'; do
  cu fresh1 pw-ok "$badkey"
  check "create-user: bad key '${badkey:0:20}' refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
[[ ! -e "$MS/users/fresh1" ]]; check "...and no user was created for them" $?
echo none >"$MS/sudo-mode"
cu fresh2 pw-ok "$PUBK"
check "create-user: a user without sudo gets sudo_none" "$(jqt '.ok==false and .error.code=="sudo_none"')"
echo password >"$MS/sudo-mode"
touch "$MS/adduser-fail"
cu fresh3 pw-ok "$PUBK"
check "create-user: adduser failing names the step" "$(jqt '.ok==false and .error.step=="adduser" and (.error.message | contains("Couldn'"'"'t create the user"))')"
rm -f "$MS/adduser-fail"
touch "$MS/installer-fail"
cu fresh3 pw-ok "$PUBK"
check "create-user: the installer failing names the step and says why" "$(jqt '.ok==false and .error.step=="installer" and (.error.message | contains("installer exploded"))')"
[[ -e "$MS/users/fresh3" && -s "$MS/home/fresh3/.ssh/authorized_keys" ]]; check "...the user stays in place with the key authorized" $?
rm -f "$MS/installer-fail"
cu fresh3 pw-ok "$PUBK"
check "create-user: re-running continues after the failure" "$(jqt '.ok and .data.created')"
[[ "$(wc -l <"$MS/adduser-log")" == 5 ]]; check "...without a second adduser" $?   # (newguy, ab, ruled, fresh3 once failing + once ok)
# docker group, root, no-password sudo
touch "$MS/has-docker-group"
cu dockerguy pw-ok "$PUBK"
check "create-user: with a docker group the user joins it" "$(jqt '.ok')"
grep -q -- "-A usermod -aG docker dockerguy" "$MS/sudo-argv"; check "create-user: usermod -aG docker NAME via sudo" $?
cu dockerguy pw-ok "$PUBK"
check "create-user: running it again for that user works" "$(jqt '.ok and .data.created')"
[[ "$(wc -l <"$MS/usermod-log")" == 1 ]]; check "create-user: a reused user is NOT added to docker again (only the run that created them does it)" $?
rm -f "$MS/has-docker-group" "$MS/sudo-argv"
echo nopasswd >"$MS/sudo-mode"
cu nopwguy "" "$PUBK"
check "create-user: no-password sudo needs no password" "$(jqt '.ok and .data.created')"
grep -q -- "^-n adduser " "$MS/sudo-argv" && ! grep -q -- "^-A " "$MS/sudo-argv"; check "create-user: ...and uses sudo -n, never -A" $?
echo password >"$MS/sudo-mode"; rm -f "$MS/sudo-argv"
STUB_ID_U=0 cu rootmade "" "$PUBK"
check "create-user: as root no password and no sudo for adduser" "$(jqt '.ok and .data.created')"
! grep -q " adduser\|^adduser" "$MS/sudo-argv" && grep -q "rootmade" "$MS/adduser-log"; check "create-user: as root adduser runs bare" $?
# autostart_pending
UD="$WORK/units"; mkdir -p "$UD"; touch "$MS/systemd-enabled"
CLAUDERC_UNIT_DIR="$UD" cu auto1 pw-ok "$PUBK"
check "create-user: boot service enabled (no unit file to compare) -> not pending" "$(jqt '.ok and .data.autostart_pending==false')"
printf '[Service]\nUser=someone-else\n' >"$UD/claude-sessions.service"
CLAUDERC_UNIT_DIR="$UD" cu auto2 pw-ok "$PUBK"
check "create-user: boot service enabled for another user -> pending" "$(jqt '.ok and .data.autostart_pending==true')"
printf '[Service]\nUser=auto3\n' >"$UD/claude-sessions.service"
CLAUDERC_UNIT_DIR="$UD" cu auto3 pw-ok "$PUBK"
check "create-user: boot service enabled for this user -> not pending" "$(jqt '.ok and .data.autostart_pending==false')"
rm -f "$MS/systemd-enabled" "$UD/claude-sessions.service"
[[ ! -e /home/newguy && ! -e /home/auto3 && ! -e /home/rootmade ]]; check "create-user: nothing was created under /home" $?
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"

echo "migrate (2): verify"
cp "$SERVER/claude-setup.sh" "$HOME/claude-setup.sh"; cp "$SERVER/clauderc-team" "$HOME/.local/bin/clauderc-team"
chmod +x "$HOME/claude-setup.sh" "$HOME/.local/bin/clauderc-team"
mkdir -p "$HOME/.claude" "$MST" "$HOME/.config/claude-launcher/workers/vw/home"
chmod 700 "$HOME/.claude" "$HOME/.config/claude-launcher"; [[ ! -e "$HOME/.config/claude-launcher/env" ]] || chmod 600 "$HOME/.config/claude-launcher/env"
echo '{"claudeAiOauth":{"accessToken":"tok"}}' >"$HOME/.claude/.credentials.json"
echo '{"claudeAiOauth":{"accessToken":"tok"}}' >"$HOME/.config/claude-launcher/workers/vw/home/.credentials.json"
echo ghp_x >"$MS/gh_token"; touch "$MS/systemd-enabled"
export CLAUDERC_UNIT_DIR="$UD"
rm -f "$MS/sudo-argv"
git init -q --bare "$WORK/vremote.git"
mkgit() { mkdir -p "$HOME/projects/$1" && git -C "$HOME/projects/$1" init -q && git -C "$HOME/projects/$1" commit -q --allow-empty -m init; }
mkgit vapp; git -C "$HOME/projects/vapp" remote add origin "$WORK/vremote.git"
mkgit vdirty
jq -cn '{repos:[{dir:"vapp",path:"projects/vapp",state:"clean",remote:"x"},{dir:"vdirty",path:"projects/vdirty",state:"dirty"}],claude_logins:{main:true,workers:["vw"]}}' >"$MST/m1.json"
mkdir -p "$HOME/.ssh"; printf '%s\n%s\n' "ssh-ed25519 AAAAkeep keepme" "restrict,command=\"x\" ssh-ed25519 AAAAmig clauderc-migrate" >"$AK"
api "migrate-verify m1.json"
check "verify: everything ok -> ok true, 13 items" "$(jqt '.ok and .data.ok and (.data.items | length) == 13 and all(.data.items[]; .ok and (.detail | length) > 0)')"
check "verify: item ids in order" "$(jqt '[.data.items[].id] == ["scripts_installed","script_api_current","claude_home","launcher_config","workers","repos","remotes","claude_runs","gh","autostart","pending_logins","tools_match","migrate_key_removed"]')"
check "verify: details" "$(jqt '(.data.items | map({(.id): .detail}) | add) | .repos=="2 repo(s) present" and .remotes=="1 remote(s) reachable" and .pending_logins=="nothing to sign in" and .migrate_key_removed=="removed"')"
[[ "$(cat "$AK")" == "ssh-ed25519 AAAAkeep keepme" && "$(stat -c %a "$AK")" == 600 ]]; check "verify: the migrate key line was removed, the others kept (mode 600)" $?
api "migrate-verify m1.json"
check "verify: again, no key to remove, still ok" "$(jqt '.data.ok and ((.data.items[] | select(.id=="migrate_key_removed")) | .ok and .detail=="no transfer key found")')"
api "migrate-verify"
check "verify without a manifest: only the manifest-independent items" "$(jqt '.ok and ([.data.items[].id] == ["scripts_installed","script_api_current","claude_home","launcher_config","claude_runs","gh","autostart","migrate_key_removed"]) and .data.ok')"
# failures
jq -cn '{repos:[{dir:"vapp",path:"projects/vapp",state:"clean"},{dir:"gone",path:"projects/gone",state:"clean"},{dir:"gone2",state:"dirty"}],claude_logins:{main:true,workers:["vw","ghost"]}}' >"$MST/m2.json"
api "migrate-verify m2.json"
check "verify: a missing repo and a missing worker fail with details" "$(jqt '(.data.items | map({(.id): .}) | add) as $i | (.data.ok|not) and ($i.repos.ok|not) and ($i.repos.detail | contains("missing: gone, gone2")) and ($i.workers.ok|not) and ($i.workers.detail | contains("ghost")) and $i.scripts_installed.ok and $i.gh.ok')"
rm -f "$HOME/.config/claude-launcher/workers/vw/home/.credentials.json" "$HOME/.claude/.credentials.json"
api "migrate-verify m1.json"
check "verify: missing logins are information only (pending_logins ok:true, lists them)" "$(jqt '.data.ok and ((.data.items[] | select(.id=="pending_logins")) | .ok and .detail=="still to sign in: main, vw")')"
jq -cn '{claude_logins:{main:false,workers:[]},tools:["bash","no-such-tool-x"],timers:["gone-timer"],cron:["0 2 * * * /bin/backup-job"]}' >"$MST/m4.json"
api "migrate-verify m4.json"
check "verify: tools_match lists missing tool and timer, cron as re-create (info only)" "$(jqt '.data.ok and ((.data.items[] | select(.id=="tools_match")) | .ok and (.detail | contains("no-such-tool-x") and contains("timer gone-timer") and contains("re-create if still needed") and contains("backup-job") and (contains("bash,")|not)))')"
echo '{"claudeAiOauth":{}}' >"$HOME/.claude/.credentials.json"
api "migrate-verify m1.json"
check "verify: a logged-out credentials file counts as no login" "$(jqt '((.data.items[] | select(.id=="pending_logins")) | .detail=="still to sign in: main, vw")')"
git -C "$HOME/projects/vapp" remote set-url origin "$WORK/no-such-remote.git"
mkdir -p "$HOME/projects/vempty" && git -C "$HOME/projects/vempty" init -q
jq -cn '{repos:[{dir:"vapp",path:"projects/vapp",state:"clean"},{dir:"vempty",path:"projects/vempty",state:"clean"}],claude_logins:{main:false,workers:[]}}' >"$MST/m3.json"
chmod 755 "$HOME/.claude"; chmod 644 "$HOME/.config/claude-launcher/env" 2>/dev/null || { touch "$HOME/.config/claude-launcher/env"; chmod 644 "$HOME/.config/claude-launcher/env"; }
rm -f "$MS/gh_token" "$MS/systemd-enabled" "$HOME/.local/bin/claude-push"
api "migrate-verify m3.json"
check "verify: unreachable remote, empty clone, bad modes, no gh, no autostart, missing script: each fails with a clear detail" "$(jqt '
  (.data.items | map({(.id): .}) | add) as $i | (.data.ok|not) and
  ($i.remotes.ok|not) and ($i.remotes.detail | contains("vapp")) and
  ($i.repos.ok|not) and ($i.repos.detail | contains("vempty")) and
  ($i.claude_home.ok|not) and ($i.claude_home.detail | contains("755")) and
  ($i.launcher_config.ok|not) and ($i.launcher_config.detail | contains("env file has mode 644")) and
  ($i.gh.ok|not) and ($i.autostart.ok|not) and ($i.autostart.detail | contains("claude-autostart")) and
  ($i.scripts_installed.ok|not) and ($i.scripts_installed.detail | contains("claude-push"))')"
chmod 700 "$HOME/.claude"; chmod 600 "$HOME/.config/claude-launcher/env"; cp "$SERVER/claude-push" "$HOME/.local/bin/claude-push"; chmod +x "$HOME/.local/bin/claude-push"
api "migrate-verify nope.json"
check "verify: unknown manifest" "$(jqt '.ok==false and .error.code=="invalid_name"')"
echo '[1]' >"$MST/bad.json"
api "migrate-verify bad.json"
check "verify: unreadable manifest" "$(jqt '.ok==false and .error.code=="invalid_name"')"
[[ ! -e "$MS/claude-logout-called" ]]; check "verify never calls claude auth logout" $?
unset CLAUDERC_UNIT_DIR

echo "migrate (2): sign out the old server"
rm -f "$MS/gh-logout-argv"
fix_signout() {
  mkdir -p "$HOME/.claude" "$HOME/.config/claude-launcher/workers/vw/home" "$HOME/.config/claude-launcher/workers/vx/home" "$MIG" "$HOME/.config/claude-setup"
  echo '{"claudeAiOauth":{"accessToken":"tok"}}' | tee "$HOME/.claude/.credentials.json" "$HOME/.config/claude-launcher/workers/vw/home/.credentials.json" "$HOME/.config/claude-launcher/workers/vx/home/.credentials.json" >/dev/null
  echo ghp_x >"$MS/gh_token"
  echo key >"$MIG/key"; echo pass >"$MIG/passphrase"; echo pass >"$MST/restore-pass.abc"
  mkdir -p "$HOME/backups" "$MST"; touch "$HOME/backups/migrate-20260101-000000.gpg" "$HOME/backups/incoming-20260101-000000.gpg"
  tmux has-session -t "=mig-a" 2>/dev/null || tmux new-session -d -s mig-a -c "$HOME" "claude --remote-control mig-a; exec bash"
  printf 'mig-a\t%s\n' "$HOME" >"$LIST"
  jq -cn '{job:"send",phase:"done",message:"x",pct:100,bytes:5,file:"",started:1,updated:1,error:"",pid:null}' >"$MST/status.json"
}
fix_signout
# It deletes logins and the backups: like the other migrate actions that change this server, it needs ALLOW_RUN=1.
api "migrate-signout-old claude"
check "signout: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
[[ -e "$HOME/.claude/.credentials.json" && -e "$MIG/key" && -e "$HOME/backups/migrate-20260101-000000.gpg" ]]; check "signout: ...and nothing was deleted" $?
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
# The send never finished: the exported backups and pass files are the only copy, so they stay (the transfer key still goes).
jq -cn '{job:"send",phase:"failed",message:"x",pct:40,bytes:5,file:"",started:1,updated:1,error:"x",pid:null}' >"$MST/status.json"
api "migrate-signout-old claude"
check "signout before the send finished: done, backups kept and said so" "$(jqt '.ok and .data.done == ["claude"] and .data.kept_backups == true and (.data.message | contains("kept"))')"
[[ ! -e "$MIG" && -e "$MST/restore-pass.abc" && -e "$HOME/backups/migrate-20260101-000000.gpg" ]]; check "signout before the send finished: ~/backups/migrate-*.gpg and pass files stay" $?
rm -f "$MST/status.json"
api "migrate-signout-old claude"
check "signout with no send at all: backups kept" "$(jqt '.ok and .data.kept_backups == true')"
[[ -e "$HOME/backups/migrate-20260101-000000.gpg" ]]; check "signout with no send at all: ...the backup is still there" $?
fix_signout
api "migrate-signout-old claude"
check "signout claude: done [claude]" "$(jqt '.ok and .data == {done:["claude"], kept_backups:false}')"
[[ ! -e "$HOME/.claude/.credentials.json" && -e "$HOME/.config/claude-launcher/workers/vw/home/.credentials.json" && -e "$MS/gh_token" ]] && tmux has-session -t "=mig-a" 2>/dev/null; check "signout claude: only ~/.claude/.credentials.json is gone" $?
# Task 6: once the send finished, the transfer key folder, the pass files and the exported backups go (an incoming file is not ours to delete)
[[ ! -e "$MIG" && ! -e "$MST/restore-pass.abc" && ! -e "$HOME/backups/migrate-20260101-000000.gpg" && -e "$HOME/backups/incoming-20260101-000000.gpg" ]]; check "signout claude: ...and the migrate key folder, passphrase files and ~/backups/migrate-*.gpg are deleted too (incoming-*.gpg stays)" $?
api "migrate-signout-old claude"
check "signout claude: nothing left to do -> done []" "$(jqt '.ok and .data == {done:[], kept_backups:false}')"
api "migrate-signout-old workers"
check "signout workers: done [workers]" "$(jqt '.ok and .data.done == ["workers"]')"
[[ ! -e "$HOME/.config/claude-launcher/workers/vw/home/.credentials.json" && ! -e "$HOME/.config/claude-launcher/workers/vx/home/.credentials.json" && -d "$HOME/.config/claude-launcher/workers/vw/home" ]]; check "signout workers: every worker's token file is gone, the folders stay" $?
api "migrate-signout-old github"
check "signout github: done [github]" "$(jqt '.ok and .data.done == ["github"]')"
[[ "$(cat "$MS/gh-logout-argv")" == "auth logout --hostname github.com" && ! -e "$MS/gh_token" ]]; check "signout github: gh auth logout --hostname github.com (local only)" $?
api "migrate-signout-old github"
check "signout github: not signed in -> done []" "$(jqt '.ok and .data.done == []')"
api "migrate-signout-old autostart"
check "signout autostart: done [autostart]" "$(jqt '.ok and .data.done == ["autostart"]')"
tmux has-session -t "=mig-a" 2>/dev/null; [[ $? -ne 0 ]]; check "signout autostart: the managed tmux session was killed" $?
[[ ! -e "$LIST" && "$(cat "$LIST.migrated")" == "mig-a	$HOME" ]]; check "signout autostart: the saved list is set aside (.migrated copy kept), so restore does nothing" $?
[[ ! -e "$MIG" ]]; check "signout autostart: the migrate key and pass files are gone" $?
OUT="$(claude-autostart restore 2>&1)"; [[ "$OUT" == *"no saved sessions"* ]] && ! tmux has-session -t "=mig-a" 2>/dev/null; check "signout autostart: claude-autostart restore is now a no-op" $?
fix_signout
api "migrate-signout-old claude workers github autostart"
check "signout all four at once" "$(jqt '.ok and .data == {done:["claude","workers","github","autostart"], kept_backups:false}')"
[[ ! -e "$MS/claude-logout-called" ]]; check "signout: claude auth logout is never called" $?
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
[[ "$(realsnap)" == "$REAL_BEFORE" ]]; check "signout / verify / create-user touched nothing outside the test HOME" $?

echo "migrate (2): reboot"
rm -f "$MS/systemctl-log" "$MS/sudo-argv"
export CLAUDERC_REBOOT_DELAY=2
api "migrate-reboot" "pw-ok"
check "reboot: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
# Task 6: no reboot while a migrate job runs
jq -cn --argjson n "$(date +%s)" '{job:"send",phase:"transfer",message:"x",pct:60,bytes:5,file:"",started:$n,updated:$n,error:"",pid:null}' >"$MST/status.json"
api "migrate-reboot" "pw-ok"
check "reboot: busy while a migrate job is running" "$(jqt '.ok==false and .error.code=="busy"')"
sleep 3; ! grep -q reboot "$MS/systemctl-log" 2>/dev/null; check "reboot: ...and nothing rebooted" $?
jq -cn '{job:"send",phase:"done",message:"x",pct:100,bytes:5,file:"",started:1,updated:1,error:"",pid:null}' >"$MST/status.json"
api "migrate-reboot" "pw-wrong"
check "reboot: a wrong sudo password is refused" "$(jqt '.ok==false and .error.code=="sudo_password"')"
sleep 3; [[ ! -e "$MS/systemctl-log" ]] || ! grep -q reboot "$MS/systemctl-log"; check "reboot: ...and nothing rebooted" $?
api "migrate-reboot" "pw-ok"
REPLY_T="$(date +%s%N)"
check "reboot: answers {rebooting:true}" "$(jqt '.ok and .data == {rebooting:true}')"
! grep -q reboot "$MS/systemctl-log" 2>/dev/null; check "reboot: the reply came before the reboot was recorded" $?
for _ in $(seq 1 40); do grep -q reboot "$MS/systemctl-log" 2>/dev/null && break; sleep 0.25; done
grep -q "reboot" "$MS/systemctl-log"; check "reboot: the stub systemctl reboot was called a moment later" $?
[[ "$(awk '/reboot/ {print $1; exit}' "$MS/systemctl-log")" -gt "$REPLY_T" ]]; check "reboot: its timestamp is after the reply" $?
grep -q -- "^-A systemctl reboot$" "$MS/sudo-argv"; check "reboot: via sudo with the askpass" $?
grep -rq "pw-ok\|pw-wrong" "$MS/sudo-argv" "$MS/systemctl-log" "$APILOG"; [[ $? -ne 0 ]]; check "reboot: the password is in no argv and not in the api log" $?
sleep 1; [[ -z "$(find "$WORK/tmp" -name pw 2>/dev/null)" ]]; check "reboot: the password file is removed after the reboot call" $?
rm -f "$MS/systemctl-log" "$MS/sudo-argv"
STUB_ID_U=0 api "migrate-reboot" ""
check "reboot as root: needs no password" "$(jqt '.ok and .data.rebooting')"
for _ in $(seq 1 40); do grep -q reboot "$MS/systemctl-log" 2>/dev/null && break; sleep 0.25; done
grep -q reboot "$MS/systemctl-log" && [[ ! -s "$MS/sudo-argv" ]]; check "reboot as root: systemctl reboot without sudo" $?
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
unset CLAUDERC_REBOOT_DELAY TMPDIR
rm -f "$MS/sudo-mode" "$HOME/claude-setup.sh"
if [[ -f "$WORK/authorized_keys.orig2" ]]; then cp "$WORK/authorized_keys.orig2" "$AK"; else rm -f "$AK"; fi

# ---- Copy between servers (docs/copy-design.md): A is this test HOME, B is a second HOME ($HB) with its own scripts and the REAL
# claude-backup. A stub ssh plays B's sshd: it honours the clauderc-copy line (key, from=, expiry-time, forced command).
echo "copy between servers"
export HB="$WORK/homeB"; SB="$WORK/stubB"
mkdir -p "$HB/bin" "$HB/.local/bin" "$HB/.ssh" "$SB"
cp "$HERE"/stubs/* "$HB/.local/bin/"
cp "$SERVER/claude-backup" "$HB/.local/bin/claude-backup"
cp "$SERVER/claude-setup.sh" "$SERVER/claude-launcher-api" "$HB/bin/"
chmod +x "$HB/bin/"* "$HB/.local/bin/"*
apiB() { OUT="$(HOME="$HB" STUB_STATE="$SB" PATH="$HB/.local/bin:$PATH" SSH_ORIGINAL_COMMAND="$1" "$HB/bin/claude-launcher-api" <<<"${2:-}")"; RC=$?; }
apiB status
echo 'ALLOW_RUN=1' >>"$HB/.config/claude-launcher/config"
CA="$HOME/.config/claude-launcher"; CB="$HB/.config/claude-launcher"; AKB="$HB/.ssh/authorized_keys"
HOST_SRC="$(hostname -s 2>/dev/null | tr -cd 'A-Za-z0-9-' | cut -c1-40)"; [[ -n "$HOST_SRC" ]] || HOST_SRC=other
# the stub ssh: a probe (user clauderc-probe) or a send into B's receive --copy
cat >"$HOME/.local/bin/ssh" <<'EOF'
#!/usr/bin/env bash
S="$STUB_STATE"
echo "$*" >"$S/ssh-argv"
key="" kh="" user=""
while (($#)); do
  case "$1" in
    -i) key="$2"; shift 2 ;;
    -o) case "$2" in UserKnownHostsFile=*) kh="${2#*=}" ;; esac; shift 2 ;;
    -p | -F) shift 2 ;;
    -T) shift ;;
    *@*) user="${1%@*}"; shift; break ;;
    *) shift ;;
  esac
done
[[ -n "$kh" && -f "$kh" ]] && cp "$kh" "$S/ssh-known-hosts"
if [[ -e "$S/ssh-down" ]]; then echo "ssh: connect to host x port 22: Connection timed out" >&2; exit 255; fi
if [[ -e "$S/ssh-wrongkey" ]]; then echo "Host key verification failed." >&2; exit 255; fi
if [[ "$user" == clauderc-probe ]]; then echo "clauderc-probe@x: Permission denied (publickey)." >&2; exit 255; fi
[[ -e "$S/ssh-fail" ]] && { echo "Host key verification failed." >&2; exit 255; }
# play sshd on B: find the clauderc-copy line for this key
pub="$(ssh-keygen -y -P '' -f "$key" 2>/dev/null | awk '{print $2}')"
line="$(grep -F " $pub " "$HB/.ssh/authorized_keys" 2>/dev/null | grep ' clauderc-copy$' | head -n 1)"
[[ -n "$line" ]] || { echo "Permission denied (publickey)." >&2; exit 255; }
exp="$(sed -n 's/.*expiry-time="\([0-9]*\)Z".*/\1/p' <<<"$line")"
[[ -z "$exp" || "$exp" -ge "$(date -u +%Y%m%d%H%M)" ]] || { echo "Permission denied (publickey)." >&2; exit 255; }
from="$(sed -n 's/.*from="\([^"]*\)".*/\1/p' <<<"$line")"
[[ -z "$from" || "$from" == "$(cat "$S/client-ip" 2>/dev/null)" ]] || { echo "Permission denied (publickey)." >&2; exit 255; }
cmd="$(sed -n 's/^restrict,command="\([^"]*\)".*/\1/p' <<<"$line")"
[[ -n "$cmd" ]] || { echo "no forced command" >&2; exit 255; }
[[ -e "$S/ssh-sleep" ]] && sleep "$(cat "$S/ssh-sleep")"
cd "$HB" && HOME="$HB" PATH="$HB/.local/bin:$PATH" SSH_ORIGINAL_COMMAND="${*:-}" exec $cmd
EOF
chmod +x "$HOME/.local/bin/ssh"
echo 203.0.113.9 >"$STUB_STATE/client-ip"
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
mkdir -p "$HOME/projects" "$HB/projects"
cstat() { # cstat A|B <jq condition> [tries]
  local i
  for ((i = 0; i < ${3:-100}; i++)); do
    if [[ "$1" == A ]]; then api "copy-status"; else apiB "copy-status"; fi
    [[ "$(jqt "$2")" == 0 ]] && return 0
    sleep 0.3
  done
  return 1
}
DONE='.data.phase=="done" or .data.phase=="failed"'
cpub() { api "copy-keygen"; jq -r .data.public_key <<<"$OUT"; }
# copy_flow <kind> <project|-> <A's chosen lines> <policy> <B's overwrite lines>: keygen, authorize, send, apply; leaves B's final status in OUT
copy_flow() {
  local pub args=() chosen="$3"
  pub="$(cpub)"
  apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$pub" 203.0.113.9 30)"
  [[ "$(jqt '.ok')" == 0 ]] || return 1
  [[ "$1" == secrets ]] && args=(secrets) || args=("$1" "$2")
  api "copy-send ${args[*]}" "$(printf '%s\n%s\n%s\n%s\n%s%s' 192.0.2.20 2222 bob ssh-ed25519 "$KB" "${chosen:+$'\n'$chosen}")"
  [[ "$(jqt '.ok and .data.started')" == 0 ]] || return 2
  cstat A "$DONE" 150 || return 3
  [[ "$(jqt '.data.phase=="done"')" == 0 ]] || return 4
  CFILE="$(jq -r .data.file <<<"$OUT")"
  apiB "copy-apply $CFILE" "$(printf '%s%s' "$4" "${5:+$'\n'$5}")"
  [[ "$(jqt '.ok and .data.started')" == 0 ]] || return 5
  cstat B "$DONE" 150 || return 6
}

echo "copy: runner allowlist"
for bad in "copy-list" "copy-list x" "copy-list secrets x" "copy-list project" "copy-list project ../x" "copy-list project .hidden;id" "copy-list project a b" \
  "copy-list bundle" "copy-list other demo" "copy-keygen x" "copy-authorize x" "copy-probe x" "copy-status x" "copy-cancel x" "copy-send" "copy-send secrets x" \
  "copy-send project" "copy-send project a/b" "copy-send bundle a b" "copy-send everything x" "copy-apply" "copy-apply x" "copy-apply ../copy-20260101-000001.tgz" \
  "copy-apply copy-20260101-000001.tgz x" "copy-apply copy-20260101-000001.tgzx" "copy-apply copy-1.tgz" "copy-apply -copy-20260101-000001.tgz" \
  "copy-apply copy-20260101-000001.tgz;id" "copy-apply /etc/passwd"; do
  api "$bad"
  check "copy: runner refuses '${bad:0:40}'" "$(jqt '.ok==false and (.error.code=="forbidden" or .error.code=="bad_args")')"
done
for bad in "copy-list project a b" "copy-send project a b c"; do
  api "$bad"; [[ "$(jqt '.ok==false')" == 0 ]]; check "copy: '$bad' is not run" $?
done

echo "copy: gating and keygen"
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
api "copy-authorize" "$(printf '%s\n%s' 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGatedGatedGatedGatedGatedGatedGatedGatedGatedGa gated' 203.0.113.5)"
check "copy-authorize: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
api "copy-send secrets" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")"
check "copy-send: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
api "copy-apply copy-20260101-000001.tgz" "new-only"
check "copy-apply: refused while Run-a-command is off" "$(jqt '.ok==false and .error.code=="run_disabled"')"
echo 'ALLOW_RUN=1' >>"$HOME/.config/claude-launcher/config"
api "copy-keygen"
check "copy-keygen: a clauderc-copy ed25519 key and a tailnet_ip string" "$(jqt '.ok and (.data.public_key | test("^ssh-ed25519 [A-Za-z0-9+/]+=* clauderc-copy$")) and (.data.tailnet_ip | type == "string")')"
P1="$(jq -r .data.public_key <<<"$OUT")"
[[ "$(stat -c %a "$CA/copy/key")" == 600 && "$(stat -c %a "$CA/copy")" == 700 ]]; check "copy-keygen: key 600, folder 700" $?
api "copy-keygen"
[[ "$(jq -r .data.public_key <<<"$OUT")" != "$P1" ]]; check "copy-keygen: a NEW key every time" $?
printf '#!/bin/sh\necho 100.101.102.103\n' >"$HOME/.local/bin/tailscale"; chmod +x "$HOME/.local/bin/tailscale"
api "copy-keygen"; check "copy-keygen: reports tailscale ip -4" "$(jqt '.data.tailnet_ip=="100.101.102.103"')"
printf '#!/bin/sh\necho not-an-ip\n' >"$HOME/.local/bin/tailscale"
api "copy-keygen"; check "copy-keygen: junk from tailscale becomes empty" "$(jqt '.data.tailnet_ip==""')"
rm -f "$HOME/.local/bin/tailscale"

echo "copy: authorize"
PUBA="$(cpub)"; BLOBA="$(awk '{print $2}' <<<"$PUBA")"
printf '%s\n' 'ssh-ed25519 AAAAOTHERKEY phone' >"$AKB"
apiB "migrate-authorize" "$(printf '%s\n%s' "$PUB2" 198.51.100.7)"
check "B: a migrate line first" "$(jqt '.ok')"
apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$PUBA" 203.0.113.9 5)"
check "copy-authorize ok" "$(jqt '.ok and .data.authorized')"
EXP_GLOB="restrict,command=\"$HB/.local/bin/claude-backup receive --copy\",from=\"203.0.113.9\",expiry-time=\"????????????Z\" ssh-ed25519 $BLOBA clauderc-copy"
OUT="$(cat "$AKB")"
# EXP_GLOB is a glob on purpose.
# shellcheck disable=SC2053
[[ "$(grep -c ' clauderc-copy$' "$AKB")" == 1 && "$(grep ' clauderc-copy$' "$AKB")" == $EXP_GLOB ]]; check "copy-authorize writes exactly one restrict/command/from/expiry-time line" $?
EXPV="$(sed -nE 's/.*expiry-time="([0-9]{12})Z".*/\1/p' "$AKB")"
[[ "$EXPV" -ge "$(date -u -d '+4 minutes' +%Y%m%d%H%M)" && "$EXPV" -le "$(date -u -d '+6 minutes' +%Y%m%d%H%M)" ]]; check "...the expiry is 5 minutes ahead" $?
[[ "$(grep -c ' clauderc-migrate$' "$AKB")" == 1 && "$(head -n 1 "$AKB")" == 'ssh-ed25519 AAAAOTHERKEY phone' && "$(stat -c %a "$AKB")" == 600 ]]; check "...the migrate line and the phone key are left alone" $?
PUBA2="$(cpub)"; BLOBA2="$(awk '{print $2}' <<<"$PUBA2")"
apiB "copy-authorize" "$PUBA2"
[[ "$(grep -c ' clauderc-copy$' "$AKB")" == 1 && "$(grep -c "$BLOBA2" "$AKB")" == 1 && -z "$(grep "$BLOBA " "$AKB")" ]]; check "an older clauderc-copy line is replaced (no address: no from=, default minutes)" $?
[[ "$(grep ' clauderc-copy$' "$AKB")" != *from=* ]]; check "...a missing address gives no from=" $?
EXPV="$(sed -nE 's/.*expiry-time="([0-9]{12})Z".*/\1/p' "$AKB")"
[[ "$EXPV" -ge "$(date -u -d '+119 minutes' +%Y%m%d%H%M)" && "$EXPV" -le "$(date -u -d '+121 minutes' +%Y%m%d%H%M)" ]]; check "...default 120 minutes" $?
apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$PUBA2" backup.example.com 720)"
[[ "$(grep ' clauderc-copy$' "$AKB")" != *from=* && "$(jqt '.ok')" == 0 ]]; check "a host name gets no from=; 720 minutes is allowed" $?
SUMK="$(cksum <"$AKB")"
for bad in "ssh-rsa AAAAB3NzaC1yc2E x" "ssh-ed25519 AAAA;id" 'ssh-ed25519 AAAA"x' "" "ssh-ed25519 AAAA x
ssh-ed25519 BBBB"; do
  apiB "copy-authorize" "$bad"; check "copy-authorize refuses key '${bad:0:20}'" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
for m in 0 721 abc -5 99999 "5 5"; do
  apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$PUBA2" 203.0.113.9 "$m")"; check "copy-authorize refuses $m minutes" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done
apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$PUBA2" 'a"b' 5)"; check "copy-authorize refuses a bad address" "$(jqt '.ok==false and .error.code=="invalid_name"')"
[[ "$(cksum <"$AKB")" == "$SUMK" ]]; check "refused authorizations changed nothing" $?
# the two kinds never touch each other's lines
apiB "migrate-authorize" "$(printf '%s\n%s' "$PUB2" 198.51.100.7)"
[[ "$(grep -c ' clauderc-copy$' "$AKB")" == 1 && "$(grep -c ' clauderc-migrate$' "$AKB")" == 1 ]]; check "migrate-authorize leaves the copy line" $?
apiB "copy-cancel"
check "copy-cancel ok" "$(jqt '.ok and .data.cancelled')"
[[ "$(grep -c ' clauderc-copy$' "$AKB")" == 0 && "$(grep -c ' clauderc-migrate$' "$AKB")" == 1 && "$(head -n 1 "$AKB")" == 'ssh-ed25519 AAAAOTHERKEY phone' ]]; check "copy-cancel removes the copy line only" $?
# expiry pruning in status: an expired line and day-old copy files go, a live line stays
apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$PUBA2" 203.0.113.9 30)"
sed 's/expiry-time="[0-9]*Z"/expiry-time="200001010000Z"/; s/ssh-ed25519 [A-Za-z0-9+\/]* clauderc-copy/ssh-ed25519 AAAAEXPIRED clauderc-copy/' <(grep ' clauderc-copy$' "$AKB") >>"$AKB"
mkdir -p "$CB/copy"; echo old >"$CB/copy/copy-20200101-000001.tgz"; echo new >"$CB/copy/copy-20260101-000002.tgz"; touch -d '3 days ago' "$CB/copy/copy-20200101-000001.tgz"
apiB "status"
[[ "$(grep -c ' clauderc-copy$' "$AKB")" == 1 && -z "$(grep AAAAEXPIRED "$AKB")" && "$(grep -c "$BLOBA2" "$AKB")" == 1 ]]; check "status prunes an expired copy line and keeps the live one" $?
[[ ! -e "$CB/copy/copy-20200101-000001.tgz" && -e "$CB/copy/copy-20260101-000002.tgz" ]]; check "status removes copy files older than a day" $?
[[ "$(grep -c ' clauderc-migrate$' "$AKB")" == 1 ]]; check "pruning leaves the migrate line" $?
apiB "copy-cancel"; rm -f "$CB/copy/"*

echo "copy: probe"
probe_in() { printf '%s\n%s\n%s\n%s' "$1" "$2" "$3" "$4"; }
api "copy-probe" "$(probe_in 192.0.2.20 2222 ssh-ed25519 "$KB")"
check "probe: Permission denied = reachable and key ok" "$(jqt '.ok and .data == {reachable:true, hostkey_ok:true}')"
[[ "$(cat "$STUB_STATE/ssh-argv")" == *"-o BatchMode=yes"* && "$(cat "$STUB_STATE/ssh-argv")" == *"-o IdentitiesOnly=yes"* && "$(cat "$STUB_STATE/ssh-argv")" == *"-o StrictHostKeyChecking=yes"* && "$(cat "$STUB_STATE/ssh-argv")" == *"-p 2222 clauderc-probe@192.0.2.20 true" ]]; check "probe: batch, pinned host key, no agent, dummy user" $?
[[ "$(cat "$STUB_STATE/ssh-known-hosts")" == "[192.0.2.20]:2222 ssh-ed25519 $KB" ]]; check "probe: known_hosts holds exactly the pinned key" $?
[[ "$(cat "$STUB_STATE/ssh-argv")" != *"-i $HOME/.ssh"* && "$(cat "$STUB_STATE/ssh-argv")" == *"-i /"*"/none "* ]]; check "probe: an explicit missing identity (default keys off)" $?
touch "$STUB_STATE/ssh-wrongkey"
api "copy-probe" "$(probe_in 192.0.2.20 22 ssh-ed25519 "$KB")"
check "probe: a wrong host key is reachable but not ok" "$(jqt '.ok and .data == {reachable:true, hostkey_ok:false}')"
rm -f "$STUB_STATE/ssh-wrongkey"; touch "$STUB_STATE/ssh-down"
api "copy-probe" "$(probe_in 192.0.2.20 22 ssh-ed25519 "$KB")"
check "probe: a dead address is unreachable" "$(jqt '.ok and .data == {reachable:false, hostkey_ok:false}')"
rm -f "$STUB_STATE/ssh-down"
for bad in "bad host|22|ssh-ed25519|$KB" "h.example.com|0|ssh-ed25519|$KB" "h.example.com|22|ssh-dss|$KB" "h.example.com|22|ssh-ed25519|AAAA" "-oProxyCommand=x|22|ssh-ed25519|$KB"; do
  IFS='|' read -r h p ty bl <<<"$bad"
  api "copy-probe" "$(probe_in "$h" "$p" "$ty" "$bl")"; check "probe refuses '${bad:0:30}'" "$(jqt '.ok==false and .error.code=="invalid_name"')"
done

echo "copy: list"
# A: a git project with a tracked, an untracked, an ignored and a junk file
rm -rf "$HOME/projects/demo"; mkdir -p "$HOME/projects/demo"
(cd "$HOME/projects/demo" && git init -q && printf 'tracked\n' >tracked.txt && printf '.env.local\nnode_modules/\n' >.gitignore &&
  git add . && git commit -qm one && printf 'notes A\n' >notes.txt && printf 'SECRET=1\n' >.env.local && mkdir -p node_modules/x sub && echo j >node_modules/x/j.js && echo s >sub/deep.txt && echo u >"sub/my file é.txt")
touch -d '2026-01-02 10:00' "$HOME/projects/demo/notes.txt"
api "copy-list project demo"
check "list project (git): untracked and ignored files only, junk excluded" "$(jqt '.ok and .data.exists==true and .data.truncated==false and ([.data.entries[].path] | sort) == [".env.local","notes.txt","sub/deep.txt","sub/my file é.txt"]')"
check "list project: entries have path, size, mtime, mode" "$(jqt '(.data.entries | all((keys | sort) == ["mode","mtime","path","size"])) and (.data.entries[] | select(.path=="notes.txt") | .size==8 and .mtime>0)')"
api "copy-list project nonesuch"
check "list project: a missing folder is an empty list, exists false" "$(jqt '.ok and .data == {entries:[], truncated:false, exists:false}')"
apiB "copy-list project demo"; check "list project on B: exists false" "$(jqt '.ok and .data.exists==false')"
api "copy-list project ..hidden"; check "list project: a bad name is refused" "$(jqt '.ok==false')"
mkdir -p "$HOME/projects/plain/a"; echo x >"$HOME/projects/plain/a/f.txt"; mkdir -p "$HOME/projects/plain/build"; echo y >"$HOME/projects/plain/build/o"
api "copy-list project plain"; check "list project (no git): every file, junk excluded" "$(jqt '[.data.entries[].path] == ["a/f.txt"]')"
ln -sfn "$WORK" "$HOME/projects/linked"
api "copy-list project linked"; check "list project: a project folder that is a symlink out is refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
rm -f "$HOME/projects/linked"
# secrets: A's env, files and the optional ones
mkdir -p "$WORK/a-save"; for d in secret-files keystores apple; do [[ -e "$CA/$d" ]] && mv "$CA/$d" "$WORK/a-save/$d"; done
[[ -e "$CA/env" ]] && cp -p "$CA/env" "$WORK/a-save/env"
printf "export AAA_TOKEN='a1-secret-value'\nexport BBB_KEY='b1-secret-value'\nexport SAME_KEY='s'\nexport PATH='/evil'\nexport ANTHROPIC_BASE_URL='x'\nexport HTTPS_PROXY='x'\nexport NODE_OPTIONS='x'\nexport GIT_CONFIG_COUNT='x'\nexport SUDO_ASKPASS='x'\nexport PYTHONPATH='x'\nexport JAVA_TOOL_OPTIONS='x'\nexport GOOGLE_APPLICATION_CREDENTIALS='x'\nexport FOO_API_KEY='foo1'\n" >"$CA/env"; chmod 600 "$CA/env"
mkdir -p "$CA/secret-files" "$CA/keystores" "$CA/apple"; echo 'file-secret-content' >"$CA/secret-files/X_FILE"; echo ks >"$CA/keystores/up.jks"; echo p8 >"$CA/apple/AuthKey.p8"
api "copy-list secrets"
check "list secrets: env names, secret files, optional keystore and apple key" "$(jqt '.ok and ([.data.entries[] | select(.optional != true) | .path] | sort) == ["env/AAA_TOKEN","env/ANTHROPIC_BASE_URL","env/BBB_KEY","env/FOO_API_KEY","env/GIT_CONFIG_COUNT","env/GOOGLE_APPLICATION_CREDENTIALS","env/HTTPS_PROXY","env/JAVA_TOOL_OPTIONS","env/NODE_OPTIONS","env/PATH","env/PYTHONPATH","env/SAME_KEY","env/SUDO_ASKPASS","secret-files/X_FILE"] and ([.data.entries[] | select(.optional == true) | .path] | sort) == ["apple/AuthKey.p8","keystores/up.jks"]')"
[[ "$OUT" != *a1-secret-value* && "$OUT" != *file-secret-content* && "$OUT" != *b1-secret-value* ]]; check "list secrets: never a value" $?
# bundle list: A has a repo with no remote
rm -rf "$HOME/projects/demo2"; mkdir -p "$HOME/projects/demo2"
(cd "$HOME/projects/demo2" && git init -q -b main && echo 1 >f && git add f && git commit -qm c1 && git branch base && echo 2 >f && git commit -qam c2 && git checkout -qb feat && echo 3 >f && git commit -qam c3 && git checkout -q main)
api "copy-list bundle demo2"
check "list bundle (source): the local branches, with commit counts and shas" "$(jqt '.ok and ([.data.entries[].path] | sort) == ["base","feat","main"] and (.data.entries[] | select(.path=="main") | .size==2 and (.mode | test("^[0-9a-f]{40}$")))')"
SHA1="$(git -C "$HOME/projects/demo2" rev-parse base)"; SHAMAIN="$(git -C "$HOME/projects/demo2" rev-parse main)"
# B has only the first commit (a repository of its own, fetched from A's branch base)
git init -q -b main "$HB/projects/demo2" && git -C "$HB/projects/demo2" fetch -q "$HOME/projects/demo2" base && git -C "$HB/projects/demo2" update-ref refs/heads/main FETCH_HEAD && git -C "$HB/projects/demo2" reset -q --hard main
apiB "copy-list bundle demo2" "$(printf 'main %s\nbase %s' "$SHAMAIN" "$SHA1")"
check "list bundle (target, with name sha lines): only the commits it already has" "$(jqt '.ok and ([.data.entries[].path]) == ["base"]')"

echo "copy: send and apply a project (missing on B = the whole folder)"
copy_flow project demo "." new-only ""; echo "  (flow rc=$?)" >/dev/null
check "copy flow: send then apply reach done" "$(jqt '.data.phase=="done"')"
check "result: copied the files, no refusals" "$(jqt '(.data.result.copied | index("tracked.txt")) != null and (.data.result.copied | index(".git/HEAD")) != null and (.data.result.copied | index("notes.txt")) != null and .data.result.refused == [] and .data.result.key_removed==true')"
[[ "$(cat "$HB/projects/demo/notes.txt")" == "notes A" && "$(cat "$HB/projects/demo/tracked.txt")" == tracked && "$(cat "$HB/projects/demo/sub/my file é.txt")" == u && -d "$HB/projects/demo/.git" && ! -e "$HB/projects/demo/node_modules" ]]; check "B has the project with .git, without junk" $?
git -C "$HB/projects/demo" log --oneline | grep -q one; check "B's repo has the history" $?
[[ "$(stat -c %Y "$HB/projects/demo/notes.txt")" == "$(stat -c %Y "$HOME/projects/demo/notes.txt")" ]]; check "mtimes are kept" $?
[[ ! -e "$CA/copy/key" && ! -e "$CA/copy/key.pub" && ! -e "$CA/copy/known_hosts" && ! -e "$CA/copy/chosen" && -z "$(ls -d "$CA"/copy/send.* 2>/dev/null)" ]]; check "A: the private key, known_hosts and temp tarball are gone after a good send" $?
[[ "$(cat "$STUB_STATE/ssh-known-hosts")" == "[192.0.2.20]:2222 ssh-ed25519 $KB" ]]; check "send: pinned host key in known_hosts" $?
[[ "$(cat "$STUB_STATE/ssh-argv")" == *"-o BatchMode=yes"* && "$(cat "$STUB_STATE/ssh-argv")" == *"-o StrictHostKeyChecking=yes"* && "$(cat "$STUB_STATE/ssh-argv")" == *"-p 2222 bob@192.0.2.20 receive" ]]; check "send: same ssh options as migrate" $?
[[ -z "$(grep ' clauderc-copy$' "$AKB")" && ! -e "$CB/copy/$CFILE" ]]; check "B: the key line and the copy file are gone after apply" $?
[[ -z "$(ls -d "$CB"/copy/stage.* 2>/dev/null)" ]]; check "B: no staging folder is left" $?
[[ -e "$HOME/projects/demo/tracked.txt" && -e "$HOME/projects/demo/notes.txt" ]]; check "A: nothing deleted" $?

echo "copy: an existing project (untracked files only), policies and backups"
printf 'notes B older\n' >"$HB/projects/demo/notes.txt"; touch -d '2026-01-01 10:00' "$HB/projects/demo/notes.txt"
printf 'SECRET=B\n' >"$HB/projects/demo/.env.local"; touch -d '2026-03-01 10:00' "$HB/projects/demo/.env.local"
touch -d '2026-02-01 10:00' "$HOME/projects/demo/.env.local"
printf 'SECRET=1\n' >"$HOME/projects/demo/.env.local"; touch -d '2026-02-01 10:00' "$HOME/projects/demo/.env.local"
copy_flow project demo "" new-only ""
check "new-only: nothing existing is overwritten" "$(jqt '.data.phase=="done" and (.data.result.copied | index("sub/deep.txt")) == null and ([.data.result.skipped[].path] | index("notes.txt")) != null and ([.data.result.skipped[].path] | index(".env.local")) != null')"
[[ "$(cat "$HB/projects/demo/notes.txt")" == "notes B older" && "$(cat "$HB/projects/demo/.env.local")" == "SECRET=B" ]]; check "new-only: B's files are as they were" $?
[[ -z "$(ls -d "$HB"/backups/pre-copy-* 2>/dev/null)" ]]; check "new-only: nothing to back up" $?
copy_flow project demo "" newer ""
check "newer: A's newer file replaces B's older one; B's newer one stays" "$(jqt '.data.phase=="done" and (.data.result.copied | index("notes.txt")) != null and ([.data.result.skipped[] | select(.path==".env.local") | .reason] == ["exists"])')"
[[ "$(cat "$HB/projects/demo/notes.txt")" == "notes A" && "$(cat "$HB/projects/demo/.env.local")" == "SECRET=B" ]]; check "newer: contents" $?
BK="$(ls -d "$HB"/backups/pre-copy-* | head -n 1)"
[[ "$(cat "$BK/notes.txt")" == "notes B older" && "$(stat -c %a "$BK")" == 700 ]]; check "B's version was kept in ~/backups/pre-copy-<time>/ (folder 700)" $?
copy_flow project demo "" newer ".env.local"
check "newer + a named path: B's newer file is overwritten when named" "$(jqt '.data.phase=="done" and (.data.result.copied | index(".env.local")) != null')"
[[ "$(cat "$HB/projects/demo/.env.local")" == "SECRET=1" && "$(cat "$(ls -d "$HB"/backups/pre-copy-* | tail -n 1)/.env.local")" == "SECRET=B" ]]; check "...and backed up first" $?
[[ -d "$HB/projects/demo/.git" && "$(git -C "$HB/projects/demo" log --oneline | wc -l)" == 1 ]]; check "an existing project's .git is never touched" $?
printf 'notes B3\n' >"$HB/projects/demo/notes.txt"; touch -d '2026-01-02 10:00' "$HB/projects/demo/notes.txt"
copy_flow project demo "notes.txt" newer ""
check "same mtime but different content: skipped unless named" "$(jqt '.data.phase=="done" and ([.data.result.skipped[] | select(.path=="notes.txt") | .reason] == ["exists"])')"
[[ "$(cat "$HB/projects/demo/notes.txt")" == "notes B3" ]]; check "...B's file kept" $?

echo "copy: refused archives (crafted tar files put straight into B's copy folder)"
mkcopy() { # mkcopy <name> <project> <spec json: [{name,type,target?,data?}]>: a copy file with a matching manifest
  python3 -I - "$CB/copy/$1" "$2" "$3" <<'PY'
import io, json, sys, tarfile
out, proj, spec = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
files = [{"path": m["name"], "size": 1, "mtime": 1, "mode": "644"} for m in spec if m["type"] in ("file", "sym")]
man = json.dumps({"version": 1, "kind": "project", "project": proj, "source": "a", "files": files, "branches": []}).encode()
with tarfile.open(out, "w:gz") as t:
    ti = tarfile.TarInfo(".clauderc-copy.json"); ti.size = len(man); t.addfile(ti, io.BytesIO(man))
    for m in spec:
        ti = tarfile.TarInfo(m["name"])
        if m["type"] == "file":
            d = m.get("data", "x").encode(); ti.size = len(d); t.addfile(ti, io.BytesIO(d))
        elif m["type"] == "sym":
            ti.type = tarfile.SYMTYPE; ti.linkname = m["target"]; t.addfile(ti)
        elif m["type"] == "hard":
            ti.type = tarfile.LNKTYPE; ti.linkname = m["target"]; t.addfile(ti)
        elif m["type"] == "dir":
            ti.type = tarfile.DIRTYPE; t.addfile(ti)
PY
}
bad_apply() { # bad_apply <label> <project> <spec> <jq condition on the final status>
  mkdir -p "$CB/copy"; chmod 700 "$CB/copy"
  mkcopy copy-20260202-000001.tgz "$2" "$3"
  apiB "copy-apply copy-20260202-000001.tgz" "new-only"
  cstat B "$DONE" 100
  check "$1" "$(jqt "$4")"
  rm -f "$CB/copy/copy-20260202-000001.tgz"
}
rm -rf "$WORK/outside"; mkdir -p "$WORK/outside"
bad_apply "tar: a ../ member is refused, nothing written" evil '[{"name":"../escape.txt","type":"file"}]' '.data.phase=="failed" and (.data.error | test("unsafe member"))'
[[ ! -e "$HB/projects/escape.txt" && ! -e "$HB/escape.txt" && ! -e "$HB/projects/evil" ]]; check "...(no file outside, no project folder made)" $?
bad_apply "tar: a ./../ member is refused" evil '[{"name":"a/../../escape.txt","type":"file"}]' '.data.phase=="failed"'
bad_apply "tar: an absolute member is refused" evil '[{"name":"/tmp/copy-abs-test.txt","type":"file"}]' '.data.phase=="failed" and (.data.error | test("unsafe member"))'
[[ ! -e /tmp/copy-abs-test.txt ]]; check "...(nothing written to /tmp)" $?
bad_apply "tar: a file below a symlink is refused" evil "[{\"name\":\"lnk\",\"type\":\"sym\",\"target\":\"$WORK/outside\"},{\"name\":\"lnk/pwned.txt\",\"type\":\"file\"}]" '.data.phase=="failed" and (.data.error | test("below a symlink"))'
[[ -z "$(ls "$WORK/outside")" ]]; check "...(nothing reached the folder the link points to)" $?
bad_apply "tar: a symlink then a file through it with ../ target is refused" evil '[{"name":"d","type":"sym","target":"../../.."},{"name":"d/pwned2.txt","type":"file"}]' '.data.phase=="failed"'
bad_apply "tar: a hardlink member is refused" evil '[{"name":"h1","type":"file"},{"name":"h2","type":"hard","target":"h1"}]' '.data.phase=="failed" and (.data.error | test("plain file"))'
bad_apply "tar: the same name twice is refused" evil '[{"name":"dup","type":"file"},{"name":"dup","type":"sym","target":"/etc"}]' '.data.phase=="failed" and (.data.error | test("twice"))'
python3 -I - "$CB/copy/copy-20260202-000001.tgz" <<'PY'
import io, json, sys, tarfile
man = json.dumps({"version": 1, "kind": "project", "project": "evil", "source": "a", "files": [], "branches": []}).encode()
with tarfile.open(sys.argv[1], "w:gz") as t:
    ti = tarfile.TarInfo(".clauderc-copy.json"); ti.size = len(man); t.addfile(ti, io.BytesIO(man))
    ti = tarfile.TarInfo("unlisted.txt"); ti.size = 1; t.addfile(ti, io.BytesIO(b"x"))
PY
apiB "copy-apply copy-20260202-000001.tgz" "new-only"; cstat B "$DONE" 100
check "tar: a file the manifest doesn't list is refused" "$(jqt '.data.phase=="failed" and (.data.error | test("manifest doesn.t list"))')"
rm -f "$CB/copy/copy-20260202-000001.tgz"; rm -rf "$HB/projects/evil"
bad_apply "tar: a symlink that points outside is listed as refused, never placed" evil '[{"name":"ok.txt","type":"file"},{"name":"out","type":"sym","target":"../../../etc"},{"name":"abs","type":"sym","target":"/etc/passwd"},{"name":"fine","type":"sym","target":"ok.txt"}]' \
  '.data.phase=="done" and ([.data.result.refused[].path] | sort) == ["abs","out"] and (.data.result.copied | sort) == ["fine","ok.txt"]'
[[ ! -e "$HB/projects/evil/out" && ! -L "$HB/projects/evil/out" && ! -L "$HB/projects/evil/abs" && -L "$HB/projects/evil/fine" ]]; check "...only the safe symlink is in place" $?
# a link that is only inside the archive's own tree because of another link: B's real folder d makes it climb out
rm -rf "$HB/projects/evil"; mkdir -p "$HB/projects/evil/d"
bad_apply "tar: a link that climbs out through B's real folder is refused" evil '[{"name":"d","type":"sym","target":"a/b/c/d"},{"name":"esc","type":"sym","target":"d/../../../../.ssh/authorized_keys"}]' \
  '.data.phase=="done" and ([.data.result.refused[].path] | index("esc")) != null'
[[ ! -L "$HB/projects/evil/esc" ]]; check "...(no such link was placed)" $?
rm -rf "$HB/projects/evil"
# a link already in B's tree: a file may not be written through it
rm -rf "$HB/projects/evil"; mkdir -p "$HB/projects/evil"; ln -s "$WORK/outside" "$HB/projects/evil/viaB"
bad_apply "a symlink already on B in the way: the file is refused, not written through it" evil '[{"name":"viaB/x.txt","type":"file"},{"name":"y.txt","type":"file"}]' \
  '.data.phase=="done" and ([.data.result.refused[].path] == ["viaB/x.txt"]) and (.data.result.copied == ["y.txt"])'
[[ -z "$(ls "$WORK/outside")" ]]; check "...(nothing in the folder the link points to)" $?
rm -rf "$HB/projects/evil"
mkdir -p "$CB/copy"; echo notatar >"$CB/copy/copy-20260202-000003.tgz"
apiB "copy-apply copy-20260202-000003.tgz" "new-only"; cstat B "$DONE" 100
check "a file that isn't an archive fails cleanly and stays for a retry" "$(jqt '.data.phase=="failed"')"
[[ -e "$CB/copy/copy-20260202-000003.tgz" && -z "$(ls -d "$CB"/copy/stage.* 2>/dev/null)" ]]; check "...the copy file is kept, the staging folder is gone" $?
apiB "copy-apply copy-20260202-000009.tgz" "new-only"; check "copy-apply: a file that isn't there" "$(jqt '.ok==false and .error.code=="invalid_name"')"
apiB "copy-apply copy-20260202-000003.tgz" "overwrite-all"; check "copy-apply: an unknown policy" "$(jqt '.ok==false and .error.code=="invalid_name"')"
apiB "copy-apply copy-20260202-000003.tgz" "$(printf 'new-only\n../x')"; check "copy-apply: an unsafe overwrite path" "$(jqt '.ok==false and .error.code=="invalid_name"')"
rm -f "$CB/copy/"*

echo "copy: secrets (env merged by name, files 600/700, optional ones separate)"
printf "export BBB_KEY='different-on-B'\nexport SAME_KEY='s'\n" >"$CB/env"; chmod 600 "$CB/env"
copy_flow secrets - "" new-only ""
check "secrets: done; AAA_TOKEN added, BBB_KEY a conflict, PATH refused" "$(jqt '.data.phase=="done" and (.data.result.env_added | sort) == ["AAA_TOKEN","FOO_API_KEY"] and .data.result.env_conflicts == ["BBB_KEY"] and ([.data.result.refused[].path] | sort) == ["env/ANTHROPIC_BASE_URL","env/GIT_CONFIG_COUNT","env/GOOGLE_APPLICATION_CREDENTIALS","env/HTTPS_PROXY","env/JAVA_TOOL_OPTIONS","env/NODE_OPTIONS","env/PATH","env/PYTHONPATH","env/SUDO_ASKPASS"] and (.data.result.copied == ["secret-files/X_FILE"])')"
[[ "$(grep -c "^export AAA_TOKEN='a1-secret-value'$" "$CB/env")" == 1 && "$(grep -c "^export BBB_KEY='different-on-B'$" "$CB/env")" == 1 && "$(grep -c '^export SAME_KEY' "$CB/env")" == 1 && -z "$(grep -E '^export (PATH|ANTHROPIC_BASE_URL|HTTPS_PROXY|NODE_OPTIONS|GIT_CONFIG_COUNT|SUDO_ASKPASS|PYTHONPATH|JAVA_TOOL_OPTIONS|GOOGLE_APPLICATION_CREDENTIALS)=' "$CB/env")" && "$(grep -c "^export FOO_API_KEY='foo1'$" "$CB/env")" == 1 ]]; check "env: a missing name is added, an existing value is never changed, behaviour-changing names are never written" $?
grep -qx FOO_API_KEY "$CB/custom-names"; check "env: a copied custom name is listed in custom-names" $?
[[ "$(stat -c %a "$CB/env")" == 600 && "$(stat -c %a "$CB/secret-files")" == 700 && "$(stat -c %a "$CB/secret-files/X_FILE")" == 600 && "$(cat "$CB/secret-files/X_FILE")" == file-secret-content ]]; check "modes: env 600, secret-files 700, the file 600" $?
[[ ! -e "$CB/keystores/up.jks" && ! -e "$CB/apple/AuthKey.p8" ]]; check "the optional keystore and Apple key are not copied unless ticked" $?
jq -e '.env.AAA_TOKEN == "a1-secret-value" and .env.BBB_KEY == "different-on-B"' "$HB/.claude/settings.json" >/dev/null 2>&1; check "ensure_env_hook ran: Claude's settings have the new name" $?
[[ -e "$(ls -d "$HB"/backups/pre-copy-* | tail -n 1)/env" ]]; check "B's env file was backed up before the merge" $?
grep -rq "a1-secret-value" "$STUB_STATE/ssh-argv" "$CA/../claude-launcher/copy" "$HOME/.local/state/claude-launcher/api.log" "$HB/.local/state/claude-launcher/api.log" 2>/dev/null; [[ $? -ne 0 ]]; check "no secret value in argv, the api logs or a leftover file" $?
copy_flow secrets - "keystores/up.jks
apple/AuthKey.p8" new-only ""
check "ticked optional files are copied" "$(jqt '.data.phase=="done" and (.data.result.copied | sort) == ["apple/AuthKey.p8","keystores/up.jks"]')"
[[ "$(stat -c %a "$CB/keystores/up.jks")" == 600 && "$(stat -c %a "$CB/keystores")" == 700 && "$(stat -c %a "$CB/apple")" == 700 ]]; check "keystore 600 in a 700 folder" $?
api "copy-send secrets" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
config"
check "send: a path outside the secrets kinds is refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "copy-send secrets" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
secret-files/../../x"
check "send: a ../ path is refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "copy-send secrets" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
migrate/key"
check "send: migrate/ is never copyable" "$(jqt '.ok==false and .error.code=="invalid_name"')"
api "copy-send secrets" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
copy/key"
check "send: copy/ is never copyable" "$(jqt '.ok==false and .error.code=="invalid_name"')"
rm -rf "$CA/secret-files" "$CA/keystores" "$CA/apple" "$CA/env"; for d in secret-files keystores apple env; do [[ -e "$WORK/a-save/$d" ]] && cp -a "$WORK/a-save/$d" "$CA/$d"; done

echo "copy: bundle (B's local branches never move)"
api "copy-send bundle demo2" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")"
check "send before keygen: not_ready" "$(jqt '.ok==false and .error.code=="not_ready"')"
MAINB="$(git -C "$HB/projects/demo2" rev-parse main)"
copy_flow bundle demo2 "" new-only ""
check "bundle: done, every branch fetched into from-<source>" "$(jqt '.data.phase=="done" and (.data.result.fetched | sort) == ["base","feat","main"]')"
[[ "$(git -C "$HB/projects/demo2" rev-parse main)" == "$MAINB" && "$MAINB" == "$SHA1" ]]; check "B's local main did not move" $?
[[ "$(git -C "$HB/projects/demo2" rev-parse "refs/remotes/from-$HOST_SRC/main")" == "$SHAMAIN" && "$(git -C "$HB/projects/demo2" rev-parse "refs/remotes/from-$HOST_SRC/feat")" == "$(git -C "$HOME/projects/demo2" rev-parse feat)" ]]; check "the branches are in refs/remotes/from-<source>/" $?
copy_flow bundle demo2 "feat" new-only ""
check "bundle with a chosen branch: only that one" "$(jqt '.data.result.fetched == ["feat"]')"
rm -rf "$HB/projects/demo2"
copy_flow bundle demo2 "main" new-only ""
check "bundle into a missing repository: made, branch checked out" "$(jqt '.data.phase=="done" and .data.result.fetched == ["main"]')"
[[ "$(git -C "$HB/projects/demo2" rev-parse HEAD)" == "$SHAMAIN" && "$(git -C "$HB/projects/demo2" rev-parse --abbrev-ref HEAD)" == main ]]; check "...with the commits" $?
api "copy-send bundle demo2" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
bad;branch"
check "send bundle: a bad branch name is refused" "$(jqt '.ok==false and .error.code=="invalid_name"')"

echo "copy: failures, key cleanup and busy"
PUBF="$(cpub)"
apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$PUBF" 203.0.113.9 30)"
touch "$STUB_STATE/ssh-fail"
api "copy-send project demo" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
."
check "send starts" "$(jqt '.ok and .data.started')"
cstat A "$DONE" 100; check "a refused host key ends in failed" "$(jqt '.data.phase=="failed" and (.data.error | contains("Host key verification failed"))')"
[[ ! -e "$CA/copy/key" && ! -e "$CA/copy/known_hosts" && -z "$(ls -d "$CA"/copy/send.* 2>/dev/null)" ]]; check "A: the private key, known_hosts and the temp tarball are gone after a FAILED send too" $?
rm -f "$STUB_STATE/ssh-fail"
apiB "copy-cancel"
# an expired key: the stub plays sshd, which refuses it
PUBE="$(cpub)"
apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$PUBE" 203.0.113.9 30)"
sed -i 's/expiry-time="[0-9]*Z"/expiry-time="200001010000Z"/' "$AKB"
api "copy-send project demo" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
."
cstat A "$DONE" 100; check "an expired key line is not honoured (sshd's expiry-time)" "$(jqt '.data.phase=="failed" and (.data.error | contains("Permission denied"))')"
apiB "copy-cancel"
# wrong source address
PUBW="$(cpub)"
apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$PUBW" 203.0.113.77 30)"
api "copy-send project demo" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
."
cstat A "$DONE" 100; check "from= pins the source address" "$(jqt '.data.phase=="failed"')"
apiB "copy-cancel"
# busy
PUBB="$(cpub)"
apiB "copy-authorize" "$(printf '%s\n%s\n%s' "$PUBB" 203.0.113.9 30)"
echo 3 >"$STUB_STATE/ssh-sleep"
api "copy-send project demo" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
."
api "copy-send project demo" "$(send_in 192.0.2.20 2222 bob ssh-ed25519 "$KB")
."
check "a second send while one runs is busy" "$(jqt '.ok==false and .error.code=="busy"')"
api "copy-keygen"; check "copy-keygen while a send runs is busy" "$(jqt '.ok==false and .error.code=="busy"')"
api "copy-status"; check "copy-status while running: contract fields" "$(jqt '.ok and .data.job=="send" and (.data.phase=="pack" or .data.phase=="transfer") and (.data | keys) == ["bytes","error","file","job","message","pct","phase","started","updated"]')"
cstat A "$DONE" 100; check "...and it finishes" "$(jqt '.data.phase=="done"')"
rm -f "$STUB_STATE/ssh-sleep"
api "migrate-status"; check "the copy job is invisible to migrate-status" "$(jqt '.data.phase != "pack" and .data.phase != "apply"')"
apiB "copy-cancel"
CF2="$(ls "$CB/copy" 2>/dev/null)"
[[ -z "$CF2" ]]; check "copy-cancel removed the received copy file and all leftovers" $?
apiB "copy-status"; check "copy-status on B after cancel still answers" "$(jqt '.ok')"

echo "copy: migrate is unchanged next to copy"
[[ "$(grep -c ' clauderc-migrate$' "$AKB")" == 1 ]]; check "B still has exactly the migrate line" $?
api "migrate-keygen"; check "migrate-keygen still works with the shared helpers" "$(jqt '.ok and (.data.public_key | test(" clauderc-migrate$"))')"
sed -i '/^ALLOW_RUN=1$/d' "$HOME/.config/claude-launcher/config"
rm -f "$HOME/.local/bin/ssh" "$STUB_STATE/client-ip"

files_tests
restart_all_tests

echo "team MCP server"
OUT="$(python3 "$HERE/test-team.py" 2>&1)"; check "clauderc-team MCP self-check" $?

echo
echo "$pass passed, $failn failed"
((failn == 0))
