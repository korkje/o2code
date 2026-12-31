The queue now survives a reload. Edits are written to **IndexedDB** before they go out, and `replay()` sends what is left when the socket comes back.

## What changed

- `src/queue.ts` keeps every edit until the server has confirmed it, so a reload in the middle loses nothing.
- `src/socket.ts` calls `replay()` on `open` instead of on the first message, which came too late when the server was quiet.
- The badge reads its number from the queue itself. It used to count in memory and was wrong after a reload.
  - With no edits waiting it is hidden.
  - With more than 99 it says `99+`.

## How a replay works

1. Read all edits that are waiting, oldest first.
2. Send one and wait for its receipt.
3. Remove it from the queue, then go on with the next.

```ts
export async function replay(socket: Socket, queue: Queue) {
  for (const edit of await queue.waiting()) {
    const receipt = await socket.send({ type: "edit", id: edit.id, body: edit.body });
    if (!receipt.ok) {
      // Stops at the first failure, so later edits never overtake an earlier one.
      return { sent: false, reason: receipt.reason };
    }
    await queue.remove(edit.id);
  }
  return { sent: true };
}
```

| Case | Before | Now | Test |
| --- | --- | --- | --- |
| Reload while offline | Edits lost | Kept and sent later | `queue keeps edits` |
| Server refuses an edit | Later edits still sent | Stops and tells the person | `replay stops at a failure` |
| Two tabs open | Sent twice | One tab holds the lock | `only one tab replays` |
| Storage is full | Silent | A notice with a way to export | Tried by hand |

> A receipt can get lost after the server saved the edit. The server ignores an `id` it has seen, so sending again is safe.

### Worth knowing

The lock uses the [Web Locks API](https://developer.mozilla.org/en-US/docs/Web/API/Web_Locks_API), which every browser we support has. If a tab is closed while it holds the lock, the next one takes over by itself within a second or so.

```sh
pnpm test src/queue.test.ts
pnpm typecheck
```

All 14 tests pass. I did not touch the old `localStorage` copy: it is read once, moved into the queue and then left alone, so going back to the version before this one still works.
