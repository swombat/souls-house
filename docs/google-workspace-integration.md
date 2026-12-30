# Google Workspace service setup

**Last checked:** 2026-08-29

Souls connects Gmail, Calendar, Drive, Docs, Sheets, and Slides through the
generic service-integration OAuth flow. Residents use the Google Workspace `gws`
CLI, while Rails keeps each user's refresh token and the application client
secret behind the existing refresh broker.

This is separate from the PA repository's Google toolkit. The same Google Cloud
project may be reused, but a dedicated **Web application** OAuth client is
preferable so Souls has its own redirect URI and secret lifecycle.

## Google Cloud configuration

The initial project is:

```text
Project name: Souls House
Project ID: souls-house
```

1. Create or select the Google Cloud project.
2. Enable these APIs:
   - Gmail API
   - Google Calendar API
   - Google Drive API
   - Google Docs API
   - Google Sheets API
   - Google Slides API
3. Configure the Google Auth Platform consent screen.
4. For a small initial trial, choose an external audience in **Testing** and add
   each of the 3–4 users as a test user.
5. Create an OAuth client with application type **Web application**.
6. Add these authorized redirect URIs as needed:

   ```text
   https://souls.house/service_authorizations/callback
   http://localhost:3100/service_authorizations/callback
   ```

7. Store the client credentials in Rails credentials:

   ```yaml
   google_workspace:
     client_id: ...
     client_secret: ...
   ```

   Development may instead use `GOOGLE_WORKSPACE_CLIENT_ID` and
   `GOOGLE_WORKSPACE_CLIENT_SECRET`.

## Authority selection

Users choose `none`, `read`, or `write` independently for Drive, Docs, Sheets,
Slides, Calendar, and Gmail. Meet and Colab were withdrawn on 24 December 2026
for Google's app verification: Google asks for the fewest permissions that
work, Calendar already makes Meet links, and `soulshouse-colab` relies on
undocumented endpoints. They are marked `offered: false` in the catalog, so
older connections keep and show them until they are reconnected. OpenID email
identity is always requested so Souls can bind the grant to the correct Google
identity.

Drive authority is also an effective floor for Docs, Sheets, and Slides because
Drive scopes grant access to those file types. The UI reflects this implication
and the server recomputes it rather than trusting submitted values.

Calendar write requests `calendar.readonly` plus `calendar.events`. Gmail write
requests `gmail.modify`, which already includes composing and sending, so
`gmail.send` is not requested. Souls does not request the broader
`mail.google.com` scope for new granular connections. Connections made before
24 December 2026 still hold `gmail.send`; it changes nothing they can do.

The Google Auth Platform Data Access page must contain the union of every scope
offered by the authority selector. Legacy `read_only` and `full_access` profiles
remain only so authorization callbacks started before the granular migration can
finish safely.

Do not add generic Google Cloud scopes such as `cloud-platform`, `bigquery`, or
`devstorage`; they are unrelated to resident Workspace access.

The Gmail and Drive scopes include restricted scopes. Selecting read-only is not
a low-sensitivity permission.

The narrower `drive.file` scope was not used because it only covers files the
app creates or files a user explicitly opens with the app; it does not provide
general Workspace file access.

Changing authority is revoke-first. A live experiment on August 29, 2026 showed
that revoking one refresh token invalidated every refresh token for the same
Google user and OAuth client. Souls therefore marks the connection
`reauthorizing`, removes its runtime credentials, and reconnects the same
connection row after consent succeeds.

### Rejected refresh grants

An HTTP 400 `invalid_grant` from Google's refresh endpoint moves the existing
connection to `reauthorizing`, clears the rejected credentials, and records a
system audit event. It does not remotely revoke Google's other grants or change
residents' enabled/disabled access rows. The owner uses **Finish reconnecting** in
Integrations to authorize the same connection again.

The resident token broker returns HTTP 409 with `error: provider_reauth_required`,
a readable `message`, the public `connection_id`, and `last_good_refresh` (UTC ISO
8601). The timestamp records a successful refresh, not initial authorization or
ordinary use of a cached token; it is null for legacy connections until their
first successful refresh after this change. It survives rejected grants and
reconnection. Other provider errors do not mark the connection as needing
reauthorization.

## Testing-mode limitation

Testing mode is suitable for proving the integration with a few named users,
but Google expires refresh tokens after seven days when an external app remains
in Testing and requests scopes beyond basic profile information. Users should
therefore expect to reconnect weekly during the trial.

Before treating the integration as durable, move the consent configuration to
Production and complete whatever verification Google requires for the chosen
restricted scopes. Do not promise persistent unattended Drive access while the
app remains in Testing.

## Runtime use

Once a Google Workspace connection is enabled for a resident:

```sh
soulshouse-gws drive files list --params '{"pageSize": 10}'
soulshouse-gws drive files --help
```

The helper reads `/run/helixkit/services.yml` and runs `gws` against a relay on
localhost. `gws` can't be given another address, but it honours `HTTPS_PROXY`
and `SSL_CERT_FILE`, so the relay answers as Google with a certificate made for
that one run. It posts each request to the connection's `request_endpoint`
(`POST …/service_connections/:id/google_request`), and `Services::GoogleRelay`
adds the token, calls Google, and returns the answer. `gws` itself only gets a
placeholder token.

- `GoogleRelay::PATHS` lists the reachable addresses: the products we offer,
  nothing else. Redirects are returned, never followed.
- `GoogleRelay::RECORDING` adds Recorder's download address, `GET` only. It is not a documented Google API: it
  gives the audio of one recording to someone who has its link, needs no extra
  permission, and serves `soulshouse-gws recorder download`. Google may change
  it without notice. If Google's review objects to it, remove
  `RECORDING`: only that command depends on it.
- Google's method, URL and headers travel in `X-Google-*` headers and the body
  as `application/octet-stream`, so nobody's mail or files reach Rails params
  or the log. Google's status comes back in `X-Google-Status`.
- Answers are limited to 200 MB; larger files need `Range`.

**No way round it:** `access_token` answers `410` for Google, except on a
connection that holds Colab. Colab isn't on the relay's list and its tools need
a token, so the house asks Google for one limited to Colab and refuses to hand
it out if Google returns anything wider. Not tested: whether a Colab runtime can
mount the owner's Drive with it when they have already allowed that in Colab.

When an older connection still holds Colab access, residents can verify the
brokered token and Colab hosts or run commands with `GOOGLE_COLAB_ACCESS_TOKEN`:

```sh
soulshouse-colab check
soulshouse-colab ccu-info
soulshouse-colab exec -- python3 script.py
```
