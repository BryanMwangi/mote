export const READER_ID = 'mote-reader';

// The colours are a reader theme's (ReaderTheme.swift, set by the reader's
// boost); without one, black on white.
export const READER_STYLE = `
html, body { background: var(--mote-ground, #fff) !important; margin: 0 !important; padding: 0 !important; }
#${READER_ID} { max-width: 38em; margin: 0 auto; padding: 72px 24px 160px;
  font: 400 18px/1.72 ui-serif, Georgia, "Times New Roman", serif; color: var(--mote-ink, #171717); }
#${READER_ID} h1 { font: 600 30px/1.24 -apple-system, BlinkMacSystemFont, sans-serif;
  margin: 0 0 8px; letter-spacing: -0.01em; }
#${READER_ID} .mote-from { font: 400 12px/1 -apple-system, sans-serif; color: var(--mote-muted, #a3a3a3);
  margin: 0 0 40px; text-transform: uppercase; letter-spacing: .06em; }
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
  display: block; max-width: 100%; overflow-x: auto; border: 0 !important; background: none !important;
  scrollbar-width: thin; scrollbar-color: transparent transparent; }
#${READER_ID} table:hover { scrollbar-color: color-mix(in srgb, currentColor 30%, transparent) transparent; }
#${READER_ID} table *:not(img) { background: none !important; color: inherit !important; border: 0 !important; }
#${READER_ID} table a { color: var(--mote-link, inherit) !important; }
#${READER_ID} th, #${READER_ID} td { padding: .55em .9em .55em 0; vertical-align: top; text-align: start !important; }
#${READER_ID} tr + tr > th, #${READER_ID} tr + tr > td,
#${READER_ID} thead + tbody > tr > th, #${READER_ID} thead + tbody > tr > td {
  border-top: 1px solid color-mix(in srgb, currentColor 14%, transparent) !important; }
#${READER_ID} th { font-weight: 600; }
#${READER_ID} caption { font-weight: 600; margin-bottom: .6em; text-align: start; }
#${READER_ID} blockquote { margin: 1.6em 0; padding-left: 1.2em; border-left: 2px solid color-mix(in srgb, currentColor 18%, transparent);
  color: color-mix(in srgb, currentColor 75%, transparent); }
`;
