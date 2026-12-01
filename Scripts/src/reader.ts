// Reading mode: the page's article, found by Mozilla's Readability (as
// Firefox's reader view finds it; Apache-2.0, Copyright (c) 2010 Arc90 Inc
// and Mozilla), as a page of its own, which Mote shows over the page
// (Reader.swift). The page itself is left as it is.

import { Readability } from '@mozilla/readability';
import {
  arrangeGalleries,
  linkedData,
  markHidden,
  minutes,
  OVERLAYS,
  prepare,
  resolveImages,
  siteName,
  unmark,
} from './reader/article';
import { READER_ID, READER_STYLE } from './reader/style';

/** Readability's reading of a copy of the page, as the page shows it. */
function parse(): ReturnType<Readability<string>['parse']> {
  const root = document.body;
  if (!root) return null;
  resolveImages(root);
  markHidden(root);
  const copy = document.cloneNode(true) as Document;
  unmark(root);
  prepare(copy);
  return readOf(copy);
}

/** Readability's reading of `copy`, without what's over the page (a cookie notice); null for too little to read. */
function readOf(copy: Document): ReturnType<Readability<string>['parse']> {
  for (const overlay of copy.querySelectorAll(OVERLAYS)) overlay.remove();
  const read = new Readability(copy, { charThreshold: 400 }).parse();
  return read && (read.textContent || '').trim().length >= 300 ? read : null;
}

/** Letters and digits only, to compare names however they're written. */
const plain = (text: string): string => text.toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');

/** A title without the site's name it often ends with ("Lyon - Wikipedia", "flex – MDN"). */
function headline(title: string, site: string): string {
  const parts = title.split(/\s+[-|–—·]\s+/);
  const names = plain(site + location.host);
  while (parts.length > 1 && names.includes(plain(parts[parts.length - 1] ?? ''))) parts.pop();
  return parts.join(' – ').trim();
}

/** The article under its publisher, headline and byline; null when there is none. */
function reading(): { title: string; container: HTMLElement } | null {
  const read = parse();
  if (!read?.content) return null;
  const container = document.createElement('div');
  container.id = READER_ID;
  container.innerHTML = read.content;
  arrangeGalleries(container);

  // The page's own data where Readability found none.
  const data = linkedData(document);
  const site = read.siteName || data.publisher || siteName(location.host);
  const title = headline(read.title || document.title, site);
  const source = document.createElement('p');
  source.className = 'mote-from';
  source.textContent = site;
  const heading = document.createElement('h1');
  heading.textContent = title;
  const byline = document.createElement('p');
  byline.className = 'mote-byline';
  const when = read.publishedTime || data.published;
  const published = when ? new Date(when) : null;
  const date =
    published && !Number.isNaN(published.getTime())
      ? published.toLocaleDateString(undefined, { year: 'numeric', month: 'short', day: 'numeric' })
      : '';
  // A byline that's a heading ("About the author") isn't a name.
  const author = [read.byline?.trim(), data.author].find((name) => name && !/^about\b/i.test(name)) ?? '';
  byline.textContent = [author, date, `${minutes(read.textContent || '')} min read`]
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
 * The article's text, read without changing the page: Readability reads a
 * copy. Falls back to the page's whole text when nothing reads like an
 * article (an app's page).
 */
export function text(): string {
  let read = '';
  if (document.body) {
    read = tidy(readOf(document.cloneNode(true) as Document)?.textContent ?? '');
  }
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
