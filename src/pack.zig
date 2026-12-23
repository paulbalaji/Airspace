// The source meshes also identify recordings. Repack only the viewer's copy.
const std = @import("std");

pub const stride = 18;
pub const max_vertices = 65536;
// Group low bytes and palette ahead of the mostly constant high bytes.
pub const lanes = [_]usize{ 0, 2, 4, 6, 1, 3, 5 };

extern fn uncompress2(out: [*]u8, size: *c_ulong, src: [*]const u8, len: *c_ulong) c_int;
extern fn compressBound(len: c_ulong) c_ulong;
extern fn compress(out: [*]u8, size: *c_ulong, src: [*]const u8, len: c_ulong) c_int;

fn transpose(vertices: []const u8, planes: []u8) void {
    const count = vertices.len / lanes.len;
    for (lanes, 0..) |lane, plane| {
        for (0..count) |j| planes[plane * count + j] = vertices[j * lanes.len + lane];
    }
}

pub inline fn delta(planes: []const u8, j: usize) @Vector(7, u8) {
    const count = planes.len / lanes.len;
    var bytes: @Vector(7, u8) = undefined;
    inline for (lanes, 0..) |lane, plane| bytes[lane] = planes[plane * count + j];
    return bytes;
}

test "tile planes restore every byte of each vertex delta" {
    const vertices = [_][7]u8{ .{ 255, 0, 6, 10, 8, 13, 9 }, .{ 4, 11, 1, 3, 5, 12, 2 } };
    var planes: [14]u8 = undefined;
    transpose(std.mem.asBytes(&vertices), &planes);
    for (vertices, 0..) |v, j| try std.testing.expectEqual(v, @as([7]u8, delta(&planes, j)));
}

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const dir = std.Io.Dir.cwd();
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const tiles = try dir.readFileAlloc(init.io, args.next().?, alloc, .unlimited);
    const mesh = try dir.readFileAlloc(init.io, args.next().?, alloc, .unlimited);
    if (tiles.len == 0 or tiles.len % stride != 0) return error.InvalidDirectory;
    const rows = std.mem.bytesAsSlice([stride]u8, tiles);
    var size: usize = 0;
    for (rows) |*row| {
        const count: usize = std.mem.readInt(u32, row[0..4], .little);
        const indices: usize = std.mem.readInt(u32, row[4..8], .little);
        if (count > max_vertices or (count == 0 and indices != 0)) return error.InvalidTile;
        size += count * lanes.len + indices * 2;
    }
    const data = try alloc.alloc(u8, size);
    var len: c_ulong = mesh.len;
    if (uncompress2(data.ptr, &size, mesh.ptr, &len) != 0 or size != data.len or len != mesh.len) return error.InvalidMesh;

    const scratch = try alloc.alloc(u8, max_vertices * lanes.len);
    var offset: usize = 0;
    for (rows) |*row| {
        const count: usize = std.mem.readInt(u32, row[0..4], .little);
        const indices: usize = std.mem.readInt(u32, row[4..8], .little);
        const vertices = data[offset..][0 .. count * lanes.len];
        @memcpy(scratch[0..vertices.len], vertices);
        transpose(scratch[0..vertices.len], vertices);
        offset += vertices.len + indices * 2;
    }
    len = compressBound(size);
    const output = try alloc.alloc(u8, len);
    if (compress(output.ptr, &len, data.ptr, size) != 0) return error.CompressionFailed;
    try dir.writeFile(init.io, .{ .sub_path = args.next().?, .data = output[0..len] });
}
