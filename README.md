# redis-rattle

A Redis client for [Rattle](https://github.com/anthropics/rattle). Experimental.

```rust
use redis::{Client, Commands, pipe};

let mut client = Client::open("redis://localhost")?;
client.set("greeting", "hello")?;
let greeting: Option<String> = client.get("greeting")?;

let (a, b): (i64, i64) = pipe().incr("a").incrby("b", 5).query(&mut client)?;
```

- Every command of Redis, up to 8.12, is a method with the command's own name, on connections and on pipelines. `cmd`
  makes any other.
- `ModuleCommands` has those of the modules that come with Redis 8: JSON, search, time series, Bloom and Cuckoo filters,
  and the sketches.
- The caller picks the type of a reply: text, bytes, numbers, lists, maps, tuples and options.
- `Client` is one connection, by TCP or a Unix socket. It speaks RESP3, or RESP2 with a server that is too old for it.
- `Pool` shares connections between threads.
- `Cluster` sends each command to the node that has its key, follows keys that move, splits commands such as `mget`
  between nodes, and can read from replicas. It needs Redis 7.
- `Sentinel` finds a master and its replicas, and a pool can follow it.
- `Subscriber` receives published messages, and `Monitor` sees every command.
- `Script` and `Lock` are for Lua scripts and locks, and `scan_all` goes through all keys, fields or members.
- `Cached` remembers replies until the server says that their keys have changed.
- `Debugger` steps through a Lua script on the server, with breakpoints and the values of its variables.

[examples/tour.rt](examples/tour.rt) uses some of them.

## Async

`redis::asynchronous` has the same client for async code, with the same names. Its commands need no trait, and only the
debugger is missing there.

```rust
use redis::asynchronous::{Client, block_on, join_all};

async fn count(name: &str) -> redis::Result<i64> {
    let mut client = Client::open("redis://localhost").await?;
    client.incr(name).await
}

let counts = block_on(join_all(vec![count("a"), count("b"), count("c")]));
```

[examples/together.rt](examples/together.rt) is a longer one.

Any executor can run its futures. The library has a small one of its own: `block_on`, `join_all`, `timeout` and `sleep`.
A thread that the library starts waits for all sockets, and each new connection takes a thread until it is made.

A future can be dropped at any time. If its command was already on the way, that connection is closed, so its reply
can't reach anybody else. Commands take turns on a `Client`, so tasks that run at the same time need one each, a `Pool`,
or a `Shared` connection.

`Shared` is one connection for any number of tasks and threads at once. Its commands don't borrow it, and those that are
asked for at the same time are sent together.

```rust
use redis::asynchronous::Shared;

let shared = Shared::open("redis://localhost").await?;
let counts = join_all(vec![shared.incr("a"), shared.incr("b"), shared.incr("c")]).await;

let mut mine = shared.clone();   // The same connection, for a pipeline or another task.
let (a, b): (i64, i64) = pipe().incr("a").incr("b").query_async(&mut mine).await?;
```

If one of its commands is dropped, the others go on, and the reply is thrown away when it comes. If the connection
fails, every command that waits for a reply gets the error, and the next one makes a new connection. Commands that would
change the connection for the others, such as `SELECT` and `WATCH`, are refused, and so are those that hold it up, such
as `BLPOP`. Transactions work.

A function for any kind of connection takes a `&mut C` with `C: redis::asynchronous::Connection`. It can `query` with
`cmd`, or with a pipeline, which has every command as a method.

## TLS

The `redis_tls` crate in [tls](tls) encrypts connections with OpenSSL. Its `Options` work for everything above.

```rust
use redis_tls::TlsOptions;

let mut client = Client::connect(&redis_tls::parse("rediss://redis.example.com")?)?;

// With an authority and a certificate of your own.
let tls = TlsOptions {
    authorities: Some("ca.crt".to_string()),
    certificate: Some("client.crt".to_string()),
    key: Some("client.key".to_string()),
    ..TlsOptions::default()
};
let mut cluster = Cluster::connect(&tls.parse("rediss://10.0.0.1")?, vec!["10.0.0.1:6379".to_string()])?;
```

It speaks TLS 1.2 and 1.3. The server's certificate has to be from an authority that is trusted, and for the host that
the connection goes to, or else nothing is sent. The nodes of a cluster and the servers behind a sentinel are checked by
the addresses that those give.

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

- Everything in `redis` is memory safe. It has no `unsafe` and no C, so a program's proof covers its whole executable.
- `encode` writes exactly the bytes of the command that it was given, whatever its arguments hold. See
  [specs/Wire.antt](specs/Wire.antt).
- `Ledger` numbers replies in the order of their commands, gives out no number twice, and gives none after it is
  closed. That holds too when commands are sent before earlier ones have their replies, as `Shared` does.
- `Scanner` finds the exact end of a reply, however its bytes are split between reads and whatever comes after them. It
  never waits for more once the whole reply is there, and never refuses a valid one of up to 2^40 bytes. See
  [specs/Reply.antt](specs/Reply.antt).

The rest is tested and not proved: turning a reply's bytes into a value, and the code that connects these parts.

A program with `redis_tls` contains C: OpenSSL, and [tls/src/openssl.c](tls/src/openssl.c), which calls it. Its proof
covers only the Rattle code and not the executable, and takes on trust that the C is safe. The build lists each such
function in `build/NAME.axioms`. That C never touches a socket and gives out no pointers.

## Build

It needs x86-64 Linux and a bootstrapped checkout of Rattle. `RATTLE` is that checkout's `rattle` folder.

```sh
RATTLE=../rattle/rattle ./build.sh                 # proves everything and builds build/tour
RATTLE=../rattle/rattle ./build.sh my_program.rt   # the same for a program of yours
RATTLE=../rattle/rattle ./build.sh --tls my_program.rt   # and for one that uses redis_tls
RATTLE=../rattle/rattle tests/run.sh               # runs the checks
```

`--tls` needs a C compiler and OpenSSL 3 with its headers, which are `libssl-dev` on Ubuntu.

The first build also proves Rattle's own library, which takes about 5 minutes and 10 GB of memory. Later ones take
about 8 minutes for this library. `--unproved` leaves the proofs out, and takes seconds.

`tests/run.sh` checks the client against a small stand-in for Redis that can also misbehave. If there is a
`redis-server`, or `REDIS_SERVER` names one, it also runs every command in RESP3 and RESP2, moves a slot of a cluster
that is in use, fails over with and without Sentinel, drops async commands at random moments, loses shared connections,
and uses TLS with right and wrong certificates. Those servers are its own, on ports from 17000 on. They load the modules
in `REDIS_MODULES`, or else `/usr/lib/redis/modules`, if there are any. It passes with Redis 7.0.15 and 8.12.2.

## License

[MIT](LICENSE)
