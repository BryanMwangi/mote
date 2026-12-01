import { beforeEach, describe, expect, it } from 'vitest';
import {
  articleTitle,
  cleanArticle,
  findArticle,
  proseScore,
  resolveImages,
  siteName,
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
