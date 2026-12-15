//! An `Io.Reader` over a socket whose reads stop at a deadline. std's `Stream.Reader` waits
//! forever; a call must not.
//!
//! When a read fails, `interface` returns `error.ReadFailed` and `err` holds the cause, as with
//! std's readers: `error.Timeout`, `error.Canceled`, or a socket error.
const SocketReader = @This();

const std = @import("std");
const Io = std.Io;

/// As many buffers as std's `Stream.Reader` gives one read.
const max_iovecs_len = 8;

io: Io,
stream: Io.net.Stream,
interface: Io.Reader,
/// Reads after this fail with `error.Timeout`. `.none` waits forever.
deadline: Io.Timeout = .none,
err: ?Error = null,

pub const Error = Io.Operation.NetRead.Error || Io.OperateTimeoutError;

pub fn init(io: Io, stream: Io.net.Stream, buffer: []u8) SocketReader {
    return .{
        .io = io,
        .stream = stream,
        .interface = .{
            .vtable = &.{ .stream = streamImpl, .readVec = readVec },
            .buffer = buffer,
            .seek = 0,
            .end = 0,
        },
    };
}

fn streamImpl(io_r: *Io.Reader, io_w: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
    const dest = limit.slice(try io_w.writableSliceGreedy(1));
    var data: [1][]u8 = .{dest};
    const n = try readVec(io_r, &data);
    io_w.advance(n);
    return n;
}

fn readVec(io_r: *Io.Reader, data: [][]u8) Io.Reader.Error!usize {
    const r: *SocketReader = @alignCast(@fieldParentPtr("interface", io_r));
    var iovecs_buffer: [max_iovecs_len][]u8 = undefined;
    const dest_n, const data_size = try io_r.writableVector(&iovecs_buffer, data);
    const op: Io.Operation = .{ .net_read = .{ .socket_handle = r.stream.socket.handle, .data = iovecs_buffer[0..dest_n] } };
    const done = r.io.operateTimeout(op, r.deadline) catch |err| return r.fail(err);
    const result = done.net_read catch |err| return r.fail(err);
    if (result.data_len == 0) return error.EndOfStream;
    // The read also filled the reader's own buffer, past what the caller asked for.
    if (result.data_len > data_size) {
        io_r.end += result.data_len - data_size;
        return data_size;
    }
    return result.data_len;
}

fn fail(r: *SocketReader, err: Error) error{ReadFailed} {
    r.err = err;
    return error.ReadFailed;
}
