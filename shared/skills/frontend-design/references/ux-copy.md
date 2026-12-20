# UX copy and clarify

Includes modified guidance from Impeccable and Anthropic. See [sources](SOURCES.md).

Read the entire path before editing strings. The UI designer owns every visible string for every state; the implementer wires those strings and does not write or rewrite them. Product copy follows the product's locale and audience, not the assistant's engineering voice: write natural target-language sentences, not translated English structure. For each state decide the needed fact, next action, context that changes the decision, and tone appropriate to risk. Use the user's words rather than implementation terms. Write active verbs and sentence case. Establish one glossary and keep names stable across buttons, navigation, states, and announcements. Keep facts, price, legal meaning, and domain terms intact unless their owner changes them.

| Situation | What to write |
|---|---|
| Command | Name the result, such as **Save changes**, not the gesture or **Submit**. Keep the same verb in the result, such as **Published** after **Publish**. |
| Destructive action | Name the affected object and consequence. Prefer undo when reliable. If confirmation is necessary, name the action instead of using **Yes** or **OK**. |
| Form | Keep a visible persistent label and show real requirements before submit. Place an example in a placeholder, not the label. Explain why only if needed. Keep optional and required conventions consistent. |
| Error | Say what failed, why if known and useful, and what the person can do now. Name the correction near its field; preserve entries, announce the error, and keep unrelated work available. Do not guess a cause or expose code as the primary message. |
| Permission | Describe what is unavailable and who or what grants access, if known. Distinguish inability to see from inability to edit; do not label every immutable row. |
| Loading | Name a meaningful operation or delay; use measured progress and honest estimates only. Keep the rest of the interface useful. |
| Empty | Distinguish first-use, no results, filtered, cleared, no access, and failure. Offer the relevant next action, not the same **Get started** everywhere. |
| Success | Confirm the actual result. Mention the next consequence only when it changes what the user should do. |
| Help | Answer a real question at its point of need. Disclose uncommon detail on request; give links meaningful names out of context. |

**Start routine UI without supporting copy.** What could someone reasonably get wrong here if this line disappeared? Check what they can already see. Try a familiar control, a clearer label or a better grouping first. Add help at the decision only if a specific risk or unfamiliar choice remains. Leave room empty rather than filling it with a subtitle or reassurance. Cutting a line changes the words only, so keep the padding, the control sizes and every avatar, count or icon that was there. Editorial content has a different job.

Keep amounts, scope, consent, irreversible effects and recovery where people make the decision. Cut generic caveats and narration of visible selections, not material exceptions, required disclosures or accessible names. Keep the design rationale in the handoff. If two facts explain one choice, connect them naturally in the user's language. A status word alone in a row has to say what it refers to, because someone reading `Não incluída` should not have to ask "in what?". When two forms are both correct, use the one people already see on that kind of product in that locale.

In tools, use utility headings such as **Last sync**, **Filter orders**, or **Plan status**. Lead with the table, form, or working task; cut greetings, feature tours, build tooling, and campaign text. In Persuade one section explains, proves, deepens, or converts; remove repeats until more cuts would remove meaning. Avoid filler, vague buzzwords, rebuttal cadence more than once per page, and technical slash labels. Separate independent metadata with layout; reserve punctuation for language, supplied names, and real relationships. See the [catalog](slop-catalog.md) for checks.

**Examples (pt-BR)**

- **Delete:** omit `Só muda a conta de Mari, Nanda e Bia` when the checked names are visible beside the amount. If confirmation happens elsewhere, show who pays there.
- **Rewrite:** `A mais por pessoa selecionada` → `R$ 26,40 a mais por pessoa`. Distinguish an increase from a total.
- **Move:** keep `Sua parte estimada` and put the exclusion in the breakdown as a row that names its cause, such as `Cerveja: você não marcou`, instead of a footnote. If someone can pay before the amount is final, say when it becomes final next to the amount, as in `Pode mudar até a sala fechar`.
- **Redesign:** show `20 cervejas` for a confirmed shared order. Keep the original quantities in receipt details. If different people shared each round, keep the rounds separate.
- **Use the control:** replace `3 arquivos selecionados. Agora você pode baixar os arquivos selecionados.` with `Baixar 3 arquivos`.
- **Keep help when needed:** if people confuse the two modes, try `Divida por unidade o que cada um pediu e por igual o que vocês compartilharam.`

OpenAI's prompt guide discourages in-app explanations of features, keyboard shortcuts, styling, and operation; onboarding guidance allows contextual teaching. Keep routine chrome free of instructional commentary, but supply necessary labels, help at unusual decision points, discoverable shortcut reference, and [first-use guidance](onboard.md). Be plain and calm about payment, consent, deletion, blocked access, and data loss. Do not joke or add ritual apologies in place of recovery.

Localize whole messages, not concatenated fragments; keep variables re-orderable and plurals locale-aware. Check widths with long names and 200% zoom, number and date formatting, and the voice under stress. Use visible labels as the accessible name's basis; alt conveys the image's role, decorative images get empty alt, and status changes need usable announcements. No punctuation, icon, or color alone should carry essential meaning. Then [polish](polish.md).
