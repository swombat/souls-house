import { describe, expect, it } from 'vitest';
import { orderDevices } from './deviceOrder.js';

const statusOf = (device) => device.state;

describe('orderDevices', () => {
  const devices = [
    { id: 'old', state: 'offline' },
    { id: 'mac', state: 'paused' },
    { id: 'new', state: 'online' },
    { id: 'dell', state: 'online' },
  ];

  it('puts this phone first, then online, paused, offline, keeping server order for ties', () => {
    expect(orderDevices(devices, 'old', statusOf).map((d) => d.id)).toEqual(['old', 'new', 'dell', 'mac']);
  });

  it('orders by status alone outside the app', () => {
    expect(orderDevices(devices, null, statusOf).map((d) => d.id)).toEqual(['new', 'dell', 'mac', 'old']);
  });
});
