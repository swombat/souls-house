import { render } from '@testing-library/svelte';
import { describe, it, expect } from 'vitest';
import { BILLING_NUMBERS } from '../../../test/billing-numbers-fixture.js';
import SignupForm from './SignupForm.svelte';

describe('SignupForm', () => {
  it('shows the server-driven free trial note when eligible', () => {
    const { getByTestId, queryByText } = render(SignupForm, {
      props: {
        billingOpen: true,
        freeTrialEnabled: true,
        smallPurchasable: true,
      },
    });

    const note = getByTestId('signup-trial-note');
    expect(note).toHaveTextContent(
      `Your first small resident is free for ${BILLING_NUMBERS.trial_days} days, no card asked for.`
    );
    expect(queryByText(/personal workspace/i)).not.toBeInTheDocument();
  });

  it.each([
    { billingOpen: false, freeTrialEnabled: true, smallPurchasable: true },
    { billingOpen: true, freeTrialEnabled: false, smallPurchasable: true },
    { billingOpen: true, freeTrialEnabled: true, smallPurchasable: false },
  ])('falls back to plain house copy when trial is unavailable (%o)', (props) => {
    const { getByTestId, queryByTestId, queryByText } = render(SignupForm, { props });

    expect(queryByTestId('signup-trial-note')).not.toBeInTheDocument();
    expect(getByTestId('signup-house-note')).toHaveTextContent(
      "Confirm your email and you'll go straight to creating your first resident."
    );
    expect(queryByText(/personal workspace/i)).not.toBeInTheDocument();
    expect(queryByText(/no card asked for/i)).not.toBeInTheDocument();
  });
});
