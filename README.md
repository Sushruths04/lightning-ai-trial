<img src="docs/media/header.webp" width="100%" alt="Sepsis Atlas. Connects warning signs of sepsis to patient outcomes.">

Sepsis Atlas reads medical papers and records which warning signs were linked to which patient outcomes. Every claim keeps a link to its source.

## How it works

<img src="docs/media/how-it-works.webp" width="100%" alt="Read: Papers are split into text and tables. Extract: A language model pulls out warning signs and outcomes. Verify: Each claim is checked against its source text. Rank: A graph and database rank the signs.">

## Why you can check it

- **Every number has an address.** It points to the passage in the paper it came from.
- **Claims are tested.** A second step checks that the passage really supports the claim.
- **The language model does no maths.** Combined statistics are calculated in Python.

This is a research prototype, not medical advice.

## Where things are

| Path | What is there |
|---|---|
| [`src/parse/`](src/parse) | Reading and translating the papers |
| [`src/extract/`](src/extract) | Finding claims, checking them and building the graph |
| [`src/stats/`](src/stats) | Combining results across studies |
| [`src/api/`](src/api) | Questions, ranking and answers |

---

Team project, Sepsis Atlas hackathon, Aachen, May 2026. Everyone who contributed is in the [commit history](https://github.com/Sushruths04/lightning-ai-trial/commits/results/qwen25-72b).

<sub><a href="docs/README_previous.md">Earlier version of this page</a></sub>
