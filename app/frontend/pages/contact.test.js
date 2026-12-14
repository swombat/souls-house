import { fireEvent, render, screen } from '@testing-library/svelte';
import { useForm } from '@inertiajs/svelte';
import { writable } from 'svelte/store';
import Contact from './contact.svelte';

function formMock(initial) {
  const post = vi.fn();
  const form = {
    ...initial,
    errors: {},
    processing: false,
    post,
    transform: vi.fn(function (callback) {
      form.transformed = callback;
      return form;
    }),
  };
  return form;
}

test('sends name, email and message under contact, with the honeypot beside them', async () => {
  let form;
  useForm.mockImplementationOnce((initial) => writable((form = formMock(initial))));
  render(Contact, { available: true });

  expect(screen.getByLabelText('Your name')).toBeRequired();
  expect(screen.getByLabelText('Your email')).toHaveAttribute('type', 'email');
  expect(screen.getByLabelText('Message')).toBeRequired();
  const honeypot = document.getElementById('contact-website');
  expect(honeypot).toHaveAttribute('tabindex', '-1');
  expect(honeypot.closest('[aria-hidden="true"]')).not.toBeNull();

  await fireEvent.submit(screen.getByRole('button', { name: 'Send message' }).closest('form'));
  expect(form.post).toHaveBeenCalledWith('/contact');
  expect(form.transformed({ name: 'Ada', email: 'ada@example.com', message: 'Hi', website: '' })).toEqual({
    contact: { name: 'Ada', email: 'ada@example.com', message: 'Hi' },
    website: '',
  });
});

test('says so when the house has no contact address', () => {
  render(Contact, { available: false });
  expect(screen.getByText("The contact form isn't set up on this house yet.")).toBeVisible();
  expect(screen.queryByRole('button', { name: 'Send message' })).toBeNull();
});
