/** Containers that may hold the article, scored by `proseScore`. */
const CANDIDATES =
  'article, main, [role="main"], .post, .entry, .article, .content, #content, div, section, td, body';

/** Everything arranged around the words rather than part of them. Headers stay: the opening image often lives there. */
const CLUTTER =
  'script,style,noscript,form,nav,aside,footer,button,input,select,textarea,' +
  '[role="complementary"],[role="navigation"],[role="banner"],[aria-hidden="true"]';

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

/** Video players whose embeds are part of an article; every other frame is dropped. */
const VIDEO_PLAYERS = /youtube|youtu\.be|vimeo|dailymotion|loom\.com|streamable|wistia|ted\.com/i;

/**
 * How much readable prose an element holds: its paragraph text, less as more of
 * its words are links. Navigation, related-content rails and comments are
 * mostly links; prose with links in it (an encyclopedia's) is mostly not, so the
 * element holding all of an article wins over its least-linked section.
 */
export function proseScore(element: Element): number {
  const all = (element.textContent || '').length;
  let linked = 0;
  for (const link of element.querySelectorAll('a')) linked += (link.textContent || '').length;
  const paragraphs = element.querySelectorAll('p');
  let letters = 0;
  if (paragraphs.length >= 2) {
    for (const paragraph of paragraphs)
      letters += (paragraph.innerText || paragraph.textContent || '').length;
  } else if (element.querySelectorAll('br').length >= 4) {
    // Paragraphs made of line breaks, as older pages and essays are written.
    letters = all - linked;
  } else {
    return 0;
  }
  if (letters < 400) return 0;
  const prose = 1 - Math.min(linked / Math.max(all, 1), 1);
  return letters * prose * prose;
}

/** The element with the most prose, or null when nothing reads like an article. */
/** Dialogs and banners over the page (a cookie notice), never its article. */
export const OVERLAYS =
  'dialog, [role="dialog"], [role="alertdialog"], [aria-modal="true"], [id*="cookie" i], [class*="cookie" i], [id*="consent" i], [class*="consent" i], [id*="onetrust" i]';

export function findArticle(document: Document): Element | null {
  let best: Element | null = null;
  let bestScore = 0;
  let body = 0;
  for (const candidate of document.querySelectorAll(CANDIDATES)) {
    if (candidate.closest(OVERLAYS)) continue;
    if (candidate === document.body) {
      // Only its own paragraphs: everything else in it is some other candidate's.
      for (const paragraph of candidate.querySelectorAll(':scope > p'))
        body += (paragraph.textContent || '').length;
      continue;
    }
    const score = proseScore(candidate);
    if (score > bestScore) {
      bestScore = score;
      best = candidate;
    }
  }
  // The whole page when most of its prose is straight in it, as a book's is.
  return body >= 400 && body > bestScore ? document.body : best;
}

/**
 * Marks what the page doesn't show (by its stylesheets too), while it
 * stands, for `cleanArticle` to leave out; a collapsed table's rows are the
 * reader's to show. `unmark` takes the marks off the page again.
 */
export function markHidden(article: Element): void {
  for (const element of article.querySelectorAll('*')) {
    if (element.tagName === 'TR' || element.tagName === 'TBODY') continue;
    const style = getComputedStyle(element);
    if (style.display === 'none' || style.visibility === 'hidden')
      element.setAttribute('data-mote-hidden', '');
  }
  // A drawing the site sizes with its stylesheet keeps the size it shows at.
  for (const drawing of article.querySelectorAll('svg')) {
    const shown = drawing.getBoundingClientRect();
    if (shown.width > 0)
      drawing.setAttribute('data-mote-size', `${Math.round(shown.width)} ${Math.round(shown.height)}`);
  }
}

export function unmark(article: Element): void {
  for (const element of article.querySelectorAll('[data-mote-hidden]'))
    element.removeAttribute('data-mote-hidden');
  for (const drawing of article.querySelectorAll('[data-mote-size]'))
    drawing.removeAttribute('data-mote-size');
}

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

/** The site's own layout, which the reader lays out again: fixed widths, colours, and what its scripts hid (a collapsed table's rows). */
const LAYOUT = [
  'style',
  'width',
  'height',
  'align',
  'valign',
  'bgcolor',
  'border',
  'cellpadding',
  'cellspacing',
  'face',
  'size',
  'color',
];

/** Boxes around an article rather than in it: newsletters, promotions, ads, sharing, related links, author bios. */
const ASIDES =
  /(^|[-_\s])(newsletter|nl-box|aside|promo|promotion|subscribe|subscription|signup|sign-up|share|sharing|social|related|recirc|advert|advertisement|ads?|sponsor(ed)?|native-ad|outbrain|taboola|author-bio|bio|comments?|paywall|cta)([-_\s]|$)/i;

/** Controls for the site, not the article: edit links and a collapsed table's toggle. */
const CONTROLS =
  '.mw-editsection, .mw-collapsible-toggle, .editsection, [class*="edit-link" i], [class*="edit-page" i]';
const EDIT =
  /^\W*(edit|edit (this|source|page|section)|edit (this page )?on github|suggest an? edits?|improve this page|skip to (main )?content|skip navigation)\W*$/i;

/** Removes clutter, the site's controls and layout, frames that aren't video players, and images with no source. */
export function cleanArticle(container: Element): void {
  for (const element of container.querySelectorAll(CLUTTER)) element.remove();
  for (const element of container.querySelectorAll(CONTROLS)) element.remove();
  for (const link of container.querySelectorAll('a')) {
    if (EDIT.test((link.textContent || '').trim())) link.remove();
  }
  // What the site hides stays hidden once its styles are gone; a collapsed
  // table's rows are the reader's to show.
  // Boxes that aren't the article: kept only when they hold real prose.
  for (const element of container.querySelectorAll('[class], [id]')) {
    if (!container.contains(element) || !ASIDES.test(`${element.getAttribute('class') ?? ''} ${element.id}`))
      continue;
    if (element.querySelectorAll('p').length >= 3 && (element.textContent || '').length > 600) continue;
    element.remove();
  }
  for (const element of container.querySelectorAll(
    '[data-mote-hidden], [hidden], [style*="display:none" i], [style*="display: none" i]',
  )) {
    if (element.tagName === 'TR' || element.tagName === 'TBODY') element.removeAttribute('hidden');
    else element.remove();
  }
  for (const drawing of container.querySelectorAll('svg[data-mote-size]')) {
    const [width, height] = (drawing.getAttribute('data-mote-size') ?? '').split(' ');
    if (width) drawing.setAttribute('width', width);
    if (height) drawing.setAttribute('height', height);
    drawing.removeAttribute('data-mote-size');
  }
  // A drawing's sizes are its shapes, not the site's layout: an SVG keeps them.
  for (const element of [container, ...container.querySelectorAll('*')]) {
    if (element.closest('svg')) continue;
    for (const name of LAYOUT) element.removeAttribute(name);
  }
  arrangeGalleries(container);

  for (const frame of container.querySelectorAll('iframe')) {
    const source = frame.getAttribute('src') || frame.getAttribute('data-src') || '';
    if (VIDEO_PLAYERS.test(source)) {
      frame.setAttribute('src', source);
      frame.removeAttribute('height');
      frame.removeAttribute('width');
    } else {
      frame.remove();
    }
  }

  for (const image of container.querySelectorAll('img')) {
    const source = image.getAttribute('src') || '';
    if (!source || source.startsWith('data:image')) image.remove();
  }
}

/**
 * The article's headline: a heading the page's title also gives (and isn't
 * the site's name), else the page's data for it, else the heading in the
 * article, else the page's title without the site's name.
 */
export function articleTitle(document: Document, article?: Element | null): string {
  // The site's names: a heading that's one of them is the site's, not the article's.
  const sites = [
    meta(document, 'meta[property="og:site_name"]'),
    names(linkedData(document)['publisher']),
    siteName(location.host),
  ]
    .filter(Boolean)
    .map((name) => name.toLowerCase());
  const site = sites[0] ?? '';
  const named = [...document.querySelectorAll('h1')]
    .map((heading) => heading.textContent?.trim() ?? '')
    .find((text) => text && !sites.includes(text.toLowerCase()) && document.title.includes(text));
  if (named) return named;
  // The article's own heading, as written, before the data's (which may be shorter).
  const own = article?.querySelector('h1')?.textContent?.trim();
  if (own) return own;
  const headline = String(linkedData(document)['headline'] ?? '').trim();
  if (headline) return headline;
  const heading = document.querySelector('h1')?.textContent?.trim();
  if (heading) return heading;
  const parts = document.title.split(/\s+[-|–—·:]\s+/);
  const kept = parts.filter((part) => !sites.includes(part.trim().toLowerCase()));
  return (kept.length ? kept : parts).join(' – ').trim() || document.title;
}

/** The host a page came from, without `www.`. */
export function siteName(host: string): string {
  return host.replace(/^www\./, '');
}

/** What a page says about its article: who published and wrote it, and when. */
export interface About {
  publisher: string;
  author: string;
  published: Date | null;
}

/** Names in schema.org's shapes: a string, `{ name }`, or a list of either. */
function names(value: unknown): string {
  if (typeof value === 'string') return value;
  if (Array.isArray(value)) return value.map(names).filter(Boolean).join(', ');
  if (value && typeof value === 'object' && 'name' in value) return names((value as { name: unknown }).name);
  return '';
}

/** The page's structured data (JSON-LD) for its article, when it has some. */
function linkedData(document: Document): Record<string, unknown> {
  for (const script of document.querySelectorAll('script[type="application/ld+json"]')) {
    try {
      const data: unknown = JSON.parse(script.textContent || '');
      const all = (
        Array.isArray(data) ? data : [data, ...((data as { '@graph'?: unknown[] })?.['@graph'] ?? [])]
      ) as Record<string, unknown>[];
      const article = all.find((item) => /Article|Posting|Report/i.test(String(item?.['@type'] ?? '')));
      if (article) return article;
    } catch {
      // A page's broken data is no data.
    }
  }
  return {};
}

const meta = (document: Document, selector: string): string =>
  document.querySelector(selector)?.getAttribute('content')?.trim() ?? '';

export function about(document: Document): About {
  const data = linkedData(document);
  const when =
    String(data['datePublished'] ?? '') ||
    meta(document, 'meta[property="article:published_time"]') ||
    document.querySelector('time[datetime]')?.getAttribute('datetime') ||
    '';
  const date = when ? new Date(when) : null;
  return {
    publisher:
      names(data['publisher']) || meta(document, 'meta[property="og:site_name"]') || siteName(location.host),
    author: names(data['author']) || meta(document, 'meta[name="author"]'),
    published: date && !Number.isNaN(date.getTime()) ? date : null,
  };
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
