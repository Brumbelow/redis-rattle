# Benchmarks

Commands per second. Higher is better, and the best of each column is bold.

| | One caller | Pipelines | 1 MB values | Thread pool | Async pool | Shared connection |
|---|--:|--:|--:|--:|--:|--:|
| rattle-redis | **58,500** | **1,646,000** | **7,970** | 94,700 | **386,000** | **1,027,000** |
| hiredis | 35,100 | 1,208,000 | 2,740 | - | - | 856,000 |
| redis-rs | 34,800 | 1,116,000 | 2,630 | 95,500 | 361,000 | 565,000 |
| go-redis | 27,900 | 1,005,000 | 6,070 | **218,000** | 218,000 | 363,000 |
| Jedis | 34,000 | 1,378,000 | 3,970 | 94,700 | 205,000 | - |
| Lettuce | 18,000 | 685,000 | 3,670 | 92,200 | 106,000 | 364,000 |
| node-redis | 29,300 | 665,000 | 4,210 | - | 162,000 | 513,000 |
| Valkey GLIDE | 12,800 | 417,000 | 2,910 | - | - | 253,000 |
| redis-py | 20,100 | 242,000 | 1,910 | 10,500 | 20,800 | - |

`-` means that the client has no such mode.

## Setup

- Half of the commands are `SET` and half are `GET`. Values have 100 bytes, except in the column for 1 MB.
- Pipelines have 100 commands. The pools and the shared connection serve 50 callers. The other columns have one.
- Each number is the median of 5 2-second runs, or 9 for the async pools, after a 1-second warm-up.
- Redis 8.12.2 ran on the same machine as the clients, without persistence: Intel Core i7-13700, Ubuntu 24.04 on WSL 2.

| Client | Version | Settings |
|---|---|---|
| rattle-redis | 0.1.1 | Proved build. A thread looks for its reply for up to 50 µs before it sleeps, which takes more processor time. Async: all callers on one thread. |
| hiredis | 1.5.1, GCC 13 | Shared: its async API, all callers on one thread |
| redis-rs | 1.8.6, Rust 1.100.1 | Threads: r2d2, without its `PING` before each use. Async: bb8, without its `PING`, on Tokio with all cores. Its results varied, so this is the best median of three. Shared: Tokio on one thread. |
| go-redis | 9.24.1, Go 1.26.10 | Callers are goroutines, so both pools are the same runs. Shared: automatic pipelining |
| Jedis | 8.1.0, Java 21 | Async: virtual threads |
| Lettuce | 7.9.0, Java 21 | With Netty's epoll. Async and shared: its async API |
| node-redis | 6.4.0, Node.js 26 | |
| Valkey GLIDE | 2.7.0, Node.js 26 | |
| redis-py | 8.2.1, Python 3.12 | With hiredis 3.5.0. Async: asyncio |
