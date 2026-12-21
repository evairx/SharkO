pub const text =
    \\# Guide: decoration
    \\
    \\Decoration gives a deck its personality, but it only frames: it never sits under text, never competes with the title and always uses the palette. Pick one motif for the whole deck (rings, blobs, waves, arcs or sparkles) and repeat it: big on the cover, dividers and closing, small in a corner on content slides.
    \\
    \\How to place an ornament: add_svg with the markup below, a w and h with the viewBox's proportions, and color set to a palette color (most recipes paint with currentColor). Ornaments may bleed past the slide edges (negative x or y, or x + w past 1280); text never does. Draw ornaments right after the background, before cards and text.
    \\
    \\Size by slide type:
    \\- Cover, divider, closing, statement: hero ornaments 360 to 640 wide.
    \\- Content slides: one corner piece up to 170 x 150 in the top right (x 1110, y 0) or bottom left (x 0, y 570), nothing else.
    \\- Data slides: no ornaments at all.
    \\
    \\## R1 glow (soft light, instead of a gradient blob)
    \\
    \\Behind a hero element or a big number, color = accent. 400 to 640 square.
    \\<svg viewBox="0 0 400 400"><circle cx="200" cy="200" r="200" fill="currentColor" fill-opacity="0.04"/><circle cx="200" cy="200" r="170" fill="currentColor" fill-opacity="0.05"/><circle cx="200" cy="200" r="140" fill="currentColor" fill-opacity="0.07"/><circle cx="200" cy="200" r="110" fill="currentColor" fill-opacity="0.09"/><circle cx="200" cy="200" r="80" fill="currentColor" fill-opacity="0.12"/><circle cx="200" cy="200" r="50" fill="currentColor" fill-opacity="0.16"/></svg>
    \\
    \\## R2 orbit rings (technology, data, premium)
    \\
    \\Concentric rings with two orbiting dots, color = accent; put it over a glow for a hero visual. 320 to 520 square.
    \\<svg viewBox="0 0 400 400" fill="none" stroke="currentColor" stroke-width="2"><circle cx="200" cy="200" r="196" stroke-opacity="0.10"/><circle cx="200" cy="200" r="156" stroke-opacity="0.16"/><circle cx="200" cy="200" r="116" stroke-opacity="0.24"/><circle cx="200" cy="200" r="76" stroke-opacity="0.34"/><circle cx="200" cy="200" r="36" fill="currentColor" fill-opacity="0.5" stroke="none"/><circle cx="356" cy="200" r="7" fill="currentColor" stroke="none"/><circle cx="118" cy="118" r="5" fill="currentColor" fill-opacity="0.8" stroke="none"/></svg>
    \\
    \\## R3 blob (organic, friendly brands)
    \\
    \\Two layers, color = accent or accent2. Bleed it off a corner: for example x -120, y -100, 420 x 420.
    \\<svg viewBox="0 0 400 400"><path d="M318 62C370 106 392 184 368 252C344 320 276 376 200 380C124 384 50 338 22 270C-6 202 18 118 76 70C134 22 266 18 318 62Z" fill="currentColor" fill-opacity="0.18"/><path d="M290 110C326 142 338 196 320 242C302 288 254 322 202 324C150 326 102 296 84 250C66 204 84 148 124 116C164 84 254 78 290 110Z" fill="currentColor" fill-opacity="0.35"/></svg>
    \\
    \\## R4 waves (water, travel, calm)
    \\
    \\Across the bottom of a cover or closing: x 0, y 520, w 1280, h 200, color = accent. Keep all text above y 500.
    \\<svg viewBox="0 0 1280 200"><path d="M0 80C160 20 320 20 480 70S800 150 960 110S1200 40 1280 60V200H0Z" fill="currentColor" fill-opacity="0.35"/><path d="M0 130C200 80 360 90 540 130S880 190 1060 150S1220 110 1280 120V200H0Z" fill="currentColor"/></svg>
    \\
    \\## R5 corner arcs (elegant frames, celebrations)
    \\
    \\Top left, x 0, y 0, 300 x 300:
    \\<svg viewBox="0 0 300 300" fill="none" stroke="currentColor" stroke-width="2"><path d="M0 100A100 100 0 0 0 100 0"/><path d="M0 170A170 170 0 0 0 170 0" stroke-opacity="0.6"/><path d="M0 240A240 240 0 0 0 240 0" stroke-opacity="0.3"/></svg>
    \\Bottom right, x 980, y 420, 300 x 300:
    \\<svg viewBox="0 0 300 300" fill="none" stroke="currentColor" stroke-width="2"><path d="M300 200A100 100 0 0 0 200 300"/><path d="M300 130A170 170 0 0 0 130 300" stroke-opacity="0.6"/><path d="M300 60A240 240 0 0 0 60 300" stroke-opacity="0.3"/></svg>
    \\
    \\## R6 corner piece (content slides)
    \\
    \\Top right, x 1110, y 0, 170 x 150, color = accent.
    \\<svg viewBox="0 0 170 150"><path d="M170 0V150C110 146 40 100 24 0Z" fill="currentColor" fill-opacity="0.14"/><circle cx="122" cy="42" r="9" fill="currentColor" fill-opacity="0.55"/></svg>
    \\
    \\## R7 dot grid (texture, structure)
    \\
    \\Near a corner or beside a title block, 132 x 84 or scaled up to 198 x 126, color = accent or muted.
    \\<svg viewBox="0 0 132 84" fill="currentColor"><g fill-opacity="0.45"><circle cx="6" cy="6" r="3"/><circle cx="30" cy="6" r="3"/><circle cx="54" cy="6" r="3"/><circle cx="78" cy="6" r="3"/><circle cx="102" cy="6" r="3"/><circle cx="126" cy="6" r="3"/><circle cx="6" cy="30" r="3"/><circle cx="30" cy="30" r="3"/><circle cx="54" cy="30" r="3"/><circle cx="78" cy="30" r="3"/><circle cx="102" cy="30" r="3"/><circle cx="126" cy="30" r="3"/><circle cx="6" cy="54" r="3"/><circle cx="30" cy="54" r="3"/><circle cx="54" cy="54" r="3"/><circle cx="78" cy="54" r="3"/><circle cx="102" cy="54" r="3"/><circle cx="126" cy="54" r="3"/><circle cx="6" cy="78" r="3"/><circle cx="30" cy="78" r="3"/><circle cx="54" cy="78" r="3"/><circle cx="78" cy="78" r="3"/><circle cx="102" cy="78" r="3"/><circle cx="126" cy="78" r="3"/></g></svg>
    \\
    \\## R8 sparkles (celebration, launch, achievement)
    \\
    \\A cluster of three four-point stars, 120 to 180 square, color = accent (gold on dark themes).
    \\<svg viewBox="0 0 140 140" fill="currentColor"><path d="M70 10C73 37 83 47 110 50C83 53 73 63 70 90C67 63 57 53 30 50C57 47 67 37 70 10Z"/><path d="M116 84C117.6 98 122 102.4 136 104C122 105.6 117.6 110 116 124C114.4 110 110 105.6 96 104C110 102.4 114.4 98 116 84Z" fill-opacity="0.7"/><path d="M28 100C29 108 31 110 39 111C31 112 29 114 28 122C27 114 25 112 17 111C25 110 27 108 28 100Z" fill-opacity="0.5"/></svg>
    \\
    \\## R9 bokeh (depth on dark backgrounds)
    \\
    \\Floating circles of light, 600 x 400, color = accent or ink. Good behind a cover's right half.
    \\<svg viewBox="0 0 600 400" fill="currentColor"><circle cx="420" cy="140" r="120" fill-opacity="0.10"/><circle cx="520" cy="300" r="70" fill-opacity="0.14"/><circle cx="300" cy="260" r="40" fill-opacity="0.18"/><circle cx="560" cy="90" r="22" fill-opacity="0.3"/><circle cx="360" cy="70" r="10" fill-opacity="0.45"/></svg>
    \\
    \\## R10 diagonal stripes (energy, sport, bold brands)
    \\
    \\A block of rounded stripes, 160 square, color = accent.
    \\<svg viewBox="0 0 160 160" fill="none" stroke="currentColor" stroke-width="10" stroke-linecap="round" stroke-opacity="0.4"><path d="M10 70L70 10M10 120L120 10M10 150L150 10M60 150L150 60M110 150L150 110"/></svg>
    \\
    \\## R11 confetti (parties, kids, celebrations)
    \\
    \\Multicolor: replace the four colors with accent, accent2, ink and a light tint of the palette. 300 x 200, near the top of a cover, never under the title.
    \\<svg viewBox="0 0 300 200"><polygon points="20,40 34,34 37,40 23,46" fill="#F2C14E"/><polygon points="88,18 96,30 90,34 82,22" fill="#E8458B"/><circle cx="150" cy="36" r="6" fill="#5B7CFA"/><polygon points="212,24 226,28 224,34 210,30" fill="#2D2250"/><polygon points="262,50 270,62 264,66 256,54" fill="#F2C14E"/><circle cx="60" cy="110" r="5" fill="#E8458B"/><polygon points="120,92 132,98 128,104 116,98" fill="#5B7CFA"/><circle cx="246" cy="118" r="4" fill="#2D2250"/><polygon points="186,150 192,162 186,166 180,154" fill="#E8458B"/><circle cx="24" cy="176" r="4" fill="#5B7CFA"/></svg>
    \\
    \\## R12 leaf (nature, health, sustainability)
    \\
    \\120 x 200, color = accent; two or three leaves at different sizes and opacities make a sprig.
    \\<svg viewBox="0 0 120 200"><path d="M60 4C108 52 108 140 60 196C12 140 12 52 60 4Z" fill="currentColor"/><path d="M60 34V176" fill="none" stroke="#FFFFFF" stroke-opacity="0.35" stroke-width="3" stroke-linecap="round"/></svg>
    \\
    \\## Shapes that decorate (no SVG needed)
    \\
    \\- Thin frame for elegant covers: add_shape {"kind":"rect","x":24,"y":24,"w":1232,"h":672,"fill":"none","stroke_color":"<accent>","stroke_width":1}. Keep all content inside it with 56 of air.
    \\- Accent bar above a title: {"kind":"rect","w":64,"h":6,"radius":3,"fill":"<accent>"}.
    \\- Big translucent circle bleeding off a corner: {"kind":"ellipse","x":900,"y":-180,"w":560,"h":560,"fill":"<accent>14"}.
    \\- Highlight band behind a key line: a rect with radius 12 in <accent>1F, 16 wider and 16 taller than the text box, drawn first.
    \\
    \\## Hero illustrations
    \\
    \\When a slide needs a picture and none was attached, build an illustration from these pieces instead of a placeholder:
    \\- A glow (R1) plus orbit rings (R2) plus one large icon from the guide "icons" at 120 to 160, centered on the rings, color = ink or accent.
    \\- A floating card stack: two or three rounded rects (radius 20) offset by 24 and rotated with update_element rot -6 and 4, in surface and accent tints, with a small icon or a big number on the top one.
    \\- A device mockup: a rounded rect "screen" (radius 24, surface) with a top bar (h 40, line color), three bars of a chart and a line drawn as an SVG polyline in accent.
    \\- Themed scenes (holidays, nature, travel): flat geometric SVG with two or three palette colors, simple shapes, no outlines, no tiny details. Example: a Christmas tree from three stacked triangles in two greens, a gold star (the icon "star" filled) on top, a few round ornaments in accent and accent2.
    \\
;
