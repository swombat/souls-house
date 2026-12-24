import { afterEach, expect, test } from 'vitest';
import { clampTranslation, imageZoom, zoomAbout, MAX_SCALE } from './image-zoom';

let cleanup = [];
afterEach(() => {
  cleanup.forEach((fn) => fn());
  cleanup = [];
  document.body.innerHTML = '';
});

// A 200x100 frame centred at (100, 50) holding a 200x100 image.
function fixture(key = 'a.png', onswipe = undefined) {
  const node = document.createElement('div');
  node.getBoundingClientRect = () => ({ left: 0, top: 0, width: 200, height: 100 });
  const img = document.createElement('img');
  img.dataset.zoomTarget = '';
  Object.defineProperty(img, 'offsetWidth', { value: 200 });
  Object.defineProperty(img, 'offsetHeight', { value: 100 });
  node.appendChild(img);
  document.body.appendChild(node);
  const action = imageZoom(node, { key, onswipe });
  cleanup.push(() => action.destroy());
  return { node, img, action };
}

let clock = 1000;
function pointer(node, type, id, x, y, { advance = 10, pointerType = 'touch' } = {}) {
  clock += advance;
  const event = new MouseEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0 });
  Object.defineProperty(event, 'pointerId', { value: id });
  Object.defineProperty(event, 'pointerType', { value: pointerType });
  Object.defineProperty(event, 'timeStamp', { value: clock });
  node.dispatchEvent(event);
  return event;
}

const scaleOf = (img) => Number(img.style.transform.match(/scale\(([\d.]+)\)/)?.[1] ?? 1);

test('zoomAbout keeps the focal point still and clamps the scale', () => {
  const next = zoomAbout({ scale: 1, x: 0, y: 0 }, 2, { x: 50, y: 20 });
  expect(next).toEqual({ scale: 2, x: -50, y: -20 });
  expect(zoomAbout({ scale: 1, x: 0, y: 0 }, 99, { x: 0, y: 0 }).scale).toBe(MAX_SCALE);
});

test('clampTranslation stops the image leaving its own footprint', () => {
  expect(clampTranslation({ scale: 2, x: 500, y: -500 }, 200, 100)).toEqual({ scale: 2, x: 100, y: -50 });
  expect(clampTranslation({ scale: 1, x: 30, y: 30 }, 200, 100)).toEqual({ scale: 1, x: 0, y: 0 });
});

test('takes the touch gestures itself so the WebView and the drawer do not', () => {
  const { node } = fixture();
  expect(node.style.touchAction).toBe('none');
  expect(pointer(node, 'pointerdown', 1, 100, 50).defaultPrevented).toBe(true);
});

test('a two-finger pinch zooms the image', () => {
  const { node, img } = fixture();
  pointer(node, 'pointerdown', 1, 80, 50);
  pointer(node, 'pointerdown', 2, 120, 50);
  pointer(node, 'pointermove', 1, 60, 50);
  pointer(node, 'pointermove', 2, 140, 50);
  expect(scaleOf(img)).toBe(2);
  expect(node.dataset.zoomed).toBe('true');
  pointer(node, 'pointerup', 1, 60, 50);
  pointer(node, 'pointerup', 2, 140, 50);
  expect(scaleOf(img)).toBe(2);
});

test('one finger pans only once zoomed, within bounds', () => {
  const { node, img } = fixture();
  pointer(node, 'pointerdown', 1, 100, 50);
  pointer(node, 'pointermove', 1, 150, 50);
  pointer(node, 'pointerup', 1, 150, 50);
  expect(img.style.transform).toBe('');

  pointer(node, 'pointerdown', 1, 80, 50);
  pointer(node, 'pointerdown', 2, 120, 50);
  pointer(node, 'pointermove', 1, 60, 50);
  pointer(node, 'pointermove', 2, 140, 50);
  pointer(node, 'pointerup', 1, 60, 50);
  pointer(node, 'pointerup', 2, 140, 50);

  pointer(node, 'pointerdown', 3, 100, 50);
  pointer(node, 'pointermove', 3, 400, 50);
  expect(img.style.transform).toBe('translate(100px, 0px) scale(2)');
});

test('double tap zooms in, and again zooms back out', () => {
  const { node, img } = fixture();
  for (const _ of [1, 2]) {
    pointer(node, 'pointerdown', 1, 100, 50, { advance: 200 });
    pointer(node, 'pointerup', 1, 100, 50);
  }
  expect(scaleOf(img)).toBe(2.5);
  for (const _ of [1, 2]) {
    pointer(node, 'pointerdown', 1, 100, 50, { advance: 200 });
    pointer(node, 'pointerup', 1, 100, 50);
  }
  expect(img.style.transform).toBe('');
});

test('two slow taps are not a double tap', () => {
  const { node, img } = fixture();
  pointer(node, 'pointerdown', 1, 100, 50, { advance: 1000 });
  pointer(node, 'pointerup', 1, 100, 50);
  pointer(node, 'pointerdown', 1, 100, 50, { advance: 1000 });
  pointer(node, 'pointerup', 1, 100, 50);
  expect(img.style.transform).toBe('');
});

test('ctrl+wheel (trackpad pinch) zooms; a plain wheel is left alone', () => {
  const { node, img } = fixture();
  const plain = new WheelEvent('wheel', { deltaY: -100, cancelable: true, clientX: 100, clientY: 50 });
  node.dispatchEvent(plain);
  expect(plain.defaultPrevented).toBe(false);
  expect(img.style.transform).toBe('');

  const pinch = new WheelEvent('wheel', { deltaY: -100, ctrlKey: true, cancelable: true, clientX: 100, clientY: 50 });
  node.dispatchEvent(pinch);
  expect(pinch.defaultPrevented).toBe(true);
  expect(scaleOf(img)).toBeCloseTo(Math.E, 3);
});

test('a new image resets the zoom', () => {
  const { node, img, action } = fixture('a.png');
  node.dispatchEvent(
    new WheelEvent('wheel', { deltaY: -100, ctrlKey: true, cancelable: true, clientX: 100, clientY: 50 })
  );
  expect(scaleOf(img)).toBeGreaterThan(1);
  action.update({ key: 'b.png' });
  expect(img.style.transform).toBe('');
  expect(node.dataset.zoomed).toBe('false');
});

function gesture(node, type, scale, x = 100, y = 50) {
  const event = new Event(type, { bubbles: true, cancelable: true });
  Object.assign(event, { scale, clientX: x, clientY: y });
  node.dispatchEvent(event);
  return event;
}

test('a Safari trackpad pinch (gesture events alone) zooms the image', () => {
  const { node, img } = fixture();
  expect(gesture(node, 'gesturestart', 1).defaultPrevented).toBe(true);
  gesture(node, 'gesturechange', 1.5);
  gesture(node, 'gesturechange', 3);
  expect(gesture(node, 'gestureend', 3).defaultPrevented).toBe(true);
  expect(scaleOf(img)).toBe(3);
  expect(node.dataset.zoomed).toBe('true');
});

test('a touch pinch that also fires gesture events zooms once, by the pointers', () => {
  const { node, img } = fixture();
  pointer(node, 'pointerdown', 1, 80, 50);
  pointer(node, 'pointerdown', 2, 120, 50);
  expect(gesture(node, 'gesturestart', 1).defaultPrevented).toBe(true);
  pointer(node, 'pointermove', 1, 60, 50);
  pointer(node, 'pointermove', 2, 140, 50);
  gesture(node, 'gesturechange', 4);
  expect(scaleOf(img)).toBe(2);
});

function drag(node, from, to, { id = 1, pointerType } = {}) {
  pointer(node, 'pointerdown', id, ...from, { advance: 1000, pointerType });
  pointer(node, 'pointermove', id, ...to, { pointerType });
  pointer(node, 'pointerup', id, ...to, { pointerType });
}

test('a sideways swipe steps; short, vertical and zoomed drags do not', () => {
  const steps = [];
  const { node } = fixture('a.png', (direction) => steps.push(direction));
  drag(node, [150, 50], [80, 60]);
  drag(node, [50, 50], [120, 40]);
  expect(steps).toEqual([1, -1]);

  drag(node, [100, 50], [70, 50]);
  drag(node, [100, 10], [40, 90]);
  expect(steps).toEqual([1, -1]);

  node.dispatchEvent(
    new WheelEvent('wheel', { deltaY: -100, ctrlKey: true, cancelable: true, clientX: 100, clientY: 50 })
  );
  drag(node, [150, 50], [50, 50]);
  expect(steps).toEqual([1, -1]);
});

test.each(['pointerup', 'pointercancel'])('the finger left over from a pinch is not a swipe (%s)', (ending) => {
  const steps = [];
  const { node } = fixture('a.png', (direction) => steps.push(direction));
  pointer(node, 'pointerdown', 1, 80, 50);
  pointer(node, 'pointerdown', 2, 120, 50);
  pointer(node, ending, 2, 120, 50);
  pointer(node, 'pointermove', 1, 10, 50);
  pointer(node, 'pointerup', 1, 10, 50);
  expect(steps).toEqual([]);
});

test('a mouse drag is not a swipe', () => {
  const steps = [];
  const { node } = fixture('a.png', (direction) => steps.push(direction));
  drag(node, [150, 50], [50, 50], { pointerType: 'mouse' });
  expect(steps).toEqual([]);
  drag(node, [150, 50], [50, 50]);
  expect(steps).toEqual([1]);
});
