Edits wait in a queue until the server has them. This is the way one takes:

```mermaid
flowchart LR
  A[Edit] --> B{Online?}
  B -->|Yes| C[Send]
  B -->|No| D[Queue]
  D --> E[Reconnect] --> C
```

With $n$ edits waiting and $r$ sent each second, the queue is empty after

$$
t = \frac{n}{r} + \sqrt{\sigma^2 + \epsilon}
$$

seconds. The queue itself is small:

```ts
const queue: Edit[] = [];
```

That is all there is to it.
