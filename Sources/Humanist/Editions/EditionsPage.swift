import Foundation
import LibraryIndexing

/// The page with both books, passage beside passage.
enum EditionsPage {
    /// More paragraphs than this that only one book has are folded away, so
    /// that an introduction doesn't push the other book out of sight.
    static let longest = 8

    static func html(
        left: EditionText, right: EditionText, rows: [EditionMatcher.Row],
        fixed: Set<EditionMatcher.Point>
    ) -> String {
        var out = head
        func paragraphs(_ side: String, _ text: EditionText, _ range: Range<Int>) -> String {
            range.map { at in
                let one = text.paragraphs[at]
                let look = one.heading.map { " class=\"h h\($0)\"" } ?? ""
                return "<p id=\"\(side)\(at)\"\(look) dir=\"auto\">\(one.html)</p>"
            }.joined()
        }
        var at = 0
        while at < rows.count {
            if rows[at].isPair {
                let row = rows[at]
                let isFixed = row.left.contains { l in
                    row.right.contains { fixed.contains(.init(left: l, right: $0)) }
                }
                let kind = isFixed ? " fixed" : row.isSure ? "" : " unsure"
                let why = isFixed ? "You matched these."
                    : row.isSure ? "" : "Matched only by where they stand and how long they are."
                out += "<section class=\"row\(kind)\"><div>\(paragraphs("l", left, row.left))</div>"
                out += "<i class=\"mark\"\(why.isEmpty ? "" : " title=\"\(why)\"")></i>"
                out += "<div>\(paragraphs("r", right, row.right))</div></section>"
                at += 1
                continue
            }
            // Everything up to the next pair, one book after the other.
            let end = rows[at...].firstIndex(where: \.isPair) ?? rows.count
            for (side, text, ranges) in [
                ("l", left, rows[at..<end].map(\.left)), ("r", right, rows[at..<end].map(\.right)),
            ] {
                let ranges = ranges.filter { !$0.isEmpty }
                guard let first = ranges.first, let last = ranges.last else { continue }
                let all = first.lowerBound..<last.upperBound
                var inside = paragraphs(side, text, all)
                if all.count > longest {
                    inside = "<details><summary>\(all.count.formatted()) paragraphs only here</summary>\(inside)</details>"
                }
                let empty = "<div></div>", full = "<div>\(inside)</div>", mark = "<i class=\"mark\"></i>"
                out += "<section class=\"row alone\">"
                    + (side == "l" ? full + mark + empty : empty + mark + full) + "</section>"
            }
            at = end
        }
        return out + "</main><script>\(script)</script></body></html>"
    }

    private static let head = """
    <!DOCTYPE html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" \
    content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'"><style>
    :root { color-scheme: light dark; --tint: rgba(200,150,40,.20); --line: rgba(128,128,128,.28); }
    html { font: 17px/1.5 ui-serif, "New York", Georgia, serif; color: CanvasText; }
    body { margin: 0; cursor: default; }
    main { padding: 14px 0 60vh; }
    .row { display: grid; grid-template-columns: 1fr 1px 1fr; content-visibility: auto; contain-intrinsic-height: auto 130px; }
    .row > div { padding: 3px 26px; min-width: 0; overflow-wrap: break-word; }
    .mark { background: var(--line); position: relative; }
    .unsure > .mark::after, .fixed > .mark::after { position: absolute; top: 9px; left: -8px; width: 17px; height: 17px;
      font: 600 11px/17px system-ui; text-align: center; border-radius: 9px; background: Canvas; color: GrayText;
      box-shadow: 0 0 0 1px var(--line); }
    .unsure > .mark::after { content: "?"; }
    .fixed > .mark::after { content: "\\2713"; }
    .alone > div { color: color-mix(in srgb, CanvasText 62%, Canvas); }
    p { margin: 0; padding: 5px 9px; border-radius: 6px; -webkit-user-select: text; cursor: text; }
    .h { font-weight: 600; line-height: 1.3; padding-top: 14px; }
    .h1, .h2 { font-size: 1.25em; }
    sup, sub { line-height: 0; font-size: .7em; }
    details > summary { font: 13px system-ui; padding: 8px 9px; cursor: pointer; }
    .partner { background: var(--tint); }
    .chosen { background: var(--tint); box-shadow: inset 0 0 0 1.5px rgba(200,150,40,.75); }
    .picking-l [id^=l], .picking-r [id^=r] { cursor: pointer; }
    .picking-l [id^=l]:hover, .picking-r [id^=r]:hover { background: var(--tint); }
    </style></head><body><main>
    """

    private static let script = """
    const send = body => window.webkit?.messageHandlers.editions.postMessage(body);
    const main = document.querySelector('main');
    let lit = [];
    const light = (side, at, kind) => {
      const p = document.getElementById(side + at);
      if (p) { p.classList.add(kind); lit.push(p); }
    };
    const editions = {
      select(side, at, partners) {
        for (const p of lit) p.classList.remove('chosen', 'partner');
        lit = [];
        if (!side) return;
        light(side, at, 'chosen');
        for (const n of partners) light(side == 'l' ? 'r' : 'l', n, 'partner');
      },
      pick(side) { main.className = side ? 'picking-' + side : ''; },
      show(id, top) {
        const p = document.getElementById(id);
        if (!p) return;
        const folded = p.closest('details');
        if (folded) folded.open = true;
        p.scrollIntoView();
        // Rows that were never on screen only now have their real height.
        requestAnimationFrame(() => {
          p.scrollIntoView();
          scrollBy(0, -(top ?? 24));
        });
      },
    };
    main.addEventListener('click', event => {
      const p = event.target.closest('p[id]');
      if (!p || !getSelection().isCollapsed) return;
      send({ kind: 'click', side: p.id[0], at: +p.id.slice(1), top: p.getBoundingClientRect().top });
    });
    let waiting = 0, place;
    addEventListener('scroll', () => {
      if (waiting) return;
      waiting = setTimeout(() => {
        waiting = 0;
        for (const [side, x] of [['l', innerWidth / 4], ['r', innerWidth * 3 / 4]]) {
          for (const y of [30, 70, 130, 220]) {
            const p = document.elementFromPoint(x, y)?.closest('p[id]');
            if (!p) continue;
            if (side == 'l' || place?.at != scrollY) place = { id: p.id, top: p.getBoundingClientRect().top, at: scrollY };
            send({ kind: 'top', side, at: +p.id.slice(1) });
            break;
          }
        }
      }, 150);
    }, { passive: true });
    // Another text size or window width keeps the passage in its place.
    addEventListener('resize', () => { if (place) editions.show(place.id, place.top); });
    """
}
