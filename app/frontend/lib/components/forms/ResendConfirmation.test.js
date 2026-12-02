import { render, fireEvent } from '@testing-library/svelte';
import { get } from 'svelte/store';
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { useForm } from '@inertiajs/svelte';
import ResendConfirmation from './ResendConfirmation.svelte';

describe('ResendConfirmation', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('posts the provided email to /signup and starts cooldown on success', async () => {
    const { getByRole } = render(ResendConfirmation, {
      props: { email: 'visitor@example.com' },
    });

    const button = getByRole('button', { name: /resend confirmation email/i });
    expect(button).not.toBeDisabled();

    const formStore = useForm.mock.results.at(-1).value;
    const formValue = get(formStore);
    formValue.post.mockImplementation((_url, options) => {
      options?.onSuccess?.();
      return Promise.resolve();
    });

    await fireEvent.click(button);

    expect(get(formStore).email_address).toBe('visitor@example.com');
    expect(formValue.post).toHaveBeenCalledWith(
      '/signup',
      expect.objectContaining({ onSuccess: expect.any(Function) })
    );
    expect(button).toHaveTextContent(/resend in 60s/i);
    expect(button).toBeDisabled();
  });
});
