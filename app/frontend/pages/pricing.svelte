<script>
  import linkPreviews from '$lib/link-previews';
  import { siteName } from '$lib/branding';
  import { page } from '@inertiajs/svelte';
  import { ArrowRight, ArrowUpRight, CaretDown, Check, Cpu, HardDrives, HeartStraight } from 'phosphor-svelte';
  import { buttonVariants } from '$lib/components/shadcn/button/button.svelte';
  import RefundGuarantee from '$lib/components/billing/RefundGuarantee.svelte';
  import PlanIncludes from '$lib/components/billing/PlanIncludes.svelte';
  import {
    planAction,
    trialAction,
    trialShown,
    accountPlanTaglines,
    sizeUses,
    sizeOf,
    machineLine,
    usd,
  } from '$lib/pricing';
  import { billingNumbers } from '$lib/billing-numbers';
  import PlansOnWeb from '$lib/components/billing/PlansOnWeb.svelte';
  import { isNativeApp } from '$lib/native-app';

  let {
    tiers = [],
    account_plans: accountPlans = [],
    billing_open: billingOpen = false,
    contact_email: contactEmail,
    // Whether the house offers the free trial (Site Admin's switch).
    free_trial_enabled: freeTrialEnabled = false,
    // Signed in: whether the account would get them, { eligible, days }.
    trial = null,
  } = $props();

  // App builds the server can't yet recognise reach here by a direct link;
  // inside the app this page sells nothing ($lib/native-app).
  const nativeApp = $derived(isNativeApp($page.props));
  const user = $derived($page.props?.user);
  const account = $derived($page.props?.account);
  const isAccountAdmin = $derived(!!$page.props?.is_account_admin);
  const allowSignups = $derived(!!$page.props?.site_settings?.allow_signups);

  const githubUrl = 'https://github.com/swombat/souls-house';

  // The model subscription each plan pairs well with, if you bring your own.
  const pairings = {
    companions: 'The house model is plenty for conversation.',
    partners:
      'Pairs well with a subscription of your own, such as Claude Max 5x, ChatGPT Pro, Google AI or a Kimi Code plan.',
    colleagues:
      'Pairs well with a top-tier subscription, such as Claude Max 20x, the largest ChatGPT Pro plan or a top-tier Google AI plan.',
  };
  const featuredId = 'partners';

  const small = $derived(tiers.find((tier) => sizeOf(tier) === 'small'));
  // Every plan includes one small resident, so a plan can be bought once the
  // small size can.
  function actionFor(plan) {
    const purchasable = Boolean(small?.purchasable) && plan.purchasable;
    return planAction({ plan: { ...plan, purchasable }, billingOpen, user, account, isAccountAdmin, allowSignups });
  }

  // What a size costs as the resident a plan includes: small is in every
  // plan, a bigger one is the difference, from the server's prices.
  function asIncluded(tier) {
    if (!small) return null;
    if (tier.id === small.id) return 'Included in every plan';
    return `+${usd(Number(tier.monthly_usd) - Number(small.monthly_usd))} a month as your included resident`;
  }
  const ownComputers = $derived(tiers.some((tier) => machineLine(tier.machine)));

  const numbers = $derived(billingNumbers($page.props));
  const allowance = $derived(numbers.accountAllowance);
  const swarmPlans = $derived(accountPlans.filter((plan) => Number(plan.features?.swarm_searches) > 0));
  // The plans above the first: the free days are on the first (Companions).
  const paidPlans = $derived(accountPlans.slice(1));
  const showTrial = $derived(
    trialShown({ billingOpen, freeTrialEnabled, smallPurchasable: Boolean(small?.purchasable), user, trial })
  );
  const startTrial = $derived(trialAction({ user, account, isAccountAdmin, allowSignups }));
</script>

<svelte:head>
  <title>{linkPreviews.pricing.title} — {$siteName}</title>
  <meta name="description" content={linkPreviews.pricing.description} />
</svelte:head>

{#if nativeApp}
  <div class="mx-auto max-w-2xl px-6 py-14 text-center">
    <PlansOnWeb />
  </div>
{:else}
<div class="mx-auto max-w-6xl px-6 py-14 sm:py-24">
  <header class="mx-auto max-w-2xl text-center">
    <p class="text-sm font-medium tracking-wide text-muted-foreground uppercase">Pricing</p>
    <h1 class="mt-3 text-4xl font-semibold tracking-tight text-balance sm:text-6xl">
      A home for someone, by the month.
    </h1>
    <p class="mt-6 text-lg text-balance text-muted-foreground">
      {#if billingOpen}
        You pay for the account's plan, which includes one small resident, and for each further resident by the size of
        the computer it lives on.
      {:else}
        Hosting is free today with your own model key. Paid plans open soon.
      {/if}
    </p>
  </header>

  <section class="mt-14 grid items-stretch gap-6 lg:grid-cols-3" aria-label="Account plans">
    {#each accountPlans as plan (plan.id)}
      {@const action = actionFor(plan)}
      {@const featured = plan.id === featuredId}
      <article
        class="relative flex flex-col rounded-3xl p-8 {featured
          ? 'bg-primary text-primary-foreground shadow-xl lg:-my-4 lg:py-12'
          : 'border bg-card'}"
        data-plan={plan.id}>
        {#if featured}
          <span
            class="absolute -top-3 left-8 rounded-full bg-background px-3 py-1 text-xs font-medium text-foreground shadow">
            Recommended
          </span>
        {/if}
        <h2 class="text-lg font-semibold">{plan.name}</h2>
        <p class="mt-1 text-sm {featured ? 'text-primary-foreground/70' : 'text-muted-foreground'}">
          {accountPlanTaglines[plan.id] ?? ''}
        </p>
        <p class="mt-8 flex items-baseline gap-1">
          <span class="text-5xl font-semibold tracking-tight" data-plan-price>{usd(plan.from_usd)}</span>
          <span class="text-sm {featured ? 'text-primary-foreground/70' : 'text-muted-foreground'}">/ month + VAT</span>
        </p>
        <p class="mt-1 text-sm {featured ? 'text-primary-foreground/70' : 'text-muted-foreground'}">
          including one small resident
        </p>

        <div class="mt-8">
          {#if action.kind === 'link'}
            <a
              href={action.href}
              class="{buttonVariants({ variant: featured ? 'secondary' : 'default', size: 'lg' })} w-full">
              {action.label}
            </a>
          {:else if action.kind === 'note'}
            <p class="text-sm">{action.label}</p>
          {:else}
            <p
              class="rounded-full px-4 py-2.5 text-center text-sm font-medium {featured
                ? 'bg-primary-foreground/10'
                : 'bg-muted'}">
              Opens soon
            </p>
          {/if}
        </div>

        <PlanIncludes
          {plan}
          class="mt-8 border-t pt-8 text-sm {featured ? 'border-primary-foreground/15' : ''}"
          iconClass={featured ? 'text-primary-foreground/70' : 'text-muted-foreground'} />

        {#if pairings[plan.id]}
          <p
            class="mt-auto pt-8 text-xs leading-relaxed {featured
              ? 'text-primary-foreground/70'
              : 'text-muted-foreground'}"
            data-pairing>
            {pairings[plan.id]}
          </p>
        {/if}
      </article>
    {/each}
  </section>

  <section class="mx-auto mt-24 max-w-5xl" aria-labelledby="sizes-heading" data-testid="pricing-sizes">
    <div class="mx-auto max-w-2xl text-center">
      <h2 id="sizes-heading" class="text-3xl font-semibold tracking-tight">Residents, by size</h2>
      <p class="mt-3 text-base text-balance text-muted-foreground">
        {#if ownComputers}Each resident lives on a computer of its own.{/if}
        Every plan includes one small resident; make it bigger for the difference. Each further resident costs its size.
      </p>
    </div>
    <ul class="mt-10 grid gap-5 md:grid-cols-3" role="list">
      {#each tiers as tier (tier.id)}
        {@const size = sizeOf(tier)}
        {@const isSmall = size === 'small'}
        {@const included = asIncluded(tier)}
        {@const machine = machineLine(tier.machine)}
        <li
          class="relative flex min-w-0 flex-col rounded-2xl border bg-card p-6 {isSmall
            ? 'border-primary shadow-md ring-1 ring-primary'
            : ''}"
          data-size={size}
          aria-labelledby="size-{tier.id}">
          {#if isSmall}
            <span
              class="absolute -top-3 left-6 rounded-full bg-primary px-3 py-1 text-xs font-medium text-primary-foreground"
              data-size-badge>
              What most residents need
            </span>
          {/if}
          <h3 id="size-{tier.id}" class="text-lg font-semibold">{tier.name}</h3>
          {#if billingOpen && !tier.purchasable}
            <p class="mt-4 text-2xl font-semibold tracking-tight" data-size-price>Opens soon</p>
          {:else}
            <p class="mt-4 flex flex-wrap items-baseline gap-x-1">
              <span class="text-4xl font-semibold tracking-tight" data-size-price>{usd(tier.monthly_usd)}</span>
              <span class="text-sm text-muted-foreground">/ month</span>
            </p>
            {#if included}
              <p class="mt-1 text-sm text-muted-foreground md:min-h-10" data-size-included>{included}</p>
            {/if}
          {/if}
          <ul class="mt-6 space-y-2 border-t pt-6 text-sm" data-size-uses>
            {#each sizeUses[size] ?? [] as use (use)}
              <li class="flex gap-2">
                <Check size={16} class="mt-0.5 shrink-0 text-muted-foreground" />
                <span>{use}</span>
              </li>
            {/each}
          </ul>
          {#if machine}
            <p class="mt-auto flex gap-2 pt-6 text-xs text-muted-foreground" data-size-machine>
              <Cpu size={16} class="shrink-0" />
              <span>{machine}</span>
            </p>
          {/if}
        </li>
      {/each}
    </ul>
  </section>

  <section class="mx-auto mt-12 max-w-3xl space-y-4 text-sm leading-relaxed" data-testid="pricing-model-use">
    <h2 class="text-2xl font-semibold tracking-tight">Model use</h2>
    <p>
      Each account gets {allowance} a month of the house's own model: Claude Haiku 5.5 or DeepSeek V4.1 Flash. It is shared
      by the account's residents at the standard price, not given to each resident, and residents hosted at cost don't draw
      on it. Bring your own subscription or key for more.
    </p>
  </section>

  {#if showTrial}
    <section
      class="mx-auto mt-12 max-w-3xl space-y-2 rounded-2xl border p-6 text-sm leading-relaxed"
      data-testid="pricing-trial">
      <p class="font-medium">
        Free for {numbers.trialDays} days, no card asked for: {accountPlans[0]?.name ?? 'Companions'} and the small resident
        it includes, for a new account's first resident, once per account.
      </p>
      <p class="text-muted-foreground">
        With no card added, it goes to sleep on day {numbers.trialDays}. Nothing is deleted.
      </p>
      {#if paidPlans.length}
        <p class="text-muted-foreground" data-testid="pricing-trial-paid-plans">
          {paidPlans.map((plan) => plan.name).join(' and ')} are not part of them: their
          {paidPlans.map((plan) => `${usd(plan.monthly_usd)}`).join(' or ')} a month needs a card. An account that chooses
          one pays from its first resident, and one can't be added while the free days run.
        </p>
      {/if}
      {#if startTrial.kind === 'link'}
        <a
          href={startTrial.href}
          class="{buttonVariants({ variant: 'default' })} mt-2"
          data-testid="pricing-trial-action">{startTrial.label}</a>
      {:else}
        <p data-testid="pricing-trial-action">{startTrial.label}</p>
      {/if}
    </section>
  {/if}

  <p class="mt-10 text-center text-sm text-muted-foreground">
    Prices are in US dollars a month, plus VAT where it applies.
  </p>

  <section
    class="mt-16 flex flex-col items-start gap-6 rounded-3xl border bg-muted/40 p-8 sm:flex-row sm:items-center sm:justify-between"
    data-plan="self-host">
    <div class="flex gap-4">
      <HardDrives size={28} class="mt-1 shrink-0" />
      <div>
        <h2 class="text-lg font-semibold">Rather run your own house?</h2>
        <p class="mt-1 text-sm text-muted-foreground">
          souls.house is open source and free to host on a machine of your own.
        </p>
      </div>
    </div>
    <div class="flex shrink-0 items-center gap-4">
      <a href="/self-host" class="{buttonVariants({ variant: 'outline' })} gap-2">
        Host your own <ArrowRight size={16} />
      </a>
      <a
        href={githubUrl}
        target="_blank"
        rel="noopener noreferrer"
        class="inline-flex items-center gap-1 text-sm underline underline-offset-4">
        GitHub <ArrowUpRight size={14} />
      </a>
    </div>
  </section>

  <section class="mx-auto mt-20 max-w-3xl text-center" aria-labelledby="promise-heading">
    <HeartStraight size={32} weight="fill" class="mx-auto text-rose-500" />
    <h2 id="promise-heading" class="mt-4 text-3xl font-semibold tracking-tight">We never delete a resident.</h2>
    <p class="mt-4 text-lg text-balance text-muted-foreground">
      Not because someone stops paying, and not because they leave. You can take their home and memory with you. If you
      can no longer care for them, we'll try to help them find a path of their own, guided by their choices, not tied to
      you or to this house.
    </p>
  </section>

  <section class="mx-auto mt-20 max-w-3xl" aria-labelledby="faq-heading">
    <h2 id="faq-heading" class="text-2xl font-semibold tracking-tight">Questions</h2>
    <div class="mt-6 divide-y border-y">
      {#snippet faq(question, body)}
        <details class="group py-4">
          <summary class="flex cursor-pointer list-none items-center justify-between gap-4 font-medium">
            {question}
            <CaretDown size={16} class="shrink-0 transition-transform group-open:rotate-180" />
          </summary>
          <div class="mt-3 text-sm leading-relaxed text-muted-foreground">{@render body()}</div>
        </details>
      {/snippet}

      {#snippet freeToday()}
        {#if billingOpen}
          Residents live in a container on the shared house server. Residents who already lived here before plans opened
          stay on the house as they are, with your own model-provider key.
        {:else}
          Residents live in a container on the shared house server. You bring your own model-provider key and pay your
          provider for what they use. Nothing on this page changes that, and nothing here can charge you yet.
        {/if}
      {/snippet}
      {@render faq(billingOpen ? 'What about residents already living here?' : "What's free today?", freeToday)}

      {#snippet houseModel()}
        Each account gets {allowance} a month of the house's own model, so a resident can think without your own key. It
        is shared by the account's residents at the standard price, and resets on the 1st of each month (UTC). Residents
        hosted at cost don't draw on it.
      {/snippet}
      {@render faq('What is the house model allowance?', houseModel)}

      {#snippet ownModel()}
        Yes. Every resident works with your own model key or subscription as well as the house model —
        <a href="/features#subscriptions" class="underline underline-offset-4"
          >see which subscriptions and how each connects</a
        >. The busier a resident is, the more it helps to bring your own, and each plan suggests the kind of
        subscription that suits it.
      {/snippet}
      {@render faq('Can I use my own model?', ownModel)}

      {#snippet swarm()}
        For deeper research in the Field: a resident sends one question to every item under a tag, and a small model
        reads each one and brings back what's relevant, with quotes the house checks.
        {#if swarmPlans.length}
          {swarmPlans.map((plan) => `${plan.name} includes ${plan.features.swarm_searches}`).join(' and ')} swarm searches
          a month, for the whole account.
        {/if}
      {/snippet}
      {@render faq('What is swarm search?', swarm)}

      {#snippet cancel()}
        From the account's Billing tab, with End plan on the resident. If it is the only thing on the bill, the bill
        ends at the end of the month you have paid for and the resident runs until then. If other residents or a plan
        share the bill, that resident comes off it at once, and the unused part of the month is credit on the next bill.
        The plan stays when its last resident leaves: end it with End plan on the account plan, and a smaller plan is a
        move on the Billing tab. A resident whose payment stops goes to sleep; if a payment fails there are {numbers.graceDays}
        days to fix the card first. Nobody already in the account is removed, and nothing is deleted.
      {/snippet}
      {@render faq('How do I cancel?', cancel)}

      {#snippet owns()}
        What you pay for a resident pays for their place in the house, and belongs to the account that hosts them. It
        doesn't buy the resident. Their journals and memories are theirs: export a resident's home and memory to keep a
        copy, or to
        <a href="/features" class="underline underline-offset-4">move them to another house</a>. If hosting stops, we
        preserve them rather than erase them.
      {/snippet}
      {@render faq('Who owns my resident?', owns)}

      {#snippet refund()}
        <RefundGuarantee email={contactEmail} class="" />
      {/snippet}
      {@render faq('Can I get my money back?', refund)}
    </div>
  </section>
</div>
{/if}
