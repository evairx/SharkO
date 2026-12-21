pub const text =
    \\# Guide: covers, section dividers and closings
    \\
    \\The cover is the poster of the deck: large type, a lot of air and one bold visual. Dividers and the closing reuse the cover's background and motif so the deck opens and ends as one piece. Colors below are palette roles (see the guide "palettes"): <bg>, <bg2>, <surface>, <ink>, <body>, <muted>, <accent>, <accent2>, <line>.
    \\
    \\Fit the title first: the longest line must fit its width. A line holds about w / (size x 0.53) bold Lato characters (88 in 720 holds 15, 72 in 544 holds 14). Shorten the words or lower the size in steps of 8; keep a cover title to 2 or 3 lines and 2 to 6 words. The heights below assume 2 lines; with 1 or 3 lines move everything under the title by the difference (size x line_height per line).
    \\
    \\## Cover A: editorial left (the safe, elegant default)
    \\
    \\Text on the left 7 columns, a hero visual on the right.
    \\
    \\1. set_slide_background {"color":"<bg>","color2":"<bg2>","angle":135}
    \\2. Hero visual in x 700..1240, y 80..640: a glow (guide "decoration") at x 700, y 80, w 560, h 560 in <accent>, then rings or an illustration on top of it centered at about (970, 360), 320 to 400 wide. Bleeding past the right edge is fine.
    \\3. add_shape {"kind":"rect","x":80,"y":212,"w":64,"h":6,"radius":3,"fill":"<accent>"}
    \\4. add_text eyebrow {"text":"PLAN ESTRATÉGICO 2027","x":80,"y":236,"w":640,"size":18,"bold":true,"color":"<accent>"}
    \\5. add_text title {"text":"Crecer con propósito","x":80,"y":284,"w":720,"size":88,"bold":true,"color":"<ink>","line_height":1.02}  (2 lines end near y 480)
    \\6. add_text subtitle {"text":"Cómo duplicaremos clientes sin perder calidad","x":80,"y":504,"w":600,"size":26,"color":"<body>","line_height":1.35}
    \\7. add_text meta {"text":"Equipo Comercial  ·  Enero 2027","x":80,"y":612,"w":600,"size":18,"color":"<muted>"}
    \\
    \\## Cover B: centered statement
    \\
    \\For a strong single message, events, celebrations and short decks.
    \\
    \\1. set_slide_background {"color":"<bg>","color2":"<bg2>","angle":180}
    \\2. Corner arcs (guide "decoration") at the top left (x 0, y 0, 300 x 300) and the bottom right (x 980, y 420, 300 x 300), in <accent>. Optionally a sparkle cluster near the top right (x 1010, y 90, 140 x 140).
    \\3. add_text eyebrow {"x":240,"y":200,"w":800,"align":"center","size":18,"bold":true,"color":"<accent>"}
    \\4. add_text title {"x":140,"y":248,"w":1000,"align":"center","size":96,"bold":true,"color":"<ink>","line_height":1.02}  (2 lines end near y 460)
    \\5. add_shape {"kind":"rect","x":608,"y":488,"w":64,"h":4,"radius":2,"fill":"<accent>"}
    \\6. add_text subtitle {"x":290,"y":516,"w":700,"align":"center","size":26,"color":"<body>","line_height":1.35}
    \\
    \\## Cover C: color block split
    \\
    \\Bold and modern; good for light palettes and brand decks.
    \\
    \\1. set_slide_background {"color":"<bg>"}
    \\2. add_shape panel {"kind":"rect","x":0,"y":0,"w":560,"h":720,"fill":"<accent>"}  (a deep tone works too: <ink> on light palettes)
    \\3. On the panel, a large motif centered at (280, 360), 300 to 340 wide: an icon from the guide "icons" drawn with stroke 1.5 in <bg>, or an illustration in two tones of <bg>. Add a few translucent circles (#FFFFFF1F) bleeding off the panel's corners.
    \\4. add_text eyebrow {"x":656,"y":232,"w":544,"size":18,"bold":true,"color":"<accent>"}
    \\5. add_text title {"x":656,"y":280,"w":544,"size":72,"bold":true,"color":"<ink>","line_height":1.05}  (3 lines end near y 523)
    \\6. add_text subtitle {"x":656,"y":548,"w":480,"size":24,"color":"<body>","line_height":1.4}
    \\
    \\## Cover D: big type poster
    \\
    \\Typography as the image. Two text boxes let the second line carry the accent.
    \\
    \\1. set_slide_background {"color":"<bg>","color2":"<bg2>","angle":160}
    \\2. add_text line 1 {"text":"Diseño que","x":80,"y":150,"w":1120,"size":136,"bold":true,"color":"<ink>","line_height":1.0}
    \\3. add_text line 2 {"text":"vende solo.","x":80,"y":302,"w":1120,"size":136,"bold":true,"color":"<accent>","line_height":1.0}
    \\4. add_text subtitle {"x":80,"y":484,"w":640,"size":26,"color":"<body>","line_height":1.35}
    \\5. add_shape rule {"kind":"rect","x":80,"y":596,"w":1120,"h":1,"fill":"<line>"}
    \\6. add_text meta left {"x":80,"y":612,"w":520,"size":18,"color":"<muted>"} and meta right {"x":680,"y":612,"w":520,"align":"right","size":18,"color":"<muted>"}
    \\
    \\## Section divider
    \\
    \\1. Background: the cover's colors with the angle turned (for example 315 instead of 135), or <bg2> to <bg>.
    \\2. Rings or a glow at x 760, y 140, 440 x 440, quieter than on the cover.
    \\3. add_text number {"text":"02","x":80,"y":168,"w":480,"size":200,"bold":true,"color":"<accent>","line_height":1.0}
    \\4. add_text title {"x":80,"y":412,"w":760,"size":64,"bold":true,"color":"<ink>","line_height":1.05}
    \\5. add_text one line {"x":80,"y":496,"w":640,"size":24,"color":"<body>"}  (move it down 67 when the title takes 2 lines)
    \\
    \\## Closing
    \\
    \\Mirror the cover (same background and motif), then give the audience something to do.
    \\
    \\1. Background and decoration of the cover.
    \\2. add_text {"text":"Gracias","x":140,"y":200,"w":1000,"align":"center","size":120,"bold":true,"color":"<ink>","line_height":1.0}
    \\3. add_text {"text":"Hablemos del siguiente paso","x":240,"y":352,"w":800,"align":"center","size":28,"color":"<body>"}
    \\4. Three pills for next steps or contact, 240 wide with 24 between them, centered: rects at x 256, 520 and 784, y 452, w 240, h 52, radius 26, fill <surface> (on dark themes add a <line> stroke of 1). Text in each: add_text {"x":<pill x>,"y":459,"w":240,"align":"center","size":18,"bold":true,"color":"<ink>"}.
    \\5. Optional contact line: add_text {"x":240,"y":556,"w":800,"align":"center","size":20,"color":"<muted>"}
    \\
    \\A closing that only says "Gracias" on an empty slide is weak: always add the next step, a contact or a one line summary.
    \\
;
