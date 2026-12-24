import { fireEvent, render, screen } from '@testing-library/svelte';
import { router } from '@inertiajs/svelte';
import PhoneNumbers from './phone_numbers.svelte';

const verified = { id: 'aaa', number: '+34600111222', label: 'Mobile', status: 'verified', code: null, failure: null };
const call = {
  id: 'ccc',
  from: '+34600111222',
  to: '+34600333444',
  status: 'completed',
  duration: 12,
  sip_response_code: '200',
  error_code: null,
  error_message: null,
  displayed: null,
  open: false,
  saw_ringing: true,
  ended_after: 14,
  created_at: '2026-12-22T16:00:00Z',
};

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

test('a number being rung shows its code and the page keeps asking until it settles', async () => {
  vi.useFakeTimers();
  const reload = vi.spyOn(router, 'reload').mockImplementation(() => {});
  const { rerender } = render(PhoneNumbers, {
    available: true,
    numbers: [{ ...verified, status: 'pending', code: '123456' }],
  });

  expect(screen.getByTestId('validation-code')).toHaveTextContent('123456');
  expect(screen.queryByText('Make a test call')).toBeNull();
  await vi.advanceTimersByTimeAsync(3100);
  expect(reload).toHaveBeenCalledTimes(1);

  await rerender({ available: true, numbers: [verified] });
  await vi.advanceTimersByTimeAsync(9000);
  expect(reload).toHaveBeenCalledTimes(1);
  expect(screen.getByText('Make a test call')).toBeInTheDocument();
});

test('the page stops asking once calling is switched off', async () => {
  vi.useFakeTimers();
  const reload = vi.spyOn(router, 'reload').mockImplementation(() => {});
  const numbers = [{ ...verified, status: 'pending', code: '123456' }];
  const { rerender } = render(PhoneNumbers, { available: true, numbers, calls: [{ ...call, open: true }] });
  await vi.advanceTimersByTimeAsync(3100);
  expect(reload.mock.calls[0][0].only).toContain('available');

  await rerender({ available: false, numbers, calls: [{ ...call, open: true }] });
  await vi.advanceTimersByTimeAsync(9000);
  expect(reload).toHaveBeenCalledTimes(1);
});

test('a test call sends the id of the number to show, not the number', async () => {
  const post = vi.spyOn(router, 'post').mockImplementation(() => {});
  render(PhoneNumbers, { available: true, numbers: [verified] });

  await fireEvent.input(screen.getByLabelText('Ring this number'), { target: { value: '+34600333444' } });
  await fireEvent.click(screen.getByRole('button', { name: 'Call now' }));

  expect(post.mock.calls[0].slice(0, 2)).toEqual(['/user/phone_calls', { phone_number_id: 'aaa', to: '+34600333444' }]);
});

test('an answered call reports what Twilio said and asks what the phone showed', async () => {
  const patch = vi.spyOn(router, 'patch').mockImplementation(() => {});
  render(PhoneNumbers, { available: true, numbers: [verified], calls: [call] });

  expect(screen.getByTestId('test-call')).toHaveTextContent('Answered · 12 seconds · network code 200');
  await fireEvent.click(screen.getByRole('button', { name: 'Another number' }));
  expect(patch.mock.calls[0].slice(0, 2)).toEqual(['/user/phone_calls/ccc', { displayed: 'other' }]);
});

test('with calling off, numbers can only be removed or renamed', () => {
  render(PhoneNumbers, { available: false, numbers: [verified] });

  expect(screen.getByTestId('calling-unavailable')).toBeInTheDocument();
  expect(screen.queryByText('Add a number')).toBeNull();
  expect(screen.queryByText('Make a test call')).toBeNull();
  expect(screen.getByRole('button', { name: 'Remove' })).toBeInTheDocument();
});

test("a busy signal straight away says what was seen and lets the person say the phone didn't ring", async () => {
  const patch = vi.spyOn(router, 'patch').mockImplementation(() => {});
  const refused = {
    ...call,
    status: 'busy',
    duration: 0,
    sip_response_code: '486',
    saw_ringing: false,
    ended_after: 1,
  };
  render(PhoneNumbers, { available: true, numbers: [verified], calls: [refused] });

  const row = screen.getByTestId('test-call');
  expect(row).toHaveTextContent('We got a busy signal straight away, before we saw any sign of ringing');
  expect(row).not.toHaveTextContent('Busy signal ·');
  expect(screen.getByTestId('busy-note')).toHaveTextContent('Spanish operators are required to block');
  await fireEvent.click(screen.getByRole('button', { name: "It didn't ring" }));
  expect(patch.mock.calls[0].slice(0, 2)).toEqual(['/user/phone_calls/ccc', { displayed: 'silent' }]);
});

test.each([
  ['after a while', { saw_ringing: false, ended_after: 14 }],
  ['that had rung, however quickly it came', { saw_ringing: true, ended_after: 2 }],
  ['with no end time from Twilio', { saw_ringing: false, ended_after: null }],
])('a busy signal %s, between other countries, claims neither haste nor Spain', (_case, seen) => {
  const engaged = { ...call, from: '+447700900123', status: 'busy', duration: 0, sip_response_code: '486', ...seen };
  render(PhoneNumbers, { available: true, numbers: [verified], calls: [engaged] });

  expect(screen.getByTestId('test-call')).toHaveTextContent('Busy signal · 0 seconds · network code 486');
  expect(screen.getByTestId('busy-note')).not.toHaveTextContent('Spanish');
  expect(screen.getByTestId('test-call')).not.toHaveTextContent('straight away');
});

test('a Spanish number shown to a Spanish phone is warned about before the call, and only then', async () => {
  const british = { ...verified, id: 'bbb', number: '+447700900123', label: 'UK' };
  render(PhoneNumbers, { available: true, numbers: [verified, british] });
  const to = screen.getByLabelText('Ring this number');

  await fireEvent.input(to, { target: { value: '+44 7700 900456' } });
  expect(screen.queryByTestId('spain-note')).toBeNull();
  await fireEvent.input(to, { target: { value: '0034 600 333 444' } });
  expect(screen.getByTestId('spain-note')).toHaveTextContent('will probably not ring');
  await fireEvent.change(screen.getByLabelText('Show this number'), { target: { value: 'bbb' } });
  expect(screen.queryByTestId('spain-note')).toBeNull();
});
