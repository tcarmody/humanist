"""python3 -I score-app.py score-fixed.py probe.json REF_DIR : scores the app's own flags."""
import importlib.util, json, pathlib, sys
src = open(sys.argv[1]).read().split("\nvision, tsvs, refs")[0]
g = {}; exec(src, g)
rows, missed, false = [], [], []
for p in json.load(open(sys.argv[2])):
    ref = pathlib.Path(sys.argv[3]) / (p["page"] + ".txt")
    if not ref.exists(): continue
    lines = [[w["text"] for w in q] for q in p["paragraphs"]]
    for li, i, ok in g["judge"](lines, ref.read_text()):
        w = p["paragraphs"][li][i]
        rows.append((p["page"], not ok, {"read differently": w.get("reason") == "readDifferently",
                                         "not in dictionary": w.get("reason") == "notInDictionary"}))
        context = " ".join(lines[li][max(0, i-3):i+4])
        if not ok and not w.get("reason"): missed.append((p["page"], w["text"], context))
        if ok and w.get("reason") == "readDifferently": false.append((p["page"], w["text"], w["readings"]))
g["report"]("The app's flags", rows)
books = {}
for r in rows: books.setdefault(r[0].rsplit("-", 1)[0], []).append(r)
for b, r in sorted(books.items()): g["report"](b, r)
print("\nMissed"); [print(m) for m in missed[::max(1, len(missed)//40)]]
print("\nFalse"); [print(m) for m in false[::max(1, len(false)//40)]]
