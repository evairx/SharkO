pub const text =
    \\# Guide: content slide layouts
    \\
    \\Every recipe sits on the 12-column grid (column k starts at x = 80 + 96k). Colors are palette roles from the guide "palettes"; <accent>1F means the accent hex with alpha 1F appended (#RRGGBB1F), a 12 percent tint. Pick the layout from the content, and never use the same one on two slides in a row.
    \\
    \\| Content | Layout |
    \\| One message with a visual | L1 split |
    \\| Three ideas, pillars, benefits | L2 three cards |
    \\| A process, phases, a method | L3 four steps |
    \\| A topic with 3 or 4 parts | L4 panel and list |
    \\| What the talk covers | L5 agenda |
    \\| A testimonial or a strong phrase | L6 quote |
    \\| Before and after, option A and B, us and them | L7 comparison |
    \\| A picture the user attached | L8 picture and text |
    \\| Four features or reasons | L9 icon grid |
    \\| One sentence that must land | L10 statement |
    \\| Numbers, charts, timelines | the guide "data" |
    \\
    \\## The content header (every content slide)
    \\
    \\- Optional ornament: a small corner piece (guide "decoration") at x 1110, y 0, 170 x 150, bleeding off the top right.
    \\- add_text eyebrow {"text":"NUESTRO ENFOQUE","x":80,"y":64,"w":736,"size":18,"bold":true,"color":"<accent>"}
    \\- add_text title {"text":"Tres pilares sostienen el plan","x":80,"y":104,"w":880,"size":48,"bold":true,"color":"<ink>","line_height":1.1}
    \\- One title line ends near y 173 and the content starts at y 224. Two lines end near y 226: start the content at y 272 and take 48 off the content's height. Keep titles to one line whenever you can (about 34 characters at 48).
    \\
    \\## L1 split: statement and visual
    \\
    \\- Text column (cols 0-5): eyebrow {"x":80,"y":176,"w":544}; title {"x":80,"y":216,"w":544,"size":52,"bold":true,"line_height":1.08} (2 lines end near 344); body {"x":80,"y":368,"w":520,"size":22,"color":"<body>","line_height":1.5} (3 lines end near 483).
    \\- Optional two key points with check icons: icon 24 x 24 at x 80, y 516 and y 564 in <accent>; text {"x":116,"y":508 (and 556),"w":480,"size":20,"color":"<ink>"}.
    \\- Visual (cols 6-11): a card rect {"x":688,"y":96,"w":512,"h":528,"radius":28,"fill":"<surface>"} holding an illustration, a chart or an icon composition centered at (944, 360); or no card and a glow with rings and a large icon.
    \\
    \\## L2 three cards
    \\
    \\- Header. Cards at x 80, 464 and 848, y 232, w 352, h 368, radius 24, fill <surface>. Light themes: first a shadow rect at the same x, y + 8, same size and radius, fill #0B12201F. Dark themes: stroke_color <line>, stroke_width 1.
    \\- In each card (cx = the card's x):
    \\  - badge {"kind":"rect","x":cx+32,"y":264,"w":64,"h":64,"radius":18,"fill":"<accent>1F"}
    \\  - icon add_svg {"x":cx+48,"y":280,"w":32,"h":32,"color":"<accent>"}
    \\  - title {"x":cx+32,"y":352,"w":288,"size":26,"bold":true,"color":"<ink>","line_height":1.2}
    \\  - body {"x":cx+32,"y":408,"w":288,"size":20,"color":"<body>","line_height":1.45} (at most 5 lines, about 25 words; if the title takes 2 lines start the body at 440 and keep it to 4 lines)
    \\- Highlight one card when one matters most: fill <accent>, its texts in <bg>, its badge #FFFFFF26 with the icon in <bg>.
    \\
    \\## L3 four steps
    \\
    \\- Header. Step columns at x 80, 368, 656 and 944 (cols 0, 3, 6, 9).
    \\- Connector behind the markers: add_shape {"kind":"rect","x":108,"y":289,"w":864,"h":2,"fill":"<line>"}
    \\- Marker for each step (sx = its column x): {"kind":"ellipse","x":sx,"y":262,"w":56,"h":56,"fill":"<accent>"}; number add_text {"text":"01","x":sx,"y":268,"w":56,"align":"center","size":22,"bold":true,"color":"<bg>"}
    \\- Step title {"x":sx,"y":344,"w":256,"size":24,"bold":true,"color":"<ink>","line_height":1.2}; body {"x":sx,"y":392,"w":240,"size":20,"color":"<body>","line_height":1.45} (at most 5 lines).
    \\- Three steps instead of four: columns at x 80, 464, 848 with width 352, connector {"x":108,"w":768}.
    \\
    \\## L4 panel and list
    \\
    \\- Panel {"kind":"rect","x":0,"y":0,"w":480,"h":720,"fill":"<surface>"} (or <accent> with texts in <bg>).
    \\- Panel text: eyebrow {"x":80,"y":200,"w":336}; title {"x":80,"y":244,"w":336,"size":48,"bold":true,"line_height":1.08} (3 lines end near 416); body {"x":80,"y":440,"w":320,"size":20,"line_height":1.45}.
    \\- Rows at y 112, 244, 376 and 508, each {"kind":"rect","x":560,"y":ry,"w":640,"h":108,"radius":20,"fill":"<surface>"} (use <bg2> when the panel is <surface>).
    \\- In each row: badge {"kind":"ellipse","x":592,"y":ry+26,"w":56,"h":56,"fill":"<accent>1F"}; icon {"x":606,"y":ry+40,"w":28,"h":28,"color":"<accent>"}; title {"x":680,"y":ry+18,"w":488,"size":24,"bold":true}; line {"x":680,"y":ry+60,"w":488,"size":20,"color":"<body>"} (one line, at most 44 characters).
    \\- Three rows: y 156, 288 and 420.
    \\
    \\## L5 agenda
    \\
    \\- Left: title {"text":"Agenda","x":80,"y":200,"w":352,"size":64,"bold":true}; line {"x":80,"y":290,"w":320,"size":22,"color":"<body>"}; a small ornament below it.
    \\- Right, up to five rows at y 140, 236, 332, 428 and 524: number {"text":"01","x":560,"y":ry,"w":80,"size":36,"bold":true,"color":"<accent>"}; item {"x":656,"y":ry+4,"w":544,"size":28,"bold":true,"color":"<ink>"}; rule {"kind":"rect","x":656,"y":ry+76,"w":544,"h":1,"fill":"<line>"} (no rule under the last row).
    \\
    \\## L6 quote
    \\
    \\- Background dark or tinted; a glow in the bottom right (x 880, y 360, 520 x 520).
    \\- Mark add_text {"text":"“","x":80,"y":40,"w":200,"size":240,"font":"Georgia","bold":true,"color":"<accent>","line_height":1.0}
    \\- Quote {"x":176,"y":200,"w":900,"size":40,"font":"Georgia","italic":true,"color":"<ink>","line_height":1.3} (at most 3 lines, end near 372).
    \\- Bar {"kind":"rect","x":176,"y":412,"w":48,"h":3,"fill":"<accent>"}; author {"x":176,"y":432,"w":700,"size":22,"bold":true,"color":"<ink>"}; role {"x":176,"y":470,"w":700,"size":18,"color":"<muted>"}.
    \\
    \\## L7 comparison
    \\
    \\- Header. Cards at x 80 and 680, y 224, w 520, h 392, radius 24: the left in <surface>, the right (the winner) with stroke_color <accent>, stroke_width 2 and fill <accent>1F.
    \\- In each card (cx): label pill {"kind":"rect","x":cx+32,"y":256,"w":152,"h":36,"radius":18,"fill":"<line>"} (the winner's pill <accent>); label {"x":cx+32,"y":255,"w":152,"align":"center","size":18,"bold":true}; title {"x":cx+32,"y":312,"w":456,"size":30,"bold":true}.
    \\- Three points at y 376, 432 and 488: icon 24 at x cx+32, y +8 (x icon on the left card in <muted>, check icon on the right in <accent>); text {"x":cx+68,"y":ry,"w":420,"size":20,"color":"<body>"} (one line, at most 38 characters).
    \\- VS badge between the cards: {"kind":"ellipse","x":604,"y":384,"w":72,"h":72,"fill":"<bg>","stroke_color":"<line>","stroke_width":2}; {"text":"VS","x":604,"y":399,"w":72,"align":"center","size":22,"bold":true,"color":"<ink>"}.
    \\
    \\## L8 picture and text
    \\
    \\- Only with a picture the user attached. Text on the left as in L1. Picture: add_image {"path":"...","x":656,"y":96,"w":544}; if its height leaves the frame, crop it in your next reply with update_element {"id":...,"x":656,"y":96,"w":544,"h":528,"fit":"cover"}.
    \\- Full bleed variant: update_element to {"x":640,"y":0,"w":640,"h":720,"fit":"cover"}, and keep the text in x 80..576.
    \\- Without a picture, never fake one: use L1 with an illustration.
    \\
    \\## L9 icon grid (four features)
    \\
    \\- Header. Cells at (80, 240), (656, 240), (80, 432) and (656, 432), each 544 x 160.
    \\- In each cell (cx, cy): badge {"kind":"rect","x":cx,"y":cy,"w":56,"h":56,"radius":16,"fill":"<accent>1F"}; icon {"x":cx+14,"y":cy+14,"w":28,"h":28,"color":"<accent>"}; title {"x":cx+80,"y":cy,"w":464,"size":26,"bold":true}; body {"x":cx+80,"y":cy+46,"w":440,"size":20,"color":"<body>","line_height":1.45} (at most 3 lines).
    \\
    \\## L10 statement
    \\
    \\- Background: the deck's strongest gradient. Decoration: rings or a glow bleeding off one corner only.
    \\- Eyebrow {"x":240,"y":220,"w":800,"align":"center","size":18,"bold":true,"color":"<accent>"}
    \\- Sentence {"x":140,"y":264,"w":1000,"align":"center","size":56,"bold":true,"color":"<ink>","line_height":1.12} (at most 3 lines, about 14 words)
    \\- Bar {"kind":"rect","x":608,"y":"under the sentence + 32","w":64,"h":4,"radius":2,"fill":"<accent>"}
    \\
;
