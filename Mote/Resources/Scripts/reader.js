// Generated from Scripts/src/reader.ts by `pnpm build`. Do not edit.
var moteReader = (function(exports) {

Object.defineProperty(exports, Symbol.toStringTag, { value: 'Module' });
//#region src/reader/article.ts
/** Containers that may hold the article, scored by `proseScore`. */
	const CANDIDATES = "article, main, [role=\"main\"], .post, .entry, .article, .content, #content, div, section";
	/** Everything arranged around the words rather than part of them. Headers stay: the opening image often lives there. */
	const CLUTTER = "script,style,noscript,form,nav,aside,footer,button,input,select,textarea,[role=\"complementary\"],[role=\"navigation\"],[role=\"banner\"],[aria-hidden=\"true\"]";
	/** Attributes lazy-loading libraries keep the real image address in. */
	const LAZY_SOURCES = [
		"data-src",
		"data-original",
		"data-lazy-src",
		"data-lazy",
		"data-full-src",
		"data-hi-res-src",
		"data-image",
		"data-echo"
	];
	/** Video players whose embeds are part of an article; every other frame is dropped. */
	const VIDEO_PLAYERS = /youtube|youtu\.be|vimeo|dailymotion|loom\.com|streamable|wistia|ted\.com/i;
	/**
	* How much readable prose an element holds: its paragraph text, less as more of
	* its words are links. Navigation, related-content rails and comments are
	* mostly links; prose with links in it (an encyclopedia's) is mostly not, so the
	* element holding all of an article wins over its least-linked section.
	*/
	function proseScore(element) {
		const paragraphs = element.querySelectorAll("p");
		if (paragraphs.length < 2) return 0;
		let letters = 0;
		for (const paragraph of paragraphs) letters += (paragraph.innerText || paragraph.textContent || "").length;
		if (letters < 400) return 0;
		const all = (element.textContent || "").length;
		let linked = 0;
		for (const link of element.querySelectorAll("a")) linked += (link.textContent || "").length;
		const prose = 1 - Math.min(linked / Math.max(all, 1), 1);
		return letters * prose * prose;
	}
	/** The element with the most prose, or null when nothing reads like an article. */
	/** Dialogs and banners over the page (a cookie notice), never its article. */
	const OVERLAYS = "dialog, [role=\"dialog\"], [role=\"alertdialog\"], [aria-modal=\"true\"], [id*=\"cookie\" i], [class*=\"cookie\" i], [id*=\"consent\" i], [class*=\"consent\" i], [id*=\"onetrust\" i]";
	function findArticle(document) {
		let best = null;
		let bestScore = 0;
		for (const candidate of document.querySelectorAll(CANDIDATES)) {
			if (candidate.closest("dialog, [role=\"dialog\"], [role=\"alertdialog\"], [aria-modal=\"true\"], [id*=\"cookie\" i], [class*=\"cookie\" i], [id*=\"consent\" i], [class*=\"consent\" i], [id*=\"onetrust\" i]")) continue;
			const score = proseScore(candidate);
			if (score > bestScore) {
				bestScore = score;
				best = candidate;
			}
		}
		return best;
	}
	/**
	* Writes each image's real address into `src` while the original page still
	* stands: `currentSrc` is what the browser chose after srcset and <picture>, and
	* lazy loaders keep the real address in data attributes behind a placeholder.
	*/
	function resolveImages(article) {
		for (const image of article.querySelectorAll("img")) {
			image.setAttribute("loading", "eager");
			let source = image.currentSrc || image.getAttribute("src") || "";
			if (!source || source.startsWith("data:image") || image.naturalWidth <= 2) {
				const lazy = LAZY_SOURCES.map((name) => image.getAttribute(name)).find(Boolean);
				if (lazy) source = lazy;
			}
			if (source) image.setAttribute("src", source);
			const width = image.naturalWidth || Number(image.getAttribute("width")) || 0;
			const height = image.naturalHeight || Number(image.getAttribute("height")) || 0;
			if (width > 2 && height > 2) {
				image.setAttribute("data-mote-ratio", String(width / height));
				image.setAttribute("data-mote-height", String(height));
			}
			const lazySet = image.getAttribute("data-srcset");
			if (lazySet && !image.getAttribute("srcset")) image.setAttribute("srcset", lazySet);
		}
	}
	/** The site's own layout, which the reader lays out again: fixed widths, colours, and what its scripts hid (a collapsed table's rows). */
	const LAYOUT = [
		"style",
		"width",
		"height",
		"align",
		"valign",
		"bgcolor",
		"border",
		"cellpadding",
		"cellspacing"
	];
	/** Controls for the site, not the article: edit links and a collapsed table's toggle. */
	const CONTROLS = ".mw-editsection, .mw-collapsible-toggle, .editsection, [class*=\"edit-link\" i], [class*=\"edit-page\" i]";
	const EDIT = /^\W*(edit|edit (this|source|page|section)|edit (this page )?on github|suggest an? edits?|improve this page)\W*$/i;
	/** Removes clutter, the site's controls and layout, frames that aren't video players, and images with no source. */
	function cleanArticle(container) {
		for (const element of container.querySelectorAll(CLUTTER)) element.remove();
		for (const element of container.querySelectorAll(CONTROLS)) element.remove();
		for (const link of container.querySelectorAll("a")) if (EDIT.test((link.textContent || "").trim())) link.remove();
		for (const element of container.querySelectorAll("[hidden], [style*=\"display:none\" i], [style*=\"display: none\" i]")) if (element.tagName === "TR" || element.tagName === "TBODY") element.removeAttribute("hidden");
		else element.remove();
		for (const element of [container, ...container.querySelectorAll("*")]) for (const name of LAYOUT) element.removeAttribute(name);
		arrangeGalleries(container);
		for (const frame of container.querySelectorAll("iframe")) {
			const source = frame.getAttribute("src") || frame.getAttribute("data-src") || "";
			if (VIDEO_PLAYERS.test(source)) {
				frame.setAttribute("src", source);
				frame.removeAttribute("height");
				frame.removeAttribute("width");
			} else frame.remove();
		}
		for (const image of container.querySelectorAll("img")) {
			const source = image.getAttribute("src") || "";
			if (!source || source.startsWith("data:image")) image.remove();
		}
	}
	/** The page's own headline, or its title. */
	function articleTitle(document) {
		return document.querySelector("h1")?.innerText.trim() || document.title;
	}
	/** The host a page came from, without `www.`. */
	function siteName(host) {
		return host.replace(/^www\./, "");
	}
	/** Names in schema.org's shapes: a string, `{ name }`, or a list of either. */
	function names(value) {
		if (typeof value === "string") return value;
		if (Array.isArray(value)) return value.map(names).filter(Boolean).join(", ");
		if (value && typeof value === "object" && "name" in value) return names(value.name);
		return "";
	}
	/** The page's structured data (JSON-LD) for its article, when it has some. */
	function linkedData(document) {
		for (const script of document.querySelectorAll("script[type=\"application/ld+json\"]")) try {
			const data = JSON.parse(script.textContent || "");
			const article = (Array.isArray(data) ? data : [data, ...data?.["@graph"] ?? []]).find((item) => /Article|Posting|Report/i.test(String(item?.["@type"] ?? "")));
			if (article) return article;
		} catch {}
		return {};
	}
	const meta = (document, selector) => document.querySelector(selector)?.getAttribute("content")?.trim() ?? "";
	function about(document) {
		const data = linkedData(document);
		const when = String(data["datePublished"] ?? "") || meta(document, "meta[property=\"article:published_time\"]") || document.querySelector("time[datetime]")?.getAttribute("datetime") || "";
		const date = when ? new Date(when) : null;
		return {
			publisher: names(data["publisher"]) || meta(document, "meta[property=\"og:site_name\"]") || siteName(location.host),
			author: names(data["author"]) || meta(document, "meta[name=\"author\"]"),
			published: date && !Number.isNaN(date.getTime()) ? date : null
		};
	}
	/** Minutes to read `words` at an unhurried pace, at least one. */
	function minutes(words) {
		return Math.max(1, Math.round(words.split(/\s+/).filter(Boolean).length / 230));
	}
	/**
	* Pictures the site set side by side with fixed widths (a montage, a row of
	* figures): any element whose children are two or more pictures, each with
	* at most a caption, is a row sharing the column's width.
	*/
	function arrangeGalleries(container) {
		for (const element of container.querySelectorAll("*")) {
			const children = [...element.children];
			if (children.length < 2) continue;
			if (!children.every((child) => (child.tagName === "IMG" ? 1 : child.querySelectorAll("img").length) === 1 && (child.textContent || "").trim().length < 160)) continue;
			element.classList.add("mote-gallery");
			const images = children.map((child) => child.tagName === "IMG" ? child : child.querySelector("img"));
			const ratios = images.map((image) => Number(image?.getAttribute("data-mote-ratio")));
			const heights = images.map((image) => Number(image?.getAttribute("data-mote-height")));
			if (!ratios.every((ratio) => ratio > 0) || !heights.every((height) => height > 0)) continue;
			children.forEach((child, i) => child.style.setProperty("flex", `${ratios[i]} 1 0`));
			const widest = ratios.reduce((sum, ratio) => sum + ratio, 0) * Math.min(...heights) * 2;
			element.style.setProperty("max-width", `${Math.round(widest)}px`);
		}
	}

//#endregion
//#region src/reader/style.ts
	const READER_ID = "mote-reader";
	const READER_STYLE = `
html, body { background: var(--mote-ground, #fff) !important; margin: 0 !important; padding: 0 !important; }
#${READER_ID} { max-width: 38em; margin: 0 auto; padding: 72px 24px 160px;
  font: 400 18px/1.72 ui-serif, Georgia, "Times New Roman", serif; color: var(--mote-ink, #171717); }
#${READER_ID} h1 { font: 700 40px/1.15 ui-serif, Georgia, serif; margin: 0 0 14px; letter-spacing: -0.015em; }
#${READER_ID} .mote-from { font: 500 13px/1.3 -apple-system, sans-serif; color: var(--mote-muted, #8e8e93);
  margin: 0 0 12px; text-transform: uppercase; letter-spacing: .08em; }
#${READER_ID} .mote-byline { font: 400 15px/1.5 -apple-system, sans-serif; color: var(--mote-muted, #8e8e93); margin: 0 0 44px; }
#${READER_ID} p { margin: 0 0 1.35em; }
#${READER_ID} img, #${READER_ID} video, #${READER_ID} iframe { max-width: 100%;
  height: auto; border-radius: 6px; margin: 1.6em 0; display: block; }
#${READER_ID} iframe { width: 100%; aspect-ratio: 16/9; height: auto; border: 0; }
#${READER_ID} figure { margin: 1.8em 0; }
#${READER_ID} figcaption { font: 400 13px/1.5 -apple-system, sans-serif; color: var(--mote-muted, #a3a3a3); margin-top: .6em; }
#${READER_ID} a { color: var(--mote-link, var(--mote-ink, #171717)); text-underline-offset: 3px; }
#${READER_ID} h2, #${READER_ID} h3 { font: 600 20px/1.3 -apple-system, sans-serif; margin: 2em 0 .6em; }
#${READER_ID} pre, #${READER_ID} code { font-family: ui-monospace, monospace; font-size: 14px; }
#${READER_ID} pre { background: color-mix(in srgb, currentColor 6%, transparent); padding: 14px; border-radius: 8px; overflow: auto; }
#${READER_ID} table { border-collapse: collapse; margin: 1.6em 0; font-size: .9em; line-height: 1.5;
  display: block; max-width: 100%; overflow-x: auto; border: 0 !important; background: none !important; }
/* Thin, without a track, in the theme's colours; a wide table's shows only under the pointer. */
::-webkit-scrollbar { width: 10px; height: 10px; background: transparent; }
::-webkit-scrollbar-track, ::-webkit-scrollbar-corner { background: transparent; }
::-webkit-scrollbar-thumb { border-radius: 10px; border: 3px solid transparent; background-clip: content-box;
  background-color: color-mix(in srgb, var(--mote-ink, #171717) 28%, transparent); }
#${READER_ID} table::-webkit-scrollbar-thumb { background-color: transparent; }
#${READER_ID} table:hover::-webkit-scrollbar-thumb { background-color: color-mix(in srgb, var(--mote-ink, #171717) 28%, transparent); }
#${READER_ID} table *:not(img) { background: none !important; color: inherit !important; border: 0 !important; }
#${READER_ID} table a { color: var(--mote-link, inherit) !important; }
#${READER_ID} th, #${READER_ID} td { padding: .55em .9em .55em 0; vertical-align: top; text-align: start !important; }
#${READER_ID} tr + tr > th, #${READER_ID} tr + tr > td,
#${READER_ID} thead + tbody > tr > th, #${READER_ID} thead + tbody > tr > td {
  border-top: 1px solid color-mix(in srgb, currentColor 14%, transparent) !important; }
#${READER_ID} th { font-weight: 600; }
#${READER_ID} caption { font-weight: 600; margin-bottom: .6em; text-align: start; }
#${READER_ID} .mote-gallery { display: flex; gap: 10px; margin: 1.2em 0; align-items: flex-start; }
#${READER_ID} .mote-gallery > * { flex: 1 1 0; min-width: 0; margin: 0; }
#${READER_ID} .mote-gallery img { width: 100%; height: auto; margin: 0 0 .45em; }
#${READER_ID} .mote-gallery, #${READER_ID} .mote-gallery * { font-size: 13px; line-height: 1.45; }
#${READER_ID} blockquote { margin: 1.6em 0; padding-left: 1.2em; border-left: 2px solid color-mix(in srgb, currentColor 18%, transparent);
  color: color-mix(in srgb, currentColor 75%, transparent); }
`;

//#endregion
//#region src/reader.ts
/** The article, cleaned, under its headline and site; null when there is none. */
	function reading() {
		const article = findArticle(document);
		if (!article) return null;
		resolveImages(article);
		const title = articleTitle(document);
		const container = document.createElement("div");
		container.id = READER_ID;
		container.innerHTML = article.innerHTML;
		cleanArticle(container);
		const told = about(document);
		const source = document.createElement("p");
		source.className = "mote-from";
		source.textContent = told.publisher;
		const heading = document.createElement("h1");
		heading.textContent = title;
		const byline = document.createElement("p");
		byline.className = "mote-byline";
		const date = told.published?.toLocaleDateString(void 0, {
			year: "numeric",
			month: "short",
			day: "numeric"
		});
		byline.textContent = [
			told.author,
			date,
			`${minutes(container.textContent || "")} min read`
		].filter(Boolean).join(" · ");
		container.prepend(source, heading, byline);
		return {
			title,
			container
		};
	}
	/**
	* The page's article as a document of its own, for Mote to show over the
	* page; null when there's nothing to read. Addresses in it resolve against
	* the article's own.
	*/
	function page() {
		const read = reading();
		if (!read) return null;
		const made = document.implementation.createHTMLDocument(read.title);
		const lang = document.documentElement.lang;
		if (lang) made.documentElement.lang = lang;
		const charset = made.createElement("meta");
		charset.setAttribute("charset", "utf-8");
		const viewport = made.createElement("meta");
		viewport.name = "viewport";
		viewport.content = "width=device-width, initial-scale=1";
		const base = made.createElement("base");
		base.href = location.href.split("#")[0] ?? location.href;
		const style = made.createElement("style");
		style.textContent = READER_STYLE;
		made.head.prepend(charset, viewport, base);
		made.head.append(style);
		made.body.append(made.importNode(read.container, true));
		return "<!doctype html>\n" + made.documentElement.outerHTML;
	}
	/**
	* The article's text, read without changing the page: the same scoring as
	* reading mode finds the article, but it is cleaned on a copy, so the page the
	* person is looking at stays where it is. Falls back to the page's whole text
	* when nothing reads like an article.
	*/
	function text() {
		const article = findArticle(document);
		let read = "";
		if (article) {
			const copy = article.cloneNode(true);
			cleanArticle(copy);
			read = tidy(copy.textContent ?? "");
		}
		if (read.length >= 200 || !document.body) return read;
		const page = document.body.cloneNode(true);
		for (const overlay of page.querySelectorAll(OVERLAYS)) overlay.remove();
		for (const noise of page.querySelectorAll("script, style, noscript, template")) noise.remove();
		const whole = tidy(page.innerText || page.textContent || "");
		return whole.length > read.length ? whole : read;
	}
	function tidy(words) {
		return words.replace(/[ \t]+/g, " ").replace(/(\n\s*){3,}/g, "\n\n").trim();
	}

//#endregion
exports.page = page;
exports.text = text;
return exports;
})({});