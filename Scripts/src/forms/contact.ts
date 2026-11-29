// Contact fields: which ask for a name, an email, a phone or an address, and
// filling them from the person's card in Contacts when they pick it (forms.ts).

import { hasSize, setFieldValue } from './sign-in';

/** What a contact field asks for, as the person's card has it. */
export type ContactPart =
  | 'name'
  | 'given'
  | 'family'
  | 'email'
  | 'tel'
  | 'street'
  | 'city'
  | 'region'
  | 'postal'
  | 'country'
  | 'organization';

/** The card, part by part; missing parts aren't filled. */
export type ContactCard = Partial<Record<ContactPart, string>>;

/** The page's own `autocomplete` tokens, the plain way to say what a field wants. */
const TOKENS: Record<string, ContactPart> = {
  name: 'name',
  'given-name': 'given',
  'family-name': 'family',
  email: 'email',
  tel: 'tel',
  'tel-national': 'tel',
  'street-address': 'street',
  'address-line1': 'street',
  'address-level2': 'city',
  'address-level1': 'region',
  'postal-code': 'postal',
  country: 'country',
  'country-name': 'country',
  organization: 'organization',
};

/**
 * Else, what the field is called, by its name, id, placeholder or label, in
 * whole words: "capacity" isn't a city, nor a "statement" a state.
 */
const WORDS: [RegExp, ContactPart][] = [
  [/\b(first ?name|given ?name|forename|vorname|prénom)\b/, 'given'],
  [/\b(last ?name|family ?name|surname|nachname)\b/, 'family'],
  [/\be ?mail\b/, 'email'],
  [/\b(phone|mobile|tel|telephone)\b/, 'tel'],
  [/\b(post ?code|zip|zip ?code|postal)\b/, 'postal'],
  [/\b(city|town)\b/, 'city'],
  [/\b(state|province|county|region)\b/, 'region'],
  [/\bcountry\b/, 'country'],
  [/\b(address|street)\b/, 'street'],
  [/\b(company|organi[sz]ation|employer)\b/, 'organization'],
  [/\b(full ?name|your ?name)\b|^name$/, 'name'],
];

/** A label longer than this is a question or a sentence, not a field's name. */
const LABEL_MAX = 40;

/** Words apart and lowercase: `billingCity`, `billing_city` and "Billing city" alike. */
function words(text: string): string {
  return text
    .replace(/(\p{Ll})(\p{Lu})/gu, '$1 $2')
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .trim()
    .toLowerCase();
}

function described(field: HTMLInputElement | HTMLSelectElement): string {
  const label = (field.labels?.[0]?.textContent ?? field.getAttribute('aria-label') ?? '').trim();
  const placeholder = 'placeholder' in field ? field.placeholder : '';
  const parts = [field.name, field.id, placeholder.length <= LABEL_MAX ? placeholder : ''];
  if (label.length <= LABEL_MAX) parts.push(label);
  return parts.map(words).filter(Boolean).join(' | ');
}

/** What a field asks for of the person's details, or null. Never a password. */
export function contactPart(element: Element | null): ContactPart | null {
  if (
    !(
      element instanceof HTMLInputElement ||
      element instanceof HTMLSelectElement ||
      element instanceof HTMLTextAreaElement
    )
  ) {
    return null;
  }
  if (element instanceof HTMLInputElement && !['text', 'email', 'tel', 'search', ''].includes(element.type))
    return null;
  for (const token of (element.getAttribute('autocomplete') ?? '').toLowerCase().split(/\s+/)) {
    if (token === 'off' || token === 'new-password' || token === 'current-password') continue;
    if (TOKENS[token]) return TOKENS[token]!;
  }
  if (element instanceof HTMLInputElement && element.type === 'email') return 'email';
  if (element instanceof HTMLInputElement && element.type === 'tel') return 'tel';
  // A box to write in is the page's question, whatever its label says.
  if (element instanceof HTMLTextAreaElement) return null;
  return (
    WORDS.find(([pattern]) =>
      described(element)
        .split(' | ')
        .some((text) => pattern.test(text)),
    )?.[1] ?? null
  );
}

/** A field's value from the card: a full name split where the page asks for parts. */
function valueFor(part: ContactPart, card: ContactCard): string | undefined {
  if (part === 'name') return card.name ?? [card.given, card.family].filter(Boolean).join(' ');
  return card[part];
}

/**
 * Fills the empty contact fields around `focused` (its form, else the page)
 * from the card, as typing would; how many it filled.
 */
export function fillContact(focused: Element | null, card: ContactCard): number {
  const scope = focused?.closest('form') ?? document;
  let filled = 0;
  for (const field of scope.querySelectorAll<HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement>(
    'input, select, textarea',
  )) {
    if (field.disabled || ('readOnly' in field && field.readOnly) || !hasSize(field) || field.value) continue;
    const part = contactPart(field);
    const value = part ? valueFor(part, card) : undefined;
    if (!value) continue;
    if (field instanceof HTMLSelectElement) {
      const wanted = value.toLowerCase();
      const option = [...field.options].find(
        (item) => item.text.trim().toLowerCase() === wanted || item.value.toLowerCase() === wanted,
      );
      if (!option) continue;
      field.value = option.value;
      field.dispatchEvent(new Event('change', { bubbles: true }));
    } else if (field instanceof HTMLInputElement) {
      setFieldValue(field, value);
    } else {
      field.value = value;
      field.dispatchEvent(new Event('input', { bubbles: true }));
    }
    filled++;
  }
  return filled;
}

/**
 * What a form being sent holds of the person's details, part by part, or
 * null when it holds no name, or nothing to reach them by besides. Never
 * from a form with a password: that's a sign-in.
 */
export function contactSent(form: Element | Document): ContactCard | null {
  if (form.querySelector('input[type=password]')) return null;
  const card: ContactCard = {};
  for (const field of form.querySelectorAll<HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement>(
    'input, select, textarea',
  )) {
    const part = contactPart(field);
    const value =
      field instanceof HTMLSelectElement
        ? (field.options[field.selectedIndex]?.text.trim() ?? '')
        : field.value.trim();
    if (part && value && !card[part]) card[part] = value.slice(0, 200);
  }
  const named = card.name || card.given || card.family;
  return named && (card.email || card.tel || card.street) ? card : null;
}
