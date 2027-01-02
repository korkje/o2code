<img src="dev/icon.svg" width="112" alt="">

# O2 Code

A native Mac client for [T3 Code](https://github.com/pingdotgg/t3code). It looks and works like a Mac app, and keeps things where T3 Code has them.

O2 Code is only a client. It pairs with the T3 server you already run, so your threads, projects and agents stay in one place, and you can use T3 Code and O2 Code side by side.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/dark.png">
  <img src="docs/light.png" alt="O2 Code with the thread list on the left, a conversation in the middle and the thread’s details on the right">
</picture>

## Install

[**Download O2 Code**](https://github.com/korkje/o2code/releases/latest/download/O2-Code.dmg), open it and drag the app to Applications. You need a Mac with Apple silicon and macOS 26 or later. The app is signed and checked by Apple.

O2 Code looks for newer versions by itself, and tells at the bottom of the sidebar when there is one. What changed is under [Releases](https://github.com/korkje/o2code/releases).

Click Connect This Mac to use the T3 Code on the same Mac. For another machine, create a link there, in T3 Code under Settings → Sharing & access or with `t3 pair` in a terminal, and paste it into O2 Code. A link works once. Add more machines under Settings.

O2 Code can’t take over the connections T3 Code already has: T3 Code encrypts them for itself.

### Build it yourself

With Xcode 26 or later:

```sh
git clone https://github.com/korkje/o2code.git
cd o2code
dev/bundle.sh install   # builds O2 Code.app and copies it to /Applications
```

A copy built like this follows `main` instead of the releases. To update, it downloads the source to a folder of its own in `~/Library/Caches/no.okal.o2code`, builds it, and takes the new version in when it restarts. Your clone is left alone. The version before is kept beside the source, as `previous.app`.

## What works

- **Threads:** several machines at once in one list, live and in T3's order, with pins, snoozing, settling, dragging and search. Conversations of any length, with approvals and questions, side chats, forks and edits of earlier messages.
- **Message box:** files and pictures, commands, skills, mentions, queueing, and the choice of agent, model, permissions and plan mode.
- **Code:** changes, files, a terminal, commits and branches, worktrees, project scripts, pull requests and issues.
- **Around it:** a browser panel, workflows and scheduled tasks, usage and limits, T3's shortcuts, a command palette, and most settings.

It is young, and has been used by one person. What is still missing is in [ROADMAP.md](ROADMAP.md), and shows as a placeholder in the app.

O2 Code is made to match one version of T3 Code at a time, now 0.1.18. It is not made by or connected with T3 Tools.

## How it is built

| Folder | What it holds |
| --- | --- |
| `Sources/T3Kit` | The T3 protocol: pairing, RPC over one WebSocket, and the state of threads. No UI, tested. |
| `Sources/O2Core` | The app's shared model and look, and the places where features plug in. |
| `Sources/Features` | One module per part of the app, such as the terminal or pull requests. Each builds and runs without the others. |
| `Sources/O2Code` | The window, sidebar and thread. SwiftUI in an AppKit window, with the transcript as one native text view. |
| `Sources/o2probe` | A command line client for trying out server calls. |
| `dev` | A separate T3 server with a scripted agent, and the scripts below. |

The login is kept in `~/Library/Application Support/o2code/session.json`, readable only by you. Moving it to the Keychain is on the roadmap. Copies you build yourself will keep the file, since macOS would ask for permission after every build.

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

`dev/showcase.sh` takes the pictures at the top again, with example threads on a server of its own.

When T3 Code has a new version:

```sh
dev/t3-changes.py           # what changed in the calls, settings and shortcuts O2 Code uses
dev/t3-try.py               # runs our calls and the app against it, beside the version we follow
dev/t3-try.py --accept      # follows it from now on, when nothing broke
```

Both take `nightly` or a version, and run T3's own release from `.dev/versions`.

Every day a workflow compares T3's latest release and nightly with the version we follow, and writes what changed in [our issues](https://github.com/korkje/o2code/issues?q=label%3At3).

`dev/studio.sh` runs the app where nobody sees it: no Dock icon, no focus, a window beyond every screen. It can open threads, type, send, take pictures and measure. The steps are in `Sources/O2Code/App/Studio.swift`.

## Thanks

The protocol follows [T3 Code](https://github.com/pingdotgg/t3code) (MIT). The terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT). The Swift client in [passingBySol's fork](https://github.com/passingBySol/t3code) (MIT) was a useful reference. Project icons use shapes from [Lucide](https://lucide.dev) (ISC). The licenses are in `Sources/O2Core/Resources/licenses.txt`.

## License

[MIT](LICENSE). Agent logos belong to their owners.
