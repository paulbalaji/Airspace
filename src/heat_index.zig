// Disposable summaries of complete replay intervals. Bump this when tick
// semantics, cell layout or sampling rules change independently of the map.
const std = @import("std");
const replay = @import("replay.zig");
const map = @import("heatmap.zig");
const ids = @import("data/sweep_ids.zig");
const Kind = @import("sim.zig").Kind;
const Io = std.Io;
const Hash = std.hash.Wyhash;

pub const magic = "AIRHEAT1";

fn key(kind: Kind, tick: usize, len: usize, hash: u64) u64 {
    const city = if (kind == .lisbon) ids.lisbon else ids.london;
    return Hash.hash(city, std.mem.asBytes(&[_]u64{ @backingInt(kind), tick, len, hash }));
}

pub fn checksum(kind: Kind, tick: usize, len: usize, hash: u64, payload: []const u8) u64 {
    return Hash.hash(key(kind, tick, len, hash), payload);
}

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const path = args.next() orelse {
        std.debug.print("usage: zig build heatmap-index -- FILE\n", .{});
        return error.MissingPath;
    };
    if (args.next() != null) return error.UnexpectedArgument;
    const source = try replay.Source.open(init.io, .cwd(), path);
    defer source.close();
    switch (source.kind) {
        inline else => |kind| try map.buildIndex(kind.model(), source, init.arena.allocator()),
    }
}

pub const Builder = struct {
    writer: *Io.Writer,
    grid: map.Grid = @splat(@splat(.{})),
    seed: u64 = undefined,
};

pub fn flushGrid(writer: *Io.Writer, grid: *map.Grid, seed: u64, output: *Io.Writer.Allocating, window: []u8) !void {
    const bytes = std.mem.asBytes(grid);
    const payload = try replay.compress(bytes, output, window);
    try replay.block(writer, bytes.len, payload, Hash.hash(seed, bytes));
    grid.* = @splat(@splat(.{}));
}

pub const Index = struct {
    source: replay.Source,
    checkpoints: []const replay.Block,
    sidecar: replay.Source,
    blocks: []replay.Block,
    alloc: std.mem.Allocator,

    pub fn open(playback: anytype, alloc: std.mem.Allocator) !Index {
        const source = playback.source;
        if (source.version < 3 or source.end < replay.interval) return error.NoIndex;
        const name = try std.fmt.allocPrint(alloc, "{s}.heatmap", .{source.path});
        defer alloc.free(name);
        var sidecar = source;
        sidecar.file = try source.dir.openFile(source.io, name, .{});
        errdefer sidecar.close();
        var header: [magic.len]u8 = undefined;
        try sidecar.read(0, &header);
        if (!std.mem.eql(u8, &header, magic)) return error.InvalidIndex;
        const blocks = try alloc.alloc(replay.Block, source.end / replay.interval);
        errdefer alloc.free(blocks);
        var offset: u64 = magic.len;
        for (blocks) |*b| {
            b.* = try replay.Block.index(sidecar, &offset);
            if (b.len != @sizeOf(map.Grid)) return error.InvalidIndex;
        }
        if (offset != try sidecar.file.length(source.io)) return error.InvalidIndex;
        return .{ .source = source, .checkpoints = playback.blocks, .sidecar = sidecar, .blocks = blocks, .alloc = alloc };
    }

    pub fn deinit(self: *const Index) void {
        self.sidecar.close();
        self.alloc.free(self.blocks);
    }

    // Bind each grid to the exact checkpoint used to generate it. Reading
    // only that payload keeps a five-minute query independent of file size.
    pub fn add(self: *const Index, tick: usize, grid: *map.Grid) !void {
        const i = tick / replay.interval;
        if (tick % replay.interval != 0 or i >= self.blocks.len) return error.InvalidTick;
        const checkpoint = self.checkpoints[i];
        var hash = Hash.init(key(self.source.kind, tick, checkpoint.len, checkpoint.hash));
        var scratch: [@sizeOf(map.Grid)]u8 = undefined;
        var pos: usize = 0;
        while (pos < checkpoint.stored) {
            const bytes = scratch[0..@min(scratch.len, checkpoint.stored - pos)];
            try self.source.read(checkpoint.offset + pos, bytes);
            hash.update(bytes);
            pos += bytes.len;
        }
        var delta: map.Grid = undefined;
        try self.blocks[i].load(self.sidecar, std.mem.asBytes(&delta), &scratch, hash.final());
        // Validate the entire block before modifying any caller-owned cell.
        for (&delta) |*row| for (row) |c| {
            if (c.airborne > 6000 * replay.interval or c.pulses > c.airborne or c.queued > 6000 * replay.interval) return error.InvalidIndex;
        };
        map.merge(grid, &delta);
    }
};
