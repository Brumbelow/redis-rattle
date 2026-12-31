# redis-rattle

A Redis client for [Rattle](https://github.com/anthropics/rattle). Experimental. It speaks RESP3, so it needs Redis 6
or later.

```rust
use redis::{Client, Command};

let mut client = Client::open("redis://localhost")?;
client.set("greeting", "hello")?;
let greeting: String = client.query(&Command::new("GET").arg("greeting"))?;

let replies = client.pipeline(&[Command::new("INCR").arg("a"), Command::new("INCR").arg("b")])?;
```

- `Client` is one connection, with pipelines, transactions and `WATCH`. It has methods for the common commands, and
  `query` sends any other.
- `Pool` shares connections between threads.
- `Subscriber` receives published messages.

[examples/tour.rt](examples/tour.rt) uses all of them.

## Replies stay with their commands

A client that gives up on a slow command and then reuses the connection hands the late reply to whoever asks next. So
here a connection that fails in any way but an error from Redis is closed for good. It doesn't reconnect by itself, as
that would silently lose a `WATCH` or `MULTI`. A pool replaces it, and also replaces a connection that comes back with
a transaction, a `WATCH`, a changed setting or unread bytes on it.

Commands that aren't answered by exactly one reply, such as `SUBSCRIBE`, `MONITOR` and `CLIENT REPLY`, are refused
before they are sent.

After an `Error::Io` the command may or may not have run. The client never sends it again.

## What is proved

Rattle's prover checks these each time that the library is built:

- Everything here is memory safe. There is no `unsafe` and no C, so a program's proof covers its whole executable.
- `encode` writes exactly the bytes of the command that it was given, whatever its arguments hold. See
  [specs/Wire.antt](specs/Wire.antt).
- `Ledger` numbers replies in the order of their commands, gives out no number twice, and gives none after it is
  closed.
- `Scanner` finds the exact end of a reply, however its bytes are split between reads and whatever comes after them. It
  never waits for more once the whole reply is there, and never refuses a valid one of up to 2^40 bytes. See
  [specs/Reply.antt](specs/Reply.antt).

The rest is tested and not proved: turning a reply's bytes into a value, and the code that connects these parts.

## Missing

TLS, Unix sockets, clusters, Sentinel, async, client-side caching, and RESP2 for older servers.

## Build

It needs x86-64 Linux and a bootstrapped checkout of Rattle. `RATTLE` is that checkout's `rattle` folder.

```sh
RATTLE=../rattle/rattle ./build.sh                 # proves everything and builds build/tour
RATTLE=../rattle/rattle ./build.sh my_program.rt   # the same for a program of yours
RATTLE=../rattle/rattle tests/run.sh               # runs the checks
```

The first build also proves Rattle's own library, which takes about 5 minutes and 10 GB of memory. Later ones take
seconds. `--unproved` leaves the proofs out.

The checks run against a small stand-in for Redis that can also misbehave. `REDIS_URL` runs them against a real server
instead.
