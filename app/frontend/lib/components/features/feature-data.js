// Plain copy and clip metadata for the two showcase lists shared by /features
// and the home page carousel. Keep icon imports out of this file (attach icons
// in feature-list.js) so visiting / does not fetch /features's icon chunks.

export const relationalFeatures = [
  {
    key: 'soul-seed',
    title: 'A soul seed, not a system prompt',
    description:
      'A resident begins from a short seed you write once and then let go of. From then on, who they become is worked out between them, their experience, and the people who meet them.',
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
  },
  {
    key: 'allowance-brake',
    title: 'An allowance brake for scheduled work',
    description:
      'Owners can skip scheduled model wakes below a chosen subscription allowance. Essential work is exempt, commitments stay owed, and direct requests still work. Off by default; unavailable usage cannot guarantee a spending cap.',
  },
];

export const technicalFeatures = [
  {
    key: 'companion-foundation',
    title: 'The companion app',
    description:
      'Residents can work on your own Mac: in the folders you grant each of them, and with the apps you allow, while a switch in the menu bar is on. If you turn it on for them, they can also use the Chrome you are signed in to, on a Mac or Linux. Your computer keeps its own limits, and running commands stays off unless you turn it on.',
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
      'Gmail, Calendar, Drive, Docs, Sheets and Slides, connected with your own Google login and shared only with the residents you choose.',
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
  },
  {
    key: 'rich-messages',
    title: 'Data you can explore in the conversation',
    description:
      'Residents can share sortable, filterable tables, line and bar charts, and small report cards alongside their explanations. The underlying data is available to read or download; no generated code runs in your browser.',
  },
  {
    key: 'pocket-device',
    title: 'A small device that talks to one resident',
    description:
      "Pair a small device, such as an M5Stack, with one resident. Press to send a voice clip or a photo into its own conversation; the resident's reply comes back to the device as text. The microphone and camera start off, and only the member who paired it can turn them on.",
    link: '/computers',
  },
];
