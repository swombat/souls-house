import { fireEvent, render, screen, waitFor } from '@testing-library/svelte';
import { expect, test, vi } from 'vitest';

vi.mock('$lib/phoneBridge.js', () => ({
  sharePhoneLocationOnce: vi.fn(),
  startPhoneLiveLocation: vi.fn(),
  stopPhoneLiveLocation: vi.fn(),
}));

import { stopPhoneLiveLocation } from '$lib/phoneBridge.js';
import PhoneLocationControls from './PhoneLocationControls.svelte';

test('captures share_id once on Stop so a refresh mid-await cannot retarget a newer share', async () => {
  let resolveStop;
  stopPhoneLiveLocation.mockImplementationOnce(
    () =>
      new Promise((resolve) => {
        resolveStop = resolve;
      })
  );

  const onsend = vi.fn();
  const baseProps = {
    share: {
      active: true,
      mode: 'live',
      share_id: 'share-old',
      expires_at: '2026-11-30T14:00:00Z',
      captured_at: '2026-11-30T13:00:00Z',
    },
    grantedNames: 'Reed',
    hasGranted: true,
    thisPhone: true,
    ownedByYou: true,
    manages: true,
    busy: false,
    onsend,
  };

  const { rerender } = render(PhoneLocationControls, baseProps);

  await fireEvent.click(screen.getByTestId('phone-location-stop'));
  expect(stopPhoneLiveLocation).toHaveBeenCalledWith('share-old');

  await rerender({
    ...baseProps,
    share: { ...baseProps.share, share_id: 'share-new' },
  });

  resolveStop({ stopped: true, serverCleared: true });

  await waitFor(() => {
    expect(onsend).toHaveBeenCalledWith({
      control: 'phone_location',
      location_action: 'stop',
      share_id: 'share-old',
    });
  });
  expect(screen.queryByTestId('phone-location-stop-pending')).toBeNull();
});

test('surfaces a distinct status when local tracking stopped offline but server clear is unconfirmed', async () => {
  stopPhoneLiveLocation.mockResolvedValueOnce({ stopped: true, serverCleared: false });

  const onsend = vi.fn();
  const baseProps = {
    share: {
      active: true,
      mode: 'live',
      share_id: 'share-offline',
      expires_at: '2026-11-30T17:00:00Z',
      captured_at: '2026-11-30T13:00:00Z',
    },
    grantedNames: 'Reed',
    hasGranted: true,
    thisPhone: true,
    ownedByYou: true,
    manages: true,
    busy: false,
    onsend,
  };

  const { rerender } = render(PhoneLocationControls, baseProps);

  await fireEvent.click(screen.getByTestId('phone-location-stop'));

  const pending = await screen.findByTestId('phone-location-stop-pending');
  expect(pending.textContent).toMatch(/Stopped tracking on this phone/i);
  expect(pending.textContent).toMatch(/couldn't be reached/i);

  await rerender({ ...baseProps, share: null });
  await waitFor(() => {
    expect(screen.queryByTestId('phone-location-stop-pending')).toBeNull();
  });
});
