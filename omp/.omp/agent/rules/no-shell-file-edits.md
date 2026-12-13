---
name: no-shell-file-edits
description: "Do not rewrite files from bash with sed -i, perl -i, or awk -i inplace; use the edit tool, ast_edit, or lsp rename"
condition:
  - "(?m)(?:^|[;&|({]|\\\\n|:\"|-[a-zA-Z]*c[ \\t]+\\\\?[\"']|\\b(?:xargs|exec|sudo|env|nohup|nice|time|command|then|do|else)[ \\t]+|\\b[A-Za-z_]\\w*=[^ \\t;&|\\n]*[ \\t]+)[ \\t]*(?:[\\w./-]*/)?g?sed\\b(?:(?!\\\\n)[^;&|\\n])*?[ \\t]-(?:[a-zA-Z]*i[a-zA-Z]*|-in-place)(?:[=.'\"\\s;&|)]|$)"
  - "(?m)(?:^|[;&|({]|\\\\n|:\"|-[a-zA-Z]*c[ \\t]+\\\\?[\"']|\\b(?:xargs|exec|sudo|env|nohup|nice|time|command|then|do|else)[ \\t]+|\\b[A-Za-z_]\\w*=[^ \\t;&|\\n]*[ \\t]+)[ \\t]*(?:[\\w./-]*/)?perl\\b(?:(?!\\\\n)[^;&|\\n])*?[ \\t]-[a-zA-Z]{0,2}i[a-zA-Z]{0,2}(?:[=.'\"\\s;&|)]|$)"
  - "(?m)(?:^|[;&|({]|\\\\n|:\"|-[a-zA-Z]*c[ \\t]+\\\\?[\"']|\\b(?:xargs|exec|sudo|env|nohup|nice|time|command|then|do|else)[ \\t]+|\\b[A-Za-z_]\\w*=[^ \\t;&|\\n]*[ \\t]+)[ \\t]*(?:[\\w./-]*/)?g?awk\\b(?:(?!\\\\n)[^;&|\\n])*?[ \\t](?:-i[ \\t]+|--include[= \\t]+)inplace\\b"
scope: "tool:bash"
---

Do not rewrite files from bash with `sed -i`, `perl -i`, or `awk -i inplace`. Use the edit tool for text changes, `ast_edit` for codemods, and `lsp` rename for symbol renames.
