#!/usr/bin/env python3
"""Tells in our issues what T3 Code has changed. .github/workflows/t3.yml runs it every day.

  dev/t3-watch.py --dry      only says what it would do

A new release of T3 gets an issue of its own, once. What its nightlies bring is kept in one issue, which
is rewritten each time and gets a comment only when a call we use has gone. An issue is closed when we
follow its version, or when a newer one has taken its place.
"""
import importlib.util, json, pathlib, re, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("changes", ROOT / "dev/t3-changes.py")
changes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(changes)

# Only we can put it on an issue, so one that somebody else opens with the same title is left alone.
LABEL = "t3"
COMING = "Coming in T3 Code"
# GitHub takes 65536 characters.
ROOM = 60000
DRY = "--dry" in sys.argv[1:]


def gh(*arguments, body=None):
    return subprocess.run(["gh", *arguments], cwd=ROOT, check=True, stdout=subprocess.PIPE, text=True, input=body).stdout


def write(*arguments, body=None):
    print("would run" if DRY else "runs", "gh", *arguments)
    if not DRY:
        print(gh(*arguments, body=body))


def numbers(version):
    """A nightly counts as the version it leads to."""
    return [int(n) for n in re.match(r"[\d.]+", version).group().split(".")]


def report(version):
    return subprocess.run([sys.executable, str(ROOT / "dev/t3-changes.py"), version], check=True, stdout=subprocess.PIPE, text=True).stdout


def gone(text):
    part = text.split("## Calls we use that are gone", 1)[1].split("\n## ", 1)[0]
    return re.findall(r"^- `([^`]+)`", part, re.M)


def fitting(text):
    if len(text) <= ROOM:
        return text
    text = text[:ROOM].rsplit("\n", 1)[0]
    return text + ("\n```" if text.count("```") % 2 else "") + "\n\nThe rest does not fit here. `dev/t3-changes.py` shows all of it."


def main():
    followed, latest, nightly = changes.followed(), changes.version("latest"), changes.version("nightly")
    print(f"follows {followed}, latest {latest}, nightly {nightly}")
    issues = {i["title"]: i for i in json.loads(gh("issue", "list", "--label", LABEL, "--state", "all", "--limit", "500", "--json", "number,title,state,body"))}

    for title, issue in issues.items():
        asked = re.fullmatch(r"Follow T3 Code ([\d.]+)", title)
        if issue["state"] != "OPEN" or not asked:
            continue
        if numbers(asked[1]) <= numbers(followed):
            write("issue", "close", str(issue["number"]), "--comment", f"O2 Code follows T3 Code {followed} now.")
        elif numbers(asked[1]) < numbers(latest):
            write("issue", "close", str(issue["number"]), "--reason", "not planned", "--comment", f"T3 Code {latest} has taken its place.")

    title = f"Follow T3 Code {latest}"
    if numbers(latest) > numbers(followed) and title not in issues:
        steps = f"T3 Code {latest} is out, and O2 Code follows {followed}.\n\n- [ ] Read what changed, below\n- [ ] `dev/t3-try.py {latest}` runs our calls and the app against it\n- [ ] `dev/t3-try.py {latest} --accept`, when nothing broke\n\n"
        write("issue", "create", "--title", title, "--label", LABEL, "--body-file", "-", body=fitting(steps + report(latest)))

    if numbers(nightly) <= max(numbers(followed), numbers(latest)):
        if issues.get(COMING, {}).get("state") == "OPEN":
            write("issue", "close", str(issues[COMING]["number"]), "--comment", "All of it is released. This opens again with the next nightly that brings something.")
        return print("the nightly brings nothing beyond the release")
    text = report(nightly)
    lost = gone(text)
    body = fitting("Rewritten every day from T3's latest nightly. Nothing here is released yet.\n\n" + text)
    issue = issues.get(COMING)
    if not issue:
        return write("issue", "create", "--title", COMING, "--label", LABEL, "--body-file", "-", body=body)
    number = str(issue["number"])
    if issue["body"].replace("\r\n", "\n").strip() != body.strip():
        write("issue", "edit", number, "--body-file", "-", body=body)
    if issue["state"] == "CLOSED":
        write("issue", "reopen", number)
    fresh = [name for name in lost if name not in gone(issue["body"])]
    if fresh:
        write("issue", "comment", number, "--body-file", "-", body="Calls we use are gone in " + nightly + ": " + ", ".join(f"`{n}`" for n in fresh))


if __name__ == "__main__":
    main()
