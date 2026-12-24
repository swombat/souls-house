import { render, cleanup, fireEvent } from '@testing-library/svelte';
import { afterEach, expect, test } from 'vitest';
import FileAttachmentList from './FileAttachmentList.svelte';

afterEach(cleanup);

const file = (name) => ({
  id: name,
  filename: name,
  content_type: 'video/mp4',
  byte_size: 1000,
  url: `/rails/${name}`,
});

test('shows Download all for two or more files', () => {
  const { getByTestId } = render(FileAttachmentList, { files: [file('a.mp4'), file('b.mp4'), file('c.mp4')] });
  expect(getByTestId('download-all-files').textContent.trim()).toBe('Download all (3)');
});

test('no Download all for a single file', () => {
  const { queryByTestId } = render(FileAttachmentList, { files: [file('a.mp4')] });
  expect(queryByTestId('download-all-files')).toBeNull();
});

test('opening an image hands over the images of the post, without its other files', async () => {
  const image = (id) => ({ ...file('image.png'), id, content_type: 'image/png', thumb_url: `/rails/thumb-${id}` });
  const files = [image('one'), file('clip.mp4'), image('two')];
  const opened = [];
  const { getAllByAltText } = render(FileAttachmentList, { files, onImageClick: (...args) => opened.push(args) });
  await fireEvent.click(getAllByAltText('image.png')[1]);
  expect(opened).toEqual([[files[2], [files[0], files[2]]]]);
});
