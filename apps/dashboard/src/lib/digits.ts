/**
 * Numbers as people type them on an Arabic keyboard, read the way the code
 * reads numbers. Number('٦٩٥') is NaN, which a money field then saves as 0 -
 * the 695 off #1733 was lost exactly so - and Number('1,500') is NaN too.
 *
 * Arabic-Indic and Persian digits become 0-9, the Arabic decimal mark
 * becomes a point, and thousands separators are dropped.
 */
export function latinDigits(value: string): string {
  return value
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/٫/g, '.')
    .replace(/[,٬]/g, '');
}
