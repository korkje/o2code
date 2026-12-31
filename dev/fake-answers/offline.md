Edits made offline now survive a reload. **Each one is saved before it is sent**, and they are replayed in order when the connection returns.

- **Saved first.** An edit goes to a queue on disk, in `queue.ts`, and leaves it once the server confirms.
- **Replayed in order.** The oldest goes first, and the replay stops at the first failure.

```ts
export async function drain(queue: Queue, server: Server) {
  for (const edit of queue.oldestFirst()) {
    await server.apply(edit); // stops at the first failure
    queue.remove(edit);
  }
}
```

| Check | Result |
| --- | --- |
| Unit tests | 14 passed |
| Offline, reload, reconnect | The note is still there |
