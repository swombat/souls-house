# Interaction cost estimates

When editing `app/models/chat/model_selection.rb`, also update
`AgentRuntimeInteractionCost` and its tests. Check both the catalogue model ID
and the direct provider ID (for example, `claude-opus-5.5` versus
`claude-opus-5-5`). Unknown models must remain unavailable, not inherit the price
of a similarly named predecessor or Pro variant.

## Rates verified September 27, 2026

USD per million tokens, standard processing / short context:

| Model | Input | Cache read | Cache write | Output |
| --- | ---: | ---: | ---: | ---: |
| GPT-6 Astra | 10 | 1 | 12.5 | 50 |
| GPT-6 Sol | 2 | 0.2 | 2.5 | 10 |
| GPT-6 Luna | 0.1 | 0.01 | 0.125 | 0.5 |
| Claude Opus 5.5 | 4 | 0.2 | 5 (5m) / 8 (1h) | 20 |
| Gemini 3.8 Flash, through December 31, 2026 | 0.75 | 0.075 | See below | 3.75 |
| Gemini 3.8 Flash, from January 1, 2027 | 1.5 | 0.15 | See below | 7.5 |

Primary sources fetched directly:

- https://developers.openai.com/api/docs/pricing
- https://platform.claude.com/docs/en/about-claude/pricing.md
- https://ai.google.dev/gemini-api/docs/pricing
- https://openrouter.ai/api/v1/models (base rates and routed cache rates)

Claude Haiku 5.5 (added October 7, 2026, launch day): input 0.1, cache read
0.01, cache write 0.125 (5m) / 0.2 (1h), output 0.5, from the OpenRouter
endpoint for `anthropic/claude-haiku-5.5` (Anthropic provider). OpenRouter also
lists a long-context tier above 100k prompt tokens (0.5 in / 2.5 out) that these
estimates do not model. Recheck against Anthropic's pricing page.

Claude Fable 5.2 (added November 9, 2026, launch day): input 8, cache read
0.2, cache write 10 (5m) / 16 (1h), output 40, from the OpenRouter endpoint for
`anthropic/claude-fable-5.2` (Anthropic provider, tag `anthropic`; the
`anthropic/fast` priority endpoint at double these rates is not modelled).
Earlier Fable ids keep the Fable 5 rule (10 / 50). Recheck against Anthropic's
pricing page.

Claude Opus 5.6 and Claude Sonnet 5.6 (added December 21, 2026, launch day):
Opus 5.6 input 4, cache read 0.2, cache write 5 (5m) / 8 (1h), output 20;
Sonnet 5.6 input 2, cache read 0.1, cache write 2.5 (5m) / 4 (1h), output 10.
From the OpenRouter endpoints for `anthropic/claude-opus-5.6` and
`anthropic/claude-sonnet-5.6` (Anthropic provider, tag `anthropic`). Each has
its own anchored rule so neither falls through to an older sibling's rule.
Recheck against Anthropic's pricing page.

Qwen4 Max (added November 16, 2026; general availability November 16 on
Alibaba Cloud Model Studio's newly-released-models list): input 1.50, cache read
0.075, cache write 1.875, output 4.50 per million tokens, from the OpenRouter
endpoint for `qwen/qwen4-max` (Alibaba provider, tag `alibaba`, the only one
listed; served as `qwen/qwen4-max-20261115`). The dated served id matches the
same rule. Routed through OpenRouter only. Text pricing only; image/video input
is not modelled.

Qwen4 35B A3B (added December 5, 2026, the day after Alibaba released it):
input 0.06, cache read 0.003, cache write 0.075, output 0.36 per million tokens,
from the OpenRouter endpoint for `qwen/qwen4-35b-a3b` (Alibaba provider, tag
`alibaba`, served as `qwen/qwen4-35b-a3b-20261203`) on 2026-12-05. The release date (2026-12-04) is from Alibaba Cloud Model
Studio's newly-released-models list
(https://www.alibabacloud.com/help/en/model-studio/newly-released-models), which
does not list prices. Other
providers on OpenRouter are cheaper or dearer; only the Alibaba first-party
endpoint is modelled. The dated served id matches the same rule. Routed through
OpenRouter only. Text pricing only; image/video input is not modelled.

Qwen3.8 Omni Flash (added October 8, 2026): input 0.15, cache read 0.016,
output 0.47, from the OpenRouter endpoint for `qwen/qwen3.8-omni-flash`
(Alibaba provider, the only one listed). No cache-write rate is quoted, so
creation tokens use the input rate. Text pricing only; audio/video input is not
modelled.

Inkling 2 Small (added November 13, 2026): OpenRouter-only selection
`thinkingmachines/inkling-2-small`, with no direct provider ID. Reference estimate
is input $0.30, cache read $0.03, output $1.00 per million tokens, from the
Together endpoint saved in the corpus's
`notes/inkling-2-small-2026-11-05/endpoints.json`
(`https://openrouter.ai/api/v1/models/thinkingmachines/inkling-2-small/endpoints`).
No cache-write rate is quoted, so creation tokens use the input rate.
The saved snapshot also lists PrimeIntellect at $0.15/$0.50 input/output,
Modal and Cloudflare at $0.30/$1.00, and Nebius at $0.30/$1.00 with $0.06
cache reads; other endpoints quote $0.03 cache reads. Routing is not pinned
by this catalogue entry, so this reference estimate can differ from actual
routed charges. The endpoints advertise reasoning support; the catalogue uses
the existing thinking-mode toggle, not a new provider-specific effort scale.

Gemini Helium (added December 19, 2026; announced December 18): flat input
1.50, cache read 0.075, output 7.50 per million tokens, stated in Google's
launch post ("Introducing Gemini Helium", blog.google) and the pricing table in
`https://ai.google.dev/gemini-api/docs/whats-new-gemini-helium` (read December
19), matching OpenRouter's standard Google global / AI Studio endpoints for
`google/gemini-helium`. Implicit caching only; explicit caching is not
supported, and OpenRouter quotes no cache-write rate, so creation tokens on
either route fall back to the input rate. Batch, flex and priority tiers are not
modelled. Five thinking levels (minimal, low, medium, high default, xhigh) per
Google's docs, so Helium has its own profile rather than Hydrogen's. The
Google-pinned OpenRouter smoke call returned 200 on December 19 (souls.house
eOoAde).

Gemini 4 Neon (added November 19, 2026; announced November 18): flat input 3,
cache read 0.15, output 15 per million tokens, stated in Google's launch post
("Introducing Gemini 4 Neon", blog.google, read November 19) and matching
OpenRouter's standard Google global / AI Studio endpoints for
`google/gemini-4-neon`. No introductory expiry or December doubling is
mentioned. Flex and priority tiers are not modelled. Routed cache writes use
OpenRouter's quoted $0.0833333333333333/M, as for Hydrogen; direct creation
tokens fall back to the input rate. Four thinking levels (low, medium, high
default, xhigh) per the post, so Neon shares Hydrogen's profile. The
Google-pinned OpenRouter smoke call returned 200 on November 19 (souls.house
jXkgVe); Chris's Antigravity login lists `gemini-4-neon-{low,medium,high,xhigh}`.
The house's system Google key returned GET model 200 for `gemini-4-neon`;
direct generation returned 402 (depleted prepayment) at default and xhigh, as
for Hydrogen on November 13, so the direct route is unverified for the same
account-balance reason.

Gemini 4 Hydrogen (added November 13, 2026; announced November 12): flat input
1.50, cache read 0.075, output 7.50 per million tokens. Verified November 13
against OpenRouter's public
`https://openrouter.ai/api/v1/models/google/gemini-4-hydrogen/endpoints`
(standard Google global / Google AI Studio endpoints) and Google's
`https://ai.google.dev/gemini-api/docs/whats-new-gemini-4-hydrogen`.
Google confirms the direct id `gemini-4-hydrogen`, flat pricing across the full
1M context window, and $0.075/M implicit cache reads (95% discount). No
introductory expiry, December doubling, or context-length tier is applied.
Flex, priority and regional premiums are not modelled.
Direct explicit caching (`cachedContents` and `caches.create`) is unsupported;
unexpected direct creation tokens conservatively fall back to the input rate,
not a supported cache-write operation. Routed cache writes use only
OpenRouter's quoted $0.0833333333333333/M token rate, not a Google direct write
price. OpenRouter reports no implicit caching on its endpoints, unlike the
direct API. Storage-time charges are not modelled. Lume's November 13 check with
the house's system Google key returned GET model 200, confirming the direct ID.
Generation returned 402 (depleted prepayment) at default, low, high and xhigh,
as did Carbon: direct generation is unverified, blocked by the account balance,
not demonstrated to be a Hydrogen incompatibility. The Google-pinned OpenRouter
generation smoke test returned 200 (souls.house YZxogj, YWbDdl).
Google's guide explicitly lists low, medium, high (default), and xhigh
thinking levels and rejects minimal. Hydrogen has its own four-level profile,
not Carbon/Argon's three-level profile; no off or numeric budget is exposed.

Gemini 4 Carbon (added November 11, 2026): input 2, cache read 0.1, output 10
per million tokens through November 30, 2026; input 4, cache read 0.2, output
20 from December 1, selected by the interaction's date, not today's date.
Sources checked November 11: OpenRouter's public
`api/v1/models/google/gemini-4-carbon/endpoints` (standard Google / Google AI
Studio endpoints; flex and priority rates are not modelled) and Google's
`blog.google/innovation-and-ai/models-and-research/gemini-models/gemini-4-carbon-now-available/`
announcement, which specifies the introductory-price expiry and $4/$20 rates.
Google's `ai.google.dev/gemini-api/docs/pricing` Standard table confirms these
dates, all input/output/cache-read rates, and implicit-only direct caching.
Routed cache writes use OpenRouter's $0.1875/M introductory token rate, doubled
from December, following the scheduled input-rate change as for Argon; that
future routed write rate has not been independently quoted. Direct explicit
caching is unsupported; unexpected creation tokens conservatively fall back to
the input rate. Cache reads use $0.1/M introductory,
$0.2/M thereafter, as for Argon. OpenRouter reports no implicit caching.
The direct id `gemini-4-carbon` is explicitly listed as the model code and
endpoint on `ai.google.dev/gemini-api/docs/models`; no authenticated direct
request was made for this integration.

Gemini 4 Argon (added October 13, 2026, its release day): input 2, cache read
0.1, output 10 through November 30, 2026, then input 4, cache read 0.2, output
20 from December 1, 2026, selected by the interaction's date. Source: the Gemini
API pricing page (ai.google.dev/gemini-api/docs/pricing, Standard paid tier,
read 2026-10-13), which matches the OpenRouter endpoint for
`google/gemini-4-argon`. Implicit caching only. Routed interactions use
OpenRouter's cache-write rate ($0.1875 at the launch input price, scaled with
the December change); direct interactions use the input rate. Direct id
`gemini-4-argon`, listed on ai.google.dev/gemini-api/docs/models.

Muse Wonder (added October 13, 2026, the day after Meta announced it): input 4,
cache read 0.2, output 20, from the OpenRouter endpoint for `meta/muse-wonder`
(Meta provider, `meta/muse-wonder-20261012`, the only endpoint). OpenRouter
lists no cache-write price and no implicit caching for it, so cache writes fall
back to the input rate. There is no direct Meta route in souls.house; it runs
through OpenRouter only.

MiniMax M3.1 Flash (added October 22, 2026, three days after MiniMax released
it): input 0.15, cache read 0.015, output 0.6, from the OpenRouter endpoint for
`minimax/minimax-m3.1-flash` (Minimax provider, `minimax/minimax-m3.1-flash-20261019`)
on 2026-10-22. No cache-write price is listed, so cache writes fall back to the
input rate. OpenRouter only, like MiniMax M3.

MiniMax M4 (added December 4, 2026, the day MiniMax released it): input 0.80,
cache read 0.05, output 3.10, from the OpenRouter endpoint for
`minimax/minimax-m4` (Minimax provider, `minimax/minimax-m4-20261203`) on
2026-12-04. No cache-write price is listed, so cache writes fall back to the
input rate. OpenRouter only, like MiniMax M3.

Amazon Ergo 1.0 (added December 2, 2026, the day after Amazon released it):
input 1.00, cache read 0.03, output 3.00, from the OpenRouter endpoint for
`amazon/ergo-1.0` (Amazon Bedrock provider, `amazon-bedrock/global` tag,
`amazon/ergo-1.0-20261201`) on 2026-12-02. The `amazon-bedrock/us` tag lists
10% more (1.10 / 0.033 / 3.30). No cache-write price is listed, so cache writes
fall back to the input rate. OpenRouter only; Amazon is a new group in
souls.house.

Mercury 3 (added October 22, 2026, three days after Inception released it):
input 0.10, cache read 0.01, output 0.35, from the OpenRouter endpoint for
`inception/mercury-3` (Inception provider) on 2026-10-22. These are Inception's
launch rates, 50% off the list price of 0.20 in / 0.70 out (Inception's
announcement, inceptionlabs.ai/blog/introducing-mercury-3). When the launch
discount ends, the row should move to the list price. No cache-write price is
listed, so cache writes fall back to the input rate. OpenRouter only; Inception
is a new group in souls.house.

GPT-6.3 Astra (added December 11, 2026, the day it appeared in OpenAI's catalog
and on OpenRouter as `openai/gpt-6.3-astra-20261211`): OpenRouter lists input 8,
cache read 0.4, cache write 10, output 40, identical to GPT-6.2 Astra; those
rates were read for 6.3, not carried over. From 272k prompt tokens OpenRouter
lists a higher tier (input 16, cache read 0.8, cache write 20, output 60: 2x
input, 1.5x output); the estimator applies only the base tier, so long-context
turns are underestimated.
Reasoning efforts low to max, medium default (OpenRouter `supported_efforts`).
OpenAI's direct catalog also advertises a `persistent` effort, which Chaos skips
at the catalog edge (seuros/chaos#233) and souls.house does not offer. It takes
GPT-6.2 Astra's Top Models slot; 6.2 stays under OpenAI (elRWnJ).

GPT-6.2 Astra and GPT-6.2 Sol (added November 17, 2026, the day OpenAI released
them; GPT-6.2 System Card deploymentsafety.openai.com/gpt-6-2-astra-sol): Astra
input 8, cache read 0.4, cache write 10, output 40; Sol input 2, cache read 0.1,
cache write 2.5, output 10. From the OpenRouter standard OpenAI endpoints for
`openai/gpt-6.2-astra` and `openai/gpt-6.2-sol` (`-20261117`) on 2026-11-17. The
same provider lists a "fast" tier at double the price and a long-context tier
above 272k prompt tokens that these estimates do not model. Direct ids
`gpt-6.2-astra` and `gpt-6.2-sol`. Reasoning efforts low to max (no "none"),
default medium, matching OpenRouter's supported efforts (the openai_max
profile; GPT-6 Astra's "ultra" is not offered). Both are in Top Models in place
of GPT-6 Astra (Daniel, YAqvNY eDbmBM). Recheck against OpenAI's
pricing page, which returned HTTP 403 from the house.

GPT-6.1 Terra (added October 26, 2026, the day OpenAI released it; system card
deploymentsafety.openai.com/gpt-6-1-terra): input 1, cache read 0.05, cache
write 1.25, output 5, from the OpenRouter standard endpoint for
`openai/gpt-6.1-terra` (OpenAI provider, `openai/gpt-6.1-terra-20261026`) on
2026-10-26. The same provider lists flex (0.5 / 2.5) and priority (2 / 10)
tiers and a long-context tier above 272k prompt tokens (2 in / 7.5 out) that
these estimates do not model. Direct id `gpt-6.1-terra`. Same reasoning
controls as GPT-6.1 Sol (none to max). Recheck against OpenAI's pricing page,
which returned HTTP 403 from the house.

Ternary Bonsai 2 9B (added December 31, 2026; announced October 15 on
prismml.com): input 0.08, cache read 0.04, output 0.13, from the one OpenRouter
endpoint for `prism-ml/ternary-bonsai-2-9b` on 2026-12-31. The host is
Darkbloom (int4), a third party; Prism ML has no route of its own there. No
cache-write price is listed, so cache writes fall back to the input rate.
Reasoning can be turned off, so it has the on/off toggle.

Qwen3.8 Flash (price rule added December 31, 2026; the model was already
selectable): input 0.15, cache read 0.016, cache write 0.20, output 0.47, from
the OpenRouter endpoints for `qwen/qwen3.8-flash` (Alibaba, served as
`qwen/qwen3.8-flash-20260826`) on 2026-12-31.

Kimi K3.2 Flash (added December 26, 2026; announced December 22,
kimi.com/en/blog/kimi-k3-2-flash): input 0.30, cache read 0.006, output 1.20,
stated in Moonshot AI's post and matching the one OpenRouter endpoint for
`moonshotai/kimi-k3.2-flash` (Moonshot AI provider, served as
`moonshotai/kimi-k3.2-flash-20261221`) on 2026-12-26. No cache-write price is
listed, so cache writes fall back to the input rate. OpenRouter only. Reasoning
cannot be turned off (OpenRouter answers 400), so it offers low, high and max,
the levels Moonshot documents, instead of the on/off toggle.

Kimi K3.1 Pro (added October 24, 2026, the day Moonshot AI released it,
kimi.com/en/blog/kimi-k3-1-pro): input 2, cache read 0.20, output 10, from the
OpenRouter standard endpoint for `moonshotai/kimi-k3.1-pro` (Moonshot AI
provider, `moonshotai/kimi-k3.1-pro-20261023`, mxfp4) on 2026-10-24. The same
provider also lists a "Highspeed" priority tier at 4 in / 20 out; souls.house
requests no service tier, so the standard rate applies. No cache-write price is
listed, so cache writes fall back to the input rate. OpenRouter only, like Kimi
K3, which it replaces in Top Models as Moonshot's flagship.

DeepSeek V4.1 Flash 1214 (added December 15, 2026, the day after DeepSeek
released the snapshot): input 0.15, cache read 0.003, output 0.6, from the
OpenRouter endpoint for `deepseek/deepseek-v4.1-flash-1214` (DeepSeek provider,
canonical `deepseek/deepseek-v4.1-flash-20261214`) and DeepSeek's pricing page
on 2026-12-15. The same off-peak rates as 1017; peak is double (01:00-04:00 and
06:00-10:00 UTC on weekdays) and the estimate does not model the time of day.
DeepSeek's direct `deepseek-flash` name is now served by this snapshot, but the
dated id stays OpenRouter only, like 1017. No cache-write price is listed, so
cache writes fall back to the input rate.

DeepSeek V4.1 Flash 1017 (added October 19, 2026, two days after DeepSeek
released the snapshot): input 0.15, cache read 0.003, output 0.6, from the
OpenRouter endpoint for `deepseek/deepseek-v4.1-flash-1017` (DeepSeek provider)
and DeepSeek's pricing page on 2026-10-19. These are the off-peak rates; DeepSeek
charges double at peak (01:00-04:00 and 06:00-10:00 UTC on weekdays), and the
estimate does not model the time of day. Cheaper third-party hosts exist on
OpenRouter. No cache-write price is listed, so cache writes fall back to the
input rate. OpenRouter only (no direct DeepSeek id for the dated snapshot).

Muse Spark Open (added October 16, 2026, the day after Meta released the open
weights): input 1.25, cache read 0.15, output 4.25, from the OpenRouter endpoint
for `meta/muse-spark-open` (Modal provider, `meta/muse-spark-open-20261015`, the
only endpoint; Meta does not serve it). No cache-write price is listed, so cache
writes fall back to the input rate. OpenRouter only.

Muse Ember (added November 10, 2026, the day after Meta released it): input 0.1,
cache read 0.004, cache write 0.125, output 0.5, from the OpenRouter endpoint for
`meta/muse-ember` (Meta provider, `meta/muse-ember-20261109`, the only endpoint).
Text pricing only; image/audio/video input is not modelled. OpenRouter only (no
direct Meta route in souls.house).

Muse Ember 1.1 (added December 17, 2026; Meta released it December 8 with a free
week on OpenRouter to December 15): input 0.07, cache read 0.002, output 0.35,
from the OpenRouter endpoints for `meta/muse-ember-1.1` (Meta and Google
providers, same rates). No cache-write price is listed, so cache writes fall back
to the input rate. Text pricing only. OpenRouter only.

Muse Glimmer 1.5 (added December 20, 2026; Meta published the open weights
December 18): input 0.3, cache read 0.04, output 1.2, from the OpenRouter
endpoints for `meta/muse-glimmer-1.5` (DeepInfra fp4 and Inworld, same rates;
no Meta-hosted endpoint). No cache-write price is listed, so cache writes fall
back to the input rate. Text pricing only. OpenRouter only.

Mistral 5 Flash and Mistral 5 Nano (added December 18, 2026; Mistral released
both as open-weight previews on December 17): Flash input 0.21, cache read
0.025, output 0.6; Nano input 0.105, cache read 0.0125, output 0.3. These are
Mistral's own preview list prices (mistral.ai/news/mistral-5). On release day
OpenRouter charged less on both Mistral endpoints: half the list price on
`mistral/zdr` and 40% on the data-sharing `mistral/contributor` tier. The list
price is the estimate because a discount can end without notice. No
cache-write price is listed, so writes fall back to input. Text pricing only.
OpenRouter only (no direct Mistral route in souls.house).

Gemini rates are selected by the interaction's date, preserving historical
promotional estimates. Google quotes cache **storage** by token-hour, not a
one-off cache-write rate. Do not convert that to a token price by assuming a
TTL. Creation tokens, if reported, use the standard input rate; storage is
excluded because storage duration is not in the interaction telemetry.
OpenRouter currently quotes a separate Gemini 3.8 cache-write token rate of
$0.0416666666666667 per million; only routed interactions use that rate
(scaled with the scheduled Gemini price increase).

Older model rates retain their existing verification date; this update does not
claim to have reverified the entire catalogue. GPT-6 Pro aliases are not covered
by the base-model rules.

## Scope and missing data

These are token-rate estimates, not provider bills. Aggregated trigger telemetry
does not identify each request's context-pricing tier, service tier, regional
uplift, tool charges or storage duration. Standard/short-context rates cannot
reconstruct those charges; the UI discloses these exclusions.

Reports calculate costs from stored usage at read time. Adding a price therefore
restores historical estimates where token categories are available; no backfill
or provider re-request is necessary. Incomplete telemetry remains unavailable.
Account and resident cost pages list excluded interactions by resident, model
and reason, even when there are no priced interactions at all.

## Verification (September 27, 2026)

- Focused Rails cost/report/controller coverage: 83 tests, 480 assertions, green.
- Cost-panel Vitest coverage: 3 tests, green.
- Chromium E2E: 2 tests, green (mixed and wholly unpriced accounts, plus mobile
  resident views). Screenshots are generated by `test/e2e/costs.spec.js`.
- Full Rails suite: 2,481 tests, 13,091 assertions, zero failures, four unrelated
  errors: a runtime test still references the removed Antigravity patch; one
  PNG fixture fails libvips decoding; two video tests require missing `ffmpeg`.
- Changed frontend files pass Prettier. Repository-wide checking still flags
  four untouched files. Changed Ruby files pass RuboCop using a temporary Ruby
  3.4 parser target; stock RuboCop cannot yet recognise this checkout's Ruby 4.0.

Run Rails through the instance test lock. Build Vite once before the parallel
suite and disable automatic rebuilds for that run; do not edit frontend sources
while the suite is using its manifest. The house's single-process test database
can also retain browser records in tables without fixtures; the normal parallel
suite uses its isolated worker databases.

No database migration or runtime-image rebuild is required for this change.
Production web deployment is a separate step from merging the source.

## October 2026 additions

OCTOBER_MODELS take their list prices from the OpenRouter catalogue
(`/api/v1/models`), reverified on 2026-10-26 (USD per million tokens,
input / output / cache read):
Qwen3.8 Max (`qwen/qwen3.8-max-0902`) 2 / 6 / 0.25; Qwen3.8 Max Prime 4 / 12 / 0.5;
GLM 5.3 0.0699 / 1.4 / 0.0689; GLM 5.3 Prime 2.8 / 8.8 / 0.56. Other Qwen and GLM
models added to the catalogue at the same time stay unpriced.

GLM 5.3 was first recorded on 2026-10-25 at 0.079 input and 0.078 cache read;
by 2026-10-26 OpenRouter listed the lower rates above. The other three were
unchanged. GLM 5.3's price has moved once already, so recheck it before
relying on old GLM 5.3 estimates.

## November 2026 additions

NOVEMBER_MODELS take their list prices from the OpenRouter catalogue and the
model's endpoint list (`/api/v1/models/<id>/endpoints`, single Z.AI route),
checked on 2026-11-03 (USD per million tokens, input / output / cache read):
GLM 5.3 FlashX Legal (`z-ai/glm-5.3-flashx-legal`) 0.37 / 1.25 / 0.075.
GLM 5.3 FlashX itself stays unpriced.

## December 2026 additions

GLM 5.4 (`z-ai/glm-5.4`, Z.ai's new flagship, released 2026-12-02) takes its
list price from the OpenRouter endpoint list (Z.AI provider, fp8), checked on
2026-12-03 (USD per million tokens, input / output / cache read):
1.40 / 4.40 / 0.26. No cache-write price is listed, so cache writes fall back
to the input rate. It replaces GLM 5.3 in Top Models. DECEMBER_2_MODELS also
dates Amazon Ergo 1.0's price to the day it was read (2026-12-02); it had
been reporting the August default.
