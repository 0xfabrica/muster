# Context is a budget, managed before it breaks

Spec 0002, milestone 2. Muster compacted only after a provider said a prompt was too long: a
failed, paid request first, and an error the person could see before the harness caught up.
Nothing told the person a conversation was filling.

**The harness measures every request before it is sent.** A small table gives each model family
its window, matched on the start of the model id after any router prefix; an unknown model gets
128,000 tokens. The count is the provider's own figure for the last request, moved by how much
Muster's estimate (characters over four, `PromptMakeup`) changed since; before the first request,
the estimate alone. `ContextBudget.action` is pure: it takes the count and the window and returns
send, warn, clear, compact or refuse.

**The cheap fix first.** From 75% of the window, tool results older than the newest twelve and the
last four turns are replaced by one line saying what they were, how long, and how to get them back
(run again, or `read_output`). Only the text changes, so a call never loses its result. From 85%,
the existing digest compaction runs, now headed by what the model needs to carry on: the person's
last two asks, the plan, the files written or edited, what the teammate last said and the jobs
still running. It is built from the turns, with no model call. Each fix runs at most once per
answer, the higher first, then the prompt is measured again. Above 95% after both, the request is
not sent; the person reads that it no longer fits, with Compact now and New chat named.

**The person sees each change.** Clearing and compacting leave a line in the chat ("Cleared 6 old
tool results to make room"); the model never reads those lines. From 70% a quiet notice over the
field says how full the context is and offers Compact now; closing it keeps it closed until the
next threshold. The teammate's panel shows "Context: N% of 200k".

**Compact now rewrites what the model reads, not the chat.** It adds a marker holding a summary
(the same header and digest; an earlier summary is carried in, shortened). From then on the model
reads the summary and only the messages after the marker. Every message stays on screen.

**Kept as it was.** The provider's "context too long" still triggers one trim and retry, as a last
resort rather than the first one. Below 70% nothing is touched: a cache miss costs more than the
tokens it would save.

The costs: an estimate that can be off for a model whose tokenizer differs a lot from four
characters a token (the provider's own count corrects it from the second request on), and a window
table to keep up as models change; a wrong small window compacts early, which is the safe side.

**Connector results are trimmed before they are counted (2026-12-22).** Service APIs wrap a few values
in links to themselves, internal ids and empty fields. `LeanJSON` drops those and keeps the order; a
result still over the limit keeps every item of its list with long texts shortened, and the trimmed
whole is saved for `read_output`, one item a line. Before, a connector result was cut to 12,000
characters, then to 6,000, and the note said the whole was saved when it was not. On a public GitHub
search of 10 pull requests, 40,085 characters become 15,906 trimmed and 11,179 as sent, with all 10
readable where none was before. The cost: a field that was null or empty is absent.

**Requests have the same bytes after a relaunch.** Keys are sorted, because dictionaries come out in
a different order in every launch and a provider's cache only matches identical bytes.
