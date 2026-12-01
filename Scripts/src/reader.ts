// Reading mode: the page's main article as a page of its own, which Mote
// shows over the page (Reader.swift). The page itself is left as it is.

import {
  about,
  articleTitle,
  cleanArticle,
  findArticle,
  markHidden,
  minutes,
  OVERLAYS,
  resolveImages,
  unmark,
} from './reader/article';
import { READER_ID, READER_STYLE } from './reader/style';

/** The article, cleaned, under its headline and site; null when there is none. */
function reading(): { title: string; container: HTMLElement } | null {
  const article = findArticle(document);
  if (!article) return null;

  resolveImages(article);
  const title = articleTitle(document, article);

  markHidden(article);
  const container = document.createElement('div');
  container.id = READER_ID;
  container.innerHTML = article.innerHTML;
  unmark(article);
  cleanArticle(container);
  // Who published it over the headline; who wrote it, when, and how long it takes under it.
  const told = about(document);
  dropOwnHeading(container, title, told.author);
  const source = document.createElement('p');
  source.className = 'mote-from';
  source.textContent = told.publisher;
  const heading = document.createElement('h1');
  heading.textContent = title;
  const byline = document.createElement('p');
  byline.className = 'mote-byline';
  const date = told.published?.toLocaleDateString(undefined, {
    year: 'numeric',
    month: 'short',
    day: 'numeric',
  });
  byline.textContent = [told.author, date, `${minutes(container.textContent || '')} min read`]
    .filter(Boolean)
    .join(' · ');
  container.prepend(source, heading, byline);
  return { title, container };
}

/**
 * The page's article as a document of its own, for Mote to show over the
 * page; null when there's nothing to read. Addresses in it resolve against
 * the article's own.
 */
export function page(): string | null {
  const read = reading();
  if (!read) return null;
  const made = document.implementation.createHTMLDocument(read.title);
  const lang = document.documentElement.lang;
  if (lang) made.documentElement.lang = lang;
  const charset = made.createElement('meta');
  charset.setAttribute('charset', 'utf-8');
  const viewport = made.createElement('meta');
  viewport.name = 'viewport';
  viewport.content = 'width=device-width, initial-scale=1';
  const base = made.createElement('base');
  base.href = location.href.split('#')[0] ?? location.href;
  const style = made.createElement('style');
  style.textContent = READER_STYLE;
  made.head.prepend(charset, viewport, base);
  made.head.append(style);
  made.body.append(made.importNode(read.container, true));
  return '<!doctype html>\n' + made.documentElement.outerHTML;
}

/**
 * The article's text, read without changing the page: the same scoring as
 * reading mode finds the article, but it is cleaned on a copy, so the page the
 * person is looking at stays where it is. Falls back to the page's whole text
 * when nothing reads like an article.
 */
export function text(): string {
  const article = findArticle(document);
  let read = '';
  if (article) {
    const copy = article.cloneNode(true) as Element;
    cleanArticle(copy);
    read = tidy(copy.textContent ?? '');
  }
  // An app's page reads as little prose: then all of it, without what's over it.
  if (read.length >= 200 || !document.body) return read;
  const page = document.body.cloneNode(true) as HTMLElement;
  for (const overlay of page.querySelectorAll(OVERLAYS)) overlay.remove();
  for (const noise of page.querySelectorAll('script, style, noscript, template')) noise.remove();
  const whole = tidy(page.innerText || page.textContent || '');
  return whole.length > read.length ? whole : read;
}

function tidy(words: string): string {
  return words
    .replace(/[ \t]+/g, ' ')
    .replace(/(\n\s*){3,}/g, '\n\n')
    .trim();
}

/** Letters only, so the same words match however they're typed. */
const plain = (text: string): string =>
  text
    .toLowerCase()
    .replace(/[\u2018\u2019\u201c\u201d'"]/g, '')
    .replace(/\s+/g, ' ')
    .trim();

/**
 * The article's own heading block, which the reader's heading replaces: the
 * headline, a short kicker just over it, and lines that only name the author
 * (with a date), before the first real paragraph. The subtitle stays.
 */
function dropOwnHeading(container: Element, title: string, author: string): void {
  const wanted = plain(title);
  const heading = [...container.querySelectorAll('h1')].find((h1) => plain(h1.textContent || '') === wanted);
  if (heading) {
    const kicker = heading.previousElementSibling;
    if (kicker && (kicker.textContent || '').trim().length < 60 && !kicker.querySelector('img, picture'))
      kicker.remove();
    heading.remove();
  }
  if (!author) return;
  const opening = [...container.querySelectorAll('p')].find((p) => (p.textContent || '').length > 200);
  const name = plain(author);
  const lines = [...container.querySelectorAll('p, div, span, address')].filter((element) => {
    if (opening && !(element.compareDocumentPosition(opening) & Node.DOCUMENT_POSITION_FOLLOWING))
      return false;
    const text = plain(element.textContent || '');
    return text.includes(name) && text.length < name.length + 60 && !element.querySelector('img, picture');
  });
  // The outermost of them, so a line and its parts go together.
  for (const line of lines) if (!lines.some((other) => other !== line && other.contains(line))) line.remove();
}
