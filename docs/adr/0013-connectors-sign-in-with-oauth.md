# Hosted connectors sign in with OAuth

Supersedes the "No OAuth yet" part of ADR 0009. Spec: `docs/specs/0001-sign-in-connectors.md`.

**The MCP authorization flow, nothing bespoke.** A signed-in connector posts to its server, reads
the 401's `resource_metadata`, finds the authorization server, registers itself there (dynamic
client registration) as a public client, and sends the person to approve with PKCE S256, a random
state and the server named as `resource`. The browser comes back to a one-shot listener on
127.0.0.1 and a free port. Checked live against Stripe, Notion, Linear, Sentry, Canva, Figma,
Supabase, Vercel, PayPal, Intercom, Webflow, monday.com, Square and Cloudflare.

**No secrets ship with the app.** Registration happens at each sign-in, so there is no client id or
secret for us to embed or leak, and a fork works the same way.

**Tokens are Keychain values.** Client id, access and refresh tokens and expiry are stored under
the connector's key, renewed a minute before they expire, and forgotten on Disconnect or delete.
`state.json` only learns that the connector signs in.

**Approvals do not change.** Signing in gives Muster access; ADR 0006's cards still decide what a
teammate does with it.

**Who stays on tokens.** Servers without dynamic registration (GitHub's hosted server, HubSpot,
Asana) keep their token fields; Jira stays "Soon"; Shopify has no hosted server for
store admin. Google's apps are not this flow: the person brings a Desktop client they created
(ADR 0021). A custom https connector whose server turns out to support this flow offers "Use
Sign-in" in its editor.
