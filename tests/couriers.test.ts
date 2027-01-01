import { describe, expect, it } from 'vitest';
import { courierOfCode } from '../apps/dashboard/src/lib/couriers';

describe('courierOfCode', () => {
  it('knows a Flextock number by our name on it', () => {
    expect(courierOfCode('#DUCH-OT-A001-1806')).toBe('flextock');
    expect(courierOfCode(' duch-ot-a001-1806 ')).toBe('flextock');
  });

  it('knows a Qemma number: an N and digits', () => {
    expect(courierOfCode('N249942')).toBe('accurate');
    expect(courierOfCode('n257321')).toBe('accurate');
  });

  it('says nothing of a number it does not know, so the switch decides', () => {
    expect(courierOfCode('1402')).toBeNull();
    expect(courierOfCode('N224309-')).toBeNull();
    expect(courierOfCode('')).toBeNull();
  });
});
