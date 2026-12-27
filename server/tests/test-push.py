#!/usr/bin/env python3
"""Self-check for claude-push against a local fake Google (token + FCM endpoints)."""
import http.server, json, os, subprocess, sys, tempfile, threading, time

HERE = os.path.dirname(os.path.abspath(__file__))
PUSH = os.path.join(os.path.dirname(HERE), "claude-push")
sent = []
created = []
gate = threading.Event(); gate.set()   # cleared = Google hangs
fail = [0]   # how many sends to refuse
tokens_file = None


class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.endswith("/androidApps"):
            out = {"apps": [{"appId": "1:2:android:3", "packageName": "life.mygig.clauderc"}] if created else []}
        else:
            gs = {"project_info": {"project_number": "2"}, "client": [{"client_info": {"mobilesdk_app_id": "1:2:android:3"}, "api_key": [{"current_key": "AIzaK"}]}]}
            import base64
            out = {"configFileContents": base64.b64encode(json.dumps(gs).encode()).decode()}
        self.send_response(200); self.end_headers(); self.wfile.write(json.dumps(out).encode())

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path.endswith("/androidApps"):
            created.append(json.loads(body)["packageName"])
            out = b"{}"
        elif self.path == "/token":
            assert b"assertion=" in body
            out = json.dumps({"access_token": "tok"}).encode()
        else:
            assert self.headers["Authorization"] == "Bearer tok"
            gate.wait(60)
            if fail[0]:
                fail[0] -= 1
                self.send_response(503); self.end_headers(); return
            m = json.loads(body)["message"]
            if m["token"] == "dead":
                self.send_response(404); self.end_headers()
                self.wfile.write(b'{"error":{"status":"NOT_FOUND","details":[{"errorCode":"UNREGISTERED"}]}}'); return
            if m["token"] == "wrong-project":
                self.send_response(404); self.end_headers()
                self.wfile.write(b'{"error":{"status":"NOT_FOUND","message":"project not found"}}'); return
            if m["token"] == "append-trigger":
                with open(tokens_file, "a") as f:
                    f.write("added-during-send\n")
            sent.append(m)
            out = b"{}"
        self.send_response(200); self.end_headers(); self.wfile.write(out)

    def log_message(self, *a):
        pass


srv = http.server.HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
base = "http://127.0.0.1:%d" % srv.server_port

home = tempfile.mkdtemp()
cfg = os.path.join(home, "claude-launcher")
os.makedirs(os.path.join(cfg, "push-done"))
tokens_file = os.path.join(cfg, "push-tokens")
pem = os.path.join(home, "k.pem")
subprocess.run(["openssl", "genrsa", "-out", pem, "2048"], check=True, capture_output=True)
json.dump({"project_id": "p1"}, open(os.path.join(cfg, "push.json"), "w"))
json.dump({"project_id": "p1", "client_email": "a@b.c", "private_key": open(pem).read()}, open(os.path.join(cfg, "fcm-key.json"), "w"))
open(tokens_file, "w").write("dead\nphone1\n")
fake = os.path.join(home, "bin"); os.makedirs(fake)
open(os.path.join(fake, "tmux"), "w").write("#!/bin/sh\necho demo\n"); os.chmod(os.path.join(fake, "tmux"), 0o755)
env = dict(os.environ, CLAUDE_PUSH_DEBUG="1", XDG_CONFIG_HOME=home, TMUX_PANE="%1", PATH=fake + ":" + os.environ["PATH"],
           CLAUDE_PUSH_TOKEN_URL=base + "/token", CLAUDE_PUSH_SEND_URL=base + "/{}/send", CLAUDE_PUSH_FIREBASE_URL=base)


def run(*args, ev=None):
    del sent[:]
    r = subprocess.run([sys.executable, PUSH, *args], input=json.dumps(ev or {}), capture_output=True, text=True, env=env)
    assert r.returncode == 0, r.stderr
    return r.stdout


os.remove(os.path.join(cfg, "push.json"))
ids = json.loads(run("--setup"))
assert ids == {"project_id": "p1", "app_id": "1:2:android:3", "api_key": "AIzaK", "sender_id": "2"}, ids
assert created == ["life.mygig.clauderc"] and json.load(open(os.path.join(cfg, "push.json"))) == ids, "app registered, ids saved"
open(os.path.join(cfg, "push-project"), "w").write("other-proj\n")
assert json.loads(run("--setup"))["project_id"] == "other-proj", "push-project overrides the key's project"
os.remove(os.path.join(cfg, "push-project"))
json.dump({"project_id": "p1"}, open(os.path.join(cfg, "push.json"), "w"))
assert json.loads(run("--test"))["sent"] == 1
assert open(tokens_file).read() == "phone1\n", "dead token dropped"
# A non-registration 404 must leave every token untouched.
open(tokens_file, "w").write("phone1\nwrong-project\n")
assert json.loads(run("--test"))["sent"] == 1
assert open(tokens_file).read() == "phone1\nwrong-project\n", "unrelated 404 preserves tokens"
# A token registered during sends must survive dead-token cleanup.
open(tokens_file, "w").write("dead\nappend-trigger\n")
assert json.loads(run("--test"))["sent"] == 1
assert open(tokens_file).read() == "append-trigger\nadded-during-send\n", "new registration survives cleanup"
open(tokens_file, "w").write("phone1\n")
run(ev={"hook_event_name": "Notification", "notification_type": "permission_prompt"})
n = sent[0]["data"]
assert len(sent) == 1 and n["channel"] == "alerts" and "demo" in n["title"] and "awaiting a response" in n["body"], sent
run(ev={"hook_event_name": "Notification", "notification_type": "idle_prompt"})
assert not sent, "idle prompt stays quiet"
run(ev={"hook_event_name": "Stop"})
assert not sent, "finished is off by default"
open(os.path.join(cfg, "push-done", "demo"), "w").close()
run(ev={"hook_event_name": "Stop"})
assert sent and sent[0]["data"]["channel"] == "finished" and sent[0]["data"]["session"] == "demo", sent
run("--alert", "qchat", "question")
assert len(sent) == 1 and sent[0]["data"]["channel"] == "alerts" and sent[0]["data"]["session"] == "qchat" and sent[0]["data"]["kind"] == "question" and "qchat" in sent[0]["data"]["title"], sent
for k in ("needs_you", "error"):
    run("--alert", "qchat", k)
    assert len(sent) == 1 and sent[0]["data"]["kind"] == k, sent
run("--alert", "qchat", "bogus"); assert not sent, "unknown kind: silent"
run("--alert", "../x", "error"); assert not sent, "bad session name: silent"
# Categories: push-off/<cat> switches one off; a missing file = on. Notify-once beats the "done" switch, once.
off = os.path.join(cfg, "push-off"); os.makedirs(off)
open(os.path.join(off, "done"), "w").close()
run(ev={"hook_event_name": "Stop"}); assert not sent, "done category off: no finished push"
run(ev={"hook_event_name": "Notification", "notification_type": "permission_prompt"}); assert len(sent) == 1, "action still on"
os.makedirs(os.path.join(cfg, "push-once"))
open(os.path.join(cfg, "push-once", "demo"), "w").close()
run(ev={"hook_event_name": "Stop"})
assert len(sent) == 1 and sent[0]["data"]["kind"] == "done", "notify-once sends with the category off"
assert not os.path.exists(os.path.join(cfg, "push-once", "demo")), "marker removed"
run(ev={"hook_event_name": "Stop"}); assert not sent, "only once"
os.remove(os.path.join(cfg, "push-done", "demo"))
os.remove(os.path.join(off, "done"))
open(os.path.join(cfg, "push-once", "demo"), "w").close()
run(ev={"hook_event_name": "Stop"}); assert len(sent) == 1, "notify-once works without the per-session switch"
open(os.path.join(off, "action"), "w").close()
run(ev={"hook_event_name": "Notification", "notification_type": "permission_prompt"}); assert not sent, "action off: silent"
run("--alert", "qchat", "question"); assert not sent, "action off: queue alert silent too"
assert json.loads(run("--test"))["sent"] == 1, "test push ignores categories"
os.remove(os.path.join(off, "action"))
# Morning briefing: title and body come on stdin.
assert json.loads(run("--briefing", ev={"title": "Morning briefing", "body": "2 tasks done"})) == {"sent": 1}
assert sent[0]["data"] == {"title": "Morning briefing", "body": "2 tasks done", "channel": "finished", "session": "", "kind": "briefing"}, sent

# Live progress: hooks return at once and print nothing; a detached copy sends.
pdir = os.path.join(cfg, "push-progress"); on = os.path.join(pdir, "on"); pstate = os.path.join(pdir, "demo.json")
PROMPT = {"hook_event_name": "UserPromptSubmit", "prompt": "SECRETWORD"}
STOP = {"hook_event_name": "Stop"}
FIELDS = {"kind", "state", "session", "done", "total", "started", "seq"}


def todos(done, total, **more):
    items = [{"content": "SECRETWORD", "activeForm": "SECRETWORD", "status": "completed" if i < done else "pending"} for i in range(total)]
    return dict({"hook_event_name": "PostToolUse", "tool_name": "TodoWrite", "tool_input": {"todos": items}}, **more)


def hook(ev):
    """Run a hook without clearing `sent`: no output, back at once whatever Google does."""
    t = time.time()
    r = subprocess.run([sys.executable, PUSH], input=json.dumps(ev), capture_output=True, text=True, env=env)
    assert (r.returncode, r.stdout, r.stderr) == (0, "", ""), r
    assert time.time() - t < 8, "the hook waited for the send"   # with the gate shut a send takes 10 s (its timeout)


def states():
    return [m["data"]["state"] for m in sent]


def wait_states(want):
    end = time.time() + 40
    while states() != want and time.time() < end:
        time.sleep(0.05)
    assert states() == want, (want, sent)


def settle():
    """Wait until no detached sender is left (they hold no pipe of ours, so look for the process)."""
    end = time.time() + 30
    while subprocess.run(["pgrep", "-f", PUSH + " --progress"], capture_output=True).returncode == 0 and time.time() < end:
        time.sleep(0.05)


def edit(**kv):
    s = json.load(open(pstate)); s.update(kv); json.dump(s, open(pstate, "w"))


del sent[:]
hook(PROMPT); hook(todos(1, 3)); hook(STOP); settle()
assert not sent and not os.path.exists(pstate), "off: nothing sent or kept"
os.makedirs(pdir, exist_ok=True); open(on, "w").close()
hook(todos(1, 3)); hook(STOP); settle(); assert not sent, "no start seen: no update, no end"
hook(PROMPT); wait_states(["start"])
hook(todos(1, 3)); wait_states(["start", "update"]); settle(); edit(last=int(time.time()))
hook(todos(2, 3)); hook({"hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_input": {}}); hook(todos(9, 9, agent_id="a1")); settle()
assert states() == ["start", "update"], "one update per 20 s, TodoWrite of the main chat only"
edit(last=int(time.time()) - 21)
hook(todos(2, 4)); wait_states(["start", "update", "update"]); settle(); edit(last=int(time.time()))
hook(todos(4, 4)); hook(STOP); wait_states(["start", "update", "update", "end"])
d = [m["data"] for m in sent]
assert all(set(x) == FIELDS and x["kind"] == "progress" and x["session"] == "demo" and all(isinstance(v, str) for v in x.values()) for x in d), d
assert [(x["done"], x["total"]) for x in d] == [("0", "0"), ("1", "3"), ("2", "4"), ("4", "4")], "the end carries the newest counts"
assert len({x["started"] for x in d}) == 1 and [int(x["seq"]) for x in d] == sorted({int(x["seq"]) for x in d}), "ordered by seq"
assert [m["android"]["priority"] for m in sent] == ["HIGH", "NORMAL", "NORMAL", "HIGH"], sent
assert "SECRETWORD" not in json.dumps(sent) + open(pstate).read(), "counts only, never text"
settle(); hook(STOP); settle(); assert len(sent) == 4, "one end per start"
# Google is slow: the hooks still return at once, a turn that ends meanwhile gets nothing after its end.
del sent[:]
hook(PROMPT); wait_states(["start"]); settle(); edit(last=0); gate.clear()
hook(todos(1, 2)); hook(STOP); gate.set(); settle()
assert states() in (["start", "end"], ["start", "update", "end"]), sent
del sent[:]; gate.clear()
hook(PROMPT); hook(STOP); gate.set(); settle()
assert states() in ([], ["start", "end"]), "never a start without an end"
# A new prompt before the old turn's end went out: the newer `started` wins.
del sent[:]
hook(PROMPT); wait_states(["start"]); hook(PROMPT); wait_states(["start", "start"])
assert int(sent[1]["data"]["started"]) > int(sent[0]["data"]["started"]), sent
# Switched off in mid-turn: the end still goes out, then nothing more. The finished switch is off all along.
os.remove(on); hook(todos(1, 1)); hook(STOP); wait_states(["start", "start", "end"])
settle(); hook(PROMPT); hook(STOP); settle(); assert len(sent) == 3, "off again"
# The end is tried again when Google fails.
open(on, "w").close(); del sent[:]
hook(PROMPT); wait_states(["start"]); fail[0] = 1
hook(STOP); wait_states(["start", "end"]); settle(); assert fail[0] == 0
assert json.load(open(pstate))["open"] is False
os.remove(on)
env.pop("TMUX_PANE")
run(ev={"hook_event_name": "Notification"})
assert not sent, "outside tmux: silent"
env["TMUX_PANE"] = "%1"; env.pop("CLAUDE_PUSH_DEBUG")
os.remove(os.path.join(cfg, "fcm-key.json"))
assert run(ev={"hook_event_name": "Notification"}) == "", "broken config never fails the hook"
print("ok")
