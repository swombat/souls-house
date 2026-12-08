import { render, screen } from '@testing-library/svelte';
import { describe, it, expect } from 'vitest';
import StuckTurnsBanner from './StuckTurnsBanner.svelte';

describe('StuckTurnsBanner', () => {
  it('names each stuck resident and links to Resident Concurrency', () => {
    render(StuckTurnsBanner, {
      stuck: {
        count: 1,
        path: '/admin/resident_turns',
        turns: [{ id: 1, resident: 'Chris', since: '2026-12-05T10:00:00Z', admitted_at: null, diagnostic: null }],
      },
    });
    const banner = screen.getByTestId('stuck-turns-banner');
    expect(banner).toHaveAttribute('role', 'alert');
    expect(banner.textContent).toContain('1 resident turn is stuck');
    expect(banner.textContent).toContain('Chris (since');
    expect(screen.getByRole('link', { name: 'Resident Concurrency' })).toHaveAttribute('href', '/admin/resident_turns');
  });

  it('shows nothing when no turn is stuck', () => {
    render(StuckTurnsBanner, { stuck: null });
    expect(screen.queryByTestId('stuck-turns-banner')).toBeNull();
  });
});
