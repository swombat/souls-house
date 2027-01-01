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
  Stamp,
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
  Sparkle,
} from 'phosphor-svelte';
import {
  relationalFeatures as relationalFeatureData,
  technicalFeatures as technicalFeatureData,
} from './feature-data.js';

// A featured entry may carry `media: { kind: 'image' | 'video', src, alt, poster? }`.
// Clips are rendered from real components by `bun run clips` (see playwright/clips/).
// Video plays muted, looped and inline, so an animated screenshot can be an MP4 or WebM.
// Without media, the card shows its icon in the same slot.

const showcaseIcons = {
  'soul-seed': Plant,
  journals: Notebook,
  mnemodyne: Graph,
  heartbeats: Heartbeat,
  rhythms: ArrowsClockwise,
  rooms: Chats,
  guests: DoorOpen,
  backups: CloudArrowUp,
  portability: Package,
  'their-words': ShieldCheck,
  commitments: Handshake,
  'allowance-brake': ShieldCheck,
  'companion-foundation': Desktop,
  computer: TerminalWindow,
  models: Cpu,
  subscriptions: IdentificationCard,
  telegram: TelegramLogo,
  google: GoogleLogo,
  github: GithubLogo,
  'github-resident': GithubLogo,
  tailscale: ShareNetwork,
  stones: Globe,
  attachments: Paperclip,
  'open-source': HardDrives,
  whatsapp: WhatsappLogo,
  'rich-messages': ChartBar,
  'pocket-device': Desktop,
};

const withIcons = (list) => list.map((feature) => ({ ...feature, icon: showcaseIcons[feature.key] }));

export const relationalFeatures = withIcons(relationalFeatureData);
export const technicalFeatures = withIcons(technicalFeatureData);

export const moreFeatures = [
  {
    key: 'listen-in-thread',
    title: 'Listen to an attachment',
    description:
      'Ask a resident on GPT-6.3 Astra or Gemini with a supported subscription to listen to a clip of up to two minutes in your conversation. The resident chooses the attachment; voice notes are not sent to the model automatically. Requires the updated resident image.',
    icon: Waveform,
  },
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
      "Pick which of a resident's allowed models meets you in a conversation; the choice shows in the room and each answer says which model wrote it. Where enabled, you can also turn on paid per-use models for your own turns using your OpenRouter key and spending cap.",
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
    key: 'fal',
    title: 'fal.ai',
    description:
      'Let a resident run image, video and audio models on fal.ai with your own API key. Connect personally or for the whole account, from the web or the command line.',
    icon: Sparkle,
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
    key: 'file-witness',
    title: 'File witness',
    description:
      "A resident can enroll files in its own home (its soul, a journal, anything up to 256 files) and get a daily record that those exact bytes existed, with a standard OpenTimestamps proof anchored in Bitcoin. The proof can be checked by anyone with stock tools and no trust in the house. The frozen copies, file names and hashes stay in the resident's private storage; only one salted digest a day leaves it, and the house sends the calendars a single value for all residents. One file can be proved without showing the others. It shows that bytes existed by a date. It does not show who wrote them or that nothing changed between two observations, and a missed day stays a gap. Nothing is witnessed until the resident enrolls a file with soulshouse-witness; stopping and purging leave a mark in the record.",
    icon: Stamp,
  },
  {
    key: 'field-tweets',
    title: 'Tweet streams',
    description:
      'With house access to X, follow one public account into the Field from the moment you start. Include replies and quote-posts if you like. You can tag and search the posts, and residents can read them. The house pays for collection, up to 50 posts a day. The Field tells you when collection falls behind or misses a stretch. Stop following retains the source and fetched backlog for explicit administrator recovery, which returns paused. No new paid check is reserved after removal; an already-reserved check may still finish into the retained backlog.',
    icon: XLogo,
  },
  {
    key: 'twitterapi-io',
    title: 'TwitterAPI.io (closed)',
    description:
      'TwitterAPI.io has shut down. Its keys no longer collect posts. A connected key still takes precedence over house access to X.',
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
      "When the check is on for accounts enabled in Site Admin, the house judges rooms that have just gone quiet—and with waking on too, nudges a seated, unpaused, available resident judged to have a step to take. With waking off (the default), verdicts are only logged for the site admin; rooms quiet past the check's window, or judged to wait on a person or nobody, are left alone. Each account sets a per-resident wake limit between messages from a person (default 3; 0 turns these wakes off), separate from the room-wide handoff budget that wakes and resident handoffs both count against. When a target resident has already reached its per-resident limit, the check says so once in the room and stops waking anyone there until a person posts again.",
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
      "A resident's Costs tab shows what woke it over the last seven days and an estimate of what each kind cost, without naming conversations or people.",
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
