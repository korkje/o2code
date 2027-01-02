# The way to parity with T3 Code

Measured against T3 Code 0.1.18: its user guide (`docs/user`), web app and server methods. T3 is the authority; when it moves, this list moves.

A row here says that something works. Where it still looks or behaves differently from T3 by default is in [docs/differences.md](docs/differences.md).

✅ works · 🔨 being built · ⬜ to do · ➖ left out on purpose

## 1. Working in a thread

| Part | What it takes | State |
| --- | --- | --- |
| Read a thread | Markdown, tables, commands with output, any length, live | ✅ |
| Richer messages | Pictures, copy buttons, find in thread, syntax colours, file links that open here, a map of the thread, Mermaid, formulas, film and sound | ✅ |
| Turn details | Plan card with Implement, task list, subagents and their timelines, file reads and searches, errors and limits with Resume | ✅ |
| Rewind and fork | Edit an earlier message, revert files, fork from a response, side chats | ✅ |
| Message box | Files and images, `/` commands, `$` skills, `@` files, threads, projects and models, `#` pull requests, quotes, prompt history, stash, edit what is queued, follow-up setting, `/secret` and pasted keys kept out of the chat. Left: 1Password references | ✅ |
| Models | Picker with search, favourites, options, limits; several models at once | ✅ |
| Start of a thread | Machine, base branch, earlier worktree, no project, in the background | ✅ |

## 2. The work around it

| Part | What it takes | State |
| --- | --- | --- |
| Changes | Turn, uncommitted, branch and per-commit sources, split view, whitespace, folding, comments on lines | ✅ |
| Files | Tree, viewer with syntax colours, editing with conflict handling, search in contents | ✅ |
| Git | Commit with a written message, push, pull, publish, create a pull request, switch and create branches, worktrees, several repositories | ✅ |
| Project scripts | Run, add, edit | ✅ |
| Terminal | Drawer and tabs, split, links, search, send a selection to the message box | ✅ |
| Pull requests | List with filters, summary, timeline, checks, files in colour and side by side, review, merge, stacks, linked ones on threads, conversations inside the diff, Fix on each finding. Artifacts, and a comment editor with a preview that completes people and references | ✅ |
| Issues | List, detail, create, edit, comment, link to threads, start a thread. Connecting Linear or Jira is left to T3 Code | ✅ |
| Browser | Local servers and pages, point at elements, zoom. Agents cannot drive it: T3 only lets its own app do that | ✅ |

## 3. Finding and organising

| Part | What it takes | State |
| --- | --- | --- |
| Thread list | Order, pins, Working, Snoozed, Settled, dragging, T3's project icons | ✅ |
| More for the list | Rename, snooze with choices, undo, select several, titles written anew, a card with the rest beside a row, linked pull requests, files dropped on a thread | ✅ |
| Grouping | By project, and thread groups across machines (both beta in T3). Threads can start in a group and move to another project. | ✅ |
| Command palette | Commands, threads by content, projects, files (⌘K, ⌘P, ⇧⌘F) | ✅ |
| Shortcuts | T3's defaults, and the person's own from T3's settings | ✅ |
| Notifications | Finished, needs an answer; badge on the Dock icon | ✅ |
| Windows | Thread in a window of its own, back and forward | ✅ |

## 4. Looking after it

| Part | What it takes | State |
| --- | --- | --- |
| Settings | General, threads, chat, changes, projects, source control, shortcuts, archive, storage, diagnostics, and what T3 keeps per device: send key, confirmations, text size and width, tool calls, sidebar. The clock follows macOS | ✅ |
| Usage | Tokens and cost by day and model, limits | ✅ |
| Workflows and schedules | Runs, questions, stop and resume, schedules, webhooks. T3 has no way for a client to start a run, so that gives a command to copy or asks an agent | ✅ |
| Agents | Sign-in, install and update, accounts, custom models | ✅ |
| Updates | Newer versions of the agents on every machine, and of O2 Code itself: the latest release, or built from source for a copy built here | ✅ |
| MCP servers, skills, secrets | Lists, sign-in, requests in a thread | ✅ |
| Handoff | Move a thread to another machine, linking the two and cloning the project there when needed. Linked machines are in Settings | ✅ |
| Voice | Dictation and read aloud with Apple's own speech, a dictionary, clean-up by an agent. Speech from the cloud or a server stays in T3 Code | ✅ |
| Visual replies and MCP apps | Pages an agent shows inside a thread, and apps that talk to their own server | ✅ |
| Keeping up with T3 | A report of what changed between two T3 versions, our calls and the app run against the new server, a line under Machines when a server is newer than what is tested, a daily look at T3's releases and nightlies that writes issues | ✅ |
| A signed app | Developer ID, notarised, downloads and updates without Xcode | ✅ |
| Login in the Keychain | For released versions, instead of a file only the person can read | ⬜ |

## Left out

➖ T3 Connect (T3's own accounts, relay and push; machines connect directly by pairing link), ➖ guest links and Wrapped, ➖ themes, the theme editor and custom frontends (the Mac's own appearance and accent colour instead), ➖ phone widgets and companion setup, ➖ installing or updating the T3 server itself. T3 Code does these, side by side.

What T3 keeps under Labs or calls beta is optional: only when it costs little. Workflows are in; grouping comes last.
