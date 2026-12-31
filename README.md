# O2 Code

A native Mac client for [T3 Code](https://github.com/pingdotgg/t3code). It looks and works like a Mac app, and keeps things where T3 Code has them.

O2 Code is only a client. It pairs with the T3 server you already run, so your threads, projects and agents stay in one place, and you can use T3 Code and O2 Code side by side.

## Run it

You need macOS 26 or later and Xcode 26 or later.

```sh
dev/bundle.sh install   # builds O2 Code.app and copies it to /Applications
```

Click Connect This Mac to use the T3 Code on the same Mac. For another machine, create a link there, in T3 Code under Settings → Sharing & access or with `t3 pair` in a terminal, and paste it into o2code. A link works once. Add more machines under Settings.

O2 Code can’t take over the connections T3 Code already has: T3 Code encrypts them for itself.

## What works

- Several machines at once, with all their threads in one list
- The thread list, live and in T3’s order, with Working, Snoozed and Settled folded at the bottom, search, and filters by machine and project
- Reading threads of any length, live, with Markdown, tables, commands and their output
- Sending, queueing and stopping, and starting threads, also in a new worktree
- Approvals and questions, including those of subagents
- Choice of agent, model, options, permissions and plan mode
- What a turn or a branch changed, as a diff
- Dragging threads into another order, or to Pinned, Threads and Settled
- Pin, settle, archive, mark as unread, add a project, open in an editor

Most settings, pull requests, usage, the terminal, the browser, the file tree, commit and push, project scripts and attachments are placeholders. They lead to T3 Code.

The whole plan is in [ROADMAP.md](ROADMAP.md).

## How it is built

| Folder | What it holds |
| --- | --- |
| `Sources/T3Kit` | The T3 protocol: pairing, RPC over one WebSocket, and the state of threads. No UI, tested. |
| `Sources/O2Core` | The app's shared model and look, and the places where features plug in. |
| `Sources/Features` | One module per part of the app, such as the terminal or pull requests. Each builds and runs without the others. |
| `Sources/O2Code` | The window, sidebar and thread. SwiftUI in an AppKit window, with the transcript as one native text view. |
| `Sources/o2probe` | A command line client for trying out server calls. |
| `dev` | A separate T3 server with a scripted agent, and the scripts below. |

The login is kept in `~/Library/Application Support/o2code/session.json`, readable only by you. It belongs in the Keychain once builds are signed with a fixed certificate; until then macOS would ask for permission after every build.

## Develop

The code to follow is T3 Code's own, at the version you have installed:

```sh
git clone --depth 1 --branch v0.1.18 https://github.com/pingdotgg/t3code .dev/reference/t3code
```

```sh
swift test              # the protocol library, on recorded server traffic
dev/serve.sh            # a T3 server on port 4773 with its own data; never touches ~/.t3
dev/pair.sh             # signs the tools in to it
dev/seed.sh             # projects and threads in every state, run by a scripted agent
dev/serve.sh second 4774 # one more server; pair.sh --print second gives its link
dev/studio.sh 'thread:Sync offline;wait:2;shot:.dev/shots/thread.png'
```

`dev/studio.sh` runs the app where nobody sees it: no Dock icon, no focus, a window beyond every screen. It can open threads, type, send, take pictures and measure. The steps are in `Sources/O2Code/App/Studio.swift`.

## Thanks

The protocol follows [T3 Code](https://github.com/pingdotgg/t3code) (MIT). The terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT). The Swift client in [passingBySol's fork](https://github.com/passingBySol/t3code) (MIT) was a useful reference. Project icons use shapes from [Lucide](https://lucide.dev) (ISC). The licenses are in `Sources/O2Core/Resources/licenses.txt`.
