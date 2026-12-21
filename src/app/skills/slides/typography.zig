pub const text =
    \\# Guide: typography
    \\
    \\Type is most of a slide. Good decks use few sizes, strong contrast between them and lines of a comfortable length.
    \\
    \\## Fonts that work in SharkO
    \\
    \\- Lato: built into SharkO, always available, regular and bold with italics. The default for everything.
    \\- Windows fonts present on every Windows 10 and 11 machine, which SharkO draws and embeds in the exported PowerPoint: Georgia, Cambria, Palatino Linotype (serif); Segoe UI, Calibri, Trebuchet MS, Verdana (sans); Consolas (monospace).
    \\- Any other name may be missing on the user's computer and fall back to Lato: do not use it unless the user asks for it.
    \\- Bold is the only heavy weight (700). There is no letter spacing control.
    \\
    \\## Pairings
    \\
    \\- Modern (default, any topic): Lato bold titles, Lato body.
    \\- Editorial and elegant (culture, luxury, celebrations, quotes): Georgia bold titles, Lato body; Georgia italic for quotes.
    \\- Classic and formal (law, finance, institutions): Cambria bold titles, Lato body.
    \\- Literary (books, history, weddings): Palatino Linotype titles, Lato body.
    \\- Technical (software, engineering, data): Segoe UI bold titles, Segoe UI body, Consolas for small labels and code.
    \\- Never two serifs or two display fonts together, never more than two families in a deck.
    \\
    \\## The scale
    \\
    \\| Role | Size | line_height | Weight | Color |
    \\| Cover title | 88 to 112 (136 for 2 or 3 short words) | 1.0 to 1.05 | bold | ink |
    \\| Hero number | 120 to 200 | 1.0 | bold | accent |
    \\| Slide title | 44 to 56 | 1.1 | bold | ink |
    \\| Statement | 48 to 60 | 1.12 | bold | ink |
    \\| Lead or subtitle | 26 to 30 | 1.3 to 1.35 | regular | body |
    \\| Card title | 24 to 30 | 1.2 | bold | ink |
    \\| Body | 20 to 24 | 1.45 to 1.5 | regular | body |
    \\| Eyebrow, label, tag | 18 | 1.25 | bold, CAPITALS | accent or muted |
    \\| Caption, source, footer | 18 | 1.35 | regular | muted |
    \\
    \\Use one size per role across the whole deck: if card titles are 26 on one slide, they are 26 on every slide.
    \\
    \\## Measuring text before placing it
    \\
    \\- Characters per line = w / (size x k), with k = 0.50 for Lato regular, 0.53 for Lato bold, 0.66 for bold capitals, 0.53 for Georgia regular, 0.58 for Georgia bold, 0.52 for Segoe UI. Spanish runs about 15 percent longer than English: measure the real sentence.
    \\- Lines = ceiling of characters / characters per line (round up, then add one line of margin for long words).
    \\- Box height = lines x size x line_height + 16.
    \\- Worked example: "Estrategia de crecimiento para 2027" (35 characters) at 56 bold in w 720 holds 24 per line, so 2 lines; height 2 x 56 x 1.1 + 16 = 139. The next element goes at y + 139 + its gap.
    \\- Compare with the h the tool returns after each add_text; when the real box is taller than planned, move what sits below it in your next reply.
    \\
    \\## Line length and alignment
    \\
    \\- Body lines of 35 to 60 characters: at size 22 that is a w of 400 to 640. Never a paragraph across the full 1120.
    \\- Left-align paragraphs, lists and anything longer than two lines. Center only titles, statements and short labels. Never justify.
    \\- Avoid a single word alone on the last line of a title: shorten the title or change w by 40 to 80 so the break falls better.
    \\- Break a two line title at a natural pause with a newline ("Crecer con\npropósito") when the automatic break looks wrong.
    \\
    \\## Writing for slides
    \\
    \\- Titles state the idea in 3 to 8 words, sentence case, no period.
    \\- Bullets: at most 4, each one line or two, starting with the key word; no period on one-line bullets. Prefer cards, steps or an icon grid to a plain bullet list.
    \\- Bullets as text: one text box per bullet with a small accent dot (ellipse 10 x 10) or an icon in front, not a "•" inside a long text box.
    \\- Numbers: big and short ("+42 %", "3,5x", "1,2 M"), with a short label under them.
    \\- Quotes in Georgia italic with real quotation marks (“ ”) and the author's name and role.
    \\- Emphasis comes from size, weight and color in separate text boxes; never underline, never all capitals in body text.
    \\
;
