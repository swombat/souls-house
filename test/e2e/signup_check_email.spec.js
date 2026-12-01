import { expect, test } from '@playwright/test';

test('signup redirects to /check-email without email in URL and allows resending confirmation', async ({
  page,
  request,
}) => {
  const runId = `signup-resend-${Date.now()}`;
  const email = `e2e-${runId}-visitor@example.com`;

  try {
    await page.goto('/signup');
    await page.getByLabel('Email').fill(email);
    await page.getByRole('button', { name: 'Create Account' }).click();

    await expect(page).toHaveURL(/\/check-email$/);
    const checkEmailUrl = new URL(page.url());
    expect(checkEmailUrl.pathname).toBe('/check-email');
    expect(checkEmailUrl.search).toBe('');
    expect(page.url()).not.toContain(email);

    await expect(page.getByText(email)).toBeVisible();
    const resendButton = page.getByRole('button', { name: 'Resend confirmation email' });
    await expect(resendButton).toBeVisible();
    await expect(resendButton).toBeEnabled();

    const resendRequestPromise = page.waitForRequest(
      (req) => new URL(req.url()).pathname === '/signup' && req.method() === 'POST'
    );
    const resendResponsePromise = page.waitForResponse(
      (res) => new URL(res.url()).pathname === '/check-email' && res.request().method() === 'GET'
    );

    await resendButton.click();

    const resendRequest = await resendRequestPromise;
    expect(resendRequest.postDataJSON()).toEqual({ email_address: email });
    const resendResponse = await resendResponsePromise;
    expect(resendResponse.ok()).toBe(true);

    await expect(page).toHaveURL(/\/check-email$/);
    expect(new URL(page.url()).search).toBe('');
    await expect(page.getByText('Confirmation email resent. Please check your inbox.').first()).toBeVisible();
    await expect(page.getByRole('button', { name: /Resend in \d+s/ })).toBeDisabled();
  } finally {
    await request.post('/test/e2e/cleanup', { data: { run_id: runId } });
  }
});
