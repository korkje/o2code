#!/usr/bin/env python3
"""Runs O2 Code against another version of T3 Code, beside the version we follow.

  dev/t3-try.py                  T3's latest
  dev/t3-try.py nightly          the latest nightly, or give a version such as 0.1.19
  dev/t3-try.py nightly --accept follows it from now on, when nothing broke

Both servers get the same example threads, each in a folder of its own under .dev. Then every call that
only reads is made to both and the shapes of the answers are compared, and the app goes through its
pages on the new one where nobody sees it. dev/t3-changes.py tells what changed in the calls that write.
"""
import argparse, concurrent.futures, hashlib, importlib.util, json, os, pathlib, re, shutil, signal, subprocess, sys, tarfile, time, urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
RELEASES = "https://github.com/pingdotgg/t3code/releases/download"
spec = importlib.util.spec_from_file_location("changes", ROOT / "dev/t3-changes.py")
changes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(changes)


def install(version):
    """T3's own build of the server, checked against the release's sums."""
    folder = ROOT / ".dev/versions" / version
    if (folder / "t3").exists():
        return folder / "t3"
    archive = f"t3-{version}-darwin-arm64.tar.gz"
    with urllib.request.urlopen(f"{RELEASES}/v{version}/SHA256SUMS", timeout=30) as answer:
        sums = {line.split()[1].lstrip("*"): line.split()[0].lower() for line in answer.read().decode().split("\n") if line.strip()}
    with urllib.request.urlopen(f"{RELEASES}/v{version}/{archive}", timeout=300) as answer:
        data = answer.read()
    if hashlib.sha256(data).hexdigest() != sums.get(archive):
        sys.exit(f"{archive} does not match the release's sum")
    part = folder.with_name(folder.name + ".part")
    shutil.rmtree(part, ignore_errors=True)
    part.mkdir(parents=True)
    (part / archive).write_bytes(data)
    subprocess.run(["tar", "-xzf", archive, "--strip-components=1"], cwd=part, check=True)
    (part / archive).unlink()
    part.rename(folder)
    return folder / "t3"


class Server:
    def __init__(self, version, port):
        self.version, self.port, self.name = version, port, f"try-{version}"
        self.folder = ROOT / ".dev" / self.name
        self.session = self.folder / "session"
        self.fresh = not self.session.exists()
        self.folder.mkdir(parents=True, exist_ok=True)
        self.log = self.folder / "server.log"
        self.process = subprocess.Popen(
            [str(ROOT / "dev/serve.sh"), self.name, str(port)], env={**os.environ, "T3_BIN": str(install(version))},
            stdout=self.log.open("w"), stderr=subprocess.STDOUT, start_new_session=True)

    def start(self):
        for _ in range(240):
            link = re.search(r"Pairing URL: (\S+)", self.log.read_text(errors="replace"))
            if link:
                break
            if self.process.poll() is not None:
                sys.exit(f"T3 {self.version} stopped: {self.log.read_text(errors='replace')[-800:]}")
            time.sleep(0.25)
        else:
            sys.exit(f"T3 {self.version} never offered a pairing link, see {self.log}")
        if self.fresh:
            self.probe("pair", link.group(1))
            seeded = subprocess.run([str(ROOT / "dev/seed.sh"), self.name], capture_output=True, text=True, env={**os.environ, "O2_PROBE": str(PROBE)})
            if seeded.returncode:
                self.session.unlink(missing_ok=True)
                sys.exit(f"Could not fill T3 {self.version}: {seeded.stderr[-800:]}")
            time.sleep(6)
        shell = self.stream("orchestration.subscribeShell", {}, 2)
        projects, threads = {}, {}

        def walk(value):
            if isinstance(value, dict):
                if "workspaceRoot" in value and "id" in value:
                    projects[value.get("title")] = value
                elif "projectId" in value and "title" in value and "id" in value:
                    threads[value["title"]] = value
                for inner in value.values():
                    walk(inner)
            elif isinstance(value, list):
                for inner in value:
                    walk(inner)
        walk(shell)
        self.project, self.thread = projects["harbor"], threads["Sync offline edits on reconnect"]
        return self

    def probe(self, *arguments, timeout=60):
        return subprocess.run([str(PROBE), *arguments], capture_output=True, text=True, timeout=timeout, env={**os.environ, "O2_SESSION": str(self.session)})

    def call(self, method, payload):
        try:
            done = self.probe("call", method, json.dumps(payload), timeout=20)
        except subprocess.TimeoutExpired:
            return None, "no answer in 20 seconds"
        if done.returncode:
            return None, (re.search(r'rejected\((.*)|: (.*)', done.stderr, re.S) or [done.stderr])[0].strip()[:300] or f"exit {done.returncode}"
        return json.loads(done.stdout), None

    def stream(self, method, payload, seconds):
        done = self.probe("stream", method, json.dumps(payload), str(seconds))
        return [json.loads(line) for line in done.stdout.split("\n") if line.strip()]

    def stop(self):
        try:
            os.killpg(self.process.pid, signal.SIGTERM)
            self.process.wait(10)
        except (ProcessLookupError, subprocess.TimeoutExpired):
            pass


def reads(server):
    """Every call that only reads, with what the app sends."""
    root, project, thread = server.project["workspaceRoot"], server.project["id"], server.thread["id"]
    calls = {
        "server.getConfig": {}, "server.getSettings": {}, "server.getHostResources": {}, "server.getProcessDiagnostics": {},
        "server.getTraceDiagnostics": {},
        "server.discoverSourceControl": {},
        "orchestration.getArchivedShellSnapshot": {}, "orchestration.getThreadFamily": {"threadId": thread},
        "orchestration.getThreadProjection": {"threadId": thread, "fields": ["messages", "runs"]},
        "orchestration.searchThreads": {"query": "offline", "limit": 20},
        "orchestration.getTurnDiff": {"threadId": thread, "fromTurnCount": 0, "toTurnCount": 1},
        "projects.listEntries": {"cwd": root}, "projects.searchEntries": {"cwd": root, "query": "add", "limit": 20},
        "projects.searchContents": {"cwd": root, "query": "add", "limit": 20, "caseSensitive": False, "wholeWord": False, "useRegex": False},
        "projects.readFile": {"cwd": root, "relativePath": "README.md"}, "filesystem.getMetadata": {"paths": [root]},
        "review.getDiffPreview": {"cwd": root}, "review.getBranchCommits": {"cwd": root},
        "vcs.listRefs": {"cwd": root, "limit": 20}, "workspace.listFolders": {"projectId": project},
        "workspace.layoutCommands": {"projectId": project}, "tools.list": {}, "tools.agentMcpServers": {}, "mcpGateway.servers": {},
        "issueTrackers.list": {}, "workflows.about": {"subject": thread},
    }
    streams = {
        "orchestration.subscribeShell": {}, "orchestration.subscribeThread": {"threadId": thread}, "subscribeServerConfig": {},
        "subscribeVcsStatus": {"cwd": root}, "subscribeTerminalMetadata": {}, "server.getDatabaseStorage": {}, "server.getStorageCleanupReport": {}, "scheduledTasks.subscribe": {}, "workflows.subscribe": {"changes": True},
    }
    return calls, streams


# Keys that are names of things rather than fields.
IDS = re.compile(r"^[0-9a-f]{8}-|^/|^fake|^\d|:|\s|\.")


def shape(value, path="", found=None):
    """Every field there is, by path, and the kinds of value it had."""
    found = {} if found is None else found
    kind = "null" if value is None else {bool: "bool", int: "number", float: "number", str: "text", list: "list", dict: "object"}[type(value)]
    found.setdefault(path, set()).add(kind)
    if isinstance(value, dict):
        tag = value.get("_tag") or value.get("type") or value.get("kind")
        here = f"{path}<{tag}>" if isinstance(tag, str) and len(tag) < 40 else path
        for key, inner in value.items():
            shape(inner, f"{here}.{'*' if IDS.search(key) else key}", found)
    elif isinstance(value, list):
        for inner in value:
            shape(inner, path + "[]", found)
    return found


def compare(old, new):
    lost, turned, added = [], [], []
    for path in sorted(old.keys() | new.keys()):
        parent = path.rsplit(".", 1)[0]
        if path not in new:
            # A whole branch that is not there, such as another kind of event, is no missing field.
            if parent in new or "." not in path:
                lost.append(path)
        elif path not in old:
            if parent in old:
                added.append(path)
        elif (old[path] - {"null"}) and (new[path] - {"null"}) and not (new[path] - {"null"}) <= (old[path] - {"null"}):
            turned.append(f"{path}: {'/'.join(sorted(old[path]))} became {'/'.join(sorted(new[path]))}")
    return lost, turned, added


def app(server):
    """The app on the new server, unseen: it connects, shows a thread, and goes through the pages."""
    exe = ROOT / ".build/lead/debug/O2Code"
    if not exe.exists():
        exe = ROOT / ".build/debug/O2Code"
    if not exe.exists():
        return ["The app is not built, so it was not tried."]
    session = server.folder / "app-session"
    shutil.copy(server.session, session)
    pages = ";".join(f"{step};wait:0.8" for step in ("page:pullRequests", "page:issues", "page:usage", "page:workflows", "settings"))
    steps = f"thread:Sync offline;wait:2;state:thread;{pages};thread:Decide how;wait:1.5;state:question;shot:{server.folder}/app.png"
    done = subprocess.run([str(ROOT / "dev/studio.sh"), steps], capture_output=True, text=True, timeout=90, env={**os.environ, "O2_EXE": str(exe), "O2_SESSION": str(session)})
    lines = {name: next((l for l in done.stdout.split("\n") if l.startswith(f"[{name}]")), "") for name in ("thread", "question")}
    wrong = []
    if "online" not in lines["thread"] or "Sync offline" not in lines["thread"]:
        wrong.append(f"The thread did not show: {lines['thread'][:200] or done.stdout[-300:]}")
    if lines["question"] and "pending 1" not in lines["question"]:
        wrong.append(f"The waiting question did not show: {lines['question'][:200]}")
    if not lines["question"]:
        wrong.append(f"The app stopped on the way: {done.stdout[-300:]}")
    return wrong


def main():
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    options.add_argument("new", nargs="?", default="latest")
    options.add_argument("--from", dest="old", default=changes.followed())
    options.add_argument("--accept", action="store_true")
    chosen = options.parse_args()
    old, new = changes.version(chosen.old), changes.version(chosen.new)
    if old == new:
        return print(f"O2 Code follows T3 Code {new} already.")
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        list(pool.map(install, (old, new)))
        servers = [Server(old, 4820), Server(new, 4821)]
        try:
            before, after = pool.map(Server.start, servers)
            (calls, streams), (new_calls, new_streams) = reads(before), reads(after)
            jobs = {}
            for method in calls:
                jobs[method] = (pool.submit(before.call, method, calls[method]), pool.submit(after.call, method, new_calls[method]))
            for method in streams:
                jobs[method] = tuple(pool.submit(lambda s=s, p=p, m=method: (s.stream(m, p, 3), None)) for s, p in ((before, streams[method]), (after, new_streams[method])))
            broken, added, untested, same = [], [], [], 0
            for method, (was, now) in jobs.items():
                (old_value, old_error), (new_value, new_error) = was.result(), now.result()
                if old_error or (method in streams and not old_value):
                    untested.append(f"`{method}`: {old_error or 'no answer from either' if not new_value else 'no answer from the old version'}")
                    continue
                if new_error or (method in streams and not new_value):
                    broken.append(f"`{method}` fails: {new_error or 'no answer'}")
                    continue
                lost, turned, more = compare(shape(old_value), shape(new_value))
                broken += [f"`{method}` no longer has `{path}`" for path in lost] + [f"`{method}` {what}" for what in turned]
                added += [f"`{method}`{path}" for path in more]
                same += not (lost or turned)
            wrong = app(after)
        finally:
            for server in servers:
                server.stop()
    print(f"# O2 Code on T3 Code {new}, compared with {old}\n\n{same} of {len(jobs)} reads answer as before.")
    for title, lines in (("Look at these", broken), ("The app", wrong), ("New in the answers", added), ("Not compared", untested)):
        print(f"\n## {title}\n\n" + ("\n".join(f"- {line}" for line in lines) or "Nothing."))
    if chosen.accept and not broken and not wrong:
        changes.VERSION.write_text(changes.VERSION.read_text().replace(f'tested = "{old}"', f'tested = "{new}"'))
        print(f"\nO2 Code follows {new} now.")
    sys.exit(1 if broken or wrong else 0)


PROBE = ROOT / ".build/lead/debug/o2probe"
if not PROBE.exists():
    PROBE = ROOT / ".build/debug/o2probe"

if __name__ == "__main__":
    main()
