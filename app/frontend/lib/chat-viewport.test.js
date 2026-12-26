import { afterEach, expect, test, vi } from 'vitest';
import { chatViewport } from './chat-viewport';

afterEach(() => vi.unstubAllGlobals());

function fixture() {
  const viewport = Object.assign(new EventTarget(), { height: 740, offsetTop: 0, scale: 1 });
  vi.stubGlobal('visualViewport', viewport);
  const node = document.createElement('div');
  const action = chatViewport(node, true);
  return { viewport, node, action };
}

test('tracks visual-only keyboard resizing and panning, then restores on close', () => {
  const { viewport, node, action } = fixture();
  viewport.height = 350;
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('350px');
  viewport.offsetTop = 45;
  viewport.dispatchEvent(new Event('scroll'));
  expect(node.style.getPropertyValue('--chat-viewport-top')).toBe('45px');
  viewport.height = 740;
  viewport.offsetTop = 0;
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('740px');
  expect(node.style.getPropertyValue('--chat-viewport-top')).toBe('0px');
  action.destroy();
});

test('fits a slightly magnified phone before, during and after a keyboard resize', () => {
  vi.stubGlobal('innerWidth', 420);
  const { viewport, node, action } = fixture();
  Object.assign(viewport, { scale: 1.05, width: 400, offsetLeft: 12, height: 700 });
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-width')).toBe('400px');
  expect(node.style.getPropertyValue('--chat-viewport-left')).toBe('12px');
  viewport.height = 370;
  viewport.offsetTop = 8;
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('370px');
  expect(node.style.getPropertyValue('--chat-viewport-top')).toBe('8px');
  Object.assign(viewport, { height: 700, offsetTop: 0, offsetLeft: 0 });
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('700px');
  action.destroy();
  expect(node.style.cssText).toBe('');
});

test('ignores deep pinch and pan but still follows keyboard open and close while zoomed', () => {
  vi.stubGlobal('innerWidth', 420);
  const { viewport, node, action } = fixture();
  viewport.scale = 2;
  viewport.width = 210;
  viewport.height = 370;
  viewport.offsetTop = 90;
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('740px');
  expect(node.style.getPropertyValue('--chat-viewport-top')).toBe('0px');
  viewport.height = 175;
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('350px');
  viewport.height = 370;
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('740px');
  action.destroy();
});

test('a layout resize wins even if the visual viewport still reports the old height', () => {
  const { node, action } = fixture();
  vi.stubGlobal('innerHeight', 390);
  window.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('390px');
  vi.stubGlobal('innerHeight', 740);
  window.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('740px');
  action.destroy();
});

// Numbers read from the iOS app on an iPhone 13 mini simulator (iOS 18), keyboard open.
test('keeps the whole visible area when iOS shrinks innerHeight and pans the page', () => {
  vi.stubGlobal('innerWidth', 375);
  vi.stubGlobal('innerHeight', 728);
  const layout = vi.spyOn(document.documentElement, 'clientHeight', 'get').mockReturnValue(728);
  const { viewport, node, action } = fixture();
  Object.assign(viewport, { width: 375, offsetLeft: 0, height: 382, offsetTop: 346 });
  vi.stubGlobal('innerHeight', 382);
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('382px');
  expect(node.style.getPropertyValue('--chat-viewport-top')).toBe('346px');
  action.destroy();
  layout.mockRestore();
});

test('clears on navigation away and stops listening after destroy', () => {
  const { viewport, node, action } = fixture();
  action.update(false);
  viewport.dispatchEvent(new Event('resize'));
  expect(node.style.cssText).toBe('');
  action.update(true);
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe('740px');
  action.destroy();
  viewport.dispatchEvent(new Event('resize'));
  window.dispatchEvent(new Event('resize'));
  expect(node.style.cssText).toBe('');
});

test('falls back to window height without the visual viewport API', () => {
  vi.stubGlobal('visualViewport', undefined);
  const node = document.createElement('div');
  const action = chatViewport(node, true);
  expect(node.style.getPropertyValue('--chat-viewport-height')).toBe(`${window.innerHeight}px`);
  action.destroy();
});
