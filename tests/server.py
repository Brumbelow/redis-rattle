"""A small stand-in for Redis, which can also misbehave. It prints its port, and stops when its input ends."""

import fnmatch
import os
import socketserver
import sys
import threading
import time


class Error(Exception):
    pass


lock = threading.RLock()
keys, versions, subscribers = {}, {}, []


def bulk(data):
    return b"$%d\r\n%s\r\n" % (len(data), data)


def reply(value):
    if value is None:
        return b"_\r\n"
    if isinstance(value, bool):
        return b"#t\r\n" if value else b"#f\r\n"
    if isinstance(value, int):
        return b":%d\r\n" % value
    if isinstance(value, float):
        return b",%r\r\n" % value if value % 1 else b",%d\r\n" % value
    if isinstance(value, str):
        return b"+%s\r\n" % value.encode()
    if isinstance(value, bytes):
        return bulk(value)
    if isinstance(value, dict):
        return b"%%%d\r\n" % len(value) + b"".join(reply(k) + reply(v) for k, v in value.items())
    if isinstance(value, set):
        return b"~%d\r\n" % len(value) + b"".join(map(reply, sorted(value)))
    return b"*%d\r\n" % len(value) + b"".join(map(reply, value))


def push(*items):
    return b">%d\r\n" % len(items) + b"".join(map(reply, items))


def get(key, kind):
    value = keys.get(key)
    if value is not None and not isinstance(value, kind):
        raise Error("WRONGTYPE Operation against a key holding the wrong kind of value")
    return value


def put(key, value):
    versions[key] = versions.get(key, 0) + 1
    if value:
        keys[key] = value
    else:
        keys.pop(key, None)


def number(data):
    try:
        return int(data)
    except ValueError:
        raise Error("ERR value is not an integer or out of range")


expiring = {}


def run(name, args):
    if name == "PING":
        return "PONG"
    if name == "SET":
        options = [a.upper() for a in args[2:]]
        if b"NX" in options and args[0] in keys:
            return None
        if b"PX" in options:
            expiring[args[0]] = number(options[options.index(b"PX") + 1])
        elif b"KEEPTTL" not in options:
            expiring.pop(args[0], None)
        put(args[0], b"")
        keys[args[0]] = args[1]
        return "OK"
    if name == "GET":
        return get(args[0], bytes)
    if name == "MGET":
        return [keys.get(k) if isinstance(keys.get(k), bytes) else None for k in args]
    if name == "DEL":
        found = [k for k in args if k in keys]
        for key in found:
            put(key, None)
        return len(found)
    if name == "EXISTS":
        return sum(k in keys for k in args)
    if name == "PEXPIRE":
        if args[0] in keys:
            expiring[args[0]] = number(args[1])
        return int(args[0] in keys)
    if name in ("PTTL", "TTL"):
        left = -2 if args[0] not in keys else expiring.get(args[0], -1)
        return left // 1000 if name == "TTL" and left > 0 else left
    if name == "KEYS":
        return [k for k in keys if fnmatch.fnmatchcase(k.decode("latin-1"), args[0].decode())]
    if name == "INCR":
        return run("INCRBY", [args[0], b"1"])
    if name == "INCRBY":
        total = number(get(args[0], bytes) or b"0") + number(args[1])
        put(args[0], b"%d" % total)
        return total
    if name == "SCAN":
        found = sorted(k for k in keys if fnmatch.fnmatchcase(k.decode("latin-1"), args[2].decode()))
        start = number(args[0])
        end = start + 2
        return [b"0" if end >= len(found) else b"%d" % end, found[start:end]]
    if name == "HSET":
        table = dict(get(args[0], dict) or {})
        before = len(table)
        table.update(zip(args[1::2], args[2::2]))
        put(args[0], table)
        return len(table) - before
    if name == "HGET":
        return (get(args[0], dict) or {}).get(args[1])
    if name == "HGETALL":
        return get(args[0], dict) or {}
    if name == "HDEL":
        table = dict(get(args[0], dict) or {})
        gone = [table.pop(f) for f in args[1:] if f in table]
        put(args[0], table)
        return len(gone)
    if name in ("LPUSH", "RPUSH"):
        items = list(get(args[0], list) or [])
        items = args[:0:-1] + items if name == "LPUSH" else items + args[1:]
        put(args[0], items)
        return len(items)
    if name in ("LPOP", "RPOP"):
        items = list(get(args[0], list) or [])
        item = items.pop(0 if name == "LPOP" else -1) if items else None
        put(args[0], items)
        return item
    if name == "LRANGE":
        items, first, last = get(args[0], list) or [], number(args[1]), number(args[2])
        return items[first : last + 1 if last != -1 else None]
    if name in ("SADD", "SREM"):
        members = set(get(args[0], set) or ())
        after = members | set(args[1:]) if name == "SADD" else members - set(args[1:])
        put(args[0], after)
        return abs(len(after) - len(members))
    if name == "SMEMBERS":
        return get(args[0], set) or set()
    if name == "SISMEMBER":
        return int(args[1] in (get(args[0], set) or ()))
    if name == "ZADD":
        table = dict(get(args[0], dict) or {})
        before = len(table)
        table.update((member, float(score)) for score, member in zip(args[1::2], args[2::2]))
        put(args[0], table)
        return len(table) - before
    if name == "ZSCORE":
        return (get(args[0], dict) or {}).get(args[1])
    if name == "ZRANGE":
        return [list(p) for p in sorted((get(args[0], dict) or {}).items(), key=lambda p: p[1])]
    if name == "PUBLISH":
        count = 0
        for client in subscribers:
            for channel in client.channels:
                if channel == args[0]:
                    client.send(push(b"message", channel, args[1]))
                    count += 1
            for pattern in client.patterns:
                if fnmatch.fnmatchcase(args[0].decode(), pattern.decode()):
                    client.send(push(b"pmessage", pattern, args[0], args[1]))
                    count += 1
        return count
    raise Error("ERR unknown command '%s'" % name)


class Client(socketserver.StreamRequestHandler):
    def setup(self):
        super().setup()
        self.channels, self.patterns, self.queue, self.watched = [], [], None, {}
        self.is_slow = False

    def send(self, data):
        with lock:
            # In pieces, so that replies are split in every way.
            size = 1 if self.is_slow else len(data)
            for i in range(0, len(data), max(size, 1)):
                self.request.sendall(data[i : i + size])

    def read(self):
        line = self.rfile.readline()
        if not line:
            return None
        assert line[:1] == b"*" and line[-2:] == b"\r\n", line
        args = []
        for _ in range(int(line[1:])):
            size = self.rfile.readline()
            assert size[:1] == b"$" and size[-2:] == b"\r\n", size
            args.append(self.rfile.read(int(size[1:])))
            assert self.rfile.read(2) == b"\r\n"
        return args

    def handle(self):
        try:
            while (args := self.read()) is not None:
                name = args[0].decode().upper()
                try:
                    self.answer(name, args[1:])
                except Error as error:
                    self.send(b"-%s\r\n" % str(error).encode())
        except (ConnectionError, StopIteration):
            pass

    def answer(self, name, args):
        if name == "HELLO":
            if len(args) > 1 and args[2:] != [b"default", b"p@ss"]:
                raise Error("WRONGPASS invalid username-password pair or user is disabled.")
            return self.send(reply({b"server": b"redis", b"proto": 3}))
        if name == "SELECT":
            return self.send(reply("OK"))
        # ---- Ways to misbehave
        if name == "RAW":
            return self.send(args[0])
        if name == "BYTEWISE":
            self.is_slow = True
            return self.send(reply("OK"))
        if name == "LATE":
            time.sleep(number(args[0]) / 1000)
            return self.send(reply(args[1]))
        if name == "HANGUP":
            raise StopIteration
        if name == "NOISY":
            return self.send(push(b"invalidate", None) + reply("OK") if len(args) == 0 else args[0])
        # ----
        if name in ("SUBSCRIBE", "PSUBSCRIBE", "UNSUBSCRIBE", "PUNSUBSCRIBE"):
            wanted = self.patterns if name[0] == "P" else self.channels
            with lock:
                for channel in args:
                    wanted.remove(channel) if "UN" in name else wanted.append(channel)
                    if self not in subscribers:
                        subscribers.append(self)
                    self.send(push(name.lower().encode(), channel, len(self.channels) + len(self.patterns)))
            return
        if name == "MULTI":
            self.queue = []
            return self.send(reply("OK"))
        if name == "WATCH":
            self.watched = {k: versions.get(k, 0) for k in args}
            return self.send(reply("OK"))
        if name == "EXEC":
            queue, self.queue = self.queue, None
            with lock:
                changed = any(versions.get(k, 0) != v for k, v in self.watched.items())
                self.watched = {}
                if queue is None:
                    raise Error("ERR EXEC without MULTI")
                if changed:
                    return self.send(reply(None))
                self.send(b"*%d\r\n" % len(queue) + b"".join(self.outcome(*command) for command in queue))
            return
        if self.queue is not None:
            self.queue.append((name, args))
            return self.send(reply("QUEUED"))
        self.send(self.outcome(name, args))

    def outcome(self, name, args):
        try:
            with lock:
                return reply(run(name, args))
        except Error as error:
            return b"-%s\r\n" % str(error).encode()

    def finish(self):
        with lock:
            if self in subscribers:
                subscribers.remove(self)
        super().finish()


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True


server = Server(("127.0.0.1", 0), Client)
print(server.server_address[1], flush=True)
threading.Thread(target=server.serve_forever, daemon=True).start()
sys.stdin.read()
os._exit(0)
