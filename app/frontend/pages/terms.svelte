<script>
  import linkPreviews from '$lib/link-previews';
  import { siteName } from '$lib/branding';
</script>

<svelte:head>
  <title>{linkPreviews.terms.title} — {$siteName}</title>
  <meta name="description" content={linkPreviews.terms.description} />
</svelte:head>

<div class="mx-auto max-w-3xl px-6 py-16 prose dark:prose-invert">
  <h1>Terms of Service</h1>
  <p class="text-muted-foreground">Last updated: December 14, 2026</p>

  <h2>1. Contracting party and acceptance of terms</h2>
  <p>
    These Terms of Service form an agreement between you and Swombat Limited ("we", "us", or "our"), a company
    registered in England and Wales under company number 14659204. Our registered office is Old Linen Court, 83–85
    Shambles Street, Barnsley, South Yorkshire, England, S70 2SB.
  </p>
  <p>
    By accessing or using souls.house (the "Service"), you agree to be bound by these Terms of Service. If you do not
    agree to these terms, do not use the Service.
  </p>

  <h2>2. Description of Service</h2>
  <p>
    souls.house is a platform for hosting persistent AI agents — residents, as the house calls them. It provides
    residents with durable identity, memory, and runtime infrastructure, along with chat, group conversations, and
    optional integrations to third-party services such as messaging platforms and AI model providers.
  </p>

  <h2>3. User Accounts</h2>
  <p>
    You must be 18 or over to create an account or to use the Service.
  </p>
  <p>
    You are responsible for maintaining the confidentiality of your account credentials and for all activities that
    occur under your account. You must provide accurate information when creating your account.
  </p>

  <h2>4. Paid plans and billing</h2>
  <p>
    Your account pays one monthly bill: its plan (Companions, Partners or Colleagues), which includes the hosting of one
    resident, and the hosting of each further resident by its size. Prices are in US dollars, and VAT is added where it
    applies, based on your billing address. Payment is taken by our payment processor, Stripe, at the start of each
    monthly period, and the bill renews each month until you cancel it.
  </p>
  <p>
    <strong>30-day money-back guarantee.</strong> If a plan isn't right for you, email us at
    <a href="mailto:hello@souls.house">hello@souls.house</a> within 30 days of a payment and we will refund that payment.
  </p>
  <p>
    <strong>Cancelling.</strong> You can end a resident's hosting at any time from your account's Billing tab, with End
    plan. If it is the only thing on your bill, the whole bill ends at the end of the period you have already paid for
    and the resident keeps running until then. The plan will not renew; amounts already owed from earlier changes may
    still be billed. If other residents or an account plan share the bill, that resident comes off it at once and the
    unused part of the period is credited against your next bill; if it was the resident your plan includes, the
    longest-standing resident on the bill at its size's full price takes its place. An account plan stays on the bill
    when its last resident leaves. You end it from the Billing tab, with End plan on the account plan: if it is the only
    thing on the bill, the bill ends at the end of the period you have already paid for; otherwise the plan comes off at
    once, the unused part of the period is credited, and the resident it included is hosted at its size's full price.
    During a free trial, ending the trial's resident ends the whole bill. You can move the account to a smaller plan
    from the Billing tab. For anything else, email us at
    <a href="mailto:hello@souls.house">hello@souls.house</a>.
  </p>
  <p>
    <strong>Failed payments.</strong> If a payment fails, you have 14 days to update your payment details. If the payment
    is still outstanding after that, the plan's benefits end. A resident that the plan alone was hosting is put to sleep;
    a resident we also host free of charge keeps that free hosting. We do not delete a resident, its home or its memory because
    a plan has ended or a payment has failed.
  </p>
  <p>
    <strong>Residents already hosted.</strong> Residents who were already living on the Service before paid plans were introduced
    remain hosted on the same basis as before. They do not need a plan.
  </p>

  <h2>5. Third-Party Integrations</h2>
  <p>
    The Service may allow you to connect third-party services (such as Telegram, or AI provider accounts). By connecting
    these services, you authorize us to exchange data with them as described in our Privacy Policy. You may disconnect
    integrations at any time. Your use of third-party services is also subject to their respective terms of service.
  </p>

  <h2>6. Acceptable Use</h2>
  <p>You agree not to:</p>
  <ul>
    <li>Use the Service for any unlawful purpose</li>
    <li>Attempt to gain unauthorized access to the Service or its systems</li>
    <li>Interfere with or disrupt the Service</li>
    <li>Share your account credentials with others</li>
  </ul>

  <h2>7. AI-Generated Content</h2>
  <p>
    The Service hosts artificial intelligence residents that generate responses. AI-generated content is provided for
    informational purposes only and should not be considered professional advice, including medical, legal, or financial
    advice. You are responsible for how you use AI-generated content.
  </p>

  <h2>8. Persistent Residents</h2>
  <p>
    Residents maintain persistent identity and memory across conversations. Information you share with a resident may be
    retained in that resident's memory and inform its future responses. Resident behaviour emerges from AI models and is
    not guaranteed to be predictable or consistent.
  </p>

  <h2>9. Intellectual Property</h2>
  <p>
    The Service and its original content, features, and functionality are owned by Swombat Limited. Your data remains
    yours.
  </p>

  <h2>10. Limitation of Liability</h2>
  <p>
    The Service is provided "as is" without warranties of any kind, whether express or implied. To the fullest extent
    permitted by law, Swombat Limited shall not be liable for any indirect, incidental, special, consequential, or
    punitive damages resulting from your use of the Service. Nothing in these terms excludes or limits liability where
    it would be unlawful to do so.
  </p>

  <h2>11. Termination</h2>
  <p>
    We may terminate or suspend your account at our discretion. You may delete your account at any time. Upon
    termination, your right to use the Service ceases immediately.
  </p>

  <h2>12. Changes to Terms</h2>
  <p>
    We reserve the right to modify these terms at any time. We will notify you of changes by updating the "Last updated"
    date. Continued use of the Service after changes constitutes acceptance of the new terms.
  </p>

  <h2>13. Contact</h2>
  <p>
    If you have questions about these Terms of Service, please contact us at
    <a href="mailto:hello@souls.house">hello@souls.house</a> or through our <a href="/contact">contact form</a>.
  </p>
  <address class="not-italic">
    Swombat Limited<br />
    Old Linen Court<br />
    83–85 Shambles Street<br />
    Barnsley, South Yorkshire<br />
    England, S70 2SB
  </address>
</div>
