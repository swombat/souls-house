// Pinch, pan, double-tap and ctrl/trackpad-wheel zoom for one image.
//
// The native apps load the house in a WebView whose page zoom is off, so the
// browser pinch that zooms an image on the web does nothing there. This gives
// the image its own zoom, which behaves the same in a browser and in the apps.
//
// Usage: <div use:imageZoom={{ key }}><img data-zoom-target ... /></div>
// Changing `key` (a new image) resets the zoom.
// `onswipe(1 | -1)` (optional) is called for a sideways one-finger swipe on an
// unzoomed image: 1 for the next image (finger moves left), -1 for the previous.

export const MIN_SCALE = 1;
export const MAX_SCALE = 5;
export const DOUBLE_TAP_SCALE = 2.5;
const DOUBLE_TAP_MS = 300;
const DOUBLE_TAP_SLOP = 24;
const TAP_SLOP = 8;
const SWIPE_DISTANCE = 50;

const clamp = (value, min, max) => Math.min(max, Math.max(min, value));

// Keep the image covering its own footprint: at scale s it may move at most
// (s - 1) / 2 of its untransformed size in each direction.
export function clampTranslation({ scale, x, y }, width, height) {
  const maxX = ((scale - 1) * width) / 2;
  const maxY = ((scale - 1) * height) / 2;
  return { scale, x: clamp(x, -maxX, maxX) || 0, y: clamp(y, -maxY, maxY) || 0 };
}

// Scale about a focal point (relative to the image centre) so the content
// under that point stays under it.
export function zoomAbout(state, nextScale, focus) {
  const scale = clamp(nextScale, MIN_SCALE, MAX_SCALE);
  const ratio = scale / state.scale;
  return {
    scale,
    x: focus.x - (focus.x - state.x) * ratio,
    y: focus.y - (focus.y - state.y) * ratio,
  };
}

export function imageZoom(node, params = {}) {
  let key = params.key;
  let onswipe = params.onswipe;
  let state = { scale: 1, x: 0, y: 0 };
  const pointers = new Map();
  let gesture = null;
  let lastTap = null;

  const target = () => node.querySelector('[data-zoom-target]');

  function centre() {
    const rect = node.getBoundingClientRect();
    return { x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 };
  }

  function relative(point) {
    const c = centre();
    return { x: point.x - c.x, y: point.y - c.y };
  }

  function apply(next) {
    const img = target();
    const width = img?.offsetWidth || 0;
    const height = img?.offsetHeight || 0;
    state = next.scale <= MIN_SCALE ? { scale: 1, x: 0, y: 0 } : clampTranslation(next, width, height);
    if (img) {
      img.style.transform = state.scale === 1 ? '' : `translate(${state.x}px, ${state.y}px) scale(${state.scale})`;
      img.style.cursor = state.scale > 1 ? 'grab' : 'zoom-in';
    }
    node.dataset.zoomed = state.scale > 1 ? 'true' : 'false';
  }

  function reset() {
    pointers.clear();
    gesture = null;
    lastTap = null;
    apply({ scale: 1, x: 0, y: 0 });
  }

  function startGesture() {
    const points = [...pointers.values()];
    if (points.length >= 2) {
      const [a, b] = points;
      const mid = relative({ x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 });
      gesture = {
        kind: 'pinch',
        distance: Math.hypot(a.x - b.x, a.y - b.y) || 1,
        mid,
        start: { ...state },
      };
    } else if (points.length === 1) {
      gesture = { kind: 'pan', origin: { ...points[0] }, start: { ...state }, moved: false };
    } else {
      gesture = null;
    }
  }

  function onPointerDown(event) {
    if (event.pointerType === 'mouse' && event.button !== 0) return;
    pointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
    node.setPointerCapture?.(event.pointerId);
    startGesture();
    event.preventDefault();
  }

  function onPointerMove(event) {
    if (!pointers.has(event.pointerId) || !gesture) return;
    pointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
    const points = [...pointers.values()];

    if (gesture.kind === 'pinch' && points.length >= 2) {
      const [a, b] = points;
      const distance = Math.hypot(a.x - b.x, a.y - b.y) || 1;
      const mid = relative({ x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 });
      const scaled = zoomAbout(gesture.start, (gesture.start.scale * distance) / gesture.distance, gesture.mid);
      // Follow the fingers too, so a pinch can also drag.
      apply({ scale: scaled.scale, x: scaled.x + mid.x - gesture.mid.x, y: scaled.y + mid.y - gesture.mid.y });
    } else if (gesture.kind === 'pan') {
      const dx = event.clientX - gesture.origin.x;
      const dy = event.clientY - gesture.origin.y;
      if (Math.hypot(dx, dy) > TAP_SLOP) gesture.moved = true;
      if (state.scale > 1) apply({ scale: state.scale, x: gesture.start.x + dx, y: gesture.start.y + dy });
    }
    event.preventDefault();
  }

  function onPointerUp(event) {
    if (!pointers.has(event.pointerId)) return;
    const fromPinch = gesture?.kind === 'pinch';
    const wasTap = gesture?.kind === 'pan' && !gesture.moved && pointers.size === 1;
    const swipe = event.type === 'pointerup' ? swipeDirection(event) : 0;
    pointers.delete(event.pointerId);
    if (event.type === 'pointercancel') {
      lastTap = null;
      startGesture();
      return;
    }
    if (wasTap) handleTap(event);
    // Lifting one finger of a pinch hands over to a pan from where it is now.
    startGesture();
    // ...and the finger left behind is not a tap when it lifts.
    if (fromPinch && gesture) gesture.moved = gesture.fromPinch = true;
    if (swipe) onswipe?.(swipe);
  }

  // A mouse drag is not a swipe, nor is a pan of a zoomed image or the finger
  // left over from a pinch.
  function swipeDirection(event) {
    if (event.pointerType === 'mouse' || pointers.size !== 1) return 0;
    if (gesture?.kind !== 'pan' || gesture.fromPinch || gesture.start.scale > 1) return 0;
    const dx = event.clientX - gesture.origin.x;
    const dy = event.clientY - gesture.origin.y;
    if (Math.abs(dx) < SWIPE_DISTANCE || Math.abs(dx) < 2 * Math.abs(dy)) return 0;
    return dx < 0 ? 1 : -1;
  }

  function handleTap(event) {
    const now = event.timeStamp || Date.now();
    const point = { x: event.clientX, y: event.clientY };
    if (
      lastTap &&
      now - lastTap.time <= DOUBLE_TAP_MS &&
      Math.hypot(point.x - lastTap.x, point.y - lastTap.y) <= DOUBLE_TAP_SLOP
    ) {
      lastTap = null;
      if (state.scale > 1) apply({ scale: 1, x: 0, y: 0 });
      else apply(zoomAbout(state, DOUBLE_TAP_SCALE, relative(point)));
      return;
    }
    lastTap = { time: now, ...point };
  }

  // Trackpad pinch arrives as ctrl+wheel in Chromium, Firefox and Safari.
  // A plain wheel keeps scrolling the page.
  function onWheel(event) {
    if (!event.ctrlKey) return;
    event.preventDefault();
    const factor = Math.exp(-event.deltaY / 100);
    apply(zoomAbout(state, state.scale * factor, relative({ x: event.clientX, y: event.clientY })));
  }

  // WebKit gesture events. On a touchscreen they arrive alongside the two
  // pointers we already follow, so only the page zoom is stopped. On a Mac
  // trackpad in Safari they can arrive alone (no ctrl+wheel), so they zoom
  // the image themselves.
  let webkitGesture = null;
  function onGestureStart(event) {
    event.preventDefault();
    webkitGesture = pointers.size >= 2 ? null : { start: { ...state } };
  }
  function onGestureChange(event) {
    event.preventDefault();
    if (!webkitGesture || pointers.size >= 2 || !event.scale) return;
    const focus = Number.isFinite(event.clientX) ? relative({ x: event.clientX, y: event.clientY }) : { x: 0, y: 0 };
    apply(zoomAbout(webkitGesture.start, webkitGesture.start.scale * event.scale, focus));
  }
  function onGestureEnd(event) {
    event.preventDefault();
    webkitGesture = null;
  }

  node.style.touchAction = 'none';
  node.addEventListener('pointerdown', onPointerDown);
  node.addEventListener('pointermove', onPointerMove);
  node.addEventListener('pointerup', onPointerUp);
  node.addEventListener('pointercancel', onPointerUp);
  node.addEventListener('wheel', onWheel, { passive: false });
  node.addEventListener('gesturestart', onGestureStart);
  node.addEventListener('gesturechange', onGestureChange);
  node.addEventListener('gestureend', onGestureEnd);
  reset();

  return {
    update(next = {}) {
      onswipe = next.onswipe;
      if (next.key !== key) {
        key = next.key;
        reset();
      }
    },
    destroy() {
      node.removeEventListener('pointerdown', onPointerDown);
      node.removeEventListener('pointermove', onPointerMove);
      node.removeEventListener('pointerup', onPointerUp);
      node.removeEventListener('pointercancel', onPointerUp);
      node.removeEventListener('wheel', onWheel);
      node.removeEventListener('gesturestart', onGestureStart);
      node.removeEventListener('gesturechange', onGestureChange);
      node.removeEventListener('gestureend', onGestureEnd);
    },
  };
}
