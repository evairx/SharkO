pub const Id = enum(u8) {
    none,
    bar,
    font,
    size_minus,
    size,
    size_plus,
    color,
    bold,
    italic,
    underline,
    link,
    list,
    align_,
    layer,
    ipc,
    remove,
    next,
    prev,
    link_input,
    link_close,
    svg_size_minus,
    svg_size,
    svg_size_plus,
    svg_fill,
    svg_bg,
    svg_border,
    shape_bg,
    shape_border,
    shape_radius,
    table_add,
    table_minus,
    table_count,
    table_plus,
    table_bg,
    slide_bg,
    slide_image,
    slide_all,
    lock,
    menu,
    font_search,
    font_item,
    list_item,
    align_item,
    layer_item,
    pop,
    side,
    style,
    bw_minus,
    bw,
    bw_plus,
    svg_sw_minus,
    svg_sw,
    svg_sw_plus,
    border_color,
    rad_global,
    rad_split,
    rad_slider,
    rad_corner,
    picker,
    tab_solid,
    tab_grad,
    sv,
    hue,
    alpha,
    hex,
    alpha_input,
    eyedrop,
    recent,
    grad_style,
    grad_style_item,
    angle,
    grad_bar,
    grad_thumb,
    add_stop,
    stop_pos,
    stop_swatch,
    stop_hex,
    stop_del,
    stop_done,
    cell_del,
};

pub fn hid(id: Id, i: usize) u32 {
    return (@as(u32, @intFromEnum(id)) << 8) | @as(u32, @intCast(i & 0xFF));
}

pub fn idOf(h: u32) Id {
    return @enumFromInt(@as(u8, @truncate(h >> 8)));
}

pub fn indexOf(h: u32) usize {
    return h & 0xFF;
}

pub fn tip(id: Id, i: usize) ?[]const u8 {
    return switch (id) {
        .font => "Tipografía",
        .size_minus, .svg_size_minus => "Disminuir tamaño",
        .size_plus, .svg_size_plus => "Aumentar tamaño",
        .size => "Tamaño de fuente (px)",
        .svg_size => "Tamaño SVG (px)",
        .color => "Color de texto",
        .bold => "Negrita",
        .italic => "Cursiva",
        .underline => "Subrayado",
        .link => "Agregar enlace URL",
        .list => "Viñetas y listas",
        .align_ => "Alineación del texto",
        .layer => "Capas",
        .ipc => "Asistente",
        .remove => "Eliminar",
        .next => "Más opciones",
        .prev => "Opciones de fuente",
        .link_close => "Volver",
        .svg_fill => "Color de relleno SVG",
        .svg_bg => "Color de fondo SVG",
        .svg_border => "Borde SVG",
        .shape_bg => "Color de fondo",
        .shape_border => "Borde",
        .shape_radius => "Redondeado",
        .table_add => "Agregar fila(s) debajo de la celda",
        .table_minus => "Menos filas",
        .table_plus => "Más filas",
        .table_count => "Cantidad de filas a agregar",
        .table_bg => "Color de la celda",
        .slide_bg => "Color de fondo de la diapositiva",
        .slide_image => "Imagen de fondo desde tu PC",
        .slide_all => "Usar este fondo en todas las diapositivas",
        .lock => "Bloquear o desbloquear (Ctrl+Shift+L)",
        .side => switch (i) {
            0 => "Todos los lados",
            1 => "Borde superior",
            2 => "Borde derecho",
            3 => "Borde inferior",
            else => "Borde izquierdo",
        },
        .style => switch (i) {
            0 => "Sin borde",
            1 => "Sólido",
            2 => "Guiones",
            else => "Puntos",
        },
        .bw_minus => "Disminuir grosor",
        .bw_plus => "Aumentar grosor",
        .bw => "Grosor del borde (px)",
        .svg_sw_minus => "Trazo más fino",
        .svg_sw_plus => "Trazo más grueso",
        .svg_sw => "Grosor del trazo del SVG",
        .border_color => "Color del borde",
        .rad_global => "Radio global (px)",
        .rad_split => "Esquinas independientes",
        .rad_corner => switch (i) {
            0 => "Superior izquierda (px)",
            1 => "Superior derecha (px)",
            2 => "Inferior izquierda (px)",
            else => "Inferior derecha (px)",
        },
        .eyedrop => "Cuentagotas",
        .alpha_input => "Transparencia (%)",
        .angle => "Ángulo (grados) — arrastra horizontalmente",
        .add_stop => "Agregar stop",
        .cell_del => "Eliminar fila",
        else => null,
    };
}

pub fn inBar(id: Id) bool {
    return @intFromEnum(id) > @intFromEnum(Id.bar) and @intFromEnum(id) < @intFromEnum(Id.menu);
}

test "ids round trip" {
    const std = @import("std");
    const h = hid(.font_item, 7);
    try std.testing.expectEqual(Id.font_item, idOf(h));
    try std.testing.expectEqual(@as(usize, 7), indexOf(h));
    try std.testing.expect(inBar(.bold));
    try std.testing.expect(!inBar(.font_item));
}
