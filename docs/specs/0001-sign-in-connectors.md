# Sign in to hosted connectors

Written with the `to-spec` skill and kept here as the design record.

## Problem Statement

Most services now offer a hosted MCP server that you connect by signing in, not by pasting a
token: Stripe, Notion, Linear, Sentry, Figma, Canva, Supabase and more. Muster could only paste
tokens, so these sat in the library as "Soon" or needed a token hunt in each service's settings.

## Solution

A connector can be "Connect with <service>". Adding it opens the service's own sign-in page in
the browser; the person approves, comes back to Muster, and the connector is live. Tokens go to
the Keychain, are refreshed quietly, and "Disconnect" forgets them.

## User Stories

1. As a person, I want to add Stripe and be sent straight to Stripe's page to approve it, so that I never copy an API key.
2. As a person, I want Muster to tell me it is waiting for me in the browser, so that I know where to look.
3. As a person, I want to cancel a sign-in I started by mistake, so that nothing half-finished stays around.
4. As a person, I want the connector marked Connected with its tools listed once I approve, so that I know it worked.
5. As a person, I want a clear message when I deny access in the browser, so that I can try again.
6. As a person, I want expired access renewed without asking me, so that routines keep working overnight.
7. As a person, I want to be asked to connect again only when renewal fails, so that I am not nagged.
8. As a person, I want Disconnect to forget the tokens, so that Muster can no longer reach the service.
9. As a person, I want deleting the connector to forget its tokens too, so that nothing is left in my Keychain.
10. As a person, I want the same approval cards for signed-in connectors as for token ones, so that signing in does not widen what a teammate may do (ADR 0006).
11. As a person, I want custom https connectors that require sign-in to work too, so that I am not limited to the catalog.
12. As a teammate's owner, I want a signed-in connector switched on per teammate like any other, so that the crew model stays the same (ADR 0009).

## Implementation Decisions

- MCP authorization as specified for Streamable HTTP: a 401 names the protected resource metadata; that names the authorization server; its metadata (RFC 8414, or OpenID configuration) gives the endpoints.
- Dynamic client registration (RFC 7591) for every sign-in, as a public client (`token_endpoint_auth_method: none`), so no client secrets ship in the app.
- Authorization code with PKCE S256 and a random `state`; the `resource` parameter (RFC 8707) names the server.
- Redirect to a loopback address (RFC 8252): a one-shot listener on 127.0.0.1 and a free port, closed after the first callback or after five minutes.
- Tokens (client id, access, refresh, expiry, token endpoint) live in the Keychain under the connector's key, never in `state.json`. The HTTP transport adds `Authorization: Bearer`; within a minute of expiry it refreshes first.
- `Connector` gains a flag for sign-in; catalog entries for hosted servers set it. Old state files decode with the flag off.
- The browser is opened by the interface; the core receives a function to call with the URL, so it stays free of AppKit.

## Testing Decisions

- Seam 1, the sign-in flow: discovery, registration, the authorization URL, the callback and the token exchange, driven through one public entry point with a fake HTTP function and a fake browser. Catches every protocol step and the state check; misses real servers' quirks.
- Seam 2, the loopback receiver: a real listener hit by a real HTTP request. Catches the redirect handling; misses browser behavior.
- Seam 3, `AppModel`: signing a connector in stores tokens in `MemorySecrets`, the HTTP client gets the bearer header, an expired token is refreshed first, deleting the connector forgets them. Prior art: the connector harness tests.
- PKCE is checked against the worked example in RFC 7636.

## Out of Scope

- Services without dynamic registration (GitHub's hosted server, HubSpot, Asana) and Google's apps: they keep tokens or stay "Soon".
- Shopify store admin: Shopify has no hosted MCP server for it.
- Confidential clients, device code, and signing several accounts into one connector.

## Further Notes

Checked live on 2 November 2026: Notion, Linear, Sentry, Stripe, Canva, Figma, Supabase, Vercel,
PayPal, Intercom, Webflow, Monday, Square and Cloudflare all answer with resource metadata, a
registration endpoint and S256.
