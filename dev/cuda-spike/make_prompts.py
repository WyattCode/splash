"""Write the 20 fixed reference prompts as token ids.

Needs a llama-server with the target model on 127.0.0.1:8089, started with --jinja: it applies the
model's chat template and tokenizes. The .u32 files this writes are the fixed artifact and are
committed; run this again only to change the prompt set, since the long prompts quote files of this
checkout.
"""
import json
import pathlib
import struct
import urllib.request

BASE = "http://127.0.0.1:8089"
HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parent.parent
OUT = HERE / "prompts"

# (name, thinking, message)
SHORT = [
    ("lru-cache", True, "Write a Python class implementing an LRU cache with get and put in O(1)."),
    ("fix-offbyone", False, "This C++ loop crashes. Find the bug and give the corrected function.\n\n"
     "int sum(const std::vector<int>& v) {\n  int s = 0;\n  for (size_t i = 0; i <= v.size(); ++i) s += v[i];\n"
     "  return s;\n}"),
    ("sql", False, "Table orders(id, customer_id, total, created_at). Write SQL returning each customer's "
     "three largest orders of 2025."),
    ("shell", False, "Give a bash one-liner that lists the ten largest files under the current directory."),
    ("refactor", True, "Refactor this to remove the duplication:\n\n"
     "def area_square(a):\n    print('computing')\n    r = a * a\n    print('done')\n    return r\n\n"
     "def area_circle(r):\n    print('computing')\n    x = 3.14159 * r * r\n    print('done')\n    return x"),
    ("math", True, "A train travels 120 km at 60 km/h and another 180 km at 90 km/h. What is its average "
     "speed for the whole trip? Show the steps."),
    ("logic", True, "Alice is taller than Bob. Carol is shorter than Bob. Dan is taller than Alice. "
     "List them from tallest to shortest and explain."),
    ("json", False, "Return only JSON describing a book with title, author, year and a list of three tags."),
    ("zh-explain", True, "请解释什么是推测解码（speculative decoding），以及它为什么能加快大模型推理。"),
    ("zh-email", False, "帮我写一封向同事请求代码评审的简短邮件。"),
    ("zh-translate", False, "把下面这句话翻译成英文：显存带宽决定了单路解码速度的上限。"),
    ("story", False, "Tell a short story about a lighthouse keeper who receives a letter from the sea."),
    ("compare", True, "Compare mutexes and atomics. When would you choose each?"),
    ("regex", False, "Write a regular expression matching IPv4 addresses and explain each part."),
]
# (name, thinking, token budget, source files, instruction)
LONG = [
    ("long-code-1k", True, 1024, "server/**/*.py", "Explain what the code above does."),
    ("long-docs-1k", False, 1024, "docs/api.md", "Summarize the document above in five bullet points."),
    ("long-code-4k", False, 4096, "runtime/engine/*.cpp",
     "Reprint the last complete function above with a short comment above each logical block."),
    ("long-docs-4k", True, 4096, "docs/internals.md", "请用中文概括上面文档的要点。"),
    ("long-code-16k", False, 16384, "runtime/ops/*.cpp",
     "List the classes and functions defined above and what each is for."),
    ("long-docs-16k", True, 16384, "docs/**/*.md", "What should a new contributor read first, and why?"),
]


def post(path, body):
    request = urllib.request.Request(
        BASE + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=600) as response:
        return json.load(response)


def tokenize(text):
    return post("/tokenize", {"content": text, "parse_special": True, "add_special": True})["tokens"]


def chat_tokens(message, thinking):
    prompt = post("/apply-template", {"messages": [{"role": "user", "content": message}],
                                      "chat_template_kwargs": {"enable_thinking": thinking}})["prompt"]
    return tokenize(prompt)


def context(pattern, budget):
    text = "".join(f"\n\n===== {p.relative_to(REPO)} =====\n{p.read_text(errors='replace')}"
                   for p in sorted(REPO.glob(pattern)))
    while (total := len(tokenize(text))) > budget:
        text = text[:int(len(text) * budget / total * 0.998)]
        text = text[:text.rfind("\n")]
    return text


prompts = [(name, chat_tokens(message, thinking)) for name, thinking, message in SHORT]
for name, thinking, budget, pattern, instruction in LONG:
    body = context(pattern, budget - 64)
    prompts.append((name, chat_tokens(body + "\n\n" + instruction, thinking)))

OUT.mkdir(exist_ok=True)
for number, (name, tokens) in enumerate(prompts, 1):
    (OUT / f"{number:02d}-{name}.u32").write_bytes(struct.pack(f"<{len(tokens)}I", *tokens))
    print(f"{number:02d} {name:<14} {len(tokens):>6} tokens")
