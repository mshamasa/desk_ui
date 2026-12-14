# Connection.zig

One connection to the D-Bus system bus. For now it opens and authenticates only.

## openSystem(gpa, io, env value)

```
openSystem(gpa, io, DBUS_SYSTEM_BUS_ADDRESS or null)        → Connection
├─ address.systemBusPath(env value)                          → SocketPath
│  └─ for each address in the list
│     ├─ unixPathValue(address)                              → escaped path | null
│     └─ unescape(escaped)                                   → SocketPath | BadPath (skip)
├─ connectSocket(io, path)                                   → Stream
├─ gpa.alloc × 2                                             → read and write buffers
├─ stream.reader, stream.writer                              → Stream.Reader, Stream.Writer
└─ handshake(reader, writer)                                 → Guid
   ├─ auth.authenticate(reader, writer, getuid())            → Guid
   │  ├─ sendAuthExternal(w, uid)                            "\0AUTH EXTERNAL <hex>\r\n"
   │  ├─ readReply(r)                                        → line
   │  ├─ guidFromReply(line)                                 → Guid | AuthFailed
   │  └─ sendBegin(w)                                        "BEGIN\r\n"
   └─ on ReadFailed / WriteFailed: streamFailed(stream err)  → Canceled | ConnectionLost
```

## deinit()

```
deinit()
├─ stream.close(io)
└─ gpa.free × 2
```
