/**
 * The couriers that collect from us (the owner, 2027-01-01): Qemma - the one
 * the database has always called `accurate` - and Flextock. Our own driver is
 * not one of them. Each has its colour wherever its name is shown, so a
 * parcel's courier reads at a glance.
 */

export const OUTSIDE_COURIERS = ['accurate', 'flextock'] as const;
export type OutsideCourier = (typeof OUTSIDE_COURIERS)[number];

export const COURIER_COLOURS: Record<OutsideCourier, { background: string; color: string }> = {
  accurate: { background: '#dc2626', color: '#ffffff' },
  flextock: { background: '#02fba2', color: '#04342c' },
};

export const isOutsideCourier = (courier: string | null | undefined): courier is OutsideCourier =>
  (OUTSIDE_COURIERS as readonly string[]).includes(courier ?? '');

/**
 * The courier a shipment number is plainly from, by its shape (the owner,
 * 2027-01-01: a Flextock number entered with the switch left on Qemma was
 * booked as Qemma's). Qemma's are an N and digits - N249942; Flextock's carry
 * our name and the order - DUCH-OT-A001-1806. Anything else says nothing,
 * and the switch decides.
 */
export function courierOfCode(code: string): OutsideCourier | null {
  const trimmed = code.trim();
  if (/^#?DUCH-/i.test(trimmed)) return 'flextock';
  if (/^N\d{4,}$/i.test(trimmed)) return 'accurate';
  return null;
}

const REMEMBERED = 'duch.bookingCourier';

/** The courier the last parcel was booked with: the next one is most likely the same. */
export function rememberedCourier(): OutsideCourier {
  try {
    const value = window.localStorage.getItem(REMEMBERED);
    return isOutsideCourier(value) ? value : 'accurate';
  } catch {
    return 'accurate';
  }
}

export function rememberCourier(courier: OutsideCourier) {
  try {
    window.localStorage.setItem(REMEMBERED, courier);
  } catch {
    // Private browsing: it is only a convenience.
  }
}
