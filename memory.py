"""Long-term memory: durable facts about the owner, learned from conversations.

After each exchange a quick, cheap model call decides whether anything worth keeping was
said (people, places, preferences, routines, ongoing projects) and updates memory.md in
the workspace. The fast voice path and background jobs both read it, so the pendant
remembers things across days without you saying "remember".

You can say "forget that ..." to remove something, or edit memory.md on the server.
"""

import json
import os
import pathlib
import re
import threading

MODEL = os.environ.get("MEMORY_MODEL", "claude-haiku-5-5")
MAX_FACTS = int(os.environ.get("MEMORY_MAX_FACTS", "120"))

PROMPT = """You maintain long-term memory for a personal voice assistant worn by its owner.
Here is what is saved now (one fact per line, numbered):
<memory>
{memory}
</memory>

The owner just had this exchange:
<owner>{question}</owner>
<assistant>{answer}</assistant>

Decide whether the memory should change. Keep only durable facts the OWNER stated about
themselves, their people, places, businesses, preferences, routines and ongoing projects:
things that will still matter weeks from now. Do not save: questions they asked, the
assistant's answers or research, news, weather, one-off errands, timers, anything already
saved, or guesses. Asking the assistant to start or stop its alerts (rain, calendar, email) is
a setting kept elsewhere, not a preference: never save it. If they asked to forget something, remove the matching lines.
If a new fact replaces an old one, remove the old line and add the new one.

Reply with JSON only: {{"add": ["short fact", ...], "remove": [line numbers]}}
Most exchanges change nothing: {{"add": [], "remove": []}}"""


class Memory:
    def __init__(self, path: pathlib.Path):
        self.path = path
        self.lock = threading.Lock()
        self._client = None

    def facts(self) -> list[str]:
        try:
            lines = self.path.read_text().splitlines()
        except FileNotFoundError:
            return []
        return [l[2:].strip() for l in lines if l.startswith("- ") and l[2:].strip()]

    def as_prompt(self) -> str:
        f = self.facts()
        if not f:
            return ""
        return "What you know about the owner (from past conversations):\n" + "\n".join(f"- {x}" for x in f)

    def _save(self, facts: list[str]) -> None:
        body = "# What the pendant knows about you\n\n" + "".join(f"- {x}\n" for x in facts[-MAX_FACTS:])
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(body)
        tmp.replace(self.path)

    def learn_async(self, question: str, answer: str) -> None:
        if len(question.split()) < 3:
            return
        threading.Thread(target=self._learn, args=(question, answer), daemon=True).start()

    def _learn(self, question: str, answer: str) -> None:
        try:
            if self._client is None:
                import anthropic
                self._client = anthropic.Anthropic()
            with self.lock:
                facts = self.facts()
                numbered = "\n".join(f"{i + 1}. {f}" for i, f in enumerate(facts)) or "(nothing yet)"
                msg = self._client.messages.create(
                    model=MODEL, max_tokens=2000, output_config={"effort": "low"},   # thinking counts toward the limit
                    messages=[{"role": "user", "content": PROMPT.format(
                        memory=numbered, question=question[:2000], answer=answer[:2000])}],
                )
                text = "".join(b.text for b in msg.content if b.type == "text")
                m = re.search(r"\{.*\}", text, re.S)
                if not m:
                    return
                change = json.loads(m.group(0))
                remove = {int(n) - 1 for n in change.get("remove", []) if str(n).isdigit()}
                add = [" ".join(str(a).split())[:200] for a in change.get("add", []) if str(a).strip()]
                if not remove and not add:
                    return
                kept = [f for i, f in enumerate(facts) if i not in remove]
                kept += [a for a in add if a not in kept]
                self._save(kept)
                print(f"memory: +{len(add)} -{len(remove)} ({len(kept)} facts)", flush=True)
        except Exception as e:
            print(f"memory error: {e!r}", flush=True)
