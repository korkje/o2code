# O2 Code (o2code)

A native Mac client for T3 Code. The aim is what T3 Code does, where T3 Code has it, looking and feeling as if Apple made it. [ROADMAP.md](ROADMAP.md) says what exists and what comes next.

## Where things are

| Folder | What it holds | Who edits it |
| --- | --- | --- |
| `Sources/T3Kit` | The protocol: JSON, connection, threads, projects. No UI. | The lead |
| `Sources/O2Core` | The shared model, the places features plug into (`Extensions.swift`), the look | The lead |
| `Sources/O2Code` | Window, sidebar, transcript, details card, panel tabs, menu bar | The lead |
| `Sources/Features/<Name>` | One part of the app each | Whoever has that part |
| `Tests/<Name>Tests` | Tests of one part. A new folder is picked up by itself. | Whoever has that part |
| `.dev/reference/t3code` | T3 Code's source at the installed version. The authority on behaviour. Read only. | Nobody |

Several people and agents work in this one checkout at once. Edit only your own part's folders. Protocol calls your part needs go in your part: `Connection.call` and `Connection.stream` take any method. When you need something from the lead's folders, work around it, and write down exactly what you need in your report. Never run `git add`, `commit`, `stash`, `checkout`, `reset` or anything else that changes the repo: the lead commits.

## Working on a part

```sh
dev/feature.sh Files build      # builds the app with only this part and the message box
dev/feature.sh Files test
dev/feature.sh Files server     # its own T3 server with example threads; safe to repeat
dev/feature.sh Files studio 'dark;wait:2;thread:Sync;wait:2;panel:files;wait:1;shot:.dev/shots/Files-1.png'
dev/feature.sh Files probe call projects.listEntries '{"cwd":"…"}'
dev/feature.sh Files stop       # when you are done
```

Others' unfinished code never breaks your build this way. A plain `swift build` builds everything and can fail on someone else's half-written file, so leave that to the lead.

`studio` runs the app where nobody sees it and takes pictures; look at them, in light and dark, at 1300x820 and at a narrow 900x700. `film:folder|step` takes pictures of the sidebar all through a step, to judge an animation. Steps are in `Sources/O2Code/App/Studio.swift`; a part can add its own through `studioSteps`. The server's agent is scripted (`dev/fake-codex.mjs`), so a test turn costs nothing.

Sheets, alerts, popovers and menus are never opened in a test run, because macOS would put them on the person's screen (`Sources/O2Code/App/Unseen.swift`). `shot-top:<file>` draws the sheet or popover on top; AppKit menus print their items. Never get around this, and never order in a window, panel or completion list of your own in a test: to look at one, draw its content view.

Only when the person has said that they are away from the Mac: `O2_SEEN=1` makes the same run a real one, in front and with its menus, sheets and full screen. `press:200x300`, `right-press:`, `press-key:cmd+40`, `drag-to:` and `point:` are its mouse and keyboard, `screen:<file>` takes a picture of all of the app's windows, and `windows:<label>` prints them and where the keyboard is. See `Sources/O2Code/App/Seen.swift`.

## Never

- Bring an app to the front, switch Spaces, move the pointer, or use `open`, `osascript`, `screencapture` or Simulator. The person is working on this Mac. `studio` is the way to look.
- Touch `~/.t3`, the T3 server on port 3773, or the running T3 Code and O2 Code apps.
- Add a dependency. Ask in your report instead.
- Act on real accounts: no pushes, pull requests, comments, merges or sign-ins against GitHub or any other service. Test git against bare repos in your part's `.dev/<Name>` folder. `dev/feature.sh` makes the app and the probe refuse such calls; don't work around it, and don't use `gh` or `curl` for them either. What needs a real account is checked against T3's source and recorded or made-up answers in a test.
- Put secrets, names or addresses in code, tests or fixtures.

## Behaviour comes from T3

Read T3's code for a thing before building it: the contract in `packages/contracts/src`, shared logic in `packages/client-runtime/src` and `packages/shared/src`, the web view in `apps/web/src/components`, the mobile app in `apps/mobile/src` for how a leaner client did it, and the guide in `docs/user`. Same order, same wording of facts, same rules and limits, same shortcuts (`packages/shared/src/keybindings.ts`). Port rules as small pure functions with tests, using T3's own test cases.

The look does not come from T3. Use what macOS 26 gives: system controls, `Form`, `Table`, menus, sheets, popovers, SF Symbols, Liquid Glass for floating controls, system fonts and colours, `ContentUnavailableView`. Search and filter fields are `SearchField`. A page with nothing to show, or that failed, is one centred `ContentUnavailableView` with a way on. One main button per view. Choices in menus are in title case, and a T3 server is a machine. No custom colours for text or background, no borders around everything, no web-style cards or badges. Everything works from the keyboard and with VoiceOver, in light and dark.

## Code

- Swift 6.4, macOS 26, SwiftUI in an AppKit window. App targets run on the main actor unless marked otherwise; move heavy work off it with `@concurrent`.
- A child of a task group returns a struct or one value, never a tuple. The optimiser in Swift 6.4 can lose a tuple's contents when the call in it throws, and the app then crashes somewhere else, in release builds only. `dev/lint.sh` looks for it.
- Two spaces. Short names, small types, no layers, protocols or options for later. A comment says why, in one plain sentence. Read a neighbouring file first and match it.
- `package` for what another module needs, nothing else.
- Unknown values from a newer server never crash and never hide the rest of a list.
- State that can be lost shows an honest message: loading, empty, failed with a way to try again, and offline.
- The app is called **O2 Code** wherever a person sees its name. `o2code` is only for the repo, folders and identifiers.
- Text in the app is sentence case in prose and title case on buttons and menus, plain, and never mentions the server's internals.
