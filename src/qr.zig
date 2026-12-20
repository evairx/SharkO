//! QR codes, written from the public standard (ISO/IEC 18004): the encoder
//! (`qr/encode.zig`), our own drawing styles to SVG (`qr/style.zig`) and the
//! reading of what a typed text is (`qr/content.zig`).

pub const encode = @import("qr/encode.zig");
pub const style = @import("qr/style.zig");
pub const content = @import("qr/content.zig");

pub const Matrix = encode.Matrix;
pub const Config = style.Config;

test {
    _ = encode;
    _ = style;
    _ = content;
}
