pub const text =
    \\# Guide: data slides
    \\
    \\Numbers persuade when they are big, few and explained. SharkO has no chart object: charts are built from shapes, SVG and text, which also makes them fully editable. Use the content header from the guide "layouts" on every data slide. Colors are palette roles; <accent>1F is the accent with alpha 1F appended.
    \\
    \\Rules for every chart:
    \\- Show at most 6 bars, 5 timeline points or 4 big numbers.
    \\- The title says the conclusion ("Las ventas crecieron 42 % en un año"), not the topic ("Ventas").
    \\- Highlight the one value that matters in <accent>; the others in <muted> or <line>. Never a different color per bar.
    \\- Write values on the chart (no axes, no grid lines, no legends unless there are two series).
    \\- Round numbers: 42 %, 1,2 M, 3,5x. In Spanish use a decimal comma.
    \\- Never invent data. Use the user's numbers; if there are none, ask or label them clearly as an example.
    \\
    \\## D1 big numbers (KPI row)
    \\
    \\- Three tiles at x 80, 464 and 848, y 240, w 352, h 300, radius 24, fill <surface> (four tiles: x 80, 368, 656, 944 with w 256).
    \\- In each tile (tx): value {"text":"42 %","x":tx+32,"y":272,"w":288,"size":88,"bold":true,"color":"<accent>","line_height":1.0}; label {"x":tx+32,"y":392,"w":288,"size":24,"bold":true,"color":"<ink>"}; context {"x":tx+32,"y":436,"w":288,"size":18,"color":"<muted>","line_height":1.4} (2 lines).
    \\- A single hero number instead: value {"x":80,"y":200,"w":720,"size":200,"bold":true,"color":"<accent>","line_height":1.0}, then its meaning at 32 below it, and a glow behind the number.
    \\
    \\## D2 vertical bar chart
    \\
    \\Plot area x 128..1152, baseline at y 600, tallest bar 320 high.
    \\- n bars: slot = 1024 / n; bar width bw = slot x 0.56; bar i starts at x = 128 + i x slot + (slot - bw) / 2; height h = value / max x 320; top y = 600 - h.
    \\- Bars: add_shape {"kind":"rect","x":...,"y":600-h,"w":bw,"h":h,"radius":8,"fill":"<line>"} (the highlighted one <accent>).
    \\- Value above each bar: {"x":128 + i x slot,"y":600-h-48,"w":slot,"align":"center","size":22,"bold":true,"color":"<ink>"}.
    \\- Category under the baseline: {"x":128 + i x slot,"y":612,"w":slot,"align":"center","size":18,"color":"<muted>"}.
    \\- Baseline: {"kind":"rect","x":128,"y":600,"w":1024,"h":2,"fill":"<line>"}.
    \\- Worked example, 4 bars (values 120, 180, 150, 260; max 260): slot 256, bw 143; x 185, 441, 697, 953; heights 148, 222, 185, 320; tops 452, 378, 415, 280.
    \\- With a side note, use the plot area x 80..760 (slot = 680 / n, start 80) and put the insight in a card at x 816, y 232, w 384, h 368.
    \\
    \\## D3 horizontal bars (ranking, survey answers)
    \\
    \\- Rows at y 240 + 80i (up to 5). Label {"x":80,"y":row,"w":320,"size":20,"bold":true,"color":"<ink>"}.
    \\- Track {"kind":"rect","x":416,"y":row+12,"w":640,"h":20,"radius":10,"fill":"<line>"}; fill {"kind":"rect","x":416,"y":row+12,"w":640 x p,"h":20,"radius":10,"fill":"<accent>"} where p is the share from 0 to 1.
    \\- Value {"x":1072,"y":row,"w":128,"align":"right","size":20,"bold":true,"color":"<ink>"}.
    \\
    \\## D4 donut (one share)
    \\
    \\Draw it as one SVG, 280 x 280, for example at x 168, y 248 with the explanation on the right half.
    \\- Track and value arc in a 200 x 200 viewBox, radius 80, ring width 24, starting at the top and running clockwise.
    \\- End point for a share p: angle a = 360 x p - 90 degrees; x = 100 + 80 cos a, y = 100 + 80 sin a; the large-arc flag is 1 when p > 0.5, else 0.
    \\- 72 percent (a = 169.2): end (21.4, 115.0), large arc 1:
    \\  <svg viewBox="0 0 200 200" fill="none"><circle cx="100" cy="100" r="80" stroke="#1E4466" stroke-width="24"/><path d="M100 20A80 80 0 1 1 21.4 115" stroke="#38BDF8" stroke-width="24" stroke-linecap="round"/></svg>
    \\- Other ends: 25 % (180, 100) flag 0; 40 % (147.0, 164.7) flag 0; 50 % (100, 180) flag 0; 60 % (53.0, 164.7) flag 1; 75 % (20, 100) flag 1; 90 % (53.0, 35.3) flag 1.
    \\- Use fixed hex colors from the palette in the markup (track = <line>, arc = <accent>).
    \\- Percentage in the middle: add_text {"text":"72 %","x":168,"y":350,"w":280,"align":"center","size":48,"bold":true,"color":"<ink>"} for the donut at x 168, y 248 (box top = donut top + 102).
    \\
    \\## D5 progress list (goals, completion)
    \\
    \\- Up to 4 rows at y 256 + 96i: label {"x":80,"y":row,"w":560,"size":22,"bold":true}; percentage {"x":1000,"y":row,"w":200,"align":"right","size":22,"bold":true,"color":"<accent>"}; track {"kind":"rect","x":80,"y":row+48,"w":1120,"h":12,"radius":6,"fill":"<line>"}; fill {"kind":"rect","x":80,"y":row+48,"w":1120 x p,"h":12,"radius":6,"fill":"<accent>"}.
    \\
    \\## D6 timeline (milestones, history, roadmap)
    \\
    \\- Line {"kind":"rect","x":128,"y":399,"w":1024,"h":2,"fill":"<line>"}.
    \\- n points (up to 5) at cx = 128 + i x 1024 / (n - 1). Dot {"kind":"ellipse","x":cx-10,"y":390,"w":20,"h":20,"fill":"<accent>"}; the current or key point gets a halo first: {"kind":"ellipse","x":cx-22,"y":378,"w":44,"h":44,"fill":"<accent>33"}.
    \\- Above each dot, the date {"x":cx-110,"y":322,"w":220,"align":"center","size":28,"bold":true,"color":"<accent>"}.
    \\- Below, the event {"x":cx-110,"y":428,"w":220,"align":"center","size":20,"bold":true,"color":"<ink>"} and a detail {"x":cx-100,"y":466,"w":200,"align":"center","size":18,"color":"<muted>","line_height":1.35} (2 lines).
    \\- Points closer than 240 apart get their texts alternating above and below the line.
    \\- Future steps: dots with fill <bg> and stroke_color <accent>, stroke_width 2.
    \\
    \\## D7 table of figures
    \\
    \\Tables are rows of text on thin rules, never a grid of boxes.
    \\- Header row at y 232: labels {"size":18,"bold":true,"color":"<muted>"}, then a rule {"kind":"rect","x":80,"y":276,"w":1120,"h":2,"fill":"<line>"}.
    \\- Rows every 64 from y 292, at most 5; values right-aligned in their column band; a rule of height 1 under each row; the key row gets a band {"kind":"rect","x":64,"y":row-8,"w":1152,"h":56,"radius":12,"fill":"<accent>1F"} drawn first.
    \\
;
