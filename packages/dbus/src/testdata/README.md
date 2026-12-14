# testdata

Real messages from the system bus, for the tests at the end of `message.zig`.

| File | What it is |
|---|---|
| `hello_reply.bin` | The bus's reply to `Hello`: our unique name. |
| `name_acquired.bin` | The `NameAcquired` signal the bus sends after `Hello`. |
| `nm_get_all_reply.bin` | NetworkManager's reply to `Properties.GetAll` on `/org/freedesktop/NetworkManager`. |

To capture them again, run `zig build capture` in `packages/dbus` (see `tools/capture.zig`). It
sends `Hello` and `GetAll` only; nothing on the system changes. The tests do not depend on the
machine, so any capture works.

Check what the files hold before you commit them. `capture` prints each property of the
`GetAll` reply: the NetworkManager version, device paths and connection paths. It holds no SSIDs
or addresses.
