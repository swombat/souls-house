import { micHeadStart, micOpensOnHover, setMicOpensOnHover } from './mic-head-start';

const mouse = { pointerType: 'mouse', button: 0, ctrlKey: false };
let permission;
let opened;
let getUserMedia;

beforeEach(() => {
  vi.useFakeTimers();
  localStorage.clear();
  permission = 'granted';
  opened = [];
  getUserMedia = vi.fn(async () => {
    const track = { readyState: 'live', stop: vi.fn() };
    const stream = { track, getTracks: () => [track] };
    opened.push(stream);
    return stream;
  });
  Object.defineProperty(navigator, 'mediaDevices', { configurable: true, value: { getUserMedia } });
  Object.defineProperty(navigator, 'permissions', {
    configurable: true,
    value: { query: async () => ({ state: permission }) },
  });
});

afterEach(() => {
  vi.useRealTimers();
  localStorage.clear();
  delete navigator.permissions;
});

let idle = true;
const start = () => micHeadStart({ isIdle: () => idle, opensOnHover: () => micOpensOnHover('me') });
const wait = (ms) => vi.advanceTimersByTimeAsync(ms);

beforeEach(() => (idle = true));

test('mouse-down opens the microphone and the click takes it', async () => {
  const mic = start();
  mic.handlers.onpointerdown(mouse);
  await wait(0);
  expect(getUserMedia).toHaveBeenCalledTimes(1);

  expect(await mic.take()).toBe(opened[0]);
  mic.handlers.onpointerleave();
  await wait(10_000);
  expect(getUserMedia).toHaveBeenCalledTimes(1);
  expect(opened[0].track.stop).not.toHaveBeenCalled();
});

test('hovering opens nothing unless this person chose it', async () => {
  const mic = start();
  setMicOpensOnHover('someone-else', true);
  mic.handlers.onpointerenter(mouse);
  await wait(500);
  expect(getUserMedia).not.toHaveBeenCalled();

  setMicOpensOnHover('me', true);
  mic.handlers.onpointerenter(mouse);
  await wait(500);
  expect(getUserMedia).toHaveBeenCalledTimes(1);
  expect(await mic.take()).toBe(opened[0]);

  setMicOpensOnHover('me', false);
  mic.handlers.onpointerenter(mouse);
  await wait(500);
  expect(getUserMedia).toHaveBeenCalledTimes(1);
});

test('touch, secondary click, Control-click, a busy button and an undecided permission open nothing early', async () => {
  const mic = start();
  mic.handlers.onpointerdown({ ...mouse, pointerType: 'touch' });
  mic.handlers.onpointerdown({ ...mouse, button: 2 });
  mic.handlers.onpointerdown({ ...mouse, ctrlKey: true });
  idle = false;
  mic.handlers.onpointerdown(mouse);
  idle = true;
  permission = 'prompt';
  mic.handlers.onpointerdown(mouse);
  await wait(500);
  expect(getUserMedia).not.toHaveBeenCalled();
});

test.each(['onpointerleave', 'onpointercancel', 'oncontextmenu'])('%s closes an unclaimed microphone', async (gone) => {
  const mic = start();
  mic.handlers.onpointerdown(mouse);
  await wait(0);
  mic.handlers[gone]();
  await wait(0);
  expect(opened[0].track.stop).toHaveBeenCalled();
  expect(await mic.take()).toBe(opened[1]);
});

test('leaving during the settling pause or the permission check opens nothing', async () => {
  setMicOpensOnHover('me', true);
  const mic = start();
  mic.handlers.onpointerenter(mouse);
  await wait(30);
  mic.handlers.onpointerleave();
  await wait(500);

  let answer;
  navigator.permissions.query = () => new Promise((resolve) => (answer = resolve));
  mic.handlers.onpointerdown(mouse);
  mic.handlers.onpointerleave();
  answer({ state: 'granted' });
  await wait(500);
  expect(getUserMedia).not.toHaveBeenCalled();
});

test('a microphone still opening when the pointer leaves is closed as it arrives', async () => {
  let arrive;
  const track = { readyState: 'live', stop: vi.fn() };
  getUserMedia.mockImplementationOnce(() => new Promise((resolve) => (arrive = resolve)));
  const mic = start();
  mic.handlers.onpointerdown(mouse);
  await wait(0);
  mic.handlers.onpointerleave();
  arrive({ getTracks: () => [track] });
  await wait(0);
  expect(track.stop).toHaveBeenCalled();
});

test('a pointer left resting on the button does not keep the microphone open', async () => {
  setMicOpensOnHover('me', true);
  const mic = start();
  mic.handlers.onpointerenter(mouse);
  await wait(4000);
  expect(opened[0].track.stop).toHaveBeenCalled();
});

test('the click opens a new microphone when the early one failed, was unplugged or has no tracks', async () => {
  const mic = start();
  getUserMedia.mockRejectedValueOnce(new Error('busy'));
  mic.handlers.onpointerdown(mouse);
  await wait(0);
  expect(await mic.take()).toBe(opened[0]);

  mic.handlers.onpointerdown(mouse);
  await wait(0);
  opened[1].track.readyState = 'ended';
  expect(await mic.take()).toBe(opened[2]);

  getUserMedia.mockResolvedValueOnce({ getTracks: () => [] });
  mic.handlers.onpointerdown(mouse);
  await wait(0);
  expect(await mic.take()).toBe(opened[3]);
});
