# Benchmarks

Commands per second. Higher is better, and the best of each row is bold.

| | rattle-redis | redis-rs | go-redis | Jedis | redis-py |
|---|--:|--:|--:|--:|--:|
| One caller | **58,200** | 34,400 | 28,000 | 33,900 | 20,100 |
| Pipelines of 100 commands | **1,644,000** | 1,108,000 | 995,000 | 1,374,000 | 241,000 |
| One caller, 1 MB values | **7,960** | 2,650 | 5,800 | 3,820 | 1,880 |
| 50 threads, connection pool | 95,000 | 96,300 | **217,000** | 95,200 | 10,600 |
| 50 async callers, connection pool | **390,000** | 361,000 | 217,000 | 205,000 | 20,800 |
| 50 callers, one shared connection | **1,027,000** | 565,000 | 359,000 | - | - |

`-` means that the client can't share a connection between callers.

## Setup

- Half of the commands are `SET` and half are `GET`, with values of 100 bytes unless the row says otherwise.
- Each number is the median of 5 2-second runs, after a 1-second warm-up.
- Redis 8.12.2 ran on the same machine as the clients, without persistence: Intel Core i7-13700, Ubuntu 24.04 on WSL 2.

| Client | Version | Settings |
|---|---|---|
| rattle-redis | 0.1.1 | Proved build. A thread looks for its reply for up to 50 µs before it sleeps, which takes more processor time. Async: all callers on one thread. |
| redis-rs | 1.8.6, Rust 1.100.1 | Pool: r2d2, without its `PING` before each use. Async: bb8, without its `PING`, on Tokio with all cores. Shared: Tokio on one thread. |
| go-redis | 9.24.1, Go 1.26.10 | Callers are goroutines, so both pool rows are the same run. Shared: automatic pipelining |
| Jedis | 8.1.0, Java 21 | Async: virtual threads |
| redis-py | 8.2.1, Python 3.12 | With hiredis 3.5.0. Async: asyncio |
