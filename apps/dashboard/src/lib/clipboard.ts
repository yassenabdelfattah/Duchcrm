/**
 * Copying has to work from a phone on the shop wifi.
 *
 * navigator.clipboard only exists on a secure origin, and the dev server is
 * plain http on a LAN address - so on the very device a message gets sent
 * from, the modern API can simply be absent. Without a fallback the button
 * would do nothing at all, silently.
 *
 * So: the real API where it exists, else selecting the textarea that shows
 * the text and the old execCommand, and if even that fails the text is left
 * selected - a selected block the person copies by hand still gets the job
 * done. Says which happened.
 */
export async function copyText(text: string, area: HTMLTextAreaElement | null): Promise<'copied' | 'selected'> {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text);
      return 'copied';
    }
  } catch {
    // Fall through to the selection route below.
  }

  if (area) {
    area.focus();
    area.select();
    area.setSelectionRange(0, text.length);
    try {
      if (document.execCommand('copy')) return 'copied';
    } catch {
      // Nothing left to try; the text is selected either way.
    }
  }

  return 'selected';
}
