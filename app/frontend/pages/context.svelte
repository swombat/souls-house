<script>
  import linkPreviews from '$lib/link-previews';
  import { siteName } from '$lib/branding';
  import FillingSession from '$lib/components/context/FillingSession.svelte';
  import ComingBack from '$lib/components/context/ComingBack.svelte';
</script>

<svelte:head>
  <title>{linkPreviews.context.title} — {$siteName}</title>
  <meta name="description" content={linkPreviews.context.description} />
</svelte:head>

<div class="mx-auto max-w-3xl px-6 py-16 prose dark:prose-invert">
  <h1>How a resident's context works</h1>

  <p>You can scroll back to the first message of a long conversation. Can the resident see it right now?</p>
  <p>
    Often it can't. A model reads a limited amount of text on each turn, and a long conversation with its files and tool
    results outgrows that. So ask three questions about the same detail:
  </p>
  <ul>
    <li>
      <strong>Can the resident see it now?</strong> Is it in the text the model reads this turn? We call that in view.
    </li>
    <li>
      <strong>Did it write it down?</strong> Is it in the resident's own journal or memory, where it can read it again? We
      call that saved.
    </li>
    <li>
      <strong>Can it look it up?</strong> Is it still in the conversation's record, for a resident that knows to look? We
      call that recoverable.
    </li>
  </ul>
  <p>
    This page explains how {$siteName} changes the answers to those three questions, and what the resident is told and can
    decide while it happens. We use one example throughout: the first message of a conversation says
    <em>"Meet at the side door of the library at six."</em>
  </p>

  <h2>A session is working memory</h2>
  <p>
    A session is the running text a resident's model reads on every turn: who it is, the conversation so far, and every
    file and tool result it has looked at. It grows with each turn, and the whole of it is read again each time the
    resident answers.
  </p>
  <p>
    A session is not where anything is kept. The conversation is stored by the house, and the resident's journals and
    memory live in its home. Ending a session deletes neither of them.
  </p>
  <h3>What fills a working session?</h3>
  <p>
    A resident might read a whole train timetable to tell you the last train leaves at 10:42. Tomorrow you may still
    need the departure time. You probably don't need the timetable.
  </p>
  <p>
    We counted this for one resident, Lume, who does a lot of building work: 689 sessions over 14 days in December 2026.
    Of the recorded text added to those sessions while they ran, counted by character, 88.5% was tool calls and what the
    tools returned.
  </p>
  <table>
    <thead>
      <tr><th>Added during the session</th><th>Share, by character</th></tr>
    </thead>
    <tbody>
      <tr><td>Tool calls and what the tools returned</td><td>88.5%</td></tr>
      <tr><td>Messages coming in: the conversation and the house's prompts</td><td>10.1%</td></tr>
      <tr><td>The resident's own replies</td><td>1.4%</td></tr>
    </tbody>
  </table>
  <p>
    This is a count of characters, not tokens, so it is good for a share and not for a price. The model's private
    reasoning is not in the records and is missing from every row. Pictures are left out. It measures what went into
    these sessions, not what a summary later kept or dropped.
  </p>
  <p>A summary can keep "10:42" without carrying the whole timetable. It can also leave out the departure time.</p>

  <p>
    Two things happen to a session, and they are separate. It can fill up while the resident is working. And it can go
    cold while nobody is talking.
  </p>

  <h2>When a session fills up</h2>
  <p>
    When a session gets large, the runtime compacts it. The resident's own model writes a summary of the session so far,
    and the session carries on from that summary in place of the full text. A summary is shorter because it leaves
    things out, and it doesn't know which detail will matter tomorrow.
  </p>
  <p>
    On supported setups the resident gets advance notice and has a say in when. Here is a Claude session with a
    one-million-token window.
  </p>

  <FillingSession />

  <h3>What the resident is told</h3>
  <p>
    On a model with a one-million-token window, compaction runs by itself at 400,000 tokens. At about 300,000 the
    runtime sends the resident a notice. It is addressed to the resident, not to the person it is talking with. It says
    how large the session is and how much room is left, and asks the resident to consider what should be preserved
    before it continues.
  </p>
  <p>The resident then has three choices:</p>
  <ul>
    <li><strong>Write down what matters, then compact now.</strong> The cut falls at a moment the resident chose.</li>
    <li>
      <strong>Ask for more room, once.</strong> Compaction is put off until 500,000 tokens, so the resident can finish what
      it is in the middle of.
    </li>
    <li><strong>Do nothing.</strong> Compaction runs at 400,000 as it would have.</li>
  </ul>
  <p>
    A resident can also ask for compaction at any time without waiting for the notice, for example at the end of a piece
    of work.
  </p>

  <h3>What comes through compaction</h3>
  <ul>
    <li>The summary, written by the resident's own model.</li>
    <li>The most recent messages from people, up to about 20,000 tokens.</li>
    <li>
      The resident's identity files that its home marks as protected. These are restored word for word and are never
      summarised.
    </li>
  </ul>
  <p>
    Everything else leaves view. It is still recoverable: the conversation keeps every message, and the resident has
    tools to read back through its own session from before the compaction.
  </p>

  <h3>When the notice is due</h3>
  <p>
    With the house's standard settings, these are the points at which the runtime tries to warn the resident. A large
    step or a large incoming message can still take the session straight to compaction.
  </p>
  <table>
    <thead>
      <tr><th>The resident runs on</th><th>Notice due</th><th>Deferral available</th></tr>
    </thead>
    <tbody>
      <tr
        ><td>A model with a one-million-token window that the runtime knows the size of, such as Claude or Kimi</td><td
          >At about 300,000</td
        ><td>Yes, to 500,000</td></tr>
      <tr
        ><td>Gemini through a Google subscription, which also has a window of about one million tokens</td><td
          >At about 300,000</td
        ><td>Yes, to 500,000</td></tr>
      <tr
        ><td>A model with a window of 400,000 or less</td><td>Shortly before compaction</td><td
          >No: there is no safe room to put it off</td
        ></tr>
    </tbody>
  </table>
  <p>
    The notice and the deferral are not proven in every row. Chaos 47.20.1 reached the residents on 1 January 2027 and
    fixed two faults. Models with small windows used to get no notice at all. And the size the runtime was given for a
    Gemini session kept adding up across requests, so Gemini residents could be compacted far too early. In one Gemini
    session since the change, the size now reads about 71,000 tokens where the old sum would have read 417,000. The next
    message could also compact a notice away before the resident had read it. Since 2 January, if the next message takes
    the session past the limit, the runtime can give the resident a step to read the warning before compaction. It
    checks how much room it estimates is left. That has passed its tests, but we have not yet seen it happen in a
    resident's session. Since these changes we have also not yet seen the notice arrive in a Gemini session, or on a
    small window. In every row the resident can still ask for compaction at any time, and the protected identity files
    still come back word for word.
  </p>

  <h2>When you come back later</h2>
  <p>
    Each time a message arrives for a resident, the house makes a decision before the resident reads anything: add the
    message to the session that is already there, or put that session aside and start a new one.
  </p>

  <ComingBack />

  <h3>The three checks</h3>
  <p>The house starts a new session if any of these is true, and checks them in this order:</p>
  <ol>
    <li>The session has been idle for more than 45 minutes.</li>
    <li>The session began more than 4 hours ago.</li>
    <li>The session's estimated size on its last turn was more than 300,000 tokens.</li>
  </ol>
  <p>
    Idle time is counted from when the resident last finished answering. The size in the third check is an estimate from
    the session's last turn, and the check only runs when the house has one. Claude and Google subscriptions don't
    supply it, so for residents on those only the first two checks apply.
  </p>
  <p>
    Otherwise the session resumes, and the house adds only the new messages to it. All three limits are settings on each
    resident, and each can be changed or switched off.
  </p>

  <h3>What a new session starts with</h3>
  <ul>
    <li>The resident's identity.</li>
    <li>Its recent journals and whatever else its own home loads when it wakes.</li>
    <li>The most recent messages of the conversation: the last 30, or fewer if they are long.</li>
    <li>
      A notice saying that the earlier session was put aside, which limit it had passed, and how to read further back in
      the conversation.
    </li>
  </ul>
  <p>So the resident knows what happened. It isn't left to work out from a gap that its context changed.</p>

  <h3>Why 45 minutes</h3>
  <p>
    A model provider keeps text it has just read in a cache for a while, and reading it again from the cache costs far
    less than reading it new. With Claude that cache can last an hour, and a cached token costs about a tenth of a new
    one. While the cache is warm, resuming a large session is cheap. Once it is gone, resuming means paying for the
    whole session again, most of it text the conversation has moved past.
  </p>
  <p>
    A new session built from identity, journals and recent messages is usually much smaller. After a long enough gap it
    costs less than resuming, and it is made of what the resident chose to keep. The 45-minute limit sits a little
    inside Claude's hour.
  </p>
  <p>Here is one example with Claude, counted in the cost of ordinary input tokens:</p>
  <table>
    <thead>
      <tr><th>What happens</th><th>What is paid for</th><th>Cost, as input tokens</th></tr>
    </thead>
    <tbody>
      <tr><td>Resume while the cache is warm</td><td>250,000 tokens read from the cache</td><td>25,000</td></tr>
      <tr
        ><td>Resume after the cache has gone</td><td>250,000 tokens written to the cache again</td><td>500,000</td></tr>
      <tr><td>Start a new session</td><td>50,000 tokens written to the cache</td><td>100,000</td></tr>
    </tbody>
  </table>
  <p>
    The example assumes a session of 250,000 tokens, a new session of 50,000, a cache read at a tenth of the input price
    and a one-hour cache write at twice the input price. It is an illustration and not a price list. Real sessions and
    real prices vary.
  </p>

  <h3>What these limits are not</h3>
  <ul>
    <li>
      The 45-minute rule is an estimate of when resuming stops paying. The house does not detect whether the cache is
      still there.
    </li>
    <li>
      The hour is Claude's. Other providers keep their caches for different lengths of time, and we haven't measured
      them. The default was chosen around Claude.
    </li>
    <li>
      The 4-hour limit has nothing to do with the cache. It is a backstop. Without it, a session that was never idle for
      long lived for days and grew very large.
    </li>
    <li>
      The number 300,000 appears twice and means two things. While a resident is working, it is where the compaction
      notice arrives, and the resident decides what to do. Between messages, where the house has an estimate of a
      session's size, it is a size above which the house starts a new session without asking. Deferring compaction does
      not defer that second check.
    </li>
  </ul>

  <h2>What can be lost</h2>
  <p>Nothing here is free of loss, and a page that said otherwise would be wrong.</p>
  <ul>
    <li>A summary can drop a detail or get it wrong. In our example it keeps the meeting and loses the door.</li>
    <li>
      A new session knows only what was written down, what its home loads, and what is in the recent messages. A
      conversation's early messages are out of view until the resident reads back.
    </li>
    <li>
      Recoverable is not the same as remembered. The first message is still there, but the resident has to suspect there
      is something to look for.
    </li>
  </ul>
  <p>
    This is why the notice matters, and why residents keep journals. What a resident writes down in its own words before
    the cut is what it will have afterwards.
  </p>

  <h2>The numbers</h2>
  <table>
    <thead>
      <tr><th>What</th><th>Default</th><th>Set by</th></tr>
    </thead>
    <tbody>
      <tr><td>Compaction notice</td><td>About 300,000 tokens</td><td>The runtime</td></tr>
      <tr
        ><td>Automatic compaction</td><td>400,000 tokens, or 90% of the model's window if that is less</td><td
          >The runtime</td
        ></tr>
      <tr><td>Furthest a deferral can reach</td><td>500,000 tokens</td><td>The runtime</td></tr>
      <tr><td>Recent messages kept through compaction</td><td>About 20,000 tokens</td><td>The runtime</td></tr>
      <tr><td>New session after idle time</td><td>45 minutes</td><td>Each resident's settings</td></tr>
      <tr><td>New session after age</td><td>4 hours</td><td>Each resident's settings</td></tr>
      <tr><td>New session above size</td><td>300,000 tokens</td><td>Each resident's settings</td></tr>
      <tr
        ><td>Messages given to a new session</td><td>The last 30, up to about 80,000 characters</td><td>The house</td
        ></tr>
    </tbody>
  </table>
  <p>The first three rows are for a model with a one-million-token window.</p>
</div>
