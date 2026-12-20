const std = @import("std");
const img = @import("image");

pub const PIXEL_BUDGET: u64 = 96 * 1024 * 1024;
pub const MAX_FRAMES: usize = 512;

pub const Frame = struct {
    width: u32,
    height: u32,
    delay_ms: u32,
    rgba: []u8,
};

pub const Image = struct {
    frames: []Frame = &.{},
    loop_count: u32 = 0,
};

pub fn free(alloc: std.mem.Allocator, im: *Image) void {
    for (im.frames) |f| alloc.free(f.rgba);
    if (im.frames.len > 0) alloc.free(im.frames);
    im.* = .{};
}

pub fn decode(alloc: std.mem.Allocator, data: []const u8) ?Image {
    if (data.len < 8) return null;
    if (data[0] == 0x89 and data[1] == 'P' and data[2] == 'N' and data[3] == 'G') {}
    else if (data[0] == 0xFF and data[1] == 0xD8 and data[2] == 0xFF) {}
    else if (std.mem.eql(u8, data[0..4], "GIF8")) {}
    else if (data.len >= 12 and std.mem.eql(u8, data[0..4], "RIFF") and std.mem.eql(u8, data[8..12], "WEBP")) {}
    else return null;

    var reader: std.Io.Reader = .fixed(data);
    var dec = img.Decoder.initDetect(&reader, .{
        .limits = .{
            .max_pixels = PIXEL_BUDGET / 4,
            .max_frames = MAX_FRAMES,
            .max_work = PIXEL_BUDGET,
        },
    }) catch return null;

    const config = dec.decodeConfig() catch return null;
    if (config.width == 0 or config.height == 0) return null;
    if (@as(u64, config.width) * @as(u64, config.height) * 4 > PIXEL_BUDGET) return null;

    const pixel_len = img.PixelBuffer.len(.rgba8, config.width, config.height) orelse return null;
    if (pixel_len > PIXEL_BUDGET) return null;
    const pixels = alloc.alloc(u8, pixel_len) catch return null;
    defer alloc.free(pixels);
    const work = alloc.alloc(u8, config.work_len) catch return null;
    defer alloc.free(work);

    const dst = img.PixelBuffer.init(pixels, .rgba8, config.width, config.height) catch return null;

    var frames: std.ArrayList(Frame) = .empty;
    defer frames.deinit(alloc);
    var total: u64 = 0;
    while (frames.items.len < MAX_FRAMES) {
        const maybe_frame = dec.decodeFrame(dst, work) catch break;
        const fr = maybe_frame orelse break;
        const frame_bytes: u64 = @as(u64, config.width) * @as(u64, config.height) * 4;
        if (total + frame_bytes > PIXEL_BUDGET) break;
        const rgba = alloc.dupe(u8, pixels) catch break;
        const ms: u32 = if (fr.duration == 0)
            0
        else
            @intCast((fr.duration * 1000 + img.flicks_per_second / 2) / img.flicks_per_second);
        frames.append(alloc, .{
            .width = config.width,
            .height = config.height,
            .delay_ms = ms,
            .rgba = rgba,
        }) catch {
            alloc.free(rgba);
            break;
        };
        total += frame_bytes;
    }
    if (frames.items.len == 0) return null;
    const slice = frames.toOwnedSlice(alloc) catch return null;
    return .{
        .frames = slice,
        .loop_count = config.loop_count orelse 0,
    };
}

pub fn encodePng(alloc: std.mem.Allocator, frame: Frame) ?[]u8 {
    const pb = img.PixelBuffer.init(frame.rgba, .rgba8, frame.width, frame.height) catch return null;
    const work_len = img.png.workLen(.{}, frame.width, frame.height) orelse return null;
    const work = alloc.alloc(u8, work_len) catch return null;
    defer alloc.free(work);

    var aw: std.Io.Writer.Allocating = .init(alloc);
    defer aw.deinit();
    img.png.encode(&aw.writer, pb, .{}, work) catch return null;
    return aw.toOwnedSlice() catch null;
}

pub fn fitAspect(
    im: ?*const Image,
    cmax: u32,
    rmax: u32,
    cell_w: u32,
    cell_h: u32,
    cols: *u32,
    rows: *u32,
) void {
    cols.* = if (cmax > 0) cmax else 1;
    rows.* = if (rmax > 0) rmax else 1;
    const image = im orelse return;
    if (image.frames.len == 0 or cmax == 0 or rmax == 0 or cell_w == 0 or cell_h == 0) return;
    const pxw: f64 = @floatFromInt(image.frames[0].width);
    const pxh: f64 = @floatFromInt(image.frames[0].height);
    if (pxw <= 0 or pxh <= 0) return;

    const h_at_cmax = @as(f64, @floatFromInt(cmax)) * (pxh / pxw) *
        (@as(f64, @floatFromInt(cell_w)) / @as(f64, @floatFromInt(cell_h)));
    if (h_at_cmax <= @as(f64, @floatFromInt(rmax))) {
        cols.* = if (cmax > 0) cmax else 1;
        rows.* = @intFromFloat(if (h_at_cmax > 1.0) h_at_cmax else 1.0);
    } else {
        rows.* = if (rmax > 0) rmax else 1;
        const c_at_rmax = @as(f64, @floatFromInt(rmax)) * (pxw / pxh) *
            (@as(f64, @floatFromInt(cell_h)) / @as(f64, @floatFromInt(cell_w)));
        cols.* = @intFromFloat(if (c_at_rmax > 1.0) c_at_rmax else 1.0);
    }
}
