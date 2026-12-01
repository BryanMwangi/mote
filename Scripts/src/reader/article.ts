// What Mote does around Readability (reader.ts): it reads the live page
// before Readability gets its copy, and lays out what comes back.

/** Attributes lazy-loading libraries keep the real image address in. */
const LAZY_SOURCES = [
  'data-src',
  'data-original',
  'data-lazy-src',
  'data-lazy',
  'data-full-src',
  'data-hi-res-src',
  'data-image',
  'data-echo',
];

/** Dialogs and banners over the page (a cookie notice), never its article. */
export const OVERLAYS =
  'dialog, [role="dialog"], [role="alertdialog"], [aria-modal="true"], [id*="cookie" i], [class*="cookie" i], [id*="consent" i], [class*="consent" i], [id*="onetrust" i]';

/**
 * Writes each image's real address into `src` while the original page still
 * stands: `currentSrc` is what the browser chose after srcset and <picture>, and
 * lazy loaders keep the real address in data attributes behind a placeholder.
 */
export function resolveImages(article: Element): void {
  for (const image of article.querySelectorAll('img')) {
    image.setAttribute('loading', 'eager');
    let source = image.currentSrc || image.getAttribute('src') || '';
    const isPlaceholder = !source || source.startsWith('data:image') || image.naturalWidth <= 2;
    if (isPlaceholder) {
      const lazy = LAZY_SOURCES.map((name) => image.getAttribute(name)).find(Boolean);
      if (lazy) source = lazy;
    }
    if (source) image.setAttribute('src', source);
    // Its shape and size, read while it shows: galleries are laid out by them.
    const width = image.naturalWidth || Number(image.getAttribute('width')) || 0;
    const height = image.naturalHeight || Number(image.getAttribute('height')) || 0;
    if (width > 2 && height > 2) {
      image.setAttribute('data-mote-ratio', String(width / height));
      image.setAttribute('data-mote-height', String(height));
    }
    const lazySet = image.getAttribute('data-srcset');
    if (lazySet && !image.getAttribute('srcset')) image.setAttribute('srcset', lazySet);
  }
}

/**
 * Marks, while the page stands, what it doesn't show (its stylesheets too,
 * which a copy can't read) and the size each drawing shows at (icons are
 * often sized by a stylesheet). `prepare` acts on the marks in the copy;
 * `unmark` takes them off the page again.
 */
export function markHidden(root: Element): void {
  for (const element of root.querySelectorAll('*')) {
    if (element.tagName === 'TR' || element.tagName === 'TBODY') continue;
    const style = getComputedStyle(element);
    // Words only for screen readers sit in a box a pixel across.
    const tiny =
      style.position === 'absolute' &&
      style.overflow === 'hidden' &&
      element.getBoundingClientRect().width <= 1;
    if (style.display === 'none' || style.visibility === 'hidden' || tiny)
      element.setAttribute('data-mote-hidden', '');
  }
  for (const drawing of root.querySelectorAll('svg')) {
    const shown = drawing.getBoundingClientRect();
    if (shown.width > 0)
      drawing.setAttribute('data-mote-size', `${Math.round(shown.width)} ${Math.round(shown.height)}`);
  }
}

export function unmark(root: Element): void {
  for (const element of root.querySelectorAll('[data-mote-hidden]'))
    element.removeAttribute('data-mote-hidden');
  for (const drawing of root.querySelectorAll('[data-mote-size]')) drawing.removeAttribute('data-mote-size');
}

/** Controls for the site, not the article: edit and skip links, a collapsed table's toggle. */
const CONTROLS = '.mw-editsection, .mw-collapsible-toggle, .editsection';
const EDIT =
  /^\W*(edit|edit (this|source|page|section)|edit (this page )?on github|suggest an? edits?|improve this page|skip to (main )?content|skip navigation)\W*$/i;

/**
 * The page's copy, made ready for Readability: what the page hid goes, but a
 * collapsed table's rows open (the reader shows them); drawings take the size
 * they showed at; the site's controls go.
 */
export function prepare(copy: Document): void {
  for (const element of copy.querySelectorAll('[data-mote-hidden]')) element.remove();
  for (const row of copy.querySelectorAll('tr[hidden], tbody[hidden]')) row.removeAttribute('hidden');
  for (const row of copy.querySelectorAll('tr[style*="display" i], tbody[style*="display" i]'))
    row.removeAttribute('style');
  for (const drawing of copy.querySelectorAll('svg[data-mote-size]')) {
    const [width, height] = (drawing.getAttribute('data-mote-size') ?? '').split(' ');
    if (width) drawing.setAttribute('width', width);
    if (height) drawing.setAttribute('height', height);
  }
  for (const element of copy.querySelectorAll(CONTROLS)) element.remove();
  for (const link of copy.querySelectorAll('a')) {
    if (EDIT.test((link.textContent || '').trim())) link.remove();
  }
}

/** The host a page came from, without `www.`. */
export function siteName(host: string): string {
  return host.replace(/^www\./, '');
}

/** Minutes to read `words` at an unhurried pace, at least one. */
export function minutes(words: string): number {
  return Math.max(1, Math.round(words.split(/\s+/).filter(Boolean).length / 230));
}

/**
 * Pictures the site set side by side with fixed widths (a montage, a row of
 * figures): any element whose children are two or more pictures, each with
 * at most a caption, is a row sharing the column's width.
 */
export function arrangeGalleries(container: Element): void {
  for (const element of container.querySelectorAll('*')) {
    const children = [...element.children];
    if (children.length < 2) continue;
    const pictures = children.every(
      (child) =>
        (child.tagName === 'IMG' ? 1 : child.querySelectorAll('img').length) === 1 &&
        (child.textContent || '').trim().length < 160,
    );
    if (!pictures) continue;
    element.classList.add('mote-gallery');
    // Each as wide as its shape, so all in the row are as tall, uncropped;
    // the row no wider than twice what its least picture holds, so a small
    // emblem isn't blown up to the column.
    const images = children.map((child) => (child.tagName === 'IMG' ? child : child.querySelector('img')));
    const ratios = images.map((image) => Number(image?.getAttribute('data-mote-ratio')));
    const heights = images.map((image) => Number(image?.getAttribute('data-mote-height')));
    if (!ratios.every((ratio) => ratio > 0) || !heights.every((height) => height > 0)) continue;
    children.forEach((child, i) => (child as HTMLElement).style.setProperty('flex', `${ratios[i]} 1 0`));
    const widest = ratios.reduce((sum, ratio) => sum + ratio, 0) * Math.min(...heights) * 2;
    (element as HTMLElement).style.setProperty('max-width', `${Math.round(widest)}px`);
  }
}

/** What a page's structured data says of its article: who published and wrote it, and when. */
export function linkedData(document: Document): { publisher: string; author: string; published: string } {
  const name = (value: unknown): string =>
    typeof value === 'string'
      ? value
      : Array.isArray(value)
        ? value.map(name).filter(Boolean).join(', ')
        : value && typeof value === 'object' && 'name' in value
          ? name((value as { name: unknown }).name)
          : '';
  for (const script of document.querySelectorAll('script[type="application/ld+json"]')) {
    try {
      const data: unknown = JSON.parse(script.textContent || '');
      const all = (
        Array.isArray(data) ? data : [data, ...((data as { '@graph'?: unknown[] })?.['@graph'] ?? [])]
      ) as Record<string, unknown>[];
      const article = all.find((item) => /Article|Posting|Report/i.test(String(item?.['@type'] ?? '')));
      if (article)
        return {
          publisher: name(article['publisher']),
          author: name(article['author']),
          published: String(article['datePublished'] ?? ''),
        };
    } catch {
      // A page's broken data is no data.
    }
  }
  return { publisher: '', author: '', published: '' };
}
