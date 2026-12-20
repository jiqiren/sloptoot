const std = @import("std");
const slop = @import("sloptoot");
const image_mod = slop.image;

const sample_png = @embedFile("fixtures/sample.png");
const sample_gif = @embedFile("fixtures/sample.gif");
const sample_webp = @embedFile("fixtures/sample.webp");
const sample_jpg = @embedFile("fixtures/sample.jpg");
const sample_anim_gif = @embedFile("fixtures/sample_anim.gif");
const sample_anim_webp = @embedFile("fixtures/sample_anim.webp");

fn pix(im: *const image_mod.Image, row: usize, col: usize) []const u8 {
    const f = im.frames[0];
    const off = (row * @as(usize, f.width) + col) * 4;
    return f.rgba[off .. off + 4];
}

test "image decode fixtures and png roundtrip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    {
        var im = image_mod.decode(alloc, sample_png) orelse return error.PngDecode;
        defer image_mod.free(alloc, &im);
        try std.testing.expectEqual(@as(usize, 1), im.frames.len);
        const p1 = pix(&im, 1, 1);
        try std.testing.expect(p1[0] == 255 and p1[1] == 0 and p1[2] == 0);
        const p6 = pix(&im, 1, 6);
        try std.testing.expect(p6[0] == 0 and p6[1] == 255 and p6[2] == 0);
        try std.testing.expect(p6[3] == 255);
    }
    {
        var im = image_mod.decode(alloc, sample_gif) orelse return error.GifDecode;
        defer image_mod.free(alloc, &im);
        if (im.frames.len == 1) {
            const p1 = pix(&im, 1, 1);
            try std.testing.expect(p1[0] == 255 and p1[1] == 0);
            const p6 = pix(&im, 1, 6);
            try std.testing.expect(p6[1] == 255 and p6[0] == 0);
        }
    }
    {
        var im = image_mod.decode(alloc, sample_webp) orelse return error.WebpDecode;
        defer image_mod.free(alloc, &im);
        if (im.frames.len == 1) {
            const p1 = pix(&im, 1, 1);
            try std.testing.expect(p1[0] == 255 and p1[1] == 0);
            const p6 = pix(&im, 1, 6);
            try std.testing.expect(p6[1] == 255 and p6[0] == 0);
        }
    }
    {
        var im = image_mod.decode(alloc, sample_jpg) orelse return error.JpegDecode;
        defer image_mod.free(alloc, &im);
        if (im.frames.len == 1) {
            const p1 = pix(&im, 1, 1);
            try std.testing.expect(p1[0] > p1[1]);
            const p6 = pix(&im, 1, 6);
            try std.testing.expect(p6[1] > p6[0]);
        }
    }
    {
        var im = image_mod.decode(alloc, sample_anim_gif) orelse return error.AnimGifDecode;
        defer image_mod.free(alloc, &im);
        try std.testing.expectEqual(@as(usize, 2), im.frames.len);
        try std.testing.expectEqual(@as(u32, 0), im.loop_count);
        try std.testing.expectEqual(@as(u32, 400), im.frames[0].delay_ms);
        try std.testing.expectEqual(@as(u32, 400), im.frames[1].delay_ms);
        try std.testing.expect(pix(&im, 0, 0)[0] == 255);
    }
    {
        var im = image_mod.decode(alloc, sample_anim_webp) orelse return error.AnimWebpDecode;
        defer image_mod.free(alloc, &im);
        try std.testing.expectEqual(@as(usize, 2), im.frames.len);
        try std.testing.expectEqual(@as(u32, 0), im.loop_count);
        try std.testing.expectEqual(@as(u32, 400), im.frames[0].delay_ms);
        try std.testing.expectEqual(@as(u32, 400), im.frames[1].delay_ms);
    }
    {
        var im = image_mod.decode(alloc, sample_png) orelse return error.PngDecode;
        defer image_mod.free(alloc, &im);
        const enc = image_mod.encodePng(alloc, im.frames[0]) orelse return error.PngEncode;
        defer alloc.free(enc);
        var back = image_mod.decode(alloc, enc) orelse return error.RoundTripDecode;
        defer image_mod.free(alloc, &back);
        try std.testing.expectEqual(@as(usize, 1), back.frames.len);
        const len = @as(usize, im.frames[0].width) * @as(usize, im.frames[0].height) * 4;
        try std.testing.expectEqualSlices(u8, im.frames[0].rgba[0..len], back.frames[0].rgba[0..len]);
    }
    {
        try std.testing.expect(image_mod.decode(alloc, "this is not an image") == null);
    }
}
