import { beforeEach, describe, expect, it } from 'vitest';
import {
  about,
  articleTitle,
  cleanArticle,
  arrangeGalleries,
  findArticle,
  markHidden,
  minutes,
  proseScore,
  resolveImages,
  siteName,
  unmark,
} from '../src/reader/article';
import { page, text } from '../src/reader';

const paragraph = `<p>${'Mote keeps the article and drops what was arranged around it. '.repeat(3)}</p>`;
const article = `<article id="story"><h1>The headline</h1>${paragraph.repeat(4)}</article>`;

function element(html: string): Element {
  const container = document.createElement('div');
  container.innerHTML = html;
  return container;
}

describe('proseScore', () => {
  it('is zero with fewer than two paragraphs', () => {
    expect(proseScore(element(paragraph))).toBe(0);
  });

  it('is zero with too little text', () => {
    expect(proseScore(element('<p>Short.</p><p>Also short.</p>'))).toBe(0);
  });

  it('is penalized by how much of its text is links', () => {
    const plain = proseScore(element(paragraph.repeat(4)));
    const linked = proseScore(
      element(paragraph.repeat(4) + '<a href="/">A related story elsewhere</a>'.repeat(40)),
    );
    expect(plain).toBeGreaterThan(0);
    expect(linked).toBeLessThan(plain / 4);
  });
});

describe('findArticle', () => {
  beforeEach(() => {
    document.body.innerHTML = '';
  });

  it('picks the element with the most prose over a link rail', () => {
    document.body.innerHTML = `<nav>${'<a href="/">Link</a>'.repeat(30)}</nav>${article}<aside>${paragraph.repeat(3)}${'<a href="/r">Related</a>'.repeat(20)}</aside>`;
    expect(findArticle(document)?.id).toBe('story');
  });

  it('takes the whole article when each section is its own element, links and all', () => {
    const linkedParagraph = `<p>${'Lyon lies where the <a href="/wiki/Rh">Rhône</a> meets the <a href="/wiki/S">Saône</a>, south of Paris. '.repeat(3)}</p>`;
    const sections = Array.from({ length: 5 }, (_, i) => {
      // The last section is the plainest: it alone would score best by link count.
      const body = i === 4 ? paragraph.repeat(2) : linkedParagraph.repeat(3);
      return `<section id="s${i}"><h2>Part ${i}</h2>${body}</section>`;
    }).join('');
    document.body.innerHTML = `<nav>${'<a href="/">Link</a>'.repeat(30)}</nav><div class="mw-parser-output" id="whole">${sections}</div>`;
    expect(findArticle(document)?.id).toBe('whole');
  });

  it('finds nothing on a page without prose', () => {
    document.body.innerHTML = '<p>Short.</p><a href="/">Home</a>';
    expect(findArticle(document)).toBeNull();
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

describe('cleanArticle', () => {
  it('removes clutter, keeps video players and drops other frames and empty images', () => {
    const container = element(`
      <p>Text</p><nav>Menu</nav><button>Share</button><div aria-hidden="true">Hidden</div>
      <iframe src="https://www.youtube.com/embed/x" width="560" height="315"></iframe>
      <iframe src="https://ads.example.com/frame"></iframe>
      <img src=""><img src="data:image/png;base64,AAAA"><img src="https://example.com/photo.jpg">`);
    cleanArticle(container);
    expect(container.querySelector('nav, button, [aria-hidden]')).toBeNull();
    const frames = [...container.querySelectorAll('iframe')];
    expect(frames.map((frame) => frame.getAttribute('src'))).toEqual(['https://www.youtube.com/embed/x']);
    expect(frames[0]?.hasAttribute('width')).toBe(false);
    expect([...container.querySelectorAll('img')].map((image) => image.getAttribute('src'))).toEqual([
      'https://example.com/photo.jpg',
    ]);
  });
});

describe('articleTitle and siteName', () => {
  it('prefers the headline over the document title', () => {
    document.title = 'Page title';
    document.body.innerHTML = '<h1>  The headline  </h1>';
    expect(articleTitle(document)).toBe('The headline');
    document.body.innerHTML = '';
    expect(articleTitle(document)).toBe('Page title');
  });

  it('drops www. from the host', () => {
    expect(siteName('www.example.com')).toBe('example.com');
    expect(siteName('news.example.com')).toBe('news.example.com');
  });
});

describe('text', () => {
  beforeEach(() => {
    document.body.innerHTML = '';
  });

  it('reads the article, leaving the page where it is', () => {
    document.body.innerHTML = `<nav>${'<a href="/">Link</a>'.repeat(30)}</nav>${article}<aside>${paragraph.repeat(3)}${'<a href="/r">Related</a>'.repeat(20)}</aside>`;
    const before = document.body.innerHTML;
    const read = text();
    expect(read).toContain('Mote keeps the article');
    expect(read).not.toContain('Related');
    expect(read).not.toContain('Link');
    expect(document.body.innerHTML).toBe(before);
  });

  it('falls back to the whole page when nothing reads like an article', () => {
    document.body.innerHTML = '<p>Short.</p><a href="/">Home</a>';
    expect(text()).toContain('Short.');
    expect(text()).toContain('Home');
  });
});

describe('text past a cookie notice', () => {
  it('reads the page, not the dialog over it', () => {
    document.body.innerHTML = `
      <div id="onetrust-banner" role="dialog"><p>${'We use cookies to improve your experience and for marketing. '.repeat(8)}</p></div>
      <main><h1>Hotel California</h1><p>Eagles · 1976</p><ol><li>Hotel California</li><li>New Kid in Town</li><li>Life in the Fast Lane</li></ol></main>`;
    const read = text();
    expect(read).toContain('New Kid in Town');
    expect(read).not.toContain('We use cookies');
  });
});

describe('page', () => {
  it("is the article as a document of its own, marked, its addresses the page's", () => {
    document.body.innerHTML = `<nav>${'<a href="/">Link</a>'.repeat(30)}</nav>${article}`;
    const made = page();
    expect(made).toBeTruthy();
    const read = new DOMParser().parseFromString(made ?? '', 'text/html');
    expect(read.querySelector('base')?.getAttribute('href')).toBe(location.href.split('#')[0]);
    expect(read.querySelector('#mote-reader')?.textContent).toContain('Mote keeps the article');
    expect(read.querySelector('nav')).toBeNull();
    // The page itself is left as it was.
    expect(document.querySelector('nav')).not.toBeNull();
  });

  it('is null on a page without prose', () => {
    document.body.innerHTML = '<p>Short.</p>';
    expect(page()).toBeNull();
  });
});

describe("cleanArticle, the site's controls and layout", () => {
  it("drops edit links, a collapsed table's toggle and the site's layout, keeping hidden rows", () => {
    const container = element(`
      <h2>History <span class="mw-editsection">[<a href="?action=edit">edit</a>]</span></h2>
      <p><a href="https://github.com/x/edit/main/a.md">Edit this page on GitHub</a> <a href="/wiki/Edit">Editing</a></p>
      <table class="mw-collapsible" style="width: 150px" width="150"><tr><th>Month <button class="mw-collapsible-toggle">show</button></th></tr>
      <tr style="display: none;"><td bgcolor="#fff" align="center">Jan</td></tr></table>`);
    cleanArticle(container);
    expect(container.querySelector('.mw-editsection')).toBeNull();
    expect(container.textContent).not.toContain('Edit this page');
    expect(container.textContent).toContain('Editing');
    expect(container.querySelector('.mw-collapsible-toggle')).toBeNull();
    expect(container.querySelectorAll('[style], [width], [bgcolor], [align]').length).toBe(0);
    expect(container.querySelector('td')?.textContent).toBe('Jan');
  });
});

describe('about', () => {
  it("reads the publisher, author and date from the page's structured data", () => {
    document.head.innerHTML = `<script type="application/ld+json">${JSON.stringify({
      '@type': 'Article',
      author: { '@type': 'Organization', name: 'Contributors to Wikimedia projects' },
      publisher: { name: 'Wikimedia Foundation, Inc.' },
      datePublished: '2001-08-16T20:45:13Z',
    })}</script>`;
    const told = about(document);
    expect(told.publisher).toBe('Wikimedia Foundation, Inc.');
    expect(told.author).toBe('Contributors to Wikimedia projects');
    expect(told.published?.getUTCFullYear()).toBe(2001);
  });

  it('falls back to meta tags, then the site', () => {
    document.head.innerHTML =
      '<meta name="author" content="Ada"><meta property="article:published_time" content="nonsense">';
    const told = about(document);
    expect(told.author).toBe('Ada');
    expect(told.published).toBeNull();
    expect(told.publisher).toBe(location.host.replace(/^www\./, ''));
  });
});

describe('minutes', () => {
  it('is at least one, and about 230 words a minute', () => {
    expect(minutes('few words')).toBe(1);
    expect(minutes('word '.repeat(2300))).toBe(10);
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

  it("keeps hidden things hidden once the site's styles go, but a collapsed table's rows show", () => {
    const container = element(`<div style="display:none">City in France</div><p>Lyon</p>
      <table><tr><th>Month</th></tr><tr style="display: none"><td>Jan</td></tr><tr hidden><td>Feb</td></tr></table>`);
    cleanArticle(container);
    expect(container.textContent).not.toContain('City in France');
    expect(container.textContent).toContain('Jan');
    expect(container.querySelectorAll('tr[hidden]').length).toBe(0);
    expect(container.textContent).toContain('Feb');
  });
});

describe('arrangeGalleries, sizes', () => {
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

describe('pages that read differently', () => {
  beforeEach(() => {
    document.head.innerHTML = '';
    document.body.innerHTML = '';
  });

  it('reads an essay written with line breaks', () => {
    const essay =
      'Great work comes from curiosity, delight and the desire to do something impressive. '.repeat(3);
    document.body.innerHTML = `<table><tr><td><img src="nav.gif"></td><td id="essay"><font>${`${essay}<br><br>`.repeat(6)}</font></td></tr></table>`;
    expect(findArticle(document)?.id).toBe('essay');
  });

  it('reads a book whose paragraphs are straight in its body', () => {
    document.body.innerHTML = `<h1>Pride and Prejudice</h1>${paragraph.repeat(8)}<div><p>Contents</p><p>Chapter 1</p></div>`;
    expect(findArticle(document)).toBe(document.body);
  });

  it("takes the headline from the page's data, or its title without the site", () => {
    document.head.innerHTML =
      '<title>Mistakes - by Scott - Astral Codex Ten</title><meta property="og:site_name" content="Astral Codex Ten">';
    document.body.innerHTML = '<h1>Astral Codex Ten</h1>';
    expect(articleTitle(document, document.createElement('div'))).toBe('Astral Codex Ten');
    document.head.innerHTML += `<script type="application/ld+json">${JSON.stringify({ '@type': 'NewsArticle', headline: 'Mistakes' })}</script>`;
    expect(articleTitle(document)).toBe('Mistakes');
    document.head.innerHTML =
      '<title>GitHub - rust-lang/rust: Empowering everyone</title><meta property="og:site_name" content="GitHub">';
    document.body.innerHTML = '';
    expect(articleTitle(document)).toBe('rust-lang/rust: Empowering everyone');
  });

  it('leaves out newsletter, ad and bio boxes, but not a long section that happens to be named so', () => {
    const container = element(`<p>Story.</p>
      <div class="newsletter-signup"><p>Weekly tips. Trusted by 182,000+ folks.</p></div>
      <div class="duet--ad--native">This is the title for the native ad</div>
      <div class="author-bio">Cosima has been an editor since 2013.</div>
      <section class="related-history">${paragraph.repeat(4)}</section>`);
    cleanArticle(container);
    expect(container.textContent).not.toContain('Weekly tips');
    expect(container.textContent).not.toContain('native ad');
    expect(container.textContent).not.toContain('Cosima');
    expect(container.querySelector('.related-history')).not.toBeNull();
  });

  it("leaves out what the page's stylesheet hides, marked while it stands", () => {
    document.head.innerHTML = '<style>.mobile-only { display: none }</style>';
    document.body.innerHTML = `<article><p class="mobile-only">The dek, again.</p>${paragraph.repeat(4)}</article>`;
    const article = document.querySelector('article') as Element;
    markHidden(article);
    const copy = article.cloneNode(true) as Element;
    unmark(article);
    cleanArticle(copy);
    expect(copy.textContent).not.toContain('The dek, again');
    expect(article.querySelector('[data-mote-hidden]')).toBeNull();
  });
});

describe('cleanArticle, drawings', () => {
  it("keeps an inline drawing's sizes, so an icon stays an icon", () => {
    const container = element(
      '<p>Story</p><svg width="16" height="16"><rect width="8" height="8"></rect></svg>',
    );
    cleanArticle(container);
    expect(container.querySelector('svg')?.getAttribute('width')).toBe('16');
    expect(container.querySelector('rect')?.getAttribute('height')).toBe('8');
  });
});

describe('page, its own heading', () => {
  it("drops the article's heading, kicker and byline for the reader's, keeping the subtitle", () => {
    document.head.innerHTML = `<script type="application/ld+json">${JSON.stringify({
      '@type': 'NewsArticle',
      headline: "After 15 months, I won't go back",
      author: { name: 'Nick Indge' },
    })}</script>`;
    document.body.innerHTML = `<article><header><div>Alt Android</div><h1>After 15 months, I won’t go back</h1>
      <p>It’s not for everyone.</p><div><a href="/a">Nick Indge</a> – 30 Nov 2026 15:00 |</div></header>${paragraph.repeat(4)}</article>`;
    const read = new DOMParser()
      .parseFromString(page() ?? '', 'text/html')
      .querySelector('#mote-reader') as Element;
    expect(read.querySelectorAll('h1').length).toBe(1);
    expect(read.textContent).not.toContain('Alt Android');
    expect(read.textContent).not.toContain('15:00');
    expect(read.textContent).toContain('It’s not for everyone.');
    expect(read.querySelector('.mote-byline')?.textContent).toContain('Nick Indge');
  });
});
