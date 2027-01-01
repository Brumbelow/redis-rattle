# redis-rattle

[![Tests](https://github.com/Brumbelow/redis-rattle/actions/workflows/tests.yml/badge.svg)](https://github.com/Brumbelow/redis-rattle/actions/workflows/tests.yml)

A Redis® client for [Rattle](https://github.com/anthropics/rattle). Experimental.

[Installation](#installation) | [Supported Redis versions](#supported-redis-versions) | [Usage](#usage) |
[Async](#async) | [TLS](#tls)

[How does it compare?](BENCHMARKS.md)

## Installation

Start a Redis with Docker:

```bash
docker run -p 6379:6379 -it redis:latest
```

To see the client at work, run `tour` from the
[latest release](https://github.com/Brumbelow/redis-rattle/releases/latest). It is
[examples/tour.rt](examples/tour.rt), proved and built for x86-64 Linux, and doesn't need Rattle:

```bash
curl -LO https://github.com/Brumbelow/redis-rattle/releases/latest/download/tour
chmod +x tour
./tour
```

To build your own program with the library, get the release's source. This needs x86-64 Linux and a bootstrapped
checkout of Rattle, whose `rattle` folder is `RATTLE`:

```bash
curl -L https://github.com/Brumbelow/redis-rattle/archive/refs/tags/v0.1.0.tar.gz | tar xz
cd redis-rattle-0.1.0
RATTLE=../rattle/rattle ./build.sh my_program.rt
```

The program is then `build/my_program`. Without a name it builds [examples/tour.rt](examples/tour.rt).

Each build proves that the library is memory safe, sends commands exactly as they were given, and finds the exact end
of each reply. That takes about 10 minutes and 11 GB of memory, and 5 minutes more the first time. `--unproved` leaves
it out and takes seconds. `tests/run.sh` runs the tests, on servers of its own if there is a `redis-server`.

## Supported Redis versions

| Redis | |
|---|---|
| 8.0 to 8.12 | Every command, also of the modules. |
| 7.0 to 7.4 | Every command. |
| 6.2 and older | Not tested. No clusters. |

Each minor version from 7.0 on is [tested](.github/workflows/tests.yml) with its latest patch.

It speaks RESP3, or RESP2 with a server that is too old for it.

## Usage

### Basic example

```rust
use redis::{Client, Commands};

let mut client = Client::open("redis://localhost:6379")?;
client.set("foo", "bar")?;
let foo: Option<String> = client.get("foo")?;
```

The caller picks the type of a reply: text, bytes, numbers, lists, maps, tuples and options. `Options` has the settings
of a connection, which can also be a Unix socket.

If a connection fails, it is closed for good, so a late reply can't reach the wrong caller. The command that was under
way may have run or not, and isn't sent again.

### Connection pools

A `Pool` shares connections between threads, and replaces those that fail.

```rust
let pool = Pool::new(Options::parse("redis://localhost:6379")?, 10);
let foo: Option<String> = pool.get(Duration::from_secs(1))?.get("foo")?;
```

### Redis commands

Every [command](https://redis.io/commands) is a method with the command's own name. Those of the modules, such as JSON
and search, are in `ModuleCommands`. `cmd` makes any other:

```rust
use redis::{Connection, cmd};

let foo: String = client.query(&cmd("GET").arg("foo"))?;
```

### Pipelines

```rust
let (a, b): (i64, i64) = pipe().incr("a").incrby("b", 5).query(&mut client)?;
```

`transaction` in place of `query` wraps them in `MULTI` and `EXEC`.

### PubSub

```rust
let mut subscriber = Subscriber::open("redis://localhost:6379")?;
subscriber.subscribe(&["my-first-channel", "my-second-channel"])?;
let message = subscriber.next()?;
```

### More

- `Cluster` follows keys that move, splits commands such as `mget` between nodes, and can read from replicas.
- `Sentinel` finds a master and its replicas, and a pool can follow it.
- `Script` and `Lock` are for Lua scripts and locks, and `Debugger` steps through a script.
- `scan_all` goes through all keys, fields or members.
- `Cached` remembers replies until their keys change.
- `Monitor` sees every command.

## Async

`redis::asynchronous` has the same client for async code, except for the debugger. Its commands need no trait.

```rust
use redis::asynchronous::{Client, block_on};

block_on(async {
    let mut client = Client::open("redis://localhost:6379").await?;
    client.set("foo", "bar").await?;
    client.get::<String, _>("foo").await
})?;
```

Any executor can run it. `block_on`, `join_all`, `timeout` and `sleep` are a small one.

`Shared` is one connection for any number of tasks and threads at once:

```rust
let shared = Shared::open("redis://localhost:6379").await?;
let counts = join_all(vec![shared.incr("a"), shared.incr("b"), shared.incr("c")]).await;
```

It refuses commands that others would notice, such as `SELECT`, `WATCH` and `BLPOP`. If the connection fails, the next
command makes a new one. `SharedCluster` is the same for a cluster, with one connection to each node.
[examples/together.rt](examples/together.rt) has more.

## TLS

The `redis_tls` crate in [tls](tls) encrypts connections with OpenSSL 3, and works for everything above.

```rust
let mut client = Client::connect(&redis_tls::parse("rediss://redis.example.com")?)?;
```

`TlsOptions` takes an authority and a certificate of your own. Such programs are built with
`./build.sh --tls my_program.rt`, which needs a C compiler and `libssl-dev`. Their proof doesn't cover the C.

## License

[MIT](LICENSE)

This project isn't endorsed, supported or certified by Redis. Redis is a registered trademark of Redis Ltd. Any rights
therein are reserved to Redis Ltd.
