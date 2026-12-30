# Pictures are made with the person's own key and kept as files

A teammate could ask a connected app for a picture, but what came back as bytes was thrown away: the
chat said `[image: image/png]`. A file in the teammate's own folder could not be shown at all, and a
hosted result was a link that expires. Someone with a Gemini or OpenAI key already had a picture
model, and no way to use it here.

**One tool, `make_image`.** It makes one picture, or edits pictures from the workspace given as
`references`. It is offered only while a key can pay for it: Gemini (Nano Banana 3, the Interactions
API) first, then OpenAI (GPT Image 2.6, the Images API). A plan sign-in has no such key. It is a rare
tool, loaded by name (ADR 0040), so it costs nothing in chats that never use it. Shapes are named by
ratio and turned into what each service takes.

**It always asks, full access or not.** Full access is about this Mac (ADR 0006); this spends money
at someone else's. The card shows the whole description, the model, whose key is billed and which
files are sent. Every call asks again. Prices change too often to print.

**What is made is a file.** It goes to `media/` in the teammate's folder, never over another file,
named by what its bytes are: something that only claims to be a picture is not saved. Pictures,
videos and sounds a connector sends as bytes are kept the same way, eight per answer and 60 MB each.
The step shows them under itself and never folds away.

**What is on this Mac shows at once; what is not waits for a click.** `![caption](media/hero.png)`
in a reply shows that file when it is inside the teammate's folder, and nothing else on the Mac by
path. A picture at a web address still loads only on a click: loading it tells its server the chat
was read, and a page could have asked a teammate to write that address. **Save a copy** keeps a
hosted file before its link expires.

Videos stay with the connectors (ADR 0071): they take minutes, run as jobs and cost much more.
