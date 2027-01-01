#!/usr/bin/env python3
"""Writes Sources/T3Kit/T3Tools.swift: how T3 Code names its own tools, and how it counts them.
Usage: dev/t3-tools.py [path to T3 Code's source]"""
import os, re, sys

os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
root = sys.argv[1] if len(sys.argv) > 1 else ".dev/reference/t3code"
names = open(f"{root}/packages/shared/src/t3McpToolPresentation.ts").read()
counts = open(f"{root}/packages/client-runtime/src/t3ToolSummary.ts").read()

tools = []
table = names[names.index("const T3_MCP_TOOL_DEFINITIONS") : names.index("satisfies Record<string, T3McpToolDefinition>")]
for name, body in re.findall(r"^  (\w+): tool\((.*?)\),?$(?=\n  \w+:|\n\})", table, re.S | re.M):
    words = re.findall(r'"([^"]*)"', body)
    tools.append("|".join([name, *words[:5], words[5] if len(words) > 5 else "t3-code"]))

# What depends on the answer of a call is told as the usual case here.
kinds = {
    "create-pr": ["Opened # pull request", "Opened # pull requests", "Tried to open # pull request", "Tried to open # pull requests"],
    "merge-pr": ["Merged # pull request", "Merged # pull requests", "Tried to merge # pull request", "Tried to merge # pull requests"],
    "ci-rerun": ["Re-ran CI # time", "Re-ran CI # times", "Tried to re-run CI # time", "Tried to re-run CI # times"],
    "attachment-send": ["Sent # attachment", "Sent # attachments", "Tried to send # attachment", "Tried to send # attachments"],
}
for block in re.split(r'\n    case "', counts[counts.index("export function summarizeT3ToolCalls") :])[1:]:
    kind = block[: block.index('"')]
    parts = [a or b for a, b in re.findall(r'(?:one|other|"=1"): (?:part`([^`]*)`|"([^"]*)")', block)][:4]
    parts = [re.sub(r"\$\{\{[^}]*\}\}", "#", part) for part in parts]
    if kind not in kinds and len(parts) == 4:
        kinds[kind] = parts
known = {tool.split("|")[5] for tool in tools}
missing = known - set(kinds)
print(len(tools), "tools,", len(kinds), "kinds, without a count:", sorted(missing))

lines = "\n".join("    " + tool for tool in tools)
sums = "\n".join("    " + "|".join([kind, *kinds[kind]]) for kind in sorted(kinds) if kind in known)
open("Sources/T3Kit/T3Tools.swift", "w").write(f'''// Written by dev/t3-tools.py from T3 Code's source (MIT). Don't edit it by hand.

enum T3Tools {{
  /// Name, what it does, is doing and did, to what, which kind it counts as, and its symbol.
  static let names = """
{lines}
    """

  /// A kind, and how so many of it are told: one, several, and the same when none of them worked.
  static let counts = """
{sums}
    """
}}
''')
