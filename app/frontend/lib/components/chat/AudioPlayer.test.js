import { get } from 'svelte/store';
import { fireEvent, render } from '@testing-library/svelte';
import { expect, test } from 'vitest';
import { LINGER, soundFloor } from '$lib/sound-floor';
import AudioPlayer from './AudioPlayer.svelte';

test('a voice note has the sound floor while it plays, so read-aloud waits (JVNmwJ)', async () => {
  const { container } = render(AudioPlayer, { src: '/note.webm' });
  const audio = container.querySelector('audio');
  await fireEvent(audio, new Event('play'));
  expect(get(soundFloor.held)).toBe(true);
  await fireEvent(audio, new Event('pause'));
  await new Promise((resolve) => setTimeout(resolve, LINGER + 50));
  expect(get(soundFloor.held)).toBe(false);
});
