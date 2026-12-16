import { describe, expect, it } from 'vitest';
import { latinDigits } from '../apps/dashboard/src/lib/digits';

describe('latinDigits', () => {
  it('reads Arabic digits as numbers (#1733: ٦٩٥ was saved as 0)', () => {
    expect(latinDigits('٦٩٥')).toBe('695');
    expect(Number(latinDigits('٦٩٥'))).toBe(695);
  });

  it('reads Persian digits, the Arabic decimal mark and thousands separators', () => {
    expect(latinDigits('۱۲۰')).toBe('120');
    expect(latinDigits('١٢٫٥')).toBe('12.5');
    expect(latinDigits('1,500')).toBe('1500');
    expect(latinDigits('١٬٥٠٠')).toBe('1500');
  });

  it('leaves Latin digits as they are', () => {
    expect(latinDigits('2215.50')).toBe('2215.50');
    expect(latinDigits('')).toBe('');
  });
});
