pub const text =
    \\# Guide: icons
    \\
    \\One icon style per deck: outline icons on a 24 unit grid, stroke 2, round caps and joins, one color (currentColor). They read best inside a tinted badge: a rounded square (radius about a quarter of its size) or a circle in accent + 1F, with the icon in accent at half the badge's size, centered.
    \\
    \\## Placing an icon
    \\
    \\- add_svg {"svg":"<the markup>","x":...,"y":...,"w":32,"h":32,"color":"<accent>"}. Sizes: 24 to 28 in rows and lists, 32 in card badges, 40 to 56 on their own, 120 to 160 as a hero illustration (then set svg_stroke_width 1.5 so the lines stay elegant).
    \\- Centered in a badge: icon x = badge x + (badge w - icon w) / 2, same for y. A 64 badge at (112, 264) holds a 32 icon at (128, 280).
    \\- Filled variant for emphasis (stars, hearts, sparkles, bolts): replace fill="none" with fill="currentColor" on the root, keep the stroke.
    \\- Every icon in a set (three cards, four steps) has the same size, badge and color.
    \\
    \\## Drawing a new icon
    \\
    \\When none below fits, draw one the same way: viewBox 0 0 24 24, everything inside 2..22, stroke 2, round caps and joins, simple geometry (lines, circles, rounded rects, arcs), at most about 6 strokes, no fills, no text. Squint test: it must read at 28 units. Prefer an honest simple metaphor (a document for reports, a shield for security) over a detailed drawing.
    \\
    \\## The set
    \\
    \\Each line: name, what it means, the full markup.
    \\
    \\- check (done, yes, included):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12l5 5l10 -10"/></svg>
    \\- x (no, excluded, problem):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M18 6l-12 12M6 6l12 12"/></svg>
    \\- plus (add, more, benefit):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 5v14M5 12h14"/></svg>
    \\- arrow-right (next, go, result):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12h14M13 6l6 6l-6 6"/></svg>
    \\- trending-up (growth, sales, improvement):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 17l6 -6l4 4l8 -8"/><path d="M14 7h7v7"/></svg>
    \\- chart-bar (data, results, metrics):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 20h16"/><rect x="5" y="11" width="3" height="6" rx="1"/><rect x="10.5" y="7" width="3" height="10" rx="1"/><rect x="16" y="4" width="3" height="13" rx="1"/></svg>
    \\- target (goals, focus, objectives):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><circle cx="12" cy="12" r="5"/><circle cx="12" cy="12" r="1"/></svg>
    \\- clock (time, speed, schedule):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 3"/></svg>
    \\- calendar (dates, events, planning):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="5" width="16" height="16" rx="2"/><path d="M16 3v4M8 3v4M4 11h16"/></svg>
    \\- user (person, customer, profile):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="8" r="4"/><path d="M6 21v-2a4 4 0 0 1 4 -4h4a4 4 0 0 1 4 4v2"/></svg>
    \\- users (team, community, audience):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="9" cy="7" r="4"/><path d="M3 21v-2a4 4 0 0 1 4 -4h4a4 4 0 0 1 4 4v2"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/><path d="M21 21v-2a4 4 0 0 0 -3 -3.85"/></svg>
    \\- mail (contact, email, message):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 7l9 6l9 -6"/></svg>
    \\- chat (conversation, support, feedback):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 4h14a2 2 0 0 1 2 2v9a2 2 0 0 1 -2 2h-7l-5 4v-4h-2a2 2 0 0 1 -2 -2v-9a2 2 0 0 1 2 -2z"/></svg>
    \\- globe (world, international, web):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><path d="M3.6 9h16.8M3.6 15h16.8"/><path d="M12 3a15 15 0 0 1 0 18M12 3a15 15 0 0 0 0 18"/></svg>
    \\- lock (security, privacy, access):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="5" y="11" width="14" height="10" rx="2"/><path d="M8 11v-4a4 4 0 0 1 8 0v4"/></svg>
    \\- shield-check (protection, trust, quality):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l8 3v6c0 5 -3.5 8 -8 9c-4.5 -1 -8 -4 -8 -9v-6z"/><path d="M9 12l2 2l4 -4"/></svg>
    \\- bolt (energy, fast, power):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M13 3v7h6l-8 11v-7h-6l8 -11"/></svg>
    \\- heart (care, love, health):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 20s-7 -4.5 -7 -10a4 4 0 0 1 7 -2.6a4 4 0 0 1 7 2.6c0 5.5 -7 10 -7 10z"/></svg>
    \\- star (quality, favorite, rating):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polygon points="12,3 14.35,8.76 20.56,9.22 15.8,13.24 17.29,19.28 12,16 6.71,19.28 8.2,13.24 3.44,9.22 9.65,8.76"/></svg>
    \\- bulb (idea, innovation, insight):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M9 18h6M10 21h4"/><path d="M12 3a6 6 0 0 0 -4 10.5c.8 .8 1 1.5 1 2.5h6c0 -1 .2 -1.7 1 -2.5a6 6 0 0 0 -4 -10.5z"/></svg>
    \\- leaf (nature, sustainability, organic):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M5 19c0 -9 5 -14 14 -14c0 9 -5 14 -14 14z"/><path d="M5 19l8 -8"/></svg>
    \\- home (home, real estate, base):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 11l8 -7l8 7"/><path d="M6 10v10h12v-10"/><path d="M10 20v-5h4v5"/></svg>
    \\- pin (place, location, office):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 21s-6 -5.5 -6 -11a6 6 0 0 1 12 0c0 5.5 -6 11 -6 11z"/><circle cx="12" cy="10" r="2"/></svg>
    \\- search (research, analysis, find):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="11" cy="11" r="6"/><path d="M20 20l-4.5 -4.5"/></svg>
    \\- sliders (settings, options, control):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 6h10M18 6h2M4 12h4M12 12h8M4 18h12"/><circle cx="16" cy="6" r="2"/><circle cx="10" cy="12" r="2"/><circle cx="18" cy="18" r="2"/></svg>
    \\- book (learning, guide, education):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 5a2 2 0 0 1 2 -2h13v16h-13a2 2 0 0 0 -2 2z"/><path d="M4 21v-16"/><path d="M8 7h7"/></svg>
    \\- trophy (achievement, winning, awards):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M8 21h8M12 17v4M7 4h10v5a5 5 0 0 1 -10 0z"/><path d="M7 6h-3v1a3 3 0 0 0 3 3M17 6h3v1a3 3 0 0 1 -3 3"/></svg>
    \\- sparkle (new, magic, AI, highlight):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3c.8 5.4 2.6 7.2 9 9c-6.4 1.8 -8.2 3.6 -9 9c-.8 -5.4 -2.6 -7.2 -9 -9c6.4 -1.8 8.2 -3.6 9 -9z"/></svg>
    \\- layers (structure, platform, stack):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l9 5l-9 5l-9 -5z"/><path d="M3 13l9 5l9 -5"/></svg>
    \\- gift (gifts, rewards, holidays):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="8" width="18" height="4" rx="1"/><path d="M5 12v9h14v-9M12 8v13"/><path d="M12 8c-2 -4 -6 -4 -6 -1.5c0 1.5 3 1.5 6 1.5c3 0 6 0 6 -1.5c0 -2.5 -4 -2.5 -6 1.5"/></svg>
    \\- rocket (launch, startup, growth):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3c3 2 5 5.5 5 9.5l-2 3.5h-6l-2 -3.5c0 -4 2 -7.5 5 -9.5z"/><circle cx="12" cy="10" r="1.5"/><path d="M9 16l-2.5 3.5l3 -1M15 16l2.5 3.5l-3 -1M12 18v3"/></svg>
    \\- money (money, price, budget):
    \\  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="6" width="18" height="12" rx="2"/><circle cx="12" cy="12" r="2.5"/><path d="M7 9.5v5M17 9.5v5"/></svg>
    \\
;
