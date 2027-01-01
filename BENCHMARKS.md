# Benchmarks

Commands per second. Higher is better, and the best of each row is bold.

| | redis-rattle | redis-rs | go-redis | Jedis | redis-py |
|---|--:|--:|--:|--:|--:|
| One caller | **34,500** | 33,900 | 27,600 | 32,800 | 19,300 |
| Pipelines of 100 commands | 1,269,000 | 1,080,000 | 979,000 | **1,338,000** | 236,000 |
| One caller, 1 MB values | **6,040** | 2,510 | 5,870 | 3,760 | 1,870 |
| 50 callers, connection pool | 94,900 | 95,200 | **198,000** | 88,900 | 9,850 |
| 50 callers, one shared connection | **653,000** | 548,000 | 341,000 | - | - |

`-` means that the client can't share a connection between callers.

## Setup

- Half of the commands are `SET` and half are `GET`, with values of 100 bytes unless the row says otherwise.
- Each number is the median of 5 2-second runs, after a 1-second warm-up.
- Redis 8.12.2 ran on the same machine as the clients, without persistence: Intel Core i7-13700, Ubuntu 24.04 on WSL 2.

| Client | Version | Settings |
|---|---|---|
| redis-rattle | Commit `2d93b29` | Built with `--unproved` |
| redis-rs | 1.8.6, Rust 1.100.1 | Pool: r2d2, without its `PING` before each use. Shared: Tokio on one thread. |
| go-redis | 9.24.1, Go 1.26.10 | Shared: automatic pipelining |
| Jedis | 8.1.0, Java 21 | |
| redis-py | 8.2.1, Python 3.12 | With hiredis 3.5.0 |
