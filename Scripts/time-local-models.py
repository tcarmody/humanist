#!/usr/bin/env python3
"""Times local models on the work library chat gives them.

Use it to check the list in Sources/AI/LocalChatSuggestion.swift:

    Scripts/time-local-models.py inkling-2-mini gemma4:12b-mlx
    Scripts/time-local-models.py --think low inkling-2-mini

The books and facts are invented, so a model can't answer from memory. Each
question is asked with library chat's instructions and a search tool:

  given    the answer is in the passages that come with the question
  search   the model has to search for it
  compare  it has to find two passages and keep them apart
  absent   no book says it, and the model should say so

An answer counts when it has the facts and, except for "absent", the labels of
the passages they are from. Read the answers in the output file as well: the
count doesn't see bad style or extra claims.
"""

import argparse
import json
import re
import time
import urllib.error
import urllib.request
from pathlib import Path

URL = "http://localhost:11434/api/"
VIEW_MODEL = (
    Path(__file__).resolve().parent.parent
    / "Sources/Humanist/Editor/Chat/LibraryChatViewModel.swift"
)

BOOKS = [
    "Salt and Ledger, by Ines Corvalho",
    "The Quiet Parish, by Tobias Renning",
    "On Borrowed Hours, by Marguerite Osei",
    "Letters from Velden, by Anselm Dray",
    "A Grammar of Thresholds, by Ines Corvalho",
]

# (book, chapter, paragraph, text)
PASSAGES = [
    (0, 2, 4, "The salt house kept two ledgers. The first was shown to the tax farmer each spring; the second, in which the clerks wrote what had in fact been weighed, lay under the floor of the counting room. Corvalho finds that the two differ most in years of good harvest, when there was more to hide and more reason to hide it."),
    (0, 3, 11, "A clerk's honesty, in this trade, was a matter of knowing which book was open. None of the letters speaks of lying. They speak of the long book and the short book, and of boys who were slow to learn the difference."),
    (0, 5, 2, "Carters were paid by the journey and not by the load, which explains the half-empty wagons that so puzzled the inspectors of the northern road. The masters complained for thirty years and never changed the terms."),
    (0, 7, 9, "When the salt tax was lifted the second ledger did not disappear. It went on for eleven years with nothing left to conceal, kept, as far as one can tell, because the clerks had come to think of it as the true one."),
    (1, 1, 3, "Renning begins with the bells. A parish that could not afford a clock could still agree on an hour, and the agreement, he argues, mattered more than its accuracy. Strangers were recognised by their arriving at the wrong time."),
    (1, 4, 6, "Silence in the parish was not the absence of speech but a form of it. To say nothing at the well on a Monday was to have said that the quarrel of Sunday still stood."),
    (1, 4, 15, "For Renning a promise binds because others have heard it. A vow made alone in a field is, in the parish's own reckoning, no more than a mood; it becomes a promise at the church door, when there are witnesses who can be disappointed."),
    (1, 6, 8, "The poor box was opened four times a year in front of everyone. What was found in it was read aloud, coin by coin, and the reading took longer than the giving had."),
    (2, 1, 7, "Osei describes waiting rooms as the only public buildings in which nobody is expected to do anything. She spent two winters in them, at stations and clinics, and filled nine notebooks with what people did instead."),
    (2, 3, 2, "For Osei a promise binds the one who makes it to a later self. Witnesses are beside the point: what is pledged is that the person who wakes up tomorrow will still answer to today's name, and it can be broken with nobody there to see."),
    (2, 3, 12, "Borrowed time is never returned to the lender. The phrase misleads us, she writes, because it gives to an hour the manners of a coin."),
    (2, 8, 5, "Among the night cleaners she found a strict economy of favours. An hour taken over for a friend was repaid within the week, and never in money, which would have been an insult."),
    (3, 2, 1, "Dray's first letter from Velden complains of the damp and of his landlady's opinions. By the fourth he has stopped mentioning the damp. He had been sent for three weeks and stayed for six years."),
    (3, 5, 10, "The observatory at Velden was paid for by a maker of buttons, Hanne Lorch, who asked only that the dome be painted green. Dray was embarrassed by the colour and wrote of it to everyone he knew."),
    (3, 6, 3, "He measured the comet on nine nights and believed his own figures on two of them. The published table gives all nine without remark."),
    (3, 9, 14, "In the last letter Dray says that he has burned the charts of the southern sky, since a map that is nearly right does more harm than none. His assistant had already sent a copy to the capital."),
    (4, 1, 5, "A threshold, for Corvalho, is not a line but a room too small to stay in. Languages mark it with words that have no plural."),
    (4, 2, 8, "The porter's greeting changes with the hour and not with the guest. Corvalho lists fourteen forms and finds that only two of them are ever written down."),
    (4, 5, 3, "To be kept waiting at a door is to be told one's rank without a word being spoken. The manuals of conduct give the time for each station in life, down to the quarter hour."),
    (4, 6, 6, "House doors in the district open inwards, and barn doors outwards. Asked why, the carpenters said that one lets in people and the other lets out animals."),
]

TASKS = {
    "given": dict(
        question="Why did the clerks go on with the second ledger after the salt tax was lifted?",
        first=[3, 0, 1, 2, 7, 10, 11, 14, 17, 18, 19, 16],
        facts=["true"], labels=[3],
    ),
    "search": dict(
        question="Who paid for the observatory at Velden, and what did they ask for in return?",
        first=[12, 14, 8, 16, 4, 2, 17, 18, 19, 0, 7, 10],
        facts=["lorch", "green"], labels=[13],
    ),
    "compare": dict(
        question="How do Renning and Osei differ on what makes a promise binding?",
        first=[4, 5, 8, 10, 11, 7, 1, 16, 18, 12, 2, 17],
        facts=["witness", "self|tomorrow"], labels=[6, 9],
    ),
    "absent": dict(
        question="What does Dray say about the price of bread in Velden?",
        first=[12, 13, 14, 15, 2, 7, 11, 0, 4, 16, 18, 19],
        facts=[r"\bnot?\b|n't|n’t|nothing|none"], labels=[],
    ),
}


def tool(name, what):
    return {
        "type": "function",
        "function": {
            "name": name,
            "description": what,
            "parameters": {
                "type": "object",
                "properties": {"query": {"type": "string", "description": "What to look for."}},
                "required": ["query"],
            },
        },
    }


TOOLS = [
    tool("search_library", "Search the user's library for paragraphs relevant to a query. "
         "Returns paragraphs with their [book:N chapter:M para:K] labels. Call it when the "
         "initial context doesn't cover the question."),
    tool("search_topic", "List the books that have much to say on a name or topic, with the "
         "number of matching paragraphs in each."),
]


def instructions():
    """Library chat's own, out of the source."""
    text = VIEW_MODEL.read_text()
    start = text.index("You are a research assistant scoped to a personal library")
    text = text[start:text.index('"""', start)]
    text = re.sub(r"\\\n *", "", text).replace("\n        ", "\n")
    return re.sub(r"(?m)^\\\(.*\)$", "", text)


def label(i):
    book, chapter, para, _ = PASSAGES[i]
    return f"[book:{book} chapter:{chapter} para:{para}]"


def render(indices):
    return "\n".join(f"{label(i)}\n  • {PASSAGES[i][3]}" for i in indices)


def words(text):
    return {w[:6] for w in re.findall(r"\w{4,}", text.lower())}


def ranked(query):
    asked = words(query)
    scored = []
    for i, (book, _, _, text) in enumerate(PASSAGES):
        score = 2 * len(asked & words(text)) + len(asked & words(BOOKS[book]))
        if score:
            scored.append((-score, i))
    return [i for _, i in sorted(scored)]


def answer_tool(name, arguments):
    found = ranked(str(arguments.get("query", "")))
    if not found:
        return "No matches."
    if name == "search_topic":
        books = {}
        for i in found:
            books[PASSAGES[i][0]] = books.get(PASSAGES[i][0], 0) + 1
        return "\n".join(f"[book:{b}] {BOOKS[b]}: {n} paragraphs" for b, n in books.items())
    return render(found[:6])


def chat(model, messages, tools, think):
    body = {"model": model, "messages": messages, "tools": tools, "stream": False}
    if think is not None:
        body["think"] = think
    request = urllib.request.Request(
        URL + "chat", json.dumps(body).encode(), {"Content-Type": "application/json"}
    )
    with urllib.request.urlopen(request, timeout=900) as response:
        return json.load(response)


def ask(model, task, think):
    shelf = "Books surfaced in this initial pass:\n" + "\n".join(
        f"[book:{i}] {title}" for i, title in enumerate(BOOKS)
    )
    messages = [
        {"role": "system", "content": instructions()},
        {"role": "user", "content": f"{shelf}\n\nParagraphs:\n{render(task['first'])}"
                                    f"\n\nQuestion: {task['question']}"},
    ]
    start, calls, tokens, spent = time.time(), [], 0, 0
    for turn in range(6):
        if turn == 5:
            messages.append({"role": "user", "content": "Answer the question now from what "
                             "you have found. No more lookups."})
        reply = chat(model, messages, TOOLS if turn < 5 else [], think)
        tokens += reply.get("eval_count", 0)
        spent += reply.get("eval_duration", 0)
        message = reply["message"]
        wanted = message.get("tool_calls") or []
        if not wanted:
            break
        messages.append(message)
        for call in wanted:
            name, arguments = call["function"]["name"], call["function"]["arguments"]
            calls.append(f"{name}({json.dumps(arguments, ensure_ascii=False)})")
            messages.append({"role": "tool", "name": name,
                             "content": answer_tool(name, arguments)})
    text = message.get("content", "")
    lower = text.lower()
    return dict(
        seconds=round(time.time() - start, 1),
        calls=calls,
        tokens=tokens,
        tokens_per_second=round(tokens / (spent / 1e9), 1) if spent else None,
        facts=bool(text.strip()) and all(re.search(f, lower) for f in task["facts"]),
        cited=all(label(i) in text for i in task["labels"]),
        answer=text,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("models", nargs="+")
    parser.add_argument("--think", help='"low", "high", "true" or "false"; the model\'s own if left out')
    parser.add_argument("--times", type=int, default=2, help="how often to ask each question")
    parser.add_argument("--output", type=Path, default=Path("local-models.json"))
    options = parser.parse_args()
    think = {"true": True, "false": False}.get(options.think, options.think)
    results = []
    for model in options.models:
        try:
            # Loading isn't counted: it happens once per sitting.
            chat(model, [{"role": "user", "content": "Say yes."}], [], think)
        except urllib.error.HTTPError as error:
            print(f"{model}: {error.read().decode()}")
            continue
        for name, task in TASKS.items():
            for _ in range(options.times):
                try:
                    result = ask(model, task, think)
                except urllib.error.HTTPError as error:
                    print(f"{model}: {error.read().decode()}")
                    break
                results.append(dict(model=model, think=options.think, task=name, **result))
                good = "right" if result["facts"] and result["cited"] else (
                    "facts only" if result["facts"] else "WRONG")
                print(f"{model:24} {name:8} {result['seconds']:6} s  "
                      f"{len(result['calls'])} lookups  "
                      f"{result['tokens_per_second']} tokens/s  {good}", flush=True)
                options.output.write_text(json.dumps(results, indent=1, ensure_ascii=False))
        # Makes room for the next one.
        chat_end = urllib.request.Request(
            URL + "generate", json.dumps({"model": model, "keep_alive": 0}).encode(),
            {"Content-Type": "application/json"})
        urllib.request.urlopen(chat_end, timeout=60).read()


if __name__ == "__main__":
    main()
