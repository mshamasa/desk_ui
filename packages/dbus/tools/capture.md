# capture.zig

A dev tool. It saves real system-bus messages in `src/testdata` for the tests.

It does not use `Connection`: `Connection.open` sends `Hello` itself, and the tool wants the raw
reply. So it has its own small connection, `RawBus`.

## main

```
main(init)                                        → exit code
├─ outDirPath(args)                               → path (src/testdata, or -Dcapture-dir)
├─ Dir.createDirPathOpen(path)                    → Dir
├─ RawBus.open(env)                               connect, auth (no Hello)
│  ├─ address.systemBusPath(env)                  → SocketPath
│  ├─ UnixAddress.connect                         → Stream
│  └─ auth.authenticate(reader, writer, uid)      → Guid
├─ call(bus, helloHeader(), "")                   → Exchange (reply, first signal)
├─ getAllBody(gpa)                                → body
├─ call(bus, getAllHeader(), body)                → Exchange
│  ├─ message.encode(header, body)                → bytes; write, flush
│  └─ loop: readMessage(bus)                      → bytes
│           ├─ peek 16, message.totalLength       → length
│           └─ readAllocAll(length)               → bytes
│     message.decode(bytes) → Message; stop at our reply_serial; keep the first signal
├─ save × 3                                       hello_reply, name_acquired, nm_get_all_reply
└─ printProperties(GetAll reply)                  each key, type, short value
```
