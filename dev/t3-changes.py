#!/usr/bin/env python3
"""What changed between two versions of T3 Code, as far as O2 Code cares.

  dev/t3-changes.py                    from the version we follow (T3Version.tested) to T3's latest
  dev/t3-changes.py nightly            to the latest nightly, or give a version such as 0.1.19
  dev/t3-changes.py 0.1.18 --from 0.1.17

It reads T3's own contracts: every server call O2 Code names in its source, with everything that call
takes and answers, and compares them. Then come new calls, settings and shortcuts.
"""
import argparse, difflib, json, pathlib, re, subprocess, sys, urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
STORE = ROOT / ".dev/reference/t3-versions.git"
ORIGIN = "https://github.com/pingdotgg/t3code"
CONTRACTS = "packages/contracts/src/"
VERSION = ROOT / "Sources/T3Kit/Version.swift"
SHORTCUTS = "packages/shared/src/keybindings.ts"


def followed():
    return re.search(r'tested = "([^"]+)"', VERSION.read_text()).group(1)


def git(*arguments):
    return subprocess.run(["git", "-C", str(STORE), *arguments], check=True, capture_output=True, text=True).stdout


def version(name):
    if name not in ("latest", "nightly"):
        return name.removeprefix("v")
    with urllib.request.urlopen("https://registry.npmjs.org/-/package/t3/dist-tags", timeout=20) as answer:
        return json.load(answer)[name]


def fetch(name):
    if not STORE.exists():
        subprocess.run(["git", "init", "-q", "--bare", str(STORE)], check=True)
    tag = f"refs/tags/v{name}"
    if subprocess.run(["git", "-C", str(STORE), "rev-parse", "-q", "--verify", tag], capture_output=True).returncode:
        got = subprocess.run(["git", "-C", str(STORE), "fetch", "-q", "--depth", "1", "--filter=blob:none", ORIGIN, f"{tag}:{tag}"], capture_output=True, text=True)
        if got.returncode:
            sys.exit(f"T3 has no version {name}: {got.stderr.strip()}")
    return tag


def files(tag, folder):
    """All of the folder's files at once, since asking for one at a time fetches one at a time."""
    names = [n for n in git("ls-tree", "-r", "--name-only", tag, folder).split("\n") if n.endswith(".ts") and not n.endswith(".test.ts")]
    archive = subprocess.run(["git", "-C", str(STORE), "archive", tag, *names], check=True, capture_output=True).stdout
    import io, tarfile
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        return {m.name: tar.extractfile(m).read().decode() for m in tar if m.isfile()}


def plain(source):
    """Without comments, which change often and mean nothing to a client. Strings are left alone."""
    pattern = r'("(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'|`(?:\\.|[^`\\])*`)|/\*[\s\S]*?\*/|//[^\n]*'
    return re.sub(pattern, lambda m: m.group(1) or "", source)


class Contracts:
    START = re.compile(r"^(?:export )?(?:declare )?(?:abstract )?(?:const|let|type|interface|class|enum|function|async function) (\w+)", re.M)

    def __init__(self, tag):
        self.own, self.shared = {}, {}
        source = files(tag, CONTRACTS)
        for name, text in source.items():
            text = plain(text)
            starts = list(self.START.finditer(text))
            # Imports and bare exports between definitions belong to none of them.
            ends = [m.start() for m in re.finditer(r"^(?:import|export (?:\*|\{)|export (?:const|type|interface|class|enum|function|async function)|const|type|interface|class|enum|function)\b", text, re.M)] + [len(text)]
            for match in starts:
                end = next(e for e in ends if e > match.start())
                # Whether T3 exports a thing, and the type beside a schema, are its own business.
                lines = [line.rstrip() for line in text[match.start():end].removeprefix("export ").split("\n") if line.strip()]
                body = "\n".join(lines)
                if re.fullmatch(r"type (\w+) = typeof \1\.Type;", body):
                    continue
                # A schema and its type share a name.
                key = match.group(1)
                self.own[(name, key)] = (self.own[(name, key)] + "\n" if (name, key) in self.own else "") + body
                if text.startswith("export", match.start()):
                    self.shared.setdefault(key, name)
        self.methods, calls = {}, {}
        for (name, key), body in self.own.items():
            if key.endswith("WS_METHODS"):
                for short, method in re.findall(r"(\w+):\s*\"([^\"]+)\"", body):
                    calls[f"{key}.{short}"] = method
        for (name, key), body in self.own.items():
            made = re.search(r"Rpc\.make\(\s*(\w+\.\w+|\"[^\"]+\")", body)
            if made:
                method = calls.get(made.group(1), made.group(1).strip('"'))
                self.methods[method] = (name, key)

    def find(self, name, key):
        if (name, key) in self.own:
            return (name, key)
        return (self.shared[key], key) if key in self.shared else None

    def reach(self, start):
        """Everything a definition is made of."""
        seen, queue = {start}, [start]
        while queue:
            here = queue.pop()
            for word in set(re.findall(r"\b[A-Za-z_]\w+\b", re.sub(r'"[^"\n]*"', "", self.own[here]))):
                found = self.find(here[0], word)
                if found and found not in seen and not word.endswith("WS_METHODS"):
                    seen.add(found)
                    queue.append(found)
        return {key: self.own[(name, key)] for name, key in seen}


def used(methods):
    """The calls our source names, in one string or as `"issues." + name`. Rather one too many than one too few."""
    ours = set()
    for part in [ROOT / "Sources/T3Kit", ROOT / "Sources/O2Core", ROOT / "Sources/O2Code", *(ROOT / "Sources/Features").iterdir()]:
        text = "\n".join(path.read_text() for path in part.rglob("*.swift") if "Studio" not in path.name)
        words = set(re.findall(r'"([A-Za-z][\w.]*)"', text))
        ours |= words
        for start in set(re.findall(r'"([A-Za-z][\w.]*\.)(?:"|\\\()', text)):
            ours |= {start + word for word in words}
    return ours & methods


def difference(old, new):
    lines = difflib.unified_diff(old.split("\n"), new.split("\n"), lineterm="", n=1)
    return "\n".join(line for line in lines if not line.startswith(("---", "+++")))


def main():
    options = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    options.add_argument("new", nargs="?", default="latest")
    options.add_argument("--from", dest="old", default=followed())
    chosen = options.parse_args()
    old_name, new_name = version(chosen.old), version(chosen.new)
    print(f"# T3 Code {old_name} to {new_name}\n")
    if old_name == new_name:
        return print("Nothing new: O2 Code follows this version already.")
    old_tag, new_tag = fetch(old_name), fetch(new_name)
    old, new = Contracts(old_tag), Contracts(new_tag)
    ours = used(set(old.methods) | set(new.methods))
    print(f"O2 Code uses {len(ours)} of T3's {len(new.methods)} calls.\n")

    gone = sorted(ours - set(new.methods))
    print("## Calls we use that are gone\n")
    print("\n".join(f"- `{name}`" for name in gone) or "None.")

    changed, reasons = {}, {}
    for method in sorted(ours & set(old.methods) & set(new.methods)):
        before, after = old.reach(old.methods[method]), new.reach(new.methods[method])
        for key in before.keys() | after.keys():
            if before.get(key) != after.get(key):
                changed.setdefault(key, (before.get(key), after.get(key)))
                reasons.setdefault(key, set()).add(method)
    touched = set().union(*reasons.values()) if reasons else set()
    print(f"\n{len(touched)} of the calls we use changed. Definitions they only stopped or started using are named, not shown.")
    loses, gains, gone, new_ones = [], [], [], []
    for key, (before, after) in sorted(changed.items()):
        if after is None:
            gone.append(key)
        elif before is None:
            new_ones.append(key)
        else:
            change = difference(before, after)
            (loses if re.search(r"^-", change, re.M) else gains).append((key, change))
    for title, group in (("May break us: something was replaced or taken away", loses), ("New to us: something was added", gains)):
        print(f"\n## {title}")
        for key, change in group:
            names = sorted(reasons[key])
            more = f" and {len(names) - 3} more" if len(names) > 3 else ""
            print(f"\n### {key}\n\n{', '.join(f'`{n}`' for n in names[:3])}{more}\n\n```diff\n{change}\n```")
        if not group:
            print("\nNothing.")
    if new_ones or gone:
        print(f"\nStarted using: {', '.join(new_ones) or 'nothing'}. Stopped using: {', '.join(gone) or 'nothing'}.")

    fresh = sorted(set(new.methods) - set(old.methods))
    print("\n## New calls\n")
    print("\n".join(f"- `{name}`" for name in fresh) or "None.")
    dropped = sorted(set(old.methods) - set(new.methods) - ours)
    if dropped:
        print("\nGone, and not used by us: " + ", ".join(f"`{name}`" for name in dropped))

    print("\n## Settings\n")
    settings = []
    for key in sorted({k for n, k in old.own.keys() | new.own.keys() if n.endswith("/settings.ts")}):
        name = CONTRACTS + "settings.ts"
        before, after = old.own.get((name, key), ""), new.own.get((name, key), "")
        if before != after and key not in changed:
            settings.append(f"### {key}\n\n```diff\n{difference(before, after)}\n```")
    print("\n\n".join(settings) or "Nothing beyond what is above.")

    print("\n## Shortcuts\n")
    before, after = (plain(files(tag, SHORTCUTS)[SHORTCUTS]) for tag in (old_tag, new_tag))
    change = difference(before, after)
    print(f"```diff\n{change}\n```" if change else "None.")


if __name__ == "__main__":
    main()
