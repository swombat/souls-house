import { expect, test } from 'vitest';
import { isInAppPath, parseSystemNotice } from './system-notice.js';

test('isInAppPath accepts only clean single-slash relative app routes', () => {
  expect(isInAppPath('/accounts/abc/chats/xyz')).toBe(true);
  expect(isInAppPath('/accounts/abc/agents/xyz/edit?tab=interactions')).toBe(true);
  expect(isInAppPath('/')).toBe(true);

  expect(isInAppPath('https://evil.example/')).toBe(false);
  expect(isInAppPath('//evil.example/')).toBe(false);
  expect(isInAppPath('/\\evil.example/')).toBe(false);
  expect(isInAppPath('javascript:alert(1)')).toBe(false);
  expect(isInAppPath('/accounts/abc def')).toBe(false);
  expect(isInAppPath(null)).toBe(false);
});

test('parseSystemNotice splits commitment due notices into strong label, provenance line, and in-app link', () => {
  const content =
    '**Commitment due:** Rebuild residents and post the receipt\n\n' +
    'Lume · due 11:00, posted 11:00 · made 27 Dec 10:00 in [Deploy [prod] thread](/accounts/abc/chats/xyz) (message JpypEV)';

  expect(parseSystemNotice(content)).toEqual([
    [
      { type: 'strong', text: 'Commitment due:' },
      { type: 'text', text: ' Rebuild residents and post the receipt' },
    ],
    [
      { type: 'text', text: 'Lume · due 11:00, posted 11:00 · made 27 Dec 10:00 in ' },
      { type: 'link', label: 'Deploy [prod] thread', href: '/accounts/abc/chats/xyz' },
      { type: 'text', text: ' (message JpypEV)' },
    ],
  ]);
});

test('parseSystemNotice renders inline code spans and leaves arithmetic asterisks and external links as plain text', () => {
  const watch = 'swombat/souls-house · No completion was seen for `4e91e6c` (CI) in 24 h; the watch has expired.';
  expect(parseSystemNotice(watch)).toEqual([
    [
      { type: 'text', text: 'swombat/souls-house · No completion was seen for ' },
      { type: 'code', text: '4e91e6c' },
      { type: 'text', text: ' (CI) in 24 h; the watch has expired.' },
    ],
  ]);

  const untrusted =
    '2 ** 3 ** 4 and [Out](https://evil.example/) and [Rel](//evil.example/) and <script>alert(1)</script>';
  expect(parseSystemNotice(untrusted)).toEqual([[{ type: 'text', text: untrusted }]]);
});

test('parseSystemNotice leaves empty or whitespace-only link labels as plain text', () => {
  expect(parseSystemNotice('[](/)')).toEqual([[{ type: 'text', text: '[](/)' }]]);
  expect(parseSystemNotice('[  ](/)')).toEqual([[{ type: 'text', text: '[  ](/)' }]]);
  expect(parseSystemNotice('[\t \u00a0](/)')).toEqual([[{ type: 'text', text: '[\t \u00a0](/)' }]]);
  expect(parseSystemNotice('[  ](/foo_**bar**_baz)')).toEqual([[{ type: 'text', text: '[  ](/foo_**bar**_baz)' }]]);

  expect(parseSystemNotice('See [](/) and [  ](/) before [Deploy](/accounts/abc/chats/xyz).')).toEqual([
    [
      { type: 'text', text: 'See [](/) and [  ](/) before ' },
      { type: 'link', label: 'Deploy', href: '/accounts/abc/chats/xyz' },
      { type: 'text', text: '.' },
    ],
  ]);
});
