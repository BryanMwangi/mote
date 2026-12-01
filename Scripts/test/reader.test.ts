import { beforeEach, describe, expect, it } from 'vitest';
import { page, text } from '../src/reader';
import {
  arrangeGalleries,
  markHidden,
  minutes,
  prepare,
  resolveImages,
  siteName,
  unmark,
} from '../src/reader/article';

const paragraph = `<p>${'Mote keeps the article and drops what was arranged around it. '.repeat(3)}</p>`;

function element(html: string): Element {
  const container = document.createElement('div');
  container.innerHTML = html;
  return container;
}

/** The reader's page for the document as it stands, parsed. */
function read(): Document {
  return new DOMParser().parseFromString(page() ?? '', 'text/html');
}

beforeEach(() => {
  document.head.innerHTML = '';
  document.body.innerHTML = '';
});

describe('page', () => {
  it("is the article as a document of its own, under its headline and byline, its addresses the page's", () => {
    document.head.innerHTML =
      '<title>The headline - Example Times</title><meta property="og:site_name" content="Example Times"><meta name="author" content="Ada">';
    document.body.innerHTML = `<nav>${'<a href="/">Link</a>'.repeat(30)}</nav><article><h1>The headline</h1>${paragraph.repeat(6)}</article>`;
    const reader = read();
    expect(reader.querySelector('base')?.getAttribute('href')).toBe(location.href.split('#')[0]);
    expect(reader.querySelector('.mote-from')?.textContent).toBe('Example Times');
    expect(reader.querySelector('h1')?.textContent).toBe('The headline');
    expect(reader.querySelector('.mote-byline')?.textContent).toContain('Ada');
    expect(reader.querySelector('.mote-byline')?.textContent).toContain('min read');
    expect(reader.querySelector('#mote-reader')?.textContent).toContain('Mote keeps the article');
    expect(reader.querySelector('nav')).toBeNull();
    // The page itself is left as it was.
    expect(document.querySelector('nav')).not.toBeNull();
    expect(document.querySelector('[data-mote-hidden], [data-mote-size]')).toBeNull();
  });

  it('is null on a page without prose', () => {
    document.body.innerHTML = '<p>Short.</p>';
    expect(page()).toBeNull();
  });

  it('opens a collapsed table and leaves out what the page hides', () => {
    document.head.innerHTML = '<style>.mobile-only { display: none }</style>';
    document.body.innerHTML = `<article>${paragraph.repeat(3)}<p class="mobile-only">The dek, again.</p>
      <table><tr><th>Month</th><th>Jan</th></tr><tr hidden><th>Record high</th><td>16.3</td></tr></table>${paragraph.repeat(3)}</article>`;
    const reader = read();
    expect(reader.body.textContent).toContain('16.3');
    expect(reader.body.textContent).not.toContain('The dek, again');
  });
});

describe('prepare', () => {
  it("drops edit and skip links and a collapsed table's toggle, keeping other links", () => {
    const copy = document.implementation.createHTMLDocument('');
    copy.body.innerHTML = `<a href="#main">Skip to content</a>
      <h2>History <span class="mw-editsection">[<a href="?action=edit">edit</a>]</span></h2>
      <p><a href="https://github.com/x/edit/main/a.md">Edit this page on GitHub</a> <a href="/wiki/Edit">Editing</a></p>
      <table><tr><th>Month <button class="mw-collapsible-toggle">show</button></th></tr><tr style="display: none"><td>Jan</td></tr></table>`;
    prepare(copy);
    expect(copy.body.textContent).not.toContain('Skip to content');
    expect(copy.querySelector('.mw-editsection, .mw-collapsible-toggle')).toBeNull();
    expect(copy.body.textContent).not.toContain('Edit this page');
    expect(copy.body.textContent).toContain('Editing');
    expect(copy.querySelector('tr[style]')).toBeNull();
  });

  it('gives a drawing the size it showed at', () => {
    const copy = document.implementation.createHTMLDocument('');
    copy.body.innerHTML = '<svg class="h-5 w-5" data-mote-size="20 20" viewBox="0 0 40 40"></svg>';
    prepare(copy);
    expect(copy.querySelector('svg')?.getAttribute('width')).toBe('20');
  });
});

describe('markHidden', () => {
  it("marks what a stylesheet hides, but not a table's rows, and unmark takes the marks off", () => {
    document.head.innerHTML = '<style>.gone { display: none }</style>';
    document.body.innerHTML = '<p class="gone">Hidden</p><table><tr class="gone"><td>Row</td></tr></table>';
    markHidden(document.body);
    expect(document.querySelector('p')?.hasAttribute('data-mote-hidden')).toBe(true);
    expect(document.querySelector('tr')?.hasAttribute('data-mote-hidden')).toBe(false);
    unmark(document.body);
    expect(document.querySelector('[data-mote-hidden]')).toBeNull();
  });
});

describe('resolveImages', () => {
  it('uses the lazy-loaded address behind a placeholder', () => {
    const container = element(
      '<img src="data:image/gif;base64,R0lG" data-src="https://example.com/real.jpg">',
    );
    resolveImages(container);
    expect(container.querySelector('img')?.getAttribute('src')).toBe('https://example.com/real.jpg');
    expect(container.querySelector('img')?.getAttribute('loading')).toBe('eager');
  });

  it('copies a lazy srcset when there is none', () => {
    const container = element('<img src="a.jpg" data-srcset="a.jpg 1x, a@2x.jpg 2x">');
    resolveImages(container);
    expect(container.querySelector('img')?.getAttribute('srcset')).toBe('a.jpg 1x, a@2x.jpg 2x');
  });
});

describe('arrangeGalleries', () => {
  it('lays pictures with captions side by side, and leaves prose alone', () => {
    const container = element(`
      <div id="row"><div><img src="a.jpg"><div>Basilica</div></div><div><img src="b.jpg"><div>Place des Terreaux</div></div></div>
      <div id="prose"><p>${'Words. '.repeat(40)}</p><p><img src="c.jpg"></p></div>`);
    arrangeGalleries(container);
    expect(container.querySelector('#row')?.classList.contains('mote-gallery')).toBe(true);
    expect(container.querySelector('#prose')?.classList.contains('mote-gallery')).toBe(false);
  });

  it("gives each picture its shape's share, and the row no more than twice its least picture", () => {
    const container = element(`<div id="row">
      <div><img src="a.jpg" data-mote-ratio="1.5" data-mote-height="200"><div>Wide</div></div>
      <div><img src="b.jpg" data-mote-ratio="0.5" data-mote-height="100"><div>Tall</div></div></div>`);
    arrangeGalleries(container);
    const [wide, tall] = [...(container.querySelector('#row')?.children ?? [])] as HTMLElement[];
    expect(wide?.style.flex).toContain('1.5 1');
    expect(tall?.style.flex).toContain('0.5 1');
    expect((container.querySelector('#row') as HTMLElement).style.maxWidth).toBe('400px');
  });
});

describe('text', () => {
  it('reads the article without changing the page', () => {
    document.body.innerHTML = `<nav>${'<a href="/">Link</a>'.repeat(30)}</nav><article>${paragraph.repeat(6)}</article>`;
    expect(text()).toContain('Mote keeps the article');
    expect(document.querySelector('nav')).not.toBeNull();
  });

  it('reads the page, not a cookie notice over it, when there is no article', () => {
    document.body.innerHTML = `
      <div id="onetrust-banner" role="dialog"><p>${'We use cookies to improve your experience and for marketing. '.repeat(8)}</p></div>
      <main><h1>Hotel California</h1><p>Eagles · 1976</p><ol><li>Hotel California</li><li>New Kid in Town</li><li>Life in the Fast Lane</li></ol></main>`;
    const words = text();
    expect(words).toContain('New Kid in Town');
    expect(words).not.toContain('We use cookies');
  });
});

describe('small things', () => {
  it('minutes: at least one, about 230 words a minute', () => {
    expect(minutes('few words')).toBe(1);
    expect(minutes('word '.repeat(2300))).toBe(10);
  });

  it('siteName drops www.', () => {
    expect(siteName('www.example.com')).toBe('example.com');
  });
});
