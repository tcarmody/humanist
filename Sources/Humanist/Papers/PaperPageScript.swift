/// Turns a paper's web page, as arXiv makes it with LaTeXML, into the
/// chapters of an EPUB. It runs in a page of its own, with the paper's page
/// passed in as text and read by `DOMParser`, which runs none of its
/// scripts and fetches nothing.
enum PaperPageScript {

    /// Defines `humanistPaper(html, options)`. The options are `url`, where
    /// the page came from, and `source`, a line for the front page.
    /// Gives null when the page isn't a paper.
    static let source = #"""
    window.humanistPaper = function(html, options) {
      var XHTML = 'http://www.w3.org/1999/xhtml';
      var MATHML = 'http://www.w3.org/1998/Math/MathML';
      var OPS = 'http://www.idpf.org/2007/ops';
      var doc = new DOMParser().parseFromString(html, 'text/html');
      var article = doc.querySelector('article.ltx_document');
      if (!article) { return null; }

      var baseElement = doc.querySelector('base[href]');
      var base = options.url;
      try {
        if (baseElement) { base = new URL(baseElement.getAttribute('href'), base).href; }
      } catch (error) {}
      // The same page may be named with or without its version.
      function pageOf(url) {
        return url.split(/[?#]/)[0].replace(/\/$/, '').replace(/v\d+$/, '');
      }
      var pages = [pageOf(base), pageOf(options.url)];

      function all(selector, root) {
        return Array.from((root || article).querySelectorAll(selector));
      }
      function make(name, className, children) {
        var el = doc.createElement(name);
        if (className) { el.className = className; }
        (children || []).forEach(function(child) { el.append(child); });
        return el;
      }
      function unwrap(el) { el.replaceWith.apply(el, Array.from(el.childNodes)); }
      function rename(el, name, className) {
        var out = make(name, className, Array.from(el.childNodes));
        if (el.id) { out.id = el.id; }
        el.replaceWith(out);
        return out;
      }
      function squeezed(text) { return text.replace(/\s+/g, ' ').trim(); }
      function has(el, name) { return el.classList.contains(name); }

      // What a reader doesn't need.
      all('script,style,link,meta,template,noscript,iframe,form,button,input,'
        + 'header,footer,nav,.ltx_TOC,.ltx_ERROR,.ltx_listing_data,.ltx_rule,'
        + '.ltx_phantom,.ltx_pagination,.ltx_page_footer,.ltx_page_logo,'
        + '.ltx_author_before,.ltx_role_institutetext:empty,annotation,annotation-xml,'
        + '#license-tr,#watermark-tr,#target-section').forEach(function(el) {
        el.remove();
      });
      var comments = doc.createTreeWalker(article, NodeFilter.SHOW_COMMENT);
      var found = [];
      while (comments.nextNode()) { found.push(comments.currentNode); }
      found.forEach(function(comment) { comment.remove(); });
      all('semantics').forEach(function(el) {
        // MathML allows one child where the wrapper stood.
        if (el.children.length > 1) {
          var row = doc.createElementNS(MATHML, 'mrow');
          row.append.apply(row, Array.from(el.childNodes));
          el.replaceWith(row);
        } else { unwrap(el); }
      });

      // Links inside the paper keep only the part after the #.
      all('a').forEach(function(a) {
        var href = a.getAttribute('href');
        var target = null;
        if (href) {
          try { target = new URL(href, base); } catch (error) {}
        }
        if (!target || !/^(https?|mailto):$/.test(target.protocol)) { unwrap(a); return; }
        if (target.hash && (href[0] === '#' || pages.indexOf(pageOf(target.href)) !== -1)) {
          var id = target.hash.slice(1);
          try { id = decodeURIComponent(id); } catch (error) {}
          if (!doc.getElementById(id)) { unwrap(a); return; }
          a.setAttribute('href', '#' + id);
        } else { a.setAttribute('href', target.href); }
      });
      // Every paragraph and formula has an id. Keep those that are used.
      var used = {};
      all('a[href^="#"]').forEach(function(a) {
        used['#' + a.getAttribute('href').slice(1)] = true;
      });
      all('[id]').forEach(function(el) {
        if (!used['#' + el.id] && !el.closest('svg')) { el.removeAttribute('id'); }
      });

      // Notes: a mark in the text, and the note at the end of its section.
      var notes = [];
      var notesByMark = {};
      all('.ltx_note').forEach(function(note) {
        var role = (note.className.match(/ltx_role_(\w+)/) || [])[1] || '';
        var markElement = note.querySelector('.ltx_note_mark');
        var mark = markElement ? squeezed(markElement.textContent) : '';
        if (role === 'footnotemark') {
          note.replaceWith(make('sup', 'mark', [mark]));
          return;
        }
        var content = note.querySelector('.ltx_note_content');
        if (!content || ['footnote', 'footnotetext', 'thanks', 'endnote', '']
            .indexOf(role) === -1) { note.remove(); return; }
        all('.ltx_note_mark,.ltx_tag_note,.ltx_note_type', content)
          .filter(function(el) { return el.closest('.ltx_note') === note; })
          .forEach(function(el) { el.remove(); });
        if (!squeezed(content.textContent) && !content.querySelector('math,img')) {
          note.remove();
          return;
        }
        var number = notes.length + 1;
        var entry = { id: 'fn-' + number, mark: mark || '*', content: content, owner: null };
        notes.push(entry);
        notesByMark[entry.mark] = entry;
        if (note.id) {
          all('a[href="#' + CSS.escape(note.id) + '"]').forEach(function(a) {
            a.setAttribute('href', '#' + entry.id);
          });
        }
        var place = make('a', 'noteref', [entry.mark]);
        place.setAttribute('href', '#' + entry.id);
        if (role === 'footnotetext') {
          // The mark is elsewhere; this only shows which section it is in.
          place.className = 'noteplace';
          place.textContent = '';
        }
        note.replaceWith(place);
      });
      all('sup.mark').forEach(function(sup) {
        var entry = notesByMark[sup.textContent];
        if (!entry) { sup.className = ''; return; }
        var a = make('a', 'noteref', [entry.mark]);
        a.setAttribute('href', '#' + entry.id);
        sup.replaceWith(a);
      });

      // Works on the article and on each note, which has left it by now.
      var blocks = 'p,div,table,figure,pre,ul,ol,dl,blockquote,section,h1,h2,h3,h4,h5,h6';
      function tidy(root) {
        function each(selector, action) { all(selector, root).forEach(action); }

        each('math', function(math) {
          math.querySelectorAll('*').forEach(function(el) {
            ['class', 'id', 'xref', 'style', 'href'].forEach(function(name) {
              el.removeAttribute(name);
            });
          });
          ['class', 'id', 'style'].forEach(function(name) { math.removeAttribute(name); });
          all('mo', math).forEach(function(el) {
            if (squeezed(el.textContent) !== '%') { return; }
            el.setAttribute('lspace', '0');
            el.setAttribute('rspace', '0');
          });
          // Half a formula, as in "8×" or "≤ 5", isn't spaced like a whole one.
          if (math.getAttribute('display') === 'block') { return; }
          var row = math;
          while (row.children.length === 1 && /^(mrow|mstyle)$/.test(row.children[0].localName)) {
            row = row.children[0];
          }
          [row.firstElementChild, row.lastElementChild].forEach(function(el) {
            if (el && el.localName === 'mo' && /^[%×÷·±+\-−=<>≤≥≈∼~→←↑↓]$/.test(squeezed(el.textContent))) {
              el.setAttribute('lspace', '0');
              el.setAttribute('rspace', '0');
            }
          });
        });

        // Listings and algorithms.
        each('.ltx_listing', function(listing) {
          if (listing.closest('pre') || !listing.querySelector('.ltx_listingline')) { return; }
          var code = make('code');
          var lines = all('.ltx_listingline', listing);
          lines.forEach(function(line, index) {
            all('br', line).forEach(function(br) { br.remove(); });
            all('.ltx_tag_listingline', line).forEach(function(tag) {
              tag.textContent = squeezed(tag.textContent) + '  ';
            });
            // Spaces around a line end belong to the page's source, the
            // others to the listing.
            var walker = doc.createTreeWalker(line, NodeFilter.SHOW_TEXT);
            var afterSpace = true;
            var last = null;
            while (walker.nextNode()) {
              var text = walker.currentNode;
              if (text.parentElement.closest('math')) { afterSpace = false; continue; }
              var pieces = text.data.split(/[ \t]*[\r\n][ \t\r\n]*/);
              text.data = pieces.reduce(function(out, piece) {
                var space = out ? / $/.test(out) : afterSpace;
                return out + (space ? '' : ' ') + piece;
              });
              if (text.data) { afterSpace = / $/.test(text.data); }
              last = text;
            }
            if (last && line.textContent.endsWith(last.data)) {
              last.data = last.data.replace(/ +$/, '');
            }
            if (index) { code.append('\n'); }
            code.append.apply(code, Array.from(line.childNodes));
          });
          var pre = make('pre', 'hu-code', [code]);
          if (listing.id) { pre.id = listing.id; }
          listing.replaceWith(pre);
        });

        // Tables, some of which LaTeXML makes out of spans.
        var parts = { ltx_tabular: 'table', ltx_thead: 'thead', ltx_tbody: 'tbody',
                      ltx_tfoot: 'tfoot', ltx_tr: 'tr' };
        Object.keys(parts).forEach(function(name) {
          each('span.' + name, function(el) {
            rename(el, parts[name], el.className);
          });
        });
        each('span.ltx_td', function(el) {
          var cell = rename(el, has(el, 'ltx_th') ? 'th' : 'td', el.className);
          var spans = (el.className.match(/ltx_colspan_(\d+)/) || [])[1];
          var rows = (el.className.match(/ltx_rowspan_(\d+)/) || [])[1];
          if (spans) { cell.setAttribute('colspan', spans); }
          if (rows) { cell.setAttribute('rowspan', rows); }
        });
        each('th,td', function(cell) {
          var names = [];
          if (has(cell, 'ltx_align_right')) { names.push('right'); }
          if (has(cell, 'ltx_align_center')) { names.push('center'); }
          if (has(cell, 'ltx_border_t') || has(cell, 'ltx_border_tt')) { names.push('above'); }
          if (has(cell, 'ltx_border_b') || has(cell, 'ltx_border_bb')) { names.push('below'); }
          if (has(cell, 'ltx_eqn_center_padleft') || has(cell, 'ltx_eqn_center_padright')) {
            names.push('pad');
          }
          if (has(cell, 'ltx_eqn_eqno')) { names = ['number']; }
          cell.className = names.join(' ');
        });
        each('table', function(table) {
          table.className = has(table, 'ltx_eqn_table') ? 'equation' : 'tabular';
          if (!table.parentElement.closest('table')) {
            var box = make('div', 'wide');
            table.replaceWith(box);
            box.append(table);
          }
        });

        // Pictures.
        each('object[data],embed[src]', function(el) {
          var image = make('img');
          image.setAttribute('src', el.getAttribute('data') || el.getAttribute('src'));
          ['width', 'height'].forEach(function(name) {
            if (el.getAttribute(name)) { image.setAttribute(name, el.getAttribute(name)); }
          });
          el.replaceWith(image);
        });
        each('img', function(image) {
          var url = null;
          try { url = new URL(image.getAttribute('src') || '', base); } catch (error) {}
          if (!image.getAttribute('src') || !url || !/^(https?|data):$/.test(url.protocol)) {
            image.replaceWith(make('span', 'missing', ['[Picture missing from the page]']));
            return;
          }
          var figure = image.closest('figure');
          // Two figures side by side can share an element. A picture's
          // caption is the one after it, or else the last.
          var captions = figure ? all('figcaption', figure) : [];
          var caption = captions.find(function(el) {
            return image.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING;
          }) || captions[captions.length - 1];
          var tag = caption && caption.querySelector('.ltx_tag');
          var alt = image.getAttribute('alt') || '';
          if (!alt || /^refer to caption$/i.test(alt)) {
            alt = tag ? squeezed(tag.textContent).replace(/[:.]$/, '') : '';
          }
          image.setAttribute('alt', alt);
          image.setAttribute('src', url.href);
        });
        each('.ltx_flex_figure', function(el) { el.className = 'panels'; });
        each('.ltx_flex_cell', function(el) {
          var size = (el.className.match(/ltx_flex_size_(\d+)/) || [])[1];
          // Tables go below each other when they don't fit.
          el.className = size > 1 && !el.querySelector('table')
            ? 'panel panel-' + Math.min(size, 4) : 'panel';
        });
        each('.ltx_flex_break', function(el) { el.remove(); });

        // Lists: a bullet or a number comes from the list or from the
        // text, not from both.
        each('.ltx_item', function(item) {
          var tag = Array.from(item.children).find(function(el) {
            return has(el, 'ltx_tag');
          });
          if (!tag || item.localName !== 'li') { return; }
          var text = squeezed(tag.textContent);
          if (/^[\u2022\u25E6\u2219\u00B7*\u2013\u2014-]?$/.test(text) && !tag.querySelector('math')) {
            tag.remove();
            return;
          }
          item.parentElement.className = 'tagged';
          tag.append(' ');
          var first = item.querySelector('p');
          if (first) { first.prepend(tag); }
        });
        each('.ltx_biblist', function(list) { rename(list, 'div', 'references'); });
        each('.ltx_bibitem', function(item) {
          var tag = item.querySelector('.ltx_tag_bibitem');
          if (tag) { tag.append(' '); }
          rename(item, 'p', 'reference');
        });

        // Headings that open a paragraph are part of it.
        each('.ltx_title_theorem,.ltx_title_proof', function(title) {
          if (!/^h\d$/.test(title.localName)) { return; }
          title = rename(title, 'strong');
          title.append(' ');
          var first = title.parentElement.querySelector('p');
          if (first) { first.prepend(title); }
          else { title.replaceWith(make('p', '', [title.cloneNode(true)])); }
        });
        each('foreignObject', function(label) {
          // The boxes were measured for these letters.
          all('.ltx_font_sansserif', label).forEach(function(el) {
            el.setAttribute('style', (el.getAttribute('style') || '')
              + ';font-family:Helvetica,Arial,sans-serif;font-size:0.94em');
          });
          var isOneLine = !label.querySelector('.ltx_p,br,p,table');
          all('.ltx_p', label).forEach(function(el) {
            if (squeezed(el.textContent) || el.querySelector('math,img')) {
              var line = rename(el, 'div', el.className);
              if (has(line, 'ltx_align_left')) { line.setAttribute('style', 'text-align:left'); }
            } else { el.remove(); }
          });
          // An algorithm in a box is a list, its numbers beside its lines.
          all('span.ltx_item', label).forEach(function(el) {
            var item = rename(el, 'div', el.className);
            item.setAttribute('style', 'display:flex;gap:0.6em;text-align:left');
            var tag = Array.from(item.children).find(function(child) {
              return has(child, 'ltx_tag');
            });
            if (tag) { tag.setAttribute('style', 'flex:none;min-width:1.2em'); }
          });
          label.setAttribute('style', (label.getAttribute('style') || '')
            + ';line-height:1.2;text-indent:0;color:#000'
            + (isOneLine ? ';white-space:nowrap' : ''));
        });
        each('span.ltx_inline-block', function(el) {
          if (el.nextSibling && !el.closest('svg')) { el.after(' '); }
        });
        each('span.ltx_p', function(el) {
          if (el.nextElementSibling) { el.append(make('br')); }
        });
        each('p.ltx_align_center', function(el) { el.className = 'middle'; });
        each('.ltx_noindent', function(el) {
          var first = el.matches('p') ? el : el.querySelector('p');
          if (first && !first.className.includes('middle')) { first.className = 'flush'; }
          else if (!first && all(blocks, el).every(function(block) {
            return block.closest('svg');
          })) { rename(el, 'p', 'flush'); }
        });

        // Letters.
        var fonts = { ltx_font_bold: 'b', ltx_font_italic: 'i', ltx_font_slanted: 'i',
                      ltx_font_typewriter: 'code', ltx_underline: 'u',
                      ltx_text_underline: 'u', ltx_text_strikethrough: 's' };
        each('[class*="ltx_font_"],[class*="underline"],[class*="strikethrough"]',
          function(el) {
            if (el.closest('math') || (el.closest('svg') && !el.closest('foreignObject'))) {
              return;
            }
            var outer = el.localName === 'span';
            if (!outer && !/^(p|td|th|em|a|cite)$/.test(el.localName)) { return; }
            var wrappers = Object.keys(fonts).filter(function(name) { return has(el, name); })
              .map(function(name) { return fonts[name]; });
            if (el.closest('pre')) {
              wrappers = wrappers.filter(function(name) { return name !== 'code'; });
            }
            if (el.localName === 'em') {
              wrappers = wrappers.filter(function(name) { return name !== 'i'; });
              if (!has(el, 'ltx_font_italic')) { el = rename(el, 'span'); }
            }
            // These end what is around them.
            if (has(el, 'ltx_font_medium')) { wrappers.push('medium'); }
            if (has(el, 'ltx_font_upright')) { wrappers.push('upright'); }
            if (has(el, 'ltx_font_smallcaps')) { wrappers.push('small-capitals'); }
            wrappers.forEach(function(name) {
              var inner = name.length > 4 ? make('span', name) : make(name);
              inner.append.apply(inner, Array.from(el.childNodes));
              el.append(inner);
            });
          });
        each('cite', unwrap);
        // Marks that open an entry of the reference list in a pop-up.
        each('a[href^="#bib"]', function(a) { a.className = 'cited'; });

        each('figcaption,caption', function(caption) {
          caption = caption.localName === 'caption' ? rename(caption, 'figcaption') : caption;
          if (!caption.querySelector('p')) {
            caption.append(make('p', '', Array.from(caption.childNodes)));
          }
        });
        each('span', function(span) {
          if (!/^(small-capitals|medium|upright|missing)$/.test(span.className) && !span.closest('svg')) {
            if (span.id && !span.firstElementChild) { return; }
            unwrap(span);
          }
        });

        // Paragraphs hold only text.
        each('b,i,u,s,em,strong,code,small,a', function(el) {
          if (!el.closest('svg,pre') && el.querySelector(blocks)) { unwrap(el); }
        });
        each('p', function(p) {
          if (!Array.from(p.children).some(function(el) { return el.matches(blocks); })) {
            return;
          }
          var pieces = [];
          var text = null;
          Array.from(p.childNodes).forEach(function(node) {
            if (node.nodeType === 1 && node.matches(blocks)) {
              text = null;
              pieces.push(node);
              return;
            }
            if (!text) {
              if (node.nodeType === 3 && !node.data.trim()) { return; }
              text = make('p', p.className);
              pieces.push(text);
            }
            text.append(node);
          });
          if (p.id && pieces.length && !pieces[0].id) { pieces[0].id = p.id; }
          p.replaceWith.apply(p, pieces);
        });
        function isBlock(node) {
          return node.nodeType === 1 && (node.matches(blocks) || node.localName === 'figcaption');
        }
        all('div', root).reverse().forEach(function(div) {
          if (div.closest('svg')
              || /^(wide|panels|panel\b.*|references)$/.test(div.className)) { return; }
          var nodes = Array.from(div.childNodes).filter(function(node) {
            return node.nodeType !== 3 || node.data.trim();
          });
          var theorem = has(div, 'ltx_theorem') || has(div, 'ltx_proof');
          var abstract = has(div, 'ltx_abstract');
          if (!nodes.length) { div.remove(); return; }
          if (!nodes.some(isBlock)) { rename(div, 'p'); return; }
          if (theorem || abstract) {
            div.className = theorem ? 'theorem' : 'abstract';
            return;
          }
          if (nodes.every(isBlock)) {
            if (div.id && !nodes[0].id) { nodes[0].id = div.id; }
            else if (div.id) { return; }
            unwrap(div);
          } else { div.className = ''; }
        });
        each('p', function(p) {
          if (!squeezed(p.textContent) && !p.querySelector('img,svg,math') && !p.id) {
            p.remove();
          }
        });
      }

      all('.ltx_title_appendix > .ltx_tag').forEach(function(tag) {
        tag.textContent = squeezed(tag.textContent).replace(/[:.]$/, '') + ': ';
      });

      // The authors, a line for each, with their notes below.
      all('.ltx_authors').forEach(function(authors) {
        var lines = [];
        all('.ltx_creator', authors).forEach(function(creator) {
          all('.ltx_personname', creator).forEach(function(name) {
            lines.push(make('p', 'author', Array.from(name.childNodes)));
          });
          all('.ltx_author_notes', creator).forEach(function(note) {
            all('br', note).forEach(function(br) { br.replaceWith(' '); });
            all('.ltx_contact', note).filter(function(el) {
              // A label with nothing after it but punctuation.
              var label = el.querySelector('.ltx_contact_name');
              var text = el.textContent.slice(label ? label.textContent.length : 0);
              if (/[\p{L}\p{N}]/u.test(text) || el.querySelector('math,img')) { return true; }
              el.remove();
              return false;
            }).forEach(function(el, index, contacts) {
              if (index) {
                var gap = el.previousSibling;
                if (gap && gap.nodeType === 3 && !gap.data.trim()) { gap.remove(); }
                el.prepend('; ');
              }
              var end = el.lastChild;
              if (index < contacts.length - 1 && end.nodeType === 3) {
                end.data = end.data.trimEnd();
              }
            });
            if (!squeezed(note.textContent)) { return; }
            lines.push(make('p', 'author-note', Array.from(note.childNodes)));
          });
        });
        if (!lines.length) {
          lines.push(make('p', 'author', Array.from(authors.childNodes)));
        }
        authors.replaceWith.apply(authors, lines);
      });
      // Set again after `tidy`, which knows nothing of these.
      tidy(article);
      notes.forEach(function(note) { tidy(note.content); });

      // One chapter for each section.
      var chapters = [];
      function open(kind) {
        var chapter = { kind: kind, nodes: [], title: '', sections: [] };
        chapters.push(chapter);
        return chapter;
      }
      var front = open('front');
      Array.from(article.childNodes).forEach(function(node) {
        var current = chapters[chapters.length - 1];
        if (node.nodeType !== 1) {
          if (node.nodeType === 3 && node.data.trim()) {
            current.nodes.push(make('p', '', [node.data]));
          }
          return;
        }
        if (node.localName === 'section') {
          if (/ltx_(section|appendix|chapter|part)\b/.test(node.className)) {
            current = open(has(node, 'ltx_appendix') ? 'appendix' : 'chapter');
          } else if (has(node, 'ltx_bibliography')) {
            current = open('bibliography');
          }
        }
        current.nodes.push(node);
      });

      var titleElement = article.querySelector('h1');
      // A title with a logo or stray layout commands loses words.
      if (titleElement && options.title && (titleElement.querySelector('img,svg')
          || /\[-?[\d.]+(em|ex|pt|mm|cm)\]/.test(titleElement.textContent))) {
        titleElement.textContent = options.title;
      }
      var bodies = chapters.map(function(chapter, index) {
        var body = make('div', '', chapter.nodes);
        if (index === 0) {
          // A paper with no title of its own on the page still gets one.
          if (!titleElement) {
            body.prepend(make('h1', '', [options.title || 'Paper']));
          } else { body.prepend(titleElement); }
          if (options.source) {
            var line = make('p', 'source', [options.source + ' ']);
            var link = make('a', '', [options.link]);
            link.setAttribute('href', options.link);
            line.append(link);
            body.append(line);
          }
        } else {
          all('h2,h3,h4,h5,h6', body).forEach(function(heading) {
            rename(heading, 'h' + (heading.localName[1] - 1));
          });
        }
        all('.ltx_abstract h6,.abstract h6', body).forEach(function(heading) {
          rename(heading, 'h2');
        });
        all('section', body).forEach(function(section) {
          if (!section.id) { unwrap(section); return; }
          var first = section.firstElementChild;
          if (first && !first.id) { first.id = section.id; unwrap(section); }
        });
        return body;
      });

      // Where each note goes, and which file each id is in.
      function fileName(index) {
        return 'chapter-' + String(index + 1).padStart(3, '0') + '.xhtml';
      }
      bodies.forEach(function(body, index) {
        // A note may have a note.
        for (var turn = 0; turn < 3; turn++) {
          notes.forEach(function(note) {
            if (note.owner !== null) { return; }
            if (!body.querySelector('a[href="#' + note.id + '"]')) { return; }
            note.owner = index;
            var section = body.querySelector('section.notes');
            if (!section) {
              section = make('section', 'notes');
              body.append(section);
            }
            var aside = make('aside', 'note');
            aside.id = note.id;
            var marker = make('span', 'fn-marker', [note.mark]);
            var first = note.content.querySelector('p');
            var blocksInside = note.content.querySelector('p,div,table,pre,ul,ol');
            if (blocksInside) {
              if (!first) { first = make('p'); aside.append(first); }
              first.prepend(marker, ' ');
              aside.append.apply(aside, Array.from(note.content.childNodes));
            } else {
              aside.append(make('p', '', [marker, ' '].concat(
                Array.from(note.content.childNodes))));
            }
            section.append(aside);
          });
        }
        all('.noteplace', body).forEach(function(el) { el.remove(); });
      });

      var fileOf = {};
      bodies.forEach(function(body, index) {
        all('[id]', body).forEach(function(el) {
          if (el.closest('svg') || fileOf[el.id] !== undefined) { return; }
          fileOf[el.id] = index;
        });
      });
      var wanted = {};
      bodies.forEach(function(body, index) {
        all('a[href^="#"]', body).forEach(function(a) {
          var id = a.getAttribute('href').slice(1);
          if (fileOf[id] === undefined) { unwrap(a); return; }
          wanted[id] = true;
          if (fileOf[id] !== index) { a.setAttribute('href', fileName(fileOf[id]) + '#' + id); }
        });
      });

      // The pictures, each fetched once.
      var images = [];
      var named = {};
      bodies.forEach(function(body) {
        all('img', body).forEach(function(image) {
          var url = image.getAttribute('src');
          if (!named[url]) {
            var kind = (url.match(/^data:image\/(\w+)/) || url.split(/[?#]/)[0]
              .match(/\.(png|jpe?g|gif|svg|webp)$/i) || [])[1] || 'png';
            kind = kind.toLowerCase();
            named[url] = 'image-' + String(images.length + 1).padStart(3, '0') + '.' + kind;
            images.push({ url: url, name: named[url] });
          }
          image.setAttribute('src', '../images/' + named[url]);
        });
      });

      var allowed = { a: ['href'], img: ['src', 'alt', 'width', 'height'],
                      td: ['colspan', 'rowspan'], th: ['colspan', 'rowspan'],
                      ol: ['start'] };
      var classes = /^(noteref|cited|hu-code|equation|tabular|right|center|above|below|pad|number|wide|panels|panel(-\d)?|missing|tagged|flush|references|reference|middle|small-capitals|medium|upright|theorem|abstract|notes|note|fn-marker|author|author-note|source)$/;
      var invalid = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]/g;

      function clean(body) {
        var seen = {};
        var count = 0;
        all('*', body).forEach(function(el) {
          if (/^(script|style)$/i.test(el.localName)) { el.remove(); return; }
          var drawing = el.closest('svg');
          var math = el.namespaceURI === MATHML;
          Array.from(el.attributes).forEach(function(attribute) {
            var name = attribute.name;
            var keep;
            if (/^on/i.test(name) || !/^[A-Za-z_][\w.-]*(:[A-Za-z_][\w.-]*)?$/.test(name)
                || /^\s*javascript:/i.test(attribute.value)) { keep = false; }
            else if (drawing) { keep = name !== 'class' && !/^xmlns/.test(name); }
            else if (math) { keep = !/^(xmlns|data-|aria-)/.test(name); }
            else if (name === 'class') {
              var names = attribute.value.split(/\s+/).filter(function(part) {
                return classes.test(part);
              });
              if (names.length) { el.setAttribute('class', names.join(' ')); }
              keep = names.length > 0;
            }
            else if (name === 'id') {
              keep = wanted[attribute.value] && !seen[attribute.value];
              seen[attribute.value] = true;
            }
            else { keep = (allowed[el.localName] || []).indexOf(name) !== -1; }
            if (!keep) { el.removeAttributeNode(attribute); return; }
            if (/^(width|height)$/.test(name) && el.localName === 'img'
                && !/^\d+$/.test(attribute.value)) {
              var size = Math.round(parseFloat(attribute.value));
              if (size > 0 && !/%/.test(attribute.value)) { attribute.value = String(size); }
              else { el.removeAttributeNode(attribute); return; }
            }
            if (invalid.test(attribute.value)) {
              attribute.value = attribute.value.replace(invalid, '');
            }
          });
          if (el.localName === 'a' && el.className === 'noteref') {
            el.removeAttribute('class');
            el.setAttributeNS(OPS, 'epub:type', 'noteref');
            el.setAttribute('role', 'doc-noteref');
          } else if (el.localName === 'a' && el.className === 'cited') {
            el.removeAttribute('class');
            el.setAttributeNS(OPS, 'epub:type', 'noteref');
          } else if (el.localName === 'aside') {
            el.removeAttribute('class');
            el.setAttributeNS(OPS, 'epub:type', 'footnote');
            el.setAttribute('role', 'doc-footnote');
          } else if (el.localName === 'section' && el.className === 'notes') {
            el.removeAttribute('class');
            el.setAttributeNS(OPS, 'epub:type', 'footnotes');
            el.setAttribute('role', 'doc-endnotes');
          }
        });
        var texts = doc.createTreeWalker(body, NodeFilter.SHOW_TEXT);
        while (texts.nextNode()) {
          var text = texts.currentNode;
          if (invalid.test(text.data)) { text.data = text.data.replace(invalid, ''); }
          if (!text.parentElement.closest('pre,svg')) {
            var short = text.data.replace(/[ \t\r\n]+/g, ' ');
            if (short !== text.data) { text.data = short; }
          }
        }
        all('h2', body).forEach(function(heading) {
          while (!heading.id) {
            count += 1;
            var id = 'part-' + count;
            if (!body.querySelector('#' + id)) { heading.id = id; }
          }
        });
      }

      function plain(el) {
        if (!el) { return ''; }
        var copy = el.cloneNode(true);
        all('a[role~="doc-noteref"]', copy).forEach(function(a) { a.remove(); });
        return squeezed(copy.textContent);
      }

      var length = 0;
      var serializer = new XMLSerializer();
      var out = bodies.map(function(body, index) {
        clean(body);
        length += body.textContent.length;
        var heading = body.querySelector('h1');
        var shell = doc.createElementNS(XHTML, 'body');
        shell.setAttributeNS('http://www.w3.org/2000/xmlns/', 'xmlns:epub', OPS);
        shell.append.apply(shell, Array.from(body.childNodes));
        var kind = chapters[index].kind;
        return {
          file: fileName(index),
          kind: kind,
          title: plain(heading) || (kind === 'bibliography' ? 'References' : ''),
          sections: all('h2', shell).map(function(el) {
            return { title: plain(el), id: el.id };
          }).filter(function(section) { return section.title; }),
          hasMath: !!shell.querySelector('math'),
          hasDrawing: !!shell.querySelector('svg'),
          body: serializer.serializeToString(shell),
        };
      });
      if (length < 1500) { return null; }
      return {
        title: out[0].title,
        language: doc.documentElement.getAttribute('lang') || 'en',
        chapters: out,
        images: images,
      };
    };
    """#
}
