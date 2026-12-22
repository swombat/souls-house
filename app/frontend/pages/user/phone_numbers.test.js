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
