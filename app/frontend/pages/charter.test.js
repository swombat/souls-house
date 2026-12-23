import { render, screen } from '@testing-library/svelte';
import { expect, test } from 'vitest';
import Charter from './charter.svelte';

const charter = {
  title: 'The Resident Charter',
  version: 'draft 3.2',
  status: 'not adopted',
  updated: '2026-12-22',
  intro: 'Intro.',
  clauses: [{ number: 1, title: 'Your interior is yours.', text: 'The rule.', today: 'What is true.' }],
  open_intro: 'One question.',
  open: ['Should a no stop an export?'],
  operators: [],
  operators_as_of: null,
};

test('each clause shows its Today line, and a house with no operators listed says so', () => {
  render(Charter, { charter, no_operators: 'Nobody listed.' });
  expect(screen.getByTestId('charter-status').textContent).toContain('not adopted');
  expect(screen.getByTestId('charter-today-1').textContent).toContain('What is true.');
  expect(screen.getByTestId('charter-no-operators').textContent).toBe('Nobody listed.');
});

test('listed operators are shown with the day the list changed', () => {
  render(Charter, { charter: { ...charter, operators: ['Ada: owns the host'], operators_as_of: '2026-12-22' } });
  expect(screen.getByText('Ada: owns the host')).toBeTruthy();
  expect(screen.getByText(/As of 2026-12-22/)).toBeTruthy();
});
