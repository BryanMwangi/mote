export const READER_ID = 'mote-reader';

// The colours are a reader theme's (ReaderTheme.swift, set by the reader's
// boost); without one, black on white.
export const READER_STYLE = `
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
