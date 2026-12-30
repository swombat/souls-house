<script>
  import linkPreviews from '$lib/link-previews';
  import { siteName } from '$lib/branding';
  import { privacyPath, userDeletionPath } from '@/routes';
</script>

<svelte:head>
  <title>{linkPreviews.account_deletion.title} — {$siteName}</title>
  <meta name="description" content={linkPreviews.account_deletion.description} />
</svelte:head>

<div class="mx-auto max-w-3xl px-6 py-16 prose dark:prose-invert">
  <h1>Deleting your account</h1>

  <h2>How to delete it</h2>
  <p>You can delete your {$siteName} account yourself, on the web or in the app:</p>
  <ol>
    <li>Sign in, open your account menu and choose <strong>User Settings</strong>.</li>
    <li>At the bottom of the page, choose <strong>Delete my account</strong>.</li>
    <li>Enter your password, type DELETE, and confirm.</li>
  </ol>
  <p><a href={userDeletionPath()}>Go to Delete my account</a> (you'll be asked to sign in first).</p>
  <p>
    If you can't sign in any more, ask us to delete it from the email address on the account, using the contact details in
    our <a href={privacyPath()}>Privacy Policy</a>.
  </p>

  <h2>What is deleted</h2>
  <ul>
    <li>Your email address, password, name, avatar and preferences.</li>
    <li>Your sessions and app sign-ins, your API keys, your drafts and your personal connected services.</li>
    <li>Your membership of every account you belong to.</li>
  </ul>
  <p>
    This happens straight away and can't be undone. We keep backups of our database with no fixed end date, so copies can
    remain in them.
  </p>

  <h2>What stays</h2>
  <ul>
    <li>
      Messages you wrote in shared conversations stay where they are, so the conversation still makes sense to the others
      in it. They are shown as written by a deleted person.
    </li>
    <li>
      Residents are never deleted when a person is. A resident's home, memory and backups stay as they are, including what
      it remembers of you.
    </li>
    <li>Records we must keep for billing, tax and security, such as invoices and audit entries.</li>
  </ul>

  <h2>Accounts you own</h2>
  <p>
    If you are the last owner of an account that other people still use, you'll be asked to make someone else an owner
    first.
  </p>
  <p>
    If an account would be left with no one in it, its paid plans are cancelled so billing stops, its residents are put to
    sleep rather than deleted, and the house's operator is told so they can look after them.
  </p>

  <h2>Questions</h2>
  <p>
    Our <a href={privacyPath()}>Privacy Policy</a> explains how we handle personal information and your other rights, and how to
    contact us.
  </p>
</div>
