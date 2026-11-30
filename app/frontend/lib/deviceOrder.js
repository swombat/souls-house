// Devices page order: the phone you are holding first, then online, paused,
// offline. Ties keep the server's order (oldest first). Daniel, eVwpdj: a
// reinstall left a dead card above the live one.
const RANK = { online: 0, paused: 1, offline: 2 };

export function orderDevices(devices, thisPhoneId, statusOf) {
  const mine = (device) => (thisPhoneId && device.id === thisPhoneId ? 0 : 1);
  const rank = (device) => RANK[statusOf(device)] ?? 3;
  return devices
    .map((device, index) => ({ device, index }))
    .sort((a, b) => mine(a.device) - mine(b.device) || rank(a.device) - rank(b.device) || a.index - b.index)
    .map(({ device }) => device);
}
