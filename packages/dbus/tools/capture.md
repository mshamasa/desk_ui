# capture.zig

A dev tool. It saves real system-bus messages in `src/testdata` for the tests.

## main

```
main(init)                                        → exit code
├─ outDirPath(args)                               → path (src/testdata, or -Dcapture-dir)
├─ Dir.createDirPathOpen(path)                    → Dir
├─ Connection.openSystem(gpa, io, env)            → Connection
├─ call(conn, helloHeader(), "")                  → Exchange (reply, first signal)
├─ getAllBody(gpa)                                → body
├─ call(conn, getAllHeader(), body)               → Exchange
│  ├─ message.encode(header, body)                → bytes; write, flush
│  └─ loop: readMessage(conn)                     → bytes
│           ├─ peek 16, message.totalLength       → length
│           └─ readAllocAll(length)               → bytes
│     message.decode(bytes) → Message; stop at our reply_serial; keep the first signal
├─ save × 3                                       hello_reply, name_acquired, nm_get_all_reply
└─ printProperties(GetAll reply)                  each key, type, short value
```
