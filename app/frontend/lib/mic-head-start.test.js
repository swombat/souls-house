import { micHeadStart, rememberMicUsed } from './mic-head-start';

const mouse = { pointerType: 'mouse' };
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

test('the press gets the microphone that began opening when the mouse settled', async () => {
  rememberMicUsed();
  const mic = micHeadStart();
  mic.settle(mouse);
  await vi.advanceTimersByTimeAsync(200);
  expect(getUserMedia).toHaveBeenCalledTimes(1);

  expect(await mic.take()).toBe(opened[0]);
  await vi.advanceTimersByTimeAsync(10_000);
  expect(getUserMedia).toHaveBeenCalledTimes(1);
  expect(opened[0].track.stop).not.toHaveBeenCalled();
});

test('without a press the microphone closes, and a later press opens a new one', async () => {
  rememberMicUsed();
  const mic = micHeadStart();
  mic.settle(mouse);
  await vi.advanceTimersByTimeAsync(4000);
  expect(opened[0].track.stop).toHaveBeenCalled();
  expect(await mic.take()).toBe(opened[1]);
});

test('passing over the button, a touch, a first-time user and an unsettled permission open nothing', async () => {
  const mic = micHeadStart();
  mic.settle(mouse);
  await vi.advanceTimersByTimeAsync(200);

  rememberMicUsed();
  mic.settle(mouse);
  await vi.advanceTimersByTimeAsync(30);
  mic.leave();
  await vi.advanceTimersByTimeAsync(200);

  mic.settle({ pointerType: 'touch' });
  await vi.advanceTimersByTimeAsync(200);

  permission = 'prompt';
  mic.settle(mouse);
  await vi.advanceTimersByTimeAsync(200);
  expect(getUserMedia).not.toHaveBeenCalled();
});

test('dropping it while the microphone is still opening closes it when it arrives', async () => {
  rememberMicUsed();
  let arrive;
  const track = { readyState: 'live', stop: vi.fn() };
  getUserMedia.mockImplementationOnce(() => new Promise((resolve) => (arrive = resolve)));
  const mic = micHeadStart();
  mic.settle(mouse);
  await vi.advanceTimersByTimeAsync(200);
  mic.drop();
  arrive({ getTracks: () => [track] });
  await vi.advanceTimersByTimeAsync(0);
  expect(track.stop).toHaveBeenCalled();
});

test('a press falls back to a new microphone when the early one failed or was unplugged', async () => {
  rememberMicUsed();
  const mic = micHeadStart();
  getUserMedia.mockRejectedValueOnce(new Error('busy'));
  mic.settle(mouse);
  await vi.advanceTimersByTimeAsync(200);
  expect(await mic.take()).toBe(opened[0]);

  mic.settle(mouse);
  await vi.advanceTimersByTimeAsync(200);
  opened[1].track.readyState = 'ended';
  expect(await mic.take()).toBe(opened[2]);
});
