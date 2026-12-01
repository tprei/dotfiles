---
name: html-explainer
description: Create a standalone HTML explainer or discussion page for PR review comments, code issues, implementation plans, technical proposals, incidents, or decisions, comparing current, issue, and proposed states.
---

# HTML explainer

Standalone HTML page for discussing a technical topic: visible tradeoffs, concrete snippets, each issue as current, problem, and proposed.

1. Gather: read the PR comments (`gh pr view --comments`), issues, docs, and files; pull exact paths, reviewer names, snippets, and current behavior; split stale or addressed items from active ones; list open decisions. Snippets come from the current branch or stack head. Never invent code, names, paths, or facts.
2. Path: `docs/<short-topic>-explainer.html` unless given (create `docs/` if missing). It's a planning artifact: never in product source dirs. No commit unless asked.
3. One file with inline CSS; no dev server, npm deps, external assets, or network. Layout: title and purpose; summary counts or an overview table; one section per issue or decision; a closing section for resolved items and open questions. Per issue: attribution (who, where), current, issue (why it's risky, confusing, wrong, or incomplete), proposed fix or decision, verification, and the discussion point.
4. Code: short and concrete. Real snippets for current, small target-state snippets for proposed, pseudocode only while code awaits a decision. Label current vs proposed.
5. Design: a quiet document. Fixed max width, readable type, tables for summaries, bordered sections for repeated issues, three columns (current, problem, proposed) on desktop and one on mobile, high-contrast code. No decorative graphics, external fonts, animation, or hero. Sentence case; ASCII unless exact non-ASCII is needed.
6. Validate: `python3 -m html.parser <file>`; `rg -n "[^[:ascii:]]" <file>` unless non-ASCII is required; `rg -n "TO""DO|FIX""ME|<<<<""<<<|>>>>"">>" <file>`; trailing newline.
7. Reply with the path, a brief summary, and the validation commands run.
