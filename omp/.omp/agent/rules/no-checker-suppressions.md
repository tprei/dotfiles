---
name: no-checker-suppressions
description: "Remove checker and linter suppressions (type: ignore, pyright: ignore, pylint disable, noqa, @ts-ignore, @ts-expect-error, eslint-disable, biome-ignore, as any) and fix the root cause"
condition:
  - "(?m)(?:^|[ \\t])#[ \\t]*(?:type|pyright)[ \\t]*:[ \\t]*ignore\\b[^\"'`\\n]*$"
  - "(?m)(?:^|[ \\t])#[ \\t]*noqa\\b[^\"'`\\n]*$"
  - "(?m)(?:^|[ \\t])#[ \\t]*pylint:[ \\t]*disable(?:-next|-msg)?\\b[^\"'`\\n]*$"
  - "(?m)(?:^|[ \\t{(;])(?://|/\\*)[ \\t]*@ts-(?:ignore|expect-error)\\b[^\"'`\\n]*$"
  - "(?m)(?:^|[ \\t{(;])(?://|/\\*)[ \\t]*eslint-disable[^\"'`\\n]*$"
  - "(?m)(?:^|[ \\t{(;])(?://|/\\*)[ \\t]*biome-ignore\\b[^\"'`\\n]*$"
  - "(?m)\\bas[ \\t]+any(?:\\[\\])*[ \\t]*(?:[;),\\]}|&]|as\\b|$)"
scope: "tool:edit(*.{py,pyi,ts,tsx,js,jsx,mjs,cjs,mts,cts,sh,bash,zsh,go,rs,lua,sql,tf,tfvars,hcl,nix,rb,php,java,kt,swift,scala,dart,c,cc,cpp,h,hpp,cs,ex,exs,clj,r,ps1,zig,vue,svelte,mk,toml,yaml,yml,jsonc}), tool:write(*.{py,pyi,ts,tsx,js,jsx,mjs,cjs,mts,cts,sh,bash,zsh,go,rs,lua,sql,tf,tfvars,hcl,nix,rb,php,java,kt,swift,scala,dart,c,cc,cpp,h,hpp,cs,ex,exs,clj,r,ps1,zig,vue,svelte,mk,toml,yaml,yml,jsonc})"
---

A checker or linter suppression was added. Remove it and fix the root cause: narrow the type, handle the case, or change the flagged code. For `as any`, type the value or narrow an `unknown`.

A suppression stays only with explicit user sign-off, the narrowest scope, a stated reason, and a tracking issue. Keep suppressions you didn't write verbatim.
