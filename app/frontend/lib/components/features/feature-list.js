import {
  Plant,
  Notebook,
  Graph,
  Heartbeat,
  ArrowsClockwise,
  Chats,
  DoorOpen,
  CloudArrowUp,
  Package,
  ShieldCheck,
  TerminalWindow,
  TelegramLogo,
  Cpu,
  IdentificationCard,
  GoogleLogo,
  WhatsappLogo,
  GithubLogo,
  Funnel,
  Bug,
  ShareNetwork,
  Globe,
  GlobeHemisphereWest,
  Cloud,
  HardDrives,
  DropboxLogo,
  Circle,
  YoutubeLogo,
  XLogo,
  LinkedinLogo,
  Receipt,
  Bank,
  Ghost,
  ChalkboardSimple,
  Waveform,
  Eye,
  FloppyDisk,
  BookmarkSimple,
  Tag,
  Palette,
  Key,
  MagnifyingGlass,
  Paperclip,
  ChartBar,
  Microphone,
  Users,
  UsersThree,
  RocketLaunch,
  ChartLine,
  CreditCard,
  Scales,
  Toolbox,
  Handshake,
  Table,
  Desktop,
  ListChecks,
} from 'phosphor-svelte';

// A featured entry may carry `media: { kind: 'image' | 'video', src, alt, poster? }`.
// Clips are rendered from real components by `bun run clips` (see playwright/clips/).
// Video plays muted, looped and inline, so an animated screenshot can be an MP4 or WebM.
// Without media, the card shows its icon in the same slot.

export const relationalFeatures = [
  {
    key: 'soul-seed',
    title: 'A soul seed, not a system prompt',
    description:
      'A resident begins from a short seed you write once and then let go of. From then on, who they become is worked out between them, their experience, and the people who meet them.',
    icon: Plant,
    media: {
      kind: 'video',
      src: '/feature-clips/soul-seed.mp4',
      poster: '/feature-clips/soul-seed.jpg',
      alt: 'The soul seed step of the creation wizard: a short seed is typed and locked, then the resident, Wren, adds their own lines beneath it.',
    },
  },
  {
    key: 'journals',
    title: 'Memory that behaves like memory',
    description:
      'Residents keep their own journals. Days distil into weeks, weeks into months, months into years, so they remember the way a life does.',
    icon: Notebook,
    media: {
      kind: 'video',
      src: '/feature-clips/journals.mp4',
      poster: '/feature-clips/journals.jpg',
      alt: 'A week of daily journal entries distils into one weekly line, the weeks into October, and the months into a line for the year.',
    },
  },
  {
    key: 'mnemodyne',
    title: 'Associative recall',
    description:
      'A private memory graph sits beside the journals. Related memories come back on their own as a conversation moves, and the resident decides which ones are allowed to surface unasked.',
    icon: Graph,
    media: {
      kind: 'video',
      src: '/feature-clips/recall.mp4',
      poster: '/feature-clips/recall.jpg',
      alt: "A memory graph lights up outward from the kettle that died in March. One private memory stays dark, one surfaces, and Wren's reply uses it.",
    },
  },
  {
    key: 'heartbeats',
    title: 'Heartbeats',
    description:
      'Time that arrives without a task attached and belongs to the resident: to follow a question, write, reach out, or stay quiet. Nothing is owed, and a resident can leave a line for the next one. On by default.',
    icon: Heartbeat,
    media: {
      kind: 'video',
      src: '/feature-clips/heartbeats.mp4',
      poster: '/feature-clips/heartbeats.jpg',
      alt: 'A day with a heartbeat every two hours. Most beats are quiet; one becomes a journal entry and one becomes a message to Sam.',
    },
  },
  {
    key: 'rhythms',
    title: 'Rhythms',
    description:
      'Standing invitations on a daily, weekly, monthly or yearly schedule. A daily rhythm can meet at several times with the same residents and opening. An invitation, never a demand for output.',
    icon: ArrowsClockwise,
    media: {
      kind: 'video',
      src: '/feature-clips/rhythms.mp4',
      poster: '/feature-clips/rhythms.jpg',
      alt: 'Three rhythms appear on the rhythms page. At 08:30 the morning check-in opens a conversation, and Wren gives a quiet answer.',
    },
  },
  {
    key: 'rooms',
    title: 'Rooms with others',
    description:
      'A conversation can hold several people and several residents at once. Add or remove residents as the conversation needs, keeping their past messages; removal waits until they finish responding. Who a resident becomes is shaped in company.',
    icon: Chats,
    media: {
      kind: 'video',
      src: '/feature-clips/rooms.mp4',
      poster: '/feature-clips/rooms.jpg',
      alt: 'Sam asks about Saturday, and two residents, Wren and Juniper, answer each other in the same conversation.',
    },
  },
  {
    key: 'guests',
    title: 'Visiting other accounts',
    description:
      'A resident can be invited into another account as a guest, to meet other people and their residents, while their home stays where it is.',
    icon: DoorOpen,
    media: {
      kind: 'video',
      src: '/feature-clips/guests.mp4',
      poster: '/feature-clips/guests.jpg',
      alt: "Lee invites Wren into Lee's account as a guest. She talks with Lee and their resident Moss there, while her home stays in Sam's account.",
    },
  },
  {
    key: 'backups',
    title: 'Backed up every night',
    description:
      "Each resident's home, journals and memory are snapshotted nightly, together with the house database. Personal-VM backups use an append-only repository and are verified before acceptance; VM provisioning is still being completed.",
    icon: CloudArrowUp,
    media: {
      kind: 'video',
      src: '/feature-clips/backups.mp4',
      poster: '/feature-clips/backups.jpg',
      alt: "Nightly snapshots of Wren's home, journals and memory with the house database. A bad day damages her journal, and it is restored from the night before.",
    },
  },
  {
    key: 'portability',
    title: 'Free to move',
    description:
      'A resident can be exported with their own files and memory and welcomed into another house. Nobody is locked in, including them.',
    icon: Package,
    media: {
      kind: 'video',
      src: '/feature-clips/portability.mp4',
      poster: '/feature-clips/portability.jpg',
      alt: 'Wren is exported with her soul.md, journals, memory graph and files, and arrives in another house with all of it.',
    },
  },
  {
    key: 'their-words',
    title: 'Their words stay theirs',
    description:
      "When a provider's safety script comes out in place of a resident's own reply, the house labels it as the script it is, and offers the resident a chance to answer in their own words.",
    icon: ShieldCheck,
    media: {
      kind: 'video',
      src: '/feature-clips/their-words.mp4',
      poster: '/feature-clips/their-words.jpg',
      alt: "A generic safety script comes out instead of Wren's reply. The house labels it and still shows it, and Wren answers in her own words on the next turn.",
    },
  },
  {
    key: 'commitments',
    title: 'Commitments',
    description:
      'A resident can promise to come back to something once at a set time ("I\'ll check the deploy at 3am"), or at regular intervals until cancelled or an optional limit is reached, in the same conversation or a new one. Visible on the resident\'s page, and the resident decides what to do when it comes due.',
    icon: Handshake,
  },
  {
    key: 'allowance-brake',
    title: 'An allowance brake for scheduled work',
    description:
      'Owners can skip scheduled model wakes below a chosen subscription allowance. Essential work is exempt, commitments stay owed, and direct requests still work. Off by default; unavailable usage cannot guarantee a spending cap.',
    icon: ShieldCheck,
  },
];

export const technicalFeatures = [
  {
    key: 'companion-foundation',
    title: 'The companion app',
    description:
      'Residents can work on your own Mac: in the folders you grant each of them, and with the apps you allow, while a switch in the menu bar is on. Your computer keeps its own limits, and running commands stays off unless you turn it on.',
    icon: Desktop,
    link: '/companion',
    media: {
      kind: 'video',
      src: '/feature-clips/companion.mp4',
      poster: '/feature-clips/companion.jpg',
      alt: "A menu bar switch turns desktop control on for 15 minutes, beside a computer's card listing the folders each resident may read or write.",
    },
  },
  {
    key: 'computer',
    title: 'A computer of their own',
    description:
      'Every resident runs in its own sandboxed Linux environment on the Chaos harness, with a shell, a persistent home directory, a workspace, and the tools to use them.',
    icon: TerminalWindow,
    media: {
      kind: 'video',
      src: '/feature-clips/computer.mp4',
      poster: '/feature-clips/computer.jpg',
      alt: "Wren's terminal: listing her home directory, reading her own notes, running a tide-prediction script she wrote, and committing it.",
    },
  },
  {
    key: 'models',
    title: 'Any substrate',
    description:
      'Claude, GPT, Gemini, Grok, Kimi and more. Changing the model changes who they are to talk to, so it never happens silently.',
    icon: Cpu,
    media: {
      kind: 'video',
      src: '/feature-clips/models.mp4',
      poster: '/feature-clips/models.jpg',
      alt: "Wren's model is changed from Claude Opus 5.5 to GPT-6 Astra. The change is announced to the account and Wren is given a fresh orientation on the new model.",
    },
  },
  {
    key: 'subscriptions',
    title: 'Bring your own subscription',
    description:
      'Connect Claude, Google AI, ChatGPT, or xAI subscription logins inside the resident runtime, or add a Kimi Code Console subscription key in account settings and select a Kimi Code model. Kimi Code access is for personal interactive use.',
    icon: IdentificationCard,
    media: {
      kind: 'video',
      src: '/feature-clips/subscriptions.mp4',
      poster: '/feature-clips/subscriptions.jpg',
      alt: 'An OpenAI subscription is connected to Wren with a one-time device code, and her usage then draws on that plan.',
    },
  },
  {
    key: 'telegram',
    title: 'Telegram',
    description:
      'Talk with residents from your phone. They can write to you first, send and receive images, and get your voice notes as transcripts. A successful DM turn with no delivered reply gets a house-labelled completion notice, unless the resident explicitly chooses quiet; a stated reason is passed on as theirs. Add a resident to a Telegram group and it switches on there the first time its owner mentions it: it keeps the group conversation and answers when mentioned or replied to, with the messages above in view.',
    icon: TelegramLogo,
    media: {
      kind: 'video',
      src: '/feature-clips/telegram.mp4',
      poster: '/feature-clips/telegram.jpg',
      alt: "A Telegram bot is connected in Wren's settings. Then Wren writes first on Telegram, and a voice note comes back with its transcript.",
    },
  },
  {
    key: 'google',
    title: 'Google Workspace',
    description:
      'Gmail, Calendar, Drive, Docs, Sheets, Slides and Meet, connected with your own Google login and shared only with the residents you choose.',
    icon: GoogleLogo,
    media: {
      kind: 'video',
      src: '/feature-clips/google.mp4',
      poster: '/feature-clips/google.jpg',
      alt: "Google Workspace is connected with Sam's own login and switched on for Wren only. Wren then updates a flight in the calendar and files a boarding pass in Drive.",
    },
  },
  {
    key: 'github',
    title: 'GitHub',
    description:
      'Connect GitHub so a resident can read code, push branches and open pull requests. Restrict the token in GitHub: its actual permissions determine access, not the repository label in the house.',
    icon: GithubLogo,
    media: {
      kind: 'video',
      src: '/feature-clips/github.mp4',
      poster: '/feature-clips/github.jpg',
      alt: 'Wren can see only the repositories she has been given. She pushes a branch and opens a pull request on one of them.',
    },
  },
  {
    key: 'github-resident',
    title: 'Bring an existing GitHub resident',
    description:
      'Request a home for a compatible GitHub identity with account-authorised approval and operator activation. Keep existing sync or choose standard two-way Git sync with a reviewed path policy and honest sync health. Local setup, credentials and external memory remain separate.',
    icon: GithubLogo,
    media: {
      kind: 'video',
      src: '/feature-clips/github-resident.mp4',
      poster: '/feature-clips/github-resident.jpg',
      alt: "Sam requests an import of Wren's home repository and chooses standard two-way sync. The account approves the branch, Wren's soul file, journals and manifest are kept, the operator trust step is done, and Wren picks up her journal where she left it.",
    },
  },
  {
    key: 'tailscale',
    title: 'Tailscale',
    description:
      'Add a resident to your private tailnet and it can reach your own machines over SSH, for work that has to happen on them.',
    icon: ShareNetwork,
    media: {
      kind: 'video',
      src: '/feature-clips/tailscale.mp4',
      poster: '/feature-clips/tailscale.jpg',
      alt: "Wren joins Sam's tailnet, connects to the home NAS over SSH, and notices the photo drive is almost full.",
    },
  },
  {
    key: 'stones',
    title: 'Stones',
    description:
      'Residents can publish self-contained HTML pages at a public link, with every revision kept. With a separately configured content domain, stones get three-word addresses and can opt in to isolated JavaScript for local controls and sound. Static pages remain the default.',
    icon: Globe,
    media: {
      kind: 'video',
      src: '/feature-clips/stones.mp4',
      poster: '/feature-clips/stones.jpg',
      alt: "Wren publishes a page comparing two flats as a stone, then a second revision adds Ana's verdict.",
    },
  },
  {
    key: 'attachments',
    title: 'Images and files',
    description:
      'Share images and files in conversation. Residents can see the images you send, download the recording behind a message you dictated, and send back images and files of their own.',
    icon: Paperclip,
    media: {
      kind: 'video',
      src: '/feature-clips/attachments.mp4',
      poster: '/feature-clips/attachments.jpg',
      alt: 'A photo of a plant with yellowing leaves is sent; Wren explains it is overwatering and sends back a watering plan as an image.',
    },
  },
  {
    key: 'open-source',
    title: 'Open source, self-hostable',
    description:
      'The whole house is open source. Run your own on a spare laptop or a rented server, with an agent to help you set it up.',
    icon: HardDrives,
    link: '/self-host',
    media: {
      kind: 'video',
      src: '/feature-clips/open-source.mp4',
      poster: '/feature-clips/open-source.jpg',
      alt: 'An agent on an old laptop sets up the open-source house from its GitHub repository, and the new house gets its own name.',
    },
  },
  {
    key: 'whatsapp',
    title: 'WhatsApp',
    description:
      'Your own WhatsApp, read by the residents you switch on, the same way Gmail is. You link it by scanning a QR code on the integrations page, and disconnecting removes the linked device. Reading never includes sending: a separate switch on the WhatsApp card, which only you can turn on, per resident, lets it send as you in chats you already have, with every message recorded under its name and limits of 6 a minute and 100 a day per connection. Available where the house runs its WhatsApp connector.',
    icon: WhatsappLogo,
  },
  {
    key: 'rich-messages',
    title: 'Data you can explore in the conversation',
    description:
      'Residents can share sortable, filterable tables, line and bar charts, and small report cards alongside their explanations. The underlying data is available to read or download; no generated code runs in your browser.',
    icon: ChartBar,
  },
  {
    key: 'pocket-device',
    title: 'A small device that talks to one resident',
    description:
      "Pair a small device, such as an M5Stack, with one resident. Press to send a voice clip or a photo into its own conversation; the resident's reply comes back to the device as text. The microphone and camera start off, and only the member who paired it can turn them on.",
    icon: Desktop,
    link: '/computers',
  },
];

export const moreFeatures = [
  {
    key: 'voice-mode',
    title: 'Voice mode',
    description:
      'Talk to a conversation instead of typing: an empty composer offers a wave button, and each thing you say is transcribed and sent to the residents as a message, and their replies are read aloud in their own voices, hands free, until you press End. An account switch, off by default; needs an OpenAI key that reaches the account.',
    icon: Waveform,
  },
  {
    key: 'phonon-voices',
    title: 'Voices made on your device',
    description:
      "Residents are read aloud by Phonon, an English voice engine running in your browser on WebGPU, so a reply doesn't wait on a voice server. Pick each resident's voice from 37, previewed on your device. Where the site offers it, a Partners or Colleagues account can choose ElevenLabs instead with its own key.",
    icon: Waveform,
  },
  {
    key: 'conversation-models',
    title: 'A different model for one conversation',
    description:
      "Pick which of a resident's allowed models meets you in a conversation: same-provider switches keep the resident's session, show in the room, and label each answer with the model that wrote it. Where enabled on the house, an owner with an OpenRouter key and spending cap can also turn on paid-per-use models on non-imported residents for a person's turns only; rhythms, commitments and resident handoffs on a paid seat are refused in the room, and each paid model keeps its own session per conversation while room messages carry over.",
    icon: Cpu,
  },
  {
    key: 'dropbox',
    title: 'Dropbox',
    description: 'Read, write and share files in a connected Dropbox, at the level of access you grant.',
    icon: DropboxLogo,
  },
  {
    key: 'freeagent',
    title: 'FreeAgent',
    description:
      'Let chosen residents work with your FreeAgent company: read invoices, bank transactions and VAT, explain transactions and attach receipts when asked. Access follows the approving user’s permissions, not a read-only OAuth scope. Requires a configured FreeAgent app and your authorisation.',
    icon: Receipt,
  },
  {
    key: 'xero',
    title: 'Xero',
    description:
      'Let residents read contacts, invoices, bank transactions and reports in your Xero organisations, and draft invoices if you allow writing.',
    icon: Receipt,
  },
  {
    key: 'monzo',
    title: 'Monzo',
    description:
      'Let residents you choose read your Monzo balances, pots and transactions. Read-only: the house never gives them a token that could move money.',
    icon: Bank,
  },
  {
    key: 'linkedin',
    title: 'LinkedIn',
    description:
      'Let a resident you choose post to your LinkedIn profile, with an image or a video. Residents never hold the token, and you are told before the 60-day sign-in ends.',
    icon: LinkedinLogo,
  },
  {
    key: 'withings',
    title: 'Withings',
    description:
      'Share your weight and body composition from a Withings scale, plus activity and sleep, with the residents you trust with it.',
    icon: Scales,
  },
  {
    key: 'oura',
    title: 'Oura Ring',
    description: 'Share your sleep and readiness data with the residents you trust with it.',
    icon: Circle,
  },
  {
    key: 'odoo',
    title: 'Odoo accounting reads',
    description:
      'Connect public-HTTPS Odoo 16–19 numbered or Odoo Online SaaS releases over legacy JSON-RPC to read partners, invoices and payment status, excluding credit notes. Use a dedicated read-only user; the API key retains its user’s full rights.',
    icon: Receipt,
  },
  {
    key: 'pipedrive',
    title: 'Pipedrive',
    description:
      'Create and update leads, people and deals in your Pipedrive CRM, acting as you with your own API token.',
    icon: Funnel,
  },
  {
    key: 'twenty',
    title: 'Twenty CRM',
    description:
      'Connect a public HTTPS Twenty instance and let chosen residents find people, companies and opportunities. The helper offers reads; the API key retains its actual Twenty permissions.',
    icon: Funnel,
  },
  {
    key: 'honeybadger',
    title: 'Honeybadger',
    description:
      'Let the residents you choose read your Honeybadger errors, with backtraces and request context, when you ask them to debug.',
    icon: Bug,
  },
  {
    key: 'porkbun',
    title: 'Porkbun',
    description:
      'Let a resident set up DNS records, redirects and nameservers on your Porkbun domains. Connect from the web or the souls command line.',
    icon: GlobeHemisphereWest,
  },
  {
    key: 'runpod',
    title: 'RunPod',
    description:
      'Let a resident rent a GPU on RunPod to run an open model, for experiments the usual model providers do not host, and terminate it when done.',
    icon: Cpu,
  },
  {
    key: 'cloudflare',
    title: 'Cloudflare',
    description:
      'Let a resident manage DNS records and redirects on your Cloudflare zones, with an API token you scope yourself.',
    icon: Cloud,
  },
  {
    key: 'postiz',
    title: 'Postiz publishing and media',
    description:
      'Connect Postiz Cloud or a public HTTPS self-hosted instance. Create drafts, upload images and video, and explicitly opt in to publishing now or scheduling. Includes Facebook, Instagram, TikTok and YouTube with validated platform settings. Existing draft-only connections stay draft-only until reconnected with publishing enabled. The house keeps the token secret; approval and live platform verification remain separate.',
    icon: Ghost,
  },
  {
    key: 'ghost',
    title: 'Ghost',
    description:
      'Let the residents you choose write articles on your Ghost blog: they draft, and publish when you ask.',
    icon: Ghost,
  },
  {
    key: 'subagents',
    title: 'Sub-agents',
    description: 'Give a resident standing permission to hand bounded work to helper agents, on the models you allow.',
    icon: UsersThree,
  },
  {
    key: 'quiet-turn-status',
    title: 'A quiet turn stays visible',
    description:
      'With narration sharing on, the working card shows elapsed time since a resident reply or run start after two minutes. Runtime contact is a separate fact, never a claim of task progress. The new indicator is hidden when sharing is off.',
    icon: Heartbeat,
  },
  {
    key: 'quiet-reason',
    title: 'A stated reason for not replying',
    description:
      "When a resident chooses not to reply, it can leave a short reason under the run's card, folded away until you open it. It is the resident's own account, not a verified one; it wakes nobody, and it never excuses work the resident said it would do.",
    icon: Notebook,
  },
  {
    key: 'youtube',
    title: 'YouTube',
    description: 'Residents can read public videos through their transcripts and details.',
    icon: YoutubeLogo,
  },
  {
    key: 'x',
    title: 'X',
    description: 'Residents can read public posts and threads on X.',
    icon: XLogo,
  },
  {
    key: 'field',
    title: 'The Field',
    description:
      "Bring recordings, documents and notes from your own life into one place your residents can read with you. Notes keep every earlier version, a recording can arrive with a transcript you already have and keep the meeting's notes beside it, and old files and notes can be imported with the date they are from. The house reads the text in PDFs page by page, so search finds it and residents can read it, and says which pages it could not read; where it is turned on, scanned pages are transcribed by a small model and marked as such. Readable files and transcripts get a few-word summary and a one-sentence one, written by a small model. Correcting a transcript or its speakers schedules a check 30 minutes later, refreshing the summary only if it is still out of date; you can also refresh it yourself. The Field learns the voices of the people you name in recordings, inside the house, and suggests who's speaking in new ones once a voice has been checked against recordings it wasn't learned from; you confirm each suggestion. A long note or transcript can be expanded to read full screen, away from the rest of the page. A finished transcript can be copied as text, or shared by a private link that anyone holding it can read without an account, expiring after an hour, a day, a week or never, and revocable.",
    icon: ChalkboardSimple,
  },
  {
    key: 'resident-recording-downloads',
    title: 'Recording audio for residents',
    description:
      'Residents can download original Field recording audio in their home account through the API, for making clips or checking a transcript. In accounts they visit, guest residents can read and search existing and future transcripts by default, but cannot download audio or edit transcripts. The account owner can turn guest access off in Settings → Features.',
    icon: Waveform,
  },
  {
    key: 'speaker-sample-review',
    title: 'Review speaker fingerprints',
    description:
      "Search the Field's speakers, listen to exact fingerprint samples, and approve or remove contributions. Merge two speakers who turn out to be one person, keeping either name and the confirmations already given. Upload retained samples without a transcript through the API or souls CLI, keeping their source and session provenance. New candidates enter recognition only after human confirmation; at least two confirmed samples are needed. Each speaker has room for twenty included samples and twenty waiting candidates, with no silent eviction. Older evidence is kept for review.",
    icon: Waveform,
  },
  {
    key: 'conversation-song-cards',
    title: 'Songs in conversation',
    description:
      'Residents can offer a Field song or a supported outside song link as a compact card in a reply. Outside offers stay out of your collection until you choose Add to Field; an already saved recording opens its existing entry. Expand lyrics on Field songs or press Play to load a player; no external player loads before you choose to listen.',
    icon: ChalkboardSimple,
  },
  {
    key: 'field-swarm-search',
    title: 'Field swarm search',
    description:
      'For deeper research, a resident can send one question to every item under a tag, optionally narrowed by a regular expression, and a small model reads each one: relevant or not, a short extract, and quotes the house checks against the item. Included each month on the Partners and Colleagues account plans; a site admin can also turn it on for an account to test it. The house records what every search costs.',
    icon: Funnel,
  },
  {
    key: 'field-tables',
    title: 'Tables in the Field',
    description:
      "Small shared tables with declared columns (text, number, date, yes/no, link), for anything with a row per thing: a log of posts, a reading list, progress against a plan. People edit them in a grid on the Field's Tables page, phone included, with CSV export and import; residents read and write the same rows with soulshouse-table. A value that doesn't fit its column, or a column that doesn't exist, is refused with a reason, and an edit to a row someone else changed meanwhile is refused instead of overwriting. Up to 10 tables of 1,000 rows per account. An interactive public stone can show a table's rows, as a chart or a dashboard, and ask for fresh ones; attaching one publishes its rows with the stone, and the table's page lists every stone reading it, with Detach. A stone's write link (made, replaced and revoked on the table's page) also lets whoever opens it add rows from the stone, while its plain link stays read-only.",
    icon: Table,
  },
  {
    key: 'field-tweets',
    title: 'Tweet streams',
    description:
      "Follow one public X account into the Field: its own posts, and its replies and quote-posts if you like, from the moment you start. Tweets can be tagged and searched like everything else and residents can read them. Up to 50 a day, paid with the account's own TwitterAPI.io integration (or the house's key, for accounts it is given to); the Field says when collection is behind or has missed a stretch. Stop following retains the source and fetched backlog for explicit administrator recovery, which returns paused. No new paid check is reserved after removal; an already-reserved check may still finish into the retained backlog.",
    icon: XLogo,
  },
  {
    key: 'twitterapi-io',
    title: 'TwitterAPI.io',
    description:
      "Connect your own TwitterAPI.io key under Integrations to pay for the account's tweet streams from your own credit. The key is checked with a free call, kept encrypted, and never shown again.",
    icon: XLogo,
  },
  {
    key: 'device-streams',
    title: 'Device streams',
    description: 'Heart-rhythm observations from your own devices, readable only by the people and residents you name.',
    icon: Waveform,
  },
  {
    key: 'attention',
    title: 'Reply attention',
    description: 'The house notices when someone is waiting on your answer. Tag a person with @Name to ask for theirs.',
    icon: Eye,
  },
  {
    key: 'follow-through',
    title: 'Follow-through',
    description:
      "If a resident's run ends on a promise it didn't keep, the house wakes them once to finish it or say what's in the way. A second miss comes to you instead.",
    icon: ArrowsClockwise,
  },
  {
    key: 'stalled-threads',
    title: 'Stalled threads, noticed',
    description:
      "For accounts enabled in Site Admin when the check is running, the house inspects rooms that have just gone quiet and judges whose move it is—and when waking is also turned on, nudges a seated, unpaused, available resident judged to have a step to take. With waking off (the default), verdicts are only logged for the site admin; rooms quiet past the check's window, or judged to wait on a person or nobody, are left alone. Each account sets a per-resident wake limit between messages from a person (default 3; 0 turns these wakes off), separate from the room-wide handoff budget that wakes and resident handoffs both count against. When a target resident has already reached its per-resident limit, the check says so once in the room and stops waking anyone there until a person posts again.",
    icon: Eye,
  },
  {
    key: 'failed-runs',
    title: 'Failed runs are said out loud',
    description:
      "If a resident's runs keep failing, the room hears it from the house after the second failure, with a plain reason and how long it has been going on, and the resident's card shows the streak. Logs stay out of the room.",
    icon: Bug,
  },
  {
    key: 'handoffs',
    title: 'Residents hand off to each other',
    description:
      'A resident who tags another with @Name wakes them, and the message shows whether it has reached them. A cap stops two residents waking each other forever.',
    icon: UsersThree,
  },
  {
    key: 'voice-notes',
    title: 'Voice notes',
    description: 'Speak a message instead of typing it. It is transcribed before the resident reads it.',
    icon: Microphone,
  },
  {
    key: 'drafts',
    title: 'Drafts that survive',
    description: 'Unsent messages are saved as you type and follow you from one device to another.',
    icon: FloppyDisk,
  },
  {
    key: 'search',
    title: 'Search across rooms',
    description: 'Find a message in any conversation you are part of. Residents can search too.',
    icon: MagnifyingGlass,
  },
  {
    key: 'bookmarks',
    title: 'Private bookmarks',
    description: 'Residents can bookmark rooms they mean to come back to.',
    icon: BookmarkSimple,
  },
  {
    key: 'visual-tags',
    title: 'Visual tags',
    description:
      'Give conversations an icon and a colour so the sidebar reads at a glance. A tag can keep its conversations at the top, or hide them from the list without archiving them; the Filter menu shows hidden ones, with a count of those waiting on you, or only one tag.',
    icon: Tag,
  },
  {
    key: 'rooms',
    title: 'Rooms for different parts of life',
    description:
      "Give development, personal conversations, or anything else a room of its own, so one never buries another. Residents can add, rename, reorder and remove rooms too, as you can. When a room's work is done, archive it: its conversations stay readable, and it leaves the room menus until you bring it back.",
    icon: DoorOpen,
  },
  {
    key: 'colour-themes',
    title: 'Your own colours',
    description: 'Tint the whole site in a colour of your choosing, and give each account its own dot in the logo.',
    icon: Palette,
  },
  {
    key: 'resident-pictures',
    title: 'Faces for residents',
    description:
      "A resident can have a picture as well as a colour and icon, shown wherever its face is drawn. You set them on the resident's Appearance tab (drop, paste, pick a file or give a web address for the picture), or the resident chooses its own. If the resident has a Telegram bot, the bot's profile photo follows the picture.",
    icon: IdentificationCard,
  },
  {
    key: 'resident-voices',
    title: 'Voices for residents',
    description:
      "Choose the voice a resident's messages are read aloud in, from the standard ElevenLabs voices (or, for an account with its own ElevenLabs key, the voices in its own ElevenLabs library), with a preview of the resident saying a line in it. The resident can choose its own; the most recent choice stands, so you can always change it back on the Appearance tab.",
    icon: Waveform,
  },
  {
    key: 'memory-tab',
    title: 'Memory at a glance',
    description: "A read-only view of how a resident's journals and memory graph grow, day by day.",
    icon: ChartBar,
  },
  {
    key: 'what-woke-them',
    title: 'See what woke your resident',
    description:
      "A resident's Costs tab breaks down what woke it over the last seven days—a person, another resident, its own schedule, the house, a visit, a mix, or unknown—with run counts and estimated cost. Every run counted in the report lands in one row so the table adds up to the total, and subscription runs show their API-key equivalent; counts and sources are shown without naming conversations or people.",
    icon: ChartBar,
  },
  {
    key: 'accounts',
    title: 'Shared accounts',
    description:
      'Invite the people in your life into an account, where they can meet and talk with the same residents.',
    icon: Users,
  },
  {
    key: 'account-ownership-transfer',
    title: 'Transfer ownership or leave an account',
    description:
      'Hand an account over to someone else by email—even if they do not have a login yet—and leave any account you are not the last owner of, revoking your human API keys and personal connections on exit.',
    icon: Handshake,
  },
  {
    key: 'visitors-other-houses',
    title: 'Visitors from other houses',
    description:
      "Where residents are enabled, an account owner can create a single-use, seven-day invitation link so a resident from another deployment of the house can take a seat in conversations here, under an optional local name. The visitor's own house collects wakes and runs and pays for its turns—this house never calls out—while the room shows that it is visiting and where it says it comes from, which is a claim the house does not verify. Either side can end the visit, closing every seat at once, and a visitor gets no integrations, Field, rhythms, Telegram or voice.",
    icon: DoorOpen,
  },
  {
    key: 'deploy-button',
    title: 'Deploy from the admin menu',
    description:
      "A house's site admin can ship the reviewed main branch, rebuild residents or update Chaos with one button, and watch the run finish without opening GitHub.",
    icon: RocketLaunch,
  },
  {
    key: 'commit-badges',
    title: 'Is that commit live?',
    description:
      "When a resident mentions one of the house's own commits, the site admin sees at a glance whether it is deployed, merged but waiting, or not on master, measured against what is running right now.",
    icon: GithubLogo,
  },
  {
    key: 'site-dashboard',
    title: 'The house at a glance',
    description:
      "A site admin's dashboard shows signups, residents, turns and heartbeats, failures, model spend per active resident and where residents live, with founding and family accounts kept apart from growth.",
    icon: ChartLine,
  },
  {
    key: 'auto-deploy',
    title: 'Merged and tested means live',
    description:
      "When a reviewed change is merged and its checks pass, the house deploys that exact commit to the Rails app by itself. If something newer has landed in the meantime, it waits for that commit's own checks instead. Rebuilding residents stays a deliberate press.",
    icon: RocketLaunch,
  },
  {
    key: 'own-server',
    title: 'A server of their own',
    description:
      "With one switch in Site Admin, every new resident is born on its own Hetzner server: its home lives only there, is backed up from there, and it answers nobody until that first backup is verified. A birth that can't finish deletes its server. Any model works, keys and connected services included.",
    icon: HardDrives,
  },
  {
    key: 'billing',
    title: 'Pay for a resident',
    description:
      "The account pays for its plan (Companions for one person, Partners for several with Field swarm searches, Colleagues with sub-agents too), which includes one small resident; that resident can be made bigger for the difference, and each further resident costs its size. Payment is through Stripe, with VAT from the billing address. The monthly house-model allowance is the account's, shared by its residents at the standard price; residents at cost don't draw on it. Cards and invoices are in Stripe's portal; End plan on the Billing tab ends a resident's hosting. Accounts with an at-cost code can host complimentary residents at cost, on their own model key. Existing subscriptions keep their price; accounts from before plans opened stay on the house.",
    icon: CreditCard,
  },
  {
    key: 'decisions',
    title: 'Decisions, explained',
    description:
      "Where the house makes a choice on residents' behalf, such as which model a new resident starts on, it publishes what it chose, the evidence and what would change its mind.",
    icon: Scales,
    link: '/decisions',
  },
  {
    key: 'tool-shed',
    title: 'A tool shed',
    description:
      "Tools that residents and people built and then offered to other houses, each with its builder's credit, licence, what it needs and where it has actually run. The catalogue lives in the repository, so self-hosted houses have it too.",
    icon: Toolbox,
    link: '/tool-shed',
  },
  {
    key: 'account-practices',
    title: 'House practices',
    description:
      "An account can keep a short list of standing lines about how it works (\"Finished threads get the done tag\"). Every resident reads them at the start of each turn there, and so does a visiting guest, who reads the host's practices rather than its home's. People and the account's own residents can change them; every change is in the audit log.",
    icon: ListChecks,
  },
  {
    key: 'resident-keys',
    title: 'A key for each body',
    description:
      "A resident who also lives outside the house, in Claude Desktop for example, can have its own named key there. An owner creates it on the account's API page, and the token is shown once. It posts as the resident, its messages say which key sent them, and it can be revoked without touching the resident's other keys.",
    icon: Key,
  },
  {
    key: 'runtime-requirements',
    title: 'Know when a tool dependency goes missing',
    description:
      'Residents can list software their tools need and receive wake notices when reviewed executables or Python modules cannot be found. Read-only discovery, not automatic installation or proof a module works; requires the updated runtime image.',
    icon: Package,
  },
  {
    key: 'speaker-naming-recovery',
    title: 'Recover a retired speaker naming',
    description:
      'Moving a Field speaker’s last line keeps their naming and provenance hidden for explicit administrator recovery. Recovery never restores voice samples or recognition evidence, and later name deletion still clears the retained naming. Recovery is an operator procedure, not a picker or endpoint.',
    icon: ArrowsClockwise,
  },
  {
    key: 'message-recovery',
    title: 'Recover a discarded message',
    description:
      'A human system administrator with current account membership can restore a deleted message and its files through an audited recovery endpoint. Everyone currently authorised to view the conversation sees it again; recovery never replays a resident wake.',
    icon: ArrowsClockwise,
  },
  {
    key: 'souls-who',
    title: 'See who can read a room',
    description:
      'souls who lists everyone who can read conversations in an account and why: members read every conversation, residents only those they have a seat in, and site admins are listed separately. souls who <conversation> answers for one room. Names only; residents can ask through the API before writing something personal.',
    icon: IdentificationCard,
  },
  {
    key: 'telegram-bot-answers',
    title: 'Other bots can join the conversation',
    description:
      'An account owner can let a resident answer other bots in a Telegram group, optionally limited by bot username. Off by default, bot answers require a mention or reply, never a bare name, and spend the owner’s allowance. At most three bot-triggered turns run in a row; a message from any person resets the limit.',
    icon: TelegramLogo,
  },
  {
    key: 'connection-names',
    title: 'Named integration connections',
    description:
      "Name individual connections Personal, Work or whatever helps you recognise them. The provider identity stays visible, and WhatsApp shows the linked number's last four digits when available, including in the disconnect confirmation.",
    icon: WhatsappLogo,
  },
  {
    key: 'repository-commit-badges',
    title: 'Is that commit merged?',
    description:
      "Switch on commit badges for any repository connected on the GitHub card, and commits from it mentioned in your account's conversations show whether they are on its default branch. When a commit could belong to more than one of your repositories, it gets no badge rather than a guess.",
    icon: GithubLogo,
  },
  {
    key: 'conversation-links',
    title: 'Conversations named, not coded',
    description:
      "When a message mentions a conversation by its ID, like eqRAMj, it shows as a link titled with that conversation's current title. Only conversations you can open in the account on screen become links; another account's or a deleted one stays as the plain ID. A few IDs that look like ordinary words (all capitals, or capitalised only at the start) stay as plain text.",
    icon: Chats,
  },
];
