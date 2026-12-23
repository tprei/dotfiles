---
name: good-diagrams
description: Makes clear, correct Mermaid diagrams from code and checks each one with a script before it is shown. Use it whenever you are about to draw, edit or review any diagram, flowchart, sequence diagram, architecture or data-flow picture, or a mermaid block in a README, PR, design doc, ADR or chat reply. Also use it when someone asks how something works, what calls what, or to visualize, map or explain a flow, even if they never say "diagram".
---

# Good diagrams

The people you draw for look at the picture first, and often at nothing else. So the picture has to make its point alone, and it has to be true. Diagrams written straight from memory tend to look finished while holding a box that isn't in the code or missing an arrow that is. That is why each one goes through a check:

```bash
node ~/.claude/skills/good-diagrams/scripts/diagram.mjs check <file.md or file.mmd> --root <repo>
```

`--root` is the folder that evidence paths start from. Pass it whenever the diagram file sits outside the repo, such as a temporary `.mmd` for a chat reply.

A diagram is done when this prints `PASS` and you have looked at the image it made. Don't show or commit one that says `FAIL` or `INCOMPLETE`. If it says it isn't set up, run the same script with `setup` (one time, about 500 MB). If setup can't work here, say plainly that the diagram is unchecked.

## 1. Settle the point

Write one sentence the reader should leave with, such as "Nothing ships until the bank says yes". It becomes the title. If you can't write it, you don't know yet what to draw. If the sentence says everything by itself, skip the diagram.

## 2. Pick the type from the question

| The reader asks | Draw |
|---|---|
| Who calls whom, and in what order? | `sequenceDiagram` |
| What happens, step by step, and where does it split? | `flowchart` with `%% kind: steps` |
| What are the parts, and what passes between them? | `flowchart` with `%% kind: map` |
| What states can this be in? | `stateDiagram-v2` |
| How is the data shaped? | `erDiagram` or `classDiagram` |

When order matters, prefer a sequence diagram: its lines can't tangle.

## 3. Collect the evidence before you draw

Read the code and list every arrow with the line that proves it. Then draw only that list. Each arrow carries its proof as a comment, which readers never see:

```
%% evidence 2: src/checkout.ts:7 "bank.charge(order.card"
```

The check opens the file and looks for the quoted text, so a guess fails now, and a stale diagram fails later when the code moves on. The key is the arrow's number, or `from->to` in a steps diagram. For what isn't in code, be honest about where it came from: `user "what they told you"`, `proposed "what you suggest building"`, or a URL. If nothing in the picture comes from code or a request, use one `%% source: ...` line instead.

If an arrow has no evidence, leave it out. Usual suspects: caches, queues, retries, load balancers and auth steps that nobody mentioned.

## 4. Write it from one of these

**Sequence.** Always `autonumber`, even when the order looks obvious: people refer to "step 4" in reviews.

```mermaid
---
title: Nothing ships until the bank says yes
---
sequenceDiagram
  autonumber
  participant C as Customer
  participant S as Shop
  participant B as Bank
  C->>S: places order
  S->>B: charges card
  B-->>S: says yes or no
  alt bank says no
    S-->>C: asks for another card
  else bank says yes
    S-->>C: confirms order
  end
  Note over C,B: Legend: solid = request, dashed = reply
  %% evidence 1: src/web.ts:2 "fetch('/checkout'"
  %% evidence 2: src/checkout.ts:7 "bank.charge(order.card"
  %% evidence 3: src/bank.ts:4 "return { ok: r.ok }"
  %% evidence 4: src/checkout.ts:9 "Try another card"
  %% evidence 5: src/checkout.ts:12 "res.status(201)"
```

**Map.** Number every arrow in the order things happen, then a verb. Write `1:`, because `1.` breaks on some Mermaid versions.

```mermaid
---
title: The shop is the only part that talks to the bank
---
flowchart LR
  %% kind: map
  customer["Customer"] -->|"1: places order"| shop["Shop"]
  shop -->|"2: charges card"| bank["Bank"]
  bank -.->|"3: says no"| shop
  legend["Legend<br/>── request<br/>┄┄ failed payment"]
  %% evidence 1: src/web.ts:2 "fetch('/checkout'"
  %% evidence 2: src/checkout.ts:7 "bank.charge(order.card"
  %% evidence 3: src/bank.ts:4 "return { ok: r.ok }"
```

**Steps.** The main path runs straight down. Label every branch with when it happens.

```mermaid
---
title: A refused card never reaches the warehouse
---
flowchart TD
  %% kind: steps
  charge["Charge card"] --> ok{"Bank says yes?"}
  ok -->|"yes"| ship["Ship order"]
  ok -.->|"no"| ask["Ask for another card"]:::failed
  ask -.->|"try again"| charge
  classDef failed stroke:#d1242f,stroke-dasharray:5 4
  legend["Legend<br/>── next step<br/>┄┄ red outline: failed payment"]
  %% evidence charge->ok: src/checkout.ts:8 "if (!result.ok)"
  %% evidence ok->ship: src/checkout.ts:11 "warehouse.ship(order.id)"
  %% evidence ok->ask: src/checkout.ts:9 "Try another card"
  %% evidence ask->charge: user "customers can retry with another card"
```

What the check holds you to, and why:

- **No crossing lines.** Crossings slow readers down more than any other layout fault. It measures the real drawing, not the source.
- **A legend** as soon as there is a dash, a thick line or a colour. Name each class after its meaning and use that word in the legend.
- **Dashed arrows in a flowchart mean failure.** The check draws them red, so don't use a dash there for anything else.
- **At most two colours**, each with a dash or a thick line too, so it works for colour-blind readers. Set outlines rather than fills, and no theme, so GitHub's dark mode stays readable.
- **About 10 boxes or 14 messages.** Past that, split by scenario or zoom level. `%% allow size: <reason>` exists for real exceptions.
- **Labels in double quotes**, and no box named lowercase `end`.

## 5. Fix what it finds

Fix the diagram, not the rule. For a crossing, try in this order: run `check` with `--fix`, which tries other directions and arrow orders and writes the best one back; remove arrows that don't serve the title; merge boxes that always act together; split it in two; or redraw it as a sequence diagram.

Then open the PNG from the `image:` line with your file-reading tool and look at it as a stranger would. Does the title's point jump out? If not, simplify, even though it passed.

## 6. Put it where the reader will see it

- **In a chat reply:** write the diagram to a temporary `.mmd` file named after its subject and check it. Copy the `<img …>` tag from the `reply:` line into your reply, alone on its own line and outside any code block. omp draws it as a picture. Don't paste the Mermaid source, because each client lays it out its own way and can bring the tangles back.
- **In a client that can't show images** (Claude Code, Codex): run `check` with `--text` and paste that version in a plain code block. If it notes that the text is wider than 76 columns, fix that first: three participants with short names usually fit.
- **In a README, PR or issue:** use a `mermaid` block. GitHub and GitLab draw it.
- **When the layout must not change, or the check says `dense`:** keep the source in a `.mmd` file and run `check <file> --out <folder>`. It writes `<name>-light.svg` and `<name>-dark.svg`. Embed both with a `<picture>` tag that picks the dark one under `prefers-color-scheme: dark`, and commit them with the source.
- **For the few diagrams that matter most:** draw the SVG by hand, starting from `assets/steps.svg`, `assets/sequence.svg` or `assets/map.svg`. That is the approved look. The check can't read SVG, so trace every arrow to the code yourself and say you did it by hand.

In your reply, show the picture and say which arrows are marked `proposed` or `user`, since those are not verified. Don't narrate the arrows again in prose.

## Checking on every write (Claude Code only)

`diagram.mjs install-hook` adds a hook to the project's `.claude/settings.json` that checks each new or changed diagram as it is written to a Markdown or `.mmd` file. It changes the user's settings, so offer it and let them decide. It can't see chat replies or files written from the shell.
