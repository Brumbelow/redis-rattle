# redis-rattle

A Redis client for [Rattle](https://github.com/anthropics/rattle). Experimental.

```rust
use redis::{Client, Commands, pipe};

let mut client = Client::open("redis://localhost")?;
client.set("greeting", "hello")?;
let greeting: Option<String> = client.get("greeting")?;

let (a, b): (i64, i64) = pipe().incr("a").incrby("b", 5).query(&mut client)?;
```

- Every command of Redis 7.0 is a method with the command's own name, on connections and on pipelines. `cmd` makes any
  other, such as those of modules and of later versions.
- The caller picks the type of a reply: text, bytes, numbers, lists, maps, tuples and options.
- `Client` is one connection, by TCP or a Unix socket. It speaks RESP3, or RESP2 with a server that is too old for it.
- `Pool` shares connections between threads.
- `Cluster` sends each command to the node that has its key, follows keys that move, splits commands such as `mget`
  between nodes, and can read from replicas. It needs Redis 7.
- `Sentinel` finds a master and its replicas, and a pool can follow it.
- `Subscriber` receives published messages, and `Monitor` sees every command.
- `Script` and `Lock` are for Lua scripts and locks, and `scan_all` goes through all keys, fields or members.
- `Cached` remembers replies until the server says that their keys have changed.

[examples/tour.rt](examples/tour.rt) uses some of them.

## Replies stay with their commands

A client that gives up on a slow command and then reuses the connection hands the late reply to whoever asks next. So
here a connection that fails in any way but an error from Redis is closed for good. It doesn't reconnect by itself, as
that would silently lose a `WATCH` or `MULTI`. A pool replaces it, and also replaces a connection that comes back with
a transaction, a `WATCH`, a changed setting or unread bytes on it. So does `Cluster`, whose transaction then doesn't run
if it relied on a `WATCH` of the lost connection.

Commands that aren't answered by exactly one reply, such as `SUBSCRIBE`, `MONITOR` and `CLIENT REPLY`, are refused
before they are sent.

After an `Error::Io` the command may or may not have run. The client never sends it again.

Redis copies writes to replicas afterwards, so a failover can lose some that it had confirmed.

In a cluster, a command that is split between nodes is atomic on each node but not as a whole. `msetnx` is never split.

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

- TLS and async.
- Methods for the commands that came after Redis 7.0, such as `hexpire`. `cmd` sends them.
- The debugger of Lua scripts.

## Build

It needs x86-64 Linux and a bootstrapped checkout of Rattle. `RATTLE` is that checkout's `rattle` folder.

```sh
RATTLE=../rattle/rattle ./build.sh                 # proves everything and builds build/tour
RATTLE=../rattle/rattle ./build.sh my_program.rt   # the same for a program of yours
RATTLE=../rattle/rattle tests/run.sh               # runs the checks
```

The first build also proves Rattle's own library, which takes about 5 minutes and 10 GB of memory. Later ones take
about 3 minutes for this library. `--unproved` leaves the proofs out, and takes seconds.

`tests/run.sh` checks the client against a small stand-in for Redis that can also misbehave. If there is a
`redis-server`, or `REDIS_SERVER` names one, it also runs every command in RESP3 and RESP2, moves a slot of a cluster
that is in use, and fails over with and without Sentinel. Those servers are its own, on ports from 17000 on.
