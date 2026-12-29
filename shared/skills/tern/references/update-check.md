# Checking what a Tern update means for our plugins

After Tern updates, the workspace plugin opens a background tab that runs this check, with the old and new version in the prompt. The question to answer: which changes should our plugins, keys or settings use, and which ones break or duplicate something we built?

Report only. Don't edit, commit, install or change settings until the user picks something.

## 1. Get what changed

Tag names are `v` plus the version. Clone without file contents, so git downloads only the files the diff needs (about 10 seconds in all):

```sh
src=$(mktemp -d)/tern
git clone -q --filter=blob:none --no-checkout https://github.com/stencil-hq/tern "$src"
cd "$src"
git diff vOLD vNEW -- app/tern/CHANGELOG.md
git diff vOLD vNEW -- app/tern-plugins/types/tern.d.luau
git diff -U1 vOLD vNEW -- docs/src
```

- Read the whole changelog diff. The type and docs diffs show what the changelog leaves out, such as a new field or a changed return value.
- To read the code behind a change, use `git show vNEW:PATH`, or `git log --oneline vOLD..vNEW` and then `git show COMMIT`. `gh search code --repo stencil-hq/tern WORDS` finds the path. Don't run `git grep` over the tree: this clone then downloads every file, and it ran past 4 minutes.
- If a tag is missing, say so, read the sections between the two versions in `git show HEAD:app/tern/CHANGELOG.md`, and don't call the comparison complete.

## 2. Compare it with what we have

Our side is `tern/` in the dotfiles checkout (three folders above the real path of this skill's folder): the four plugins, `keys.json`, and the other files in `references/`, which list the workarounds we rely on. For each change ask:

- Does it make one of our workarounds unnecessary?
- Does it change something our code depends on: an API, an action, a default setting, Tern's own CSS classes or page structure?
- Does Tern now do something we built ourselves?
- Is there a new API, action or setting that would improve something we use every day?

Open our code before you say a change affects it. When a change could break something, reproduce it headless if you can (`references/verified-behavior.md`), one run at a time on a small machine.

## 3. Report

Start with whether anything broke. Then list only the changes that matter to us, most useful first: what changed, which of our files it touches (`path:line`), and what you would do. Say which claims you ran and which you only read. If nothing matters, say that in one line.
