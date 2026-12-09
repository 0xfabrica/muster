# Plans and balances come from the providers themselves

Usage showed what was spent, never what was left. The person wanted each plan's limits and each
account's balance beside the counts.

**Only what a provider publishes.** A figure is shown when the provider reports it through a
documented channel, with the person's own key or sign-in; otherwise nothing is shown, never an
estimate.

- **Claude Code** reports its windows in its own output: the five hours and the week, each with
  when it resets. Usage shows both as bars with the time left, as of the last answer through it.
  Muster does not read Claude Code's sign-in to ask on its own: those tokens are Claude Code's.
- **The ChatGPT plan** (Codex) can send its limits as headers on an answer: the share used of the
  five-hour window and of the week, and when each resets. The header names are those of OpenAI's
  open-source Codex client; Muster reads them when the response it already gets carries them, and
  shows nothing when it does not.
- **DeepSeek** (`/user/balance`), **OpenRouter** (`/api/v1/key`) and **Kimi**
  (`/v1/users/me/balance`) publish a balance endpoint. Usage asks them when it opens and on
  Check again, with the saved key; a provider that does not answer keeps its last figure.

**Not shown.** Anthropic's and OpenAI's API keys have no balance endpoint (only organisation admin
keys do), nor do Gemini, Mistral or Groq. OpenCode runs on the person's own providers and has no
plan of its own. Cursor publishes no way to read its plan's use from outside the app.

Plans are as of their last answer; balances as of the last check. Both say when.

The ChatGPT sign-in also got sturdier while this landed: a code exchange cut off by a dropped
connection is tried once more, and a code OpenAI refuses (`invalid_grant`: used already, expired,
or finished in an older tab) says so in words and what to do.
