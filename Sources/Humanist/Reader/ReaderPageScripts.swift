import LibraryIndexing

/// Scripts that run in each chapter the reader shows: links and note
/// pop-ups, and find.
enum ReaderPageScripts {

    /// Scrolling that works in both layouts. Page view moves the text with
    /// a transform, so ordinary scrolling would misplace it.
    static let scrolling = """
    (function() {
      function paged() {
        return window.humanistPagination && humanistPagination.isActive();
      }
      function maxY() {
        return document.documentElement.scrollHeight
          - document.documentElement.clientHeight;
      }
      window.humanistPlace = {
        /// How far into the chapter, 0 to 1.
        fraction: function() {
          if (paged()) { return humanistPagination.fraction(); }
          return maxY() > 0 ? window.scrollY / maxY() : 0;
        },
        go: function(fraction) {
          if (paged()) { humanistPagination.toFraction(fraction); return; }
          if (maxY() > 0) {
            window.scrollTo({ top: fraction * maxY(), behavior: 'auto' });
          }
        },
        /// Show an element or a range.
        reveal: function(target, options) {
          options = options || {};
          if (paged()) { humanistPagination.reveal(target); return; }
          if (target.scrollIntoView && !options.gently) {
            target.scrollIntoView({
              behavior: options.behavior || 'smooth', block: 'start'
            });
            return;
          }
          var rect = target.getBoundingClientRect();
          var height = window.innerHeight;
          if (rect.top < height * 0.08 || rect.bottom > height * 0.9) {
            window.scrollTo({
              top: window.scrollY + rect.top - height * 0.3, behavior: 'auto'
            });
          }
        },
      };
    })();
    """

    /// Hands link clicks to the app, which knows the chapters, and shows
    /// notes in a pop-up over the page.
    static let links = #"""
    (function() {
      var last = null;    // the link clicked last
      var popup = null;
      var blocks = 'p,li,dt,dd,td,th,tr,div,aside,blockquote,h1,h2,h3,h4,h5,h6,'
        + 'section,article,figure,figcaption,body';

      function tokens(el) {
        return ((el.getAttribute('epub:type') || '') + ' '
          + (el.getAttribute('role') || '')).toLowerCase().split(/\s+/);
      }
      function has(el, names) {
        return tokens(el).some(function(t) { return names.indexOf(t) !== -1; });
      }
      var noteTypes = ['footnote', 'endnote', 'rearnote', 'note',
                       'doc-footnote', 'doc-endnote'];
      var markTypes = ['noteref', 'doc-noteref'];
      function noteAround(el) {
        for (var n = el; n && n.getAttribute; n = n.parentElement) {
          if (has(n, noteTypes)) { return n; }
        }
        return null;
      }
      function hrefOf(a) {
        return a.getAttribute('href') || a.getAttribute('xlink:href');
      }

      // Many books don't say which links are note marks. Take a raised or
      // bracketed number or symbol that follows some text.
      function isNoteMark(a) {
        if (has(a, ['backlink', 'doc-backlink', 'referrer'])) { return false; }
        if (has(a, markTypes)) { return true; }
        var text = a.textContent.trim();
        if (!/^[\[(]?(\d{1,4}|[*\u2020\u2021\u00A7\u00B6]{1,4}|[a-z])[\])]?$/i.test(text)) {
          return false;
        }
        var raised = /^[\[(]/.test(text) || a.closest('sup') || a.querySelector('sup')
          || getComputedStyle(a).verticalAlign === 'super';
        if (!raised || noteAround(a)) { return false; }
        var block = a.closest(blocks);
        if (!block) { return false; }
        var before = document.createRange();
        before.setStart(block, 0);
        before.setEndBefore(a);
        return before.toString().trim() !== '';
      }

      function post(url, isNote) {
        window.webkit.messageHandlers.reader.postMessage({
          type: 'link', url: url, note: isNote,
        });
      }

      function close() {
        if (popup) { popup.remove(); popup = null; }
      }

      document.addEventListener('click', function(e) {
        var path = e.composedPath();
        var inPopup = popup && path.indexOf(popup) !== -1;
        var a = path.find(function(n) {
          return (n.localName === 'a' || n.localName === 'area') && hrefOf(n);
        });
        if (!inPopup) { close(); }
        if (!a || e.defaultPrevented) { return; }
        e.preventDefault();
        var url;
        try { url = new URL(hrefOf(a), a.baseURI).href; } catch (error) { return; }
        last = inPopup ? null : a;
        close();
        post(url, !inPopup && isNoteMark(a));
      });
      document.addEventListener('keydown', function(e) {
        if (e.key === 'Escape' && popup) { close(); e.preventDefault(); }
      });
      window.addEventListener('scroll', close, { passive: true });
      window.addEventListener('resize', close, { passive: true });

      // The element with `id` and what belongs to it, or null when it
      // isn't a note.
      function noteParts(doc, id) {
        var el = doc.getElementById(id)
          || Array.from(doc.getElementsByTagName('a')).find(function(a) {
               return a.getAttribute('name') === id;
             });
        if (!el) { return null; }
        var note = noteAround(el);
        if (note) { return note.textContent.trim() ? [note] : null; }
        var block = el.closest('p,li,dd,dt,tr,div,aside,blockquote');
        if (!block || block.querySelector('h1,h2,h3,h4,h5,h6')) { return null; }
        var parts = [block];
        if (block.localName === 'dt' && block.nextElementSibling) {
          parts.push(block.nextElementSibling);
        }
        var text = parts.map(function(p) { return p.textContent; }).join(' ').trim();
        return text && text.length <= 4000 ? parts : null;
      }

      // A copy that can stand on its own in the pop-up.
      function copy(part, base) {
        var out = document.createElement('div');
        Array.from(part.childNodes).forEach(function(child) {
          out.appendChild(document.importNode(child, true));
          if (child.localName === 'td' || child.localName === 'th') {
            out.appendChild(document.createTextNode(' '));
          }
        });
        out.querySelectorAll('script,style,iframe,object,embed').forEach(function(n) {
          n.remove();
        });
        out.querySelectorAll('*').forEach(function(n) {
          Array.from(n.attributes).forEach(function(attribute) {
            var name = attribute.name;
            if (name === 'id' || /^on/i.test(name)) { n.removeAttribute(name); }
            if (name === 'src' || name === 'href') {
              try { n.setAttribute(name, new URL(attribute.value, base).href); }
              catch (error) {}
            }
          });
        });
        // The way back is to close the pop-up.
        var first = out.querySelector('a');
        out.querySelectorAll('a').forEach(function(a) {
          var isBack = has(a, ['backlink', 'doc-backlink', 'referrer'])
            || /^[\u21A9\u21B5\u2191\u2190^\uFE0E\s]+$/.test(a.textContent);
          if (isBack && !/[\p{L}\p{N}]/u.test(a.textContent)) { a.remove(); return; }
          var start = document.createRange();
          start.setStart(out, 0);
          start.setEndBefore(a);
          if (isBack || (a === first && !start.toString().trim())) {
            a.replaceWith.apply(a, Array.from(a.childNodes));
          }
        });
        return out;
      }

      function element(name, className, text) {
        var el = document.createElement(name);
        if (className) { el.className = className; }
        if (text) { el.textContent = text; }
        return el;
      }

      window.humanistNote = {
        close: close,
        /// Shows the note `id` of a chapter by the link clicked last. False
        /// when there is no such note.
        show: function(xhtml, id, url) {
          close();
          var parser = new DOMParser();
          var doc = parser.parseFromString(xhtml, 'application/xhtml+xml');
          if (doc.getElementsByTagName('parsererror').length) {
            doc = parser.parseFromString(xhtml, 'text/html');
          }
          var parts = noteParts(doc, id);
          if (!parts || !last) { return false; }

          var body = getComputedStyle(document.body);
          var background = body.backgroundColor;
          if (/^rgba\(.*, 0\)$/.test(background) || background === 'transparent') {
            background = '#fff';
          }
          popup = element('div');
          popup.id = 'humanist-note';
          var root = popup.attachShadow({ mode: 'open' });
          var style = element('style');
          style.textContent =
            '.box { position: fixed; z-index: 2147483647; box-sizing: border-box;'
            + ' overflow: auto; overscroll-behavior: contain; padding: 0.8em 1em;'
            + ' border: 1px solid rgba(127,127,127,0.45); border-radius: 8px;'
            + ' box-shadow: 0 6px 24px rgba(0,0,0,0.28); outline: none;'
            + ' line-height: 1.45; text-align: left; }'
            + 'p { margin: 0 0 0.5em 0; } img { max-width: 100%; height: auto; }'
            + 'button { font: 12px -apple-system, sans-serif; color: inherit;'
            + ' opacity: 0.7; background: none; border: none; padding: 0.3em 0 0 0;'
            + ' cursor: pointer; text-decoration: underline; }';
          root.appendChild(style);
          var box = element('div', 'box');
          box.setAttribute('role', 'dialog');
          box.setAttribute('aria-label', 'Note');
          box.tabIndex = -1;
          box.style.background = background;
          box.style.color = body.color;
          box.style.fontFamily = body.fontFamily;
          box.style.fontSize = parseFloat(body.fontSize) * 0.92 + 'px';
          parts.forEach(function(part) { box.appendChild(copy(part, url)); });
          var go = element('button', '', 'Go to Note');
          go.addEventListener('click', function() { close(); post(url, false); });
          box.appendChild(go);
          root.appendChild(box);
          document.documentElement.appendChild(popup);

          // Under the mark, or above it where there is more room.
          var mark = last.getClientRects()[0] || last.getBoundingClientRect();
          var width = Math.min(440, window.innerWidth - 24);
          var below = window.innerHeight - mark.bottom - 20;
          var above = mark.top - 20;
          box.style.width = width + 'px';
          box.style.left = Math.max(12, Math.min(
            mark.left - 40, window.innerWidth - width - 12)) + 'px';
          var under = below >= Math.min(box.offsetHeight, 160) || below >= above;
          box.style.maxHeight = Math.max(80, Math.min(
            under ? below : above, window.innerHeight * 0.6)) + 'px';
          if (under) {
            box.style.top = mark.bottom + 8 + 'px';
          } else {
            box.style.bottom = window.innerHeight - mark.top + 8 + 'px';
          }
          box.focus({ preventScroll: true });
          return true;
        },
      };

      // Humanist's older stylesheet meant to raise note marks but didn't.
      // Books that style their own marks are left alone.
      function raiseMarks() {
        document.querySelectorAll('a').forEach(function(a) {
          if (!has(a, markTypes) || a.closest('sup') || a.querySelector('sup')) { return; }
          if (!/^(\d{1,4}|[*\u2020\u2021\u00A7\u00B6]{1,4}|[a-z])$/i.test(a.textContent.trim())) {
            return;
          }
          var look = getComputedStyle(a);
          if (look.verticalAlign !== 'baseline' || look.position !== 'static'
              || look.fontSize !== getComputedStyle(a.parentElement).fontSize) { return; }
          a.style.verticalAlign = 'super';
          a.style.fontSize = '0.75em';
          a.style.lineHeight = '0';
        });
      }
      if (document.readyState === 'complete') { raiseMarks(); }
      else { window.addEventListener('load', raiseMarks); }
    })();
    """#

    /// `humanistFind.show(needle, index, fraction)` marks every match in
    /// the chapter and goes to one: the match `index`, or else the first at
    /// or after `fraction` of the chapter. Returns the index gone to, or
    /// -1. With neither it only marks. The text is read as in `BookFinder`.
    static let find = """
    (function() {
      var blocks = new Set('\(BookFinder.blocks)'.split(' '));
      var skipped = new Set('\(BookFinder.skipped)'.split(' '));
      """ + #"""

      var known = new Map();
      function fold(c) {
        var out = known.get(c);
        if (out === undefined) {
          out = c.normalize('NFKD').toLowerCase().normalize('NFKD')
            .replace(/[\p{M}\u00AD\u200B-\u200D\u2060\uFEFF]/gu, '')
            .replace(/\u03C2/g, '\u03C3')
            .replace(/[\u2018\u2019\u201A\u201B\u2032]/g, "'")
            .replace(/[\u201C\u201D\u201E\u201F\u2033]/g, '"')
            .replace(/\s/g, ' ');
          known.set(c, out);
        }
        return out;
      }

      // The chapter's text and where each character of it stands.
      function read() {
        var text = [], nodes = [], offsets = [], lengths = [];
        function put(c, node, offset, length) {
          text.push(c); nodes.push(node); offsets.push(offset); lengths.push(length);
        }
        function lineBreak() {
          if (text[text.length - 1] !== '\n') { put('\n', null, 0, 0); }
        }
        function space(node, offset, length) {
          if (text[text.length - 1] !== ' ') { put(' ', node, offset, length); }
        }
        function visit(node) {
          if (node.nodeType === 3 || node.nodeType === 4) {
            var offset = 0;
            for (var c of node.data) {
              var folded = fold(c);
              for (var i = 0; i < folded.length; i++) {
                if (folded[i] === ' ') { space(node, offset, c.length); }
                else { put(folded[i], node, offset, c.length); }
              }
              offset += c.length;
            }
            return;
          }
          if (node.nodeType !== 1) { return; }
          var name = node.localName.toLowerCase();
          if (skipped.has(name)) { return; }
          if (name === 'br') { space(null, 0, 0); return; }
          var isBlock = blocks.has(name);
          if (isBlock) { lineBreak(); }
          for (var child = node.firstChild; child; child = child.nextSibling) { visit(child); }
          if (isBlock) { lineBreak(); }
        }
        visit(document.body);
        return { text: text.join(''), nodes: nodes, offsets: offsets, lengths: lengths };
      }

      function clear() {
        if (window.CSS && CSS.highlights) {
          CSS.highlights.delete('hu-search');
          CSS.highlights.delete('hu-search-current');
        }
      }

      function show(needle, index, fraction) {
        clear();
        if (!needle || !window.CSS || !CSS.highlights) { return -1; }
        var page = read(), ranges = [];
        for (var at = page.text.indexOf(needle); at !== -1;
             at = page.text.indexOf(needle, at + needle.length)) {
          var end = at + needle.length - 1;
          var range = document.createRange();
          range.setStart(page.nodes[at], page.offsets[at]);
          range.setEnd(page.nodes[end], page.offsets[end] + page.lengths[end]);
          ranges.push(range);
        }
        if (!ranges.length) { return -1; }
        if (!document.getElementById('hu-find-style')) {
          var style = document.createElement('style');
          style.id = 'hu-find-style';
          style.textContent =
            '::highlight(hu-search) { background-color: rgba(255, 204, 0, 0.45); }'
            + '::highlight(hu-search-current) {'
            + ' background-color: rgb(255, 150, 0); color: black; }';
          document.documentElement.appendChild(style);
        }
        if (index === null && fraction !== null) {
          // Matches come in reading order, so look for the first place
          // that isn't before the one the reader is at.
          var before = window.humanistPlace.fraction();
          if (Math.abs(before - fraction) > 0.0005) { window.humanistPlace.go(fraction); }
          index = ranges.findIndex(function(range) {
            var rect = range.getBoundingClientRect();
            if (window.humanistPagination && humanistPagination.isActive()) {
              return humanistPagination.pageOf(range) >= humanistPagination.page();
            }
            return rect.top >= 0;
          });
          if (index === -1) { index = null; fraction = null; }
        } else if (index !== null) {
          index = Math.min(index, ranges.length - 1);
        }
        var marks = new Highlight();
        ranges.forEach(function(range) { marks.add(range); });
        CSS.highlights.set('hu-search', marks);
        if (index === null) { return -1; }
        var current = new Highlight(ranges[index]);
        current.priority = 1;
        CSS.highlights.set('hu-search-current', current);
        window.humanistPlace.reveal(ranges[index], { gently: true });
        return index;
      }
      window.humanistFind = { show: show, clear: clear };
    })();
    """#
}
