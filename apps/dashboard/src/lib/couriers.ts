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
