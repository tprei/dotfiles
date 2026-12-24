---
name: deep-bug-hunt
description: Read-only parallel bug hunt across a codebase. Use to hunt bugs, find everything wrong, or run a pre-release audit.
---

# Deep bug hunt

Slice the codebase, send one adversarial agent per slice, confirm what they find, and report by severity. Never change code. You dispatch, confirm, and aggregate; the agents read.

## 1. Map

`git ls-files` and `git log --oneline -20`. On a large repo, send `explorer` agents to list each area's entry points, state, and external calls, so the strong models start from a map instead of searching.

## 2. Slice

Cut into non-overlapping slices, each small enough for one agent to read end to end (usually 10 to 20 for a mid-size repo). Pick the axes that suit the code:
- bounded context and layer
- concern: concurrency, error handling, security, leaks, contract drift, state machines, domain invariants
- recent commits, where most new bugs are
- user flow × edge condition (create × disconnect, retry × quota, switch × in-flight)
- tests: ones that can't fail, and untested behavior

Track slices in the task tracker if there is one, otherwise in chat.

## 3. Hunt

One `enemy` per slice, in parallel. Each prompt:
- names the exact files to read end to end
- names the categories that fit the slice: races, leaks, off-by-one, inverted conditions, validator gaps, state machine violations, broken contracts and invariants, security gaps, missing failure handling
- asks for every bug it can support with `file:line`, a snippet, the triggering scenario, and a severity; finding none is a valid result
- forbids code changes

Wait for completions instead of polling; in omp, spawn the round with `wake: "all"`.

## 4. Confirm

Merge duplicates. For each critical or high finding, open the cited code and trace the scenario yourself, or give it to a fresh `enemy` told to disprove it. Drop what fails. Mark what you couldn't settle as unconfirmed.

## 5. Go again where it pays

Send another round for cross-cutting concerns, the areas around confirmed high-severity bugs, and slices nobody covered. Stop when a round confirms nothing new at medium or above, or at the budget the user gave.

## 6. Report

Group by severity, then domain. End with coverage: slices swept, slices skipped and why, and how many findings you dropped in step 4.

```
## Critical
- [file:line] Description, scenario, impact
## High
## Medium
## Low
## Unconfirmed
## Coverage
```
