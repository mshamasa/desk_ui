# Connection.zig

One connection to a D-Bus bus: open it (auth, then `Hello`), make calls, close it. One call at a
time. After `Timeout`, `Canceled` or `ConnectionLost` the connection is broken: open a new one.

## openSystem(gpa, io, env value)

```
openSystem(gpa, io, DBUS_SYSTEM_BUS_ADDRESS or null)        → Connection
├─ address.systemBusPath(env value)                          → SocketPath
│  └─ for each address in the list
│     ├─ unixPathValue(address)                              → escaped path | null
│     └─ unescape(escaped)                                   → SocketPath | BadPath (skip)
└─ open(gpa, io, path)                                       → Connection
```

## open(gpa, io, path)

Tests call it directly, with a fake bus's path.

```
open(gpa, io, path)                                          → Connection
├─ connectSocket(io, path)                                   → Stream
├─ gpa.alloc × 2                                             → read and write buffers
├─ SocketReader.init, stream.writer                          → reader (with deadline), writer
├─ handshake(reader, writer)                                 → Guid
│  ├─ auth.authenticate(reader, writer, getuid())            → Guid
│  │  ├─ sendAuthExternal(w, uid)                            "\0AUTH EXTERNAL <hex>\r\n"
│  │  ├─ readReply(r)                                        → line
│  │  ├─ guidFromReply(line)                                 → Guid | AuthFailed
│  │  └─ sendBegin(w)                                        "BEGIN\r\n"
│  └─ on ReadFailed / WriteFailed: authStreamFailed(err)     → Canceled | ConnectionLost
└─ hello()                                                   → unique name (owned)
   └─ call(Hello)                                            → Reply; body "s"
```

## call(Call, options)

```
call(c, options)                                             → Reply | CallError
├─ broken?                                                   yes: ConnectionLost
├─ nextSerial()                                              → serial
├─ send(c, serial)
│  ├─ message.encode(header, body)                           → bytes | InvalidCall
│  └─ writer: writeAll, flush                                on failure: streamFailed
├─ reader.deadline = now + options.timeout
└─ loop
   ├─ readMessage(member)                                    → bytes
   │  ├─ reader.peek(16)                                     on failure: readFailed
   │  ├─ message.totalLength(first 16)                       → length | InvalidMessage (broken)
   │  └─ reader.readAllocAll(length)                         → bytes
   ├─ message.decode(bytes)                                  → Message | InvalidMessage (broken)
   └─ isReplyTo(message, serial)?                            yes: return Reply; no: drop, loop
```

Failures of the stream:

```
readFailed(member, err)                                      → CallError
├─ EndOfStream                                               → ConnectionLost (broken)
└─ else: streamFailed(member, reader.err)
   streamFailed(member, err)                                 → CallError (always broken)
   ├─ Canceled                                               → Canceled
   ├─ Timeout                                                → Timeout
   └─ else                                                   → ConnectionLost
```

## Reply

```
reply.errorName()                                            → D-Bus error name | null
reply.errorMessage()                                         → the error's text | null
reply.bodyDecoder()                                          → Decoder
reply.deinit()                                               frees the bytes
```

## deinit()

```
deinit()
├─ stream.close(io)
└─ gpa.free × 3                                              buffers, unique name
```

## SocketReader (SocketReader.zig)

An `Io.Reader` over the socket. Each read uses `io.operateTimeout` with `deadline`.

```
reader.interface.peek / take / readAllocAll
└─ readVec
   └─ io.operateTimeout(net_read, deadline)                  → bytes | ReadFailed (err: Timeout, Canceled, …)
```
