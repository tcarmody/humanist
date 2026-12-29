"""Which signal finds the words OCR got wrong?

python3 -I score.py vision.json TSV_DIR REF_DIR [surya.json]

vision.json  from read-pages. TSV_DIR has <page>.tsv from `tesseract img out tsv`.
REF_DIR has <page>.txt. surya.json is {"<page>": "text", ...}.
"""
import csv, json, pathlib, re, sys, unicodedata
from collections import Counter, defaultdict

def norm(w):
    w = unicodedata.normalize("NFKC", w).replace("\u2019", "'").casefold()
    return re.sub(r"[^\w']", "", w).strip("'_")

def grams(words):
    s = set()
    for a, b in zip(words, words[1:]):
        s.add((a, b))
    return s

def judge(lines, truth):
    """For lines of words: (line, word index, is right). Lines that aren't in the truth
    (running heads, folios) are left out."""
    tw = [norm(w) for w in truth.replace("\u2014", " ").split()]
    tw = [w for w in tw if w]
    pairs, single = grams(tw), set(tw)
    out = []
    prev_hyphen = False
    for li, words in enumerate(lines):
        n = [norm(w) for w in words]
        marks = []
        for i, w in enumerate(n):
            if not w:
                marks.append(None); continue
            left = next((x for x in reversed(n[:i]) if x), None)
            right = next((x for x in n[i+1:] if x), None)
            ok = (left, w) in pairs or (w, right) in pairs
            if left is None and right is None: ok = w in single
            if i == len(n)-1 and words[i].rstrip().endswith("-"):
                ok = any(t.startswith(w) for t in single)
            if i == 0 and prev_hyphen:
                ok = ok or any(t.endswith(w) for t in single)
            # one side of a line break: the other neighbour is on another line
            if not ok and i in (0, len(n)-1) and w in single and len(w) > 3: ok = True
            if "\u2014" in words[i]:
                ok = all(p in single for p in map(norm, words[i].split("\u2014")) if p)
            marks.append(ok)
        prev_hyphen = bool(words) and words[-1].rstrip().endswith("-")
        real = [m for m in marks if m is not None]
        if len(real) >= 3 and sum(real) / len(real) < 0.5: continue
        if len(real) < 3 and not all(real): continue
        out += [(li, i, m) for i, m in enumerate(marks) if m is not None]
    return out

def near(box, others):
    """Words of another reading at the same place."""
    if len(box) < 4: return set()
    x, y, w, h = box
    pad = 0.6 * h
    got = set()
    for text, (a, b, c, d) in others:
        up = min(y+h, b+d) - max(y, b)
        across = min(x+w+pad, a+c) - max(x-pad, a)
        if up > 0.4 * min(h, d) and across > 0:
            got.add(norm(text))
            got |= {norm(p) for p in re.split("[\u2014-]", text)}
    return got

def report(name, rows):
    """rows: (page, wrong, {signal: bool})"""
    errors = sum(r[1] for r in rows)
    pages = len({r[0] for r in rows})
    print(f"\n{name}: {len(rows)} words, {errors} wrong ({100*errors/len(rows):.1f}%), {pages} pages")
    print(f"{'signal':34}{'flagged/page':>13}{'right flag %':>13}{'errors found %':>15}")
    signals = list(rows[0][2])
    combos = [(s,) for s in signals]
    combos += [(a, b) for i, a in enumerate(signals) for b in signals[i+1:]]
    for c in combos:
        for op, f in (("or", any), ("and", all)):
            if len(c) == 1 and op == "and": continue
            hit = [r for r in rows if f(r[2][s] for s in c)]
            good = sum(r[1] for r in hit)
            print(f"{(' '+op+' ').join(c):34}{len(hit)/pages:13.1f}"
                  f"{100*good/max(1,len(hit)):13.1f}{100*good/max(1,errors):15.1f}")
    hit = [r for r in rows if sum(r[2].values()) >= 2]
    good = sum(r[1] for r in hit)
    print(f"{'any two signals':34}{len(hit)/pages:13.1f}{100*good/max(1,len(hit)):13.1f}{100*good/max(1,errors):15.1f}")

vision, tsvs, refs = json.load(open(sys.argv[1])), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
rows, by_book, samples, conf = [], defaultdict(list), [], defaultdict(Counter)
for page in vision:
    name = pathlib.Path(page["file"]).stem
    ref = refs / f"{name}.txt"
    if not ref.exists(): print("no reference for", name); continue
    tess, size = [], None
    with open(tsvs / f"{name}.tsv", encoding="utf-8") as f:
        for r in csv.DictReader(f, delimiter="\t", quoting=csv.QUOTE_NONE):
            l, t, w, h = (int(r[k]) for k in ("left", "top", "width", "height"))
            if r["level"] == "1": size = (w, h)
            if r["level"] == "5" and r["text"].strip():
                tess.append((r["text"], (l/size[0], 1-(t+h)/size[1], w/size[0], h/size[1])))
    plain = [(w["text"], w["box"]) for l in page["plain"] for w in l["words"] if len(w["box"]) == 4]
    lines = page["corrected"]
    for li, i, ok in judge([[w["text"] for w in l["words"]] for l in lines], ref.read_text()):
        line, word = lines[li], lines[li]["words"][i]
        n = norm(word["text"])
        alts = [set(map(norm, a.split())) for a in line["alternatives"]]
        flags = {
            "low confidence": line["confidence"] < 1,
            "not in dictionary": not word["known"],
            "plain Vision differs": n not in near(word["box"], plain),
            "Tesseract differs": n not in near(word["box"], tess),
            "alternatives differ": any(n not in a for a in alts),
            "has a digit": any(c.isdigit() for c in n),
        }
        conf[line["confidence"]][ok] += 1
        row = (name, not ok, flags)
        rows.append(row); by_book[name.rsplit("-", 1)[0]].append(row)
        if not ok: samples.append((name, word["text"], line["text"], [k for k, v in flags.items() if v]))
report("Apple Vision text", rows)
print("\nconfidence: right, wrong", {k: (v[True], v[False]) for k, v in sorted(conf.items())})
for book, r in sorted(by_book.items()):
    if any(x[1] for x in r): report(book, r)
print("\nWrong words")
for s in samples[:: max(1, len(samples)//80)]: print(s)

if len(sys.argv) > 4:
    surya, rows = json.load(open(sys.argv[4])), []
    seen = {pathlib.Path(p["file"]).stem: p for p in vision}
    known = {}
    for p in vision:
        for l in p["corrected"] + p["plain"]:
            for w in l["words"]: known[norm(w["text"])] = w["known"]
    for name, text in surya.items():
        if name not in seen or not (refs / f"{name}.txt").exists(): continue
        lines = [l.split() for l in text.splitlines() if l.strip()]
        vis = " ".join(l["text"] for l in seen[name]["corrected"])
        vis = re.sub(r"(\w)- (\w)", r"\1\2", vis)
        second = {(li, i): ok for li, i, ok in judge(lines, vis)}
        for li, i, ok in judge(lines, (refs / f"{name}.txt").read_text()):
            n = norm(lines[li][i])
            rows.append((name, not ok, {
                "Vision differs": not second.get((li, i), False),
                "word not on Vision's page": n not in {norm(w) for w in vis.split()},
                "has a digit": any(c.isdigit() for c in n)}))
    report("Surya 2.5 text", rows)
