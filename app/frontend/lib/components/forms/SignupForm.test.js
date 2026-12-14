import { render } from '@testing-library/svelte';
import { describe, it, expect } from 'vitest';
import { BILLING_NUMBERS } from '../../../test/billing-numbers-fixture.js';
import SignupForm from './SignupForm.svelte';
import { enterPhoneApp, leavePhoneApp } from '../../../test/phone-app.js';

describe('SignupForm', () => {
  it('shows the server-driven free trial note when offered', () => {
    const { getByTestId, queryByText } = render(SignupForm, {
      props: {
        freeTrialOffered: true,
      },
    });

    const note = getByTestId('signup-trial-note');
    expect(note).toHaveTextContent(
      `Your first small resident is free for ${BILLING_NUMBERS.trial_days} days, no card asked for. Confirm your email and set a password to finish opening your account.`
    );
    expect(queryByText(/personal workspace/i)).not.toBeInTheDocument();
  });

  it('falls back to plain house copy when trial is not offered', () => {
    const { getByTestId, queryByTestId, queryByText } = render(SignupForm, {
      props: { freeTrialOffered: false },
    });

    expect(queryByTestId('signup-trial-note')).not.toBeInTheDocument();
    expect(getByTestId('signup-house-note')).toHaveTextContent(
      'Confirm your email and set a password to finish opening your account.'
    );
    expect(queryByText(/personal workspace/i)).not.toBeInTheDocument();
    expect(queryByText(/no card asked for/i)).not.toBeInTheDocument();
  });

  it('says nothing of the free days inside the phone app, where they are not started', () => {
    enterPhoneApp();
    try {
      const { getByTestId, queryByTestId } = render(SignupForm, { props: { freeTrialOffered: true } });
      expect(queryByTestId('signup-trial-note')).not.toBeInTheDocument();
      expect(getByTestId('signup-house-note')).toHaveTextContent(
        'Confirm your email and set a password to finish opening your account.'
      );
    } finally {
      leavePhoneApp();
    }
  });
});
