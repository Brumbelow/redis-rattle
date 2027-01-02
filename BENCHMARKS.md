# Benchmarks

Commands per second. Higher is better, and the best of each row is bold.

| | rattle-redis | redis-rs | go-redis | Jedis | redis-py |
|---|--:|--:|--:|--:|--:|
| One caller | **35,600** | 34,900 | 27,900 | 34,100 | 20,200 |
| Pipelines of 100 commands | 1,306,000 | 1,117,000 | 1,012,000 | **1,389,000** | 242,000 |
| One caller, 1 MB values | 5,860 | 2,550 | **5,970** | 3,790 | 1,930 |
| 50 callers, connection pool | 96,200 | 95,800 | **217,000** | 94,800 | 10,500 |
| 50 callers, one shared connection | **671,000** | 565,000 | 363,000 | - | - |

`-` means that the client can't share a connection between callers.

## Setup

- Half of the commands are `SET` and half are `GET`, with values of 100 bytes unless the row says otherwise.
- Each number is the median of 5 2-second runs, after a 1-second warm-up.
- Redis 8.12.2 ran on the same machine as the clients, without persistence: Intel Core i7-13700, Ubuntu 24.04 on WSL 2.

| Client | Version | Settings |
|---|---|---|
| rattle-redis | Commit `cd83c02` | Proved build |
| redis-rs | 1.8.6, Rust 1.100.1 | Pool: r2d2, without its `PING` before each use. Shared: Tokio on one thread. |
| go-redis | 9.24.1, Go 1.26.10 | Shared: automatic pipelining |
| Jedis | 8.1.0, Java 21 | |
| redis-py | 8.2.1, Python 3.12 | With hiredis 3.5.0 |
