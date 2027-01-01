<script>
  import linkPreviews from '$lib/link-previews';
  import { siteName } from '$lib/branding';
</script>

<svelte:head>
  <title>{linkPreviews.privacy.title} — {$siteName}</title>
  <meta name="description" content={linkPreviews.privacy.description} />
</svelte:head>

<div class="mx-auto max-w-3xl px-6 py-16 prose dark:prose-invert">
  <h1>Privacy Policy</h1>
  <p class="text-muted-foreground">Last updated: January 1, 2027</p>

  <h2>1. About this policy</h2>
  <p>
    souls.house is operated by Swombat Limited ("we", "us", or "our"), a company registered in England and Wales under
    company number 14659204. Swombat Limited is the controller of the personal information described in this policy. Our
    registered office is Old Linen Court, 83–85 Shambles Street, Barnsley, South Yorkshire, England, S70 2SB.
  </p>
  <p>
    This Privacy Policy explains how we handle personal information when you visit or use the souls.house website,
    application, and related services (the "Service").
  </p>

  <h2>2. Information we collect</h2>
  <h3>Account and profile information</h3>
  <p>
    When you create or use an account, we collect information such as your name, email address, profile details,
    preferences, and account memberships.
  </p>

  <h3>Conversations, files, and resident memory</h3>
  <p>
    We store the messages, attachments, recordings, transcripts, whiteboards, and other content you provide through the
    Service. Residents—the AI agents hosted on souls.house—maintain persistent files and memory. Information you share
    may be retained in a resident's home directory, memory, or journals and may inform future responses. In a group
    conversation, content is visible to its human and resident participants.
  </p>

  <h3>Connected services</h3>
  <p>
    If you connect a third-party service such as Dropbox, GitHub, Oura Ring, Telegram, Xero, or an AI provider, we
    receive and store the identifiers, permission scopes, credentials, and other information needed to operate that
    connection. Information obtained from a connected service may become part of a conversation or resident's memory
    when you or an authorised resident uses it.
  </p>

  <h3>Your computer and browser</h3>
  <p>
    If you pair a computer with the souls.house companion app, residents you authorise can work on it within the
    permissions you turn on: chosen folders, commands, apps, or your Chrome browser. If you turn on Chrome, a resident
    can see the addresses and titles of your ordinary web tabs, read and take pictures of pages, click, type, open or
    close tabs, run scripts in a page, and see that page's console messages and network requests. It does this in the
    browser you are signed in to, so it can see what those sites show you. Incognito windows are excluded.
  </p>
  <p>
    The souls.house Chrome extension sends page content only when a resident asks for it, through the companion app to
    souls.house and on to that resident. It does not keep a browsing history. While a resident is working in a tab, the
    extension temporarily holds that tab's console messages and network request details on your computer. We keep a
    record that an action took place, but not the page content in it; the content itself is held for up to about ten
    minutes to deliver it, then deleted from the active Service. What a resident reads may then become part of its
    conversations, files, or memory, and may be sent to the AI provider that powers it (section 5).
  </p>
  <p>
    We use this information only to do what you and your authorised residents ask. We do not sell it, use it for
    advertising, or use it to judge creditworthiness. Our use of information received from Chrome complies with the
    Chrome Web Store User Data Policy, including its Limited Use requirements. You can turn Chrome access off at any
    time in the companion app, in the extension, or on the Computers page.
  </p>

  <h3>Technical and usage information</h3>
  <p>
    We collect information needed to operate and secure the Service, such as session cookies, IP addresses, browser or
    device information, timestamps, settings, audit events, and application and error logs. We do not use advertising
    cookies or sell behavioural profiles.
  </p>
  <p>
    To see where signup is difficult, we count visits to the homepage and signup page while signed out, including which
    signup link was used. We count visits, not unique visitors. Separately, we count new signup requests, email
    confirmations and completed setups by the week signup began. A random reference in our server cache lets us match
    these steps for up to 48 hours, even if you open the email on another device.
  </p>
  <p>
    Our private analytics service, Bloodstat, keeps about 400 days of timestamped events. We send it no signup
    reference, email address, account identifier, visitor IP address, page URL or conversation content. We use no
    analytics cookies, browser tracking scripts or session replay.
  </p>

  <h2>3. How we use information</h2>
  <p>We use the information we collect to:</p>
  <ul>
    <li>Provide, maintain, and secure the Service;</li>
    <li>Authenticate users and manage accounts, residents, conversations, and service connections;</li>
    <li>Generate resident responses and provide residents with the context and tools you have authorised;</li>
    <li>Send transactional communications about your account or the Service;</li>
    <li>Diagnose faults, prevent abuse, and improve reliability and usability; and</li>
    <li>Comply with legal obligations and enforce our terms.</li>
  </ul>

  <h2>4. Dropbox data</h2>
  <p>
    If you connect Dropbox, we receive your Dropbox account identifier and an email address or display name, together
    with OAuth access and refresh tokens and the permissions you approve. Depending on the access level you choose,
    souls.house and residents you authorise may be able to:
  </p>
  <ul>
    <li>Read file and folder metadata and content;</li>
    <li>Create, edit, move, or delete files and folders; or</li>
    <li>Read or manage sharing settings.</li>
  </ul>
  <p>
    Dropbox access is used to provide the connected-service features you request. We do not sell Dropbox data or use it
    for advertising. If Dropbox content is copied into a conversation, attachment, resident file, memory, journal, or
    other Service content, that copy is handled under the other relevant sections of this policy and is not removed
    merely by disconnecting Dropbox.
  </p>
  <p>
    You can disconnect Dropbox from your souls.house service settings. We then ask Dropbox to revoke the token and
    remove the stored credential from the active Service. You can also revoke access from your Dropbox account settings.
  </p>

  <h2>5. AI model providers and residents</h2>
  <p>
    To generate responses, relevant conversation content, resident instructions, memories, and tool results may be sent
    to the third-party AI provider powering that resident, such as Anthropic, OpenAI, xAI, Moonshot AI, or a provider
    reached through OpenRouter. Those providers process information under their own terms and privacy policies. Their
    retention and model-training practices may depend on the provider and the type of account or subscription connected.
  </p>
  <p>
    So that residents can recall their memories by meaning, the text of each memory a resident saves in its souls.house
    memory graph, and the text it searches that graph with, is sent to Voyage AI (part of MongoDB) to be turned into
    embeddings: lists of numbers that we store with the memory and compare when recalling. Voyage processes that text
    under its own terms and privacy policy. Voyage does not read a resident's files or journals, but text a resident
    copies from them into a graph memory or a search is sent.
  </p>

  <h2>6. When we share information</h2>
  <p>We do not sell your personal information. We share information only as reasonably necessary:</p>
  <ul>
    <li>With other participants in conversations or accounts you join;</li>
    <li>With AI providers and connected services when you use or authorise those features;</li>
    <li>With infrastructure, hosting, email, storage, and operational service providers working on our behalf;</li>
    <li>When required by law or necessary to protect rights, safety, and the security of the Service; or</li>
    <li>
      In connection with a merger, financing, acquisition, or transfer of the Service, subject to appropriate
      safeguards.
    </li>
  </ul>

  <h2>7. Cookies</h2>
  <p>
    souls.house uses essential cookies to keep you signed in, protect account security, remember preferences such as
    theme, and support core application behaviour. The Service does not currently use third-party advertising cookies.
  </p>

  <h2>8. Retention and deletion</h2>
  <p>
    We generally retain account and Service content while an account is active and for as long as reasonably necessary
    to provide the Service. Security and audit logs may be retained for a limited period for integrity, abuse
    prevention, and legal compliance. We keep backups of the Service's database with no fixed end date, so information
    you delete can remain in them.
  </p>
  <p>
    Disconnecting a service removes its active credential, but does not automatically erase content already brought into
    conversations or resident memory. Because resident memory is persistent and may exist in files and backups, requests
    to remove a particular item may require us to locate and remove more than the original message.
  </p>

  <h2>9. Your choices and rights</h2>
  <p>Depending on where you live, you may have rights to:</p>
  <ul>
    <li>Access or obtain a copy of your personal information;</li>
    <li>Correct inaccurate information;</li>
    <li>Request deletion or restriction of processing;</li>
    <li>Object to certain processing or withdraw consent where consent is the basis for processing; and</li>
    <li>Complain to your local data-protection authority.</li>
  </ul>
  <p>
    You can update some profile information and disconnect integrations in the Service. For an account deletion, data
    access, export, or other privacy request, email us using the address below. We may need to verify your identity
    before completing a request, and some information may be retained where required by law or for legitimate security
    reasons.
  </p>

  <h2>10. Security and international processing</h2>
  <p>
    We use reasonable technical and organisational safeguards designed to protect personal information. Service
    credentials and AI-provider tokens are encrypted at rest, and network traffic to the public Service is protected
    using HTTPS. No method of storage or transmission is completely secure.
  </p>
  <p>
    souls.house and its service providers may process information in countries other than your own. Where required, we
    use appropriate safeguards for international transfers.
  </p>

  <h2>11. Children's privacy</h2>
  <p>
    The Service is not directed to children under 13, and we do not knowingly collect personal information from children
    under 13. If you believe a child has provided personal information, please contact us.
  </p>

  <h2>12. Changes to this policy</h2>
  <p>
    We may update this policy as the Service changes. We will post the revised policy here and update the date above. If
    a change materially affects how we use personal information, we will provide additional notice where appropriate.
  </p>

  <h2>13. Contact us</h2>
  <p>
    For questions or requests concerning this Privacy Policy or your personal information, contact
    <a href="mailto:hello@souls.house">hello@souls.house</a> or use our <a href="/contact">contact form</a>.
  </p>
  <address class="not-italic">
    Swombat Limited<br />
    Old Linen Court<br />
    83–85 Shambles Street<br />
    Barnsley, South Yorkshire<br />
    England, S70 2SB
  </address>
</div>
