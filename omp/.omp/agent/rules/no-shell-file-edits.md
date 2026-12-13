---
name: no-shell-file-edits
description: "Do not rewrite files from bash with sed -i, perl -i, or awk -i inplace; use the edit tool, ast_edit, or lsp rename"
condition:
  - "^\\{\\s*(?:\"(?:[^\"\\\\]|\\\\.)*\"\\s*:\\s*(?:\"(?:[^\"\\\\]|\\\\.)*\"|[^\",{}\\[\\]]*?)\\s*,\\s*)*\"command\"\\s*:\\s*\"(?:\\s|\\\\[nrt])*(?:[\\w./-]*/)?(?:g?sed(?:\\s+--?\\w[\\w-]*)*?\\s+(?:-[a-zA-Z]*[iI]|--in-place)|perl(?:\\s+--?\\w[\\w-]*)*?\\s+-[lnpasw0-9]{0,3}i|g?awk(?:\\s+--?\\w[\\w-]*)*?\\s+(?:-i\\s+|--include[= ]+)inplace\\b)"
scope: "tool:bash"
---

Do not rewrite files from bash with `sed -i`, `perl -i`, or `awk -i inplace`. Use the edit tool for text changes, `ast_edit` for codemods, and `lsp` rename for symbol renames.
