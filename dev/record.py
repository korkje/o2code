#!/usr/bin/env python3
"""Records Tests/T3KitTests/Fixtures from the dev server after dev/seed.sh. Machine paths are removed."""
import json, os, pathlib, subprocess, threading, time, uuid

root = pathlib.Path(__file__).resolve().parent.parent
probe, out = str(root / ".build/debug/o2probe"), root / "Tests/T3KitTests/Fixtures"

def record(method, payload, seconds, name):
    text = subprocess.run([probe, "stream", method, json.dumps(payload), str(seconds)], capture_output=True, text=True, cwd=root).stdout
    text = text.replace(f"{root}/.dev/sandbox", "/work").replace(str(pathlib.Path.home()), "/home")
    (out / name).write_text(text)
    return [json.loads(line) for line in text.splitlines()]

shell = record("orchestration.subscribeShell", {"requestCompletionMarker": True}, 1, "shell.jsonl")
ids = {thread["title"]: thread["id"] for thread in shell[0]["snapshot"]["threads"]}
options = {"requestCompletionMarker": True, "acceptBoundedSnapshot": True, "acceptTextDeltas": True}
for title, name in {
    "Rate limit the public search endpoint": "approval.jsonl",
    "Decide how conflicts resolve": "question.jsonl",
    "Sync offline edits on reconnect": "finished.jsonl",
}.items():
    record("orchestration.subscribeThread", {**options, "threadId": ids[title]}, 1, name)

guide = ids["Rewrite the quickstart guide"]
def send():
    time.sleep(1)
    command = {"type": "message.dispatch", "commandId": str(uuid.uuid4()), "threadId": guide, "messageId": str(uuid.uuid4()), "createdBy": "user",
               "creationSource": "web", "text": "Shorter please. [long=60] [rate=40]", "attachments": [], "deliveryIntent": "auto", "dispatchMode": {"type": "start_immediately"}}
    subprocess.run([probe, "call", "orchestration.dispatchCommand", json.dumps(command)], cwd=root, stdout=subprocess.DEVNULL)
sender = threading.Thread(target=send); sender.start()
record("orchestration.subscribeThread", {**options, "threadId": guide}, 4, "streaming.jsonl")
sender.join()
