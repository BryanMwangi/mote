// Tells Swift (FormRelay in Forms.swift) about the page's sign-in form, what it
// sends (so Mote can offer to save the password once the sign-in took), where
// the caret is, and full screen; fills a saved account when the user picks one.
//
// Injected at document end into the main frame, in Mote's isolated content
// world, so pages can't reach `window.__moteForms` or the message handler.
// Swift calls `window.__moteForms` there (Tab.swift).

import {
  fillAround,
  fillNewPassword,
  fillSignIn,
  isNameField,
  isPassword,
  nameStep,
  setFieldValue,
  signInFields,
  submittedCredentials,
} from './forms/sign-in';
import { type ContactCard, contactPart, contactSent, fillContact } from './forms/contact';
import { acceptsTyping, fieldFrame, TypedFields } from './forms/typing';

/** What Swift can ask the page, from Mote's world. */
interface FormsAPI {
  /** Whether a field typed into by hand holds text that wasn't sent. */
  unsaved(): boolean;
  /**
   * Fills the account the user picked, into the page's sign-in or (`menu`)
   * from the field last right-clicked; false when the fields are gone.
   */
  fill(user: string, password: string, menu?: boolean): boolean;
  /**
   * Whether there is still a sign-in on the page. Asked after a password went
   * out, to tell a sign-in that took from one refused.
   */
  hasPassword(): boolean;
  /**
   * Puts a new password in the password field last right-clicked, and in the
   * empty ones after it that ask for it again; what went in (fitted to the
   * field), or null when that field is gone.
   */
  suggest(password: string): string | null;
  /** Fills the empty contact fields around the focused one from the person's card; how many. */
  contact(card: ContactCard): number;
}

type FormMessage =
  | { kind: 'form' }
  | { kind: 'submit'; user: string; password: string }
  | { kind: 'settled' }
  | {
      kind: 'focus';
      typing: boolean;
      rect: { x: number; y: number; w: number; h: number } | null;
      /** A field asking for the person's details (a name, an email, an address). */
      contact: { x: number; y: number; w: number; h: number } | null;
      /** What that field asks for, and what's typed in it so far. */
      part?: string;
      typed?: string;
    }
  | { kind: 'fullscreen'; on: boolean }
  /** A form sent with the person's details in it, for Mote to offer to keep. */
  | { kind: 'contact'; card: ContactCard }
  | { kind: 'menu'; field: 'password' | 'user' | null };

declare global {
  interface Window {
    __moteForms?: FormsAPI;
  }
}

/** Once the sign-in fields are gone, how long they must stay gone for a sign-in done in place. */
const SETTLE_MS = 400;
/** When to look again for a sign-in the page builds itself, or the password step after the name. */
const LATE_FORM_CHECKS_MS = [700, 2200];

function post(message: FormMessage): void {
  window.webkit.messageHandlers.moteForms?.postMessage(message);
}

function findSignIn() {
  return signInFields(document);
}

/** A sign-in's first step, filled with the account's name alone. */
function fillStep(user: string): boolean {
  const field = nameStep(document.activeElement);
  if (!field) return false;
  setFieldValue(field, user);
  return true;
}

/**
 * What is in the fields when they are sent. Said every time (a click on "show
 * password" says it too) because Swift only listens once the page has moved
 * on, and keeps the last thing it heard.
 */
function offer(): void {
  const sent = submittedCredentials(findSignIn());
  if (sent) post({ kind: 'submit', user: sent.user, password: sent.password });
}

/** The last caret report, so the same one isn't sent twice. */
let reported = '';
/** Whether the caret is in a sign-in field, whose frame moves with the page. */
let hanging = false;

/**
 * Where the caret is, and the frame of the sign-in field it's in, which the
 * account list hangs from: a sign-in's, or its first step's, the name
 * before the password. Else a contact field's, with what's typed in it.
 */
function caret(): void {
  const focused = document.activeElement;
  const fields = findSignIn();
  const inSignIn =
    (fields && focused && (focused === fields.user || focused === fields.password)) || !!nameStep(focused);
  const rect = inSignIn && focused ? fieldFrame(focused) : null;
  const part = inSignIn ? null : contactPart(focused);
  const contact = part ? fieldFrame(focused!) : null;
  hanging = rect !== null || contact !== null;
  const message: FormMessage = { kind: 'focus', typing: acceptsTyping(focused), rect, contact };
  if (part && contact) {
    message.part = part;
    message.typed = 'value' in focused! ? String((focused as HTMLInputElement).value).slice(0, 100) : '';
  }
  const said = JSON.stringify(message);
  if (said === reported) return;
  reported = said;
  post(message);
}

/**
 * Full screen, on or off, as the page hears it. Swift learns of going full
 * screen earlier from the web view itself (FormRelay.watchFullscreen): the
 * page's own requestFullscreen can't be seen from this world, and nothing
 * patched here could be without the page seeing it too.
 */
function immersed(): void {
  const webkitElement = (document as { webkitFullscreenElement?: Element | null }).webkitFullscreenElement;
  post({ kind: 'fullscreen', on: !!(document.fullscreenElement || webkitElement) });
}

if (!window.__moteForms) installForms();

function installForms(): void {
  const typed = new TypedFields();
  document.addEventListener('input', (event) => typed.record(event), true);
  // Typing in a contact field narrows its cards, or puts them away.
  let typing = false;
  document.addEventListener(
    'input',
    () => {
      if (!hanging || typing) return;
      typing = true;
      requestAnimationFrame(() => {
        typing = false;
        caret();
      });
    },
    true,
  );

  window.__moteForms = {
    unsaved: () => typed.unsaved(),
    fill: (user, password, menu) =>
      menu
        ? fillAround(menuField, user, password) !== null
        : fillSignIn(findSignIn(), user, password) || fillStep(user),
    hasPassword: () => !!findSignIn(),
    suggest: (password) => fillNewPassword(menuField, password),
    contact: (card) => fillContact(document.activeElement, card),
  };

  // The sign-in field a menu opens on, for Mote's saved and strong passwords.
  // Told before WebKit shows the menu, which comes after the page has seen this.
  let menuField: HTMLInputElement | null = null;
  document.addEventListener(
    'contextmenu',
    (event) => {
      const target = event.composedPath()[0];
      menuField = target instanceof HTMLInputElement && !target.readOnly && !target.disabled ? target : null;
      const field = !menuField
        ? null
        : isPassword(menuField)
          ? 'password'
          : isNameField(menuField) || menuField === findSignIn()?.user
            ? 'user'
            : null;
      if (!field) menuField = null;
      post({ kind: 'menu', field });
    },
    true,
  );

  document.addEventListener('submit', offer, true);
  // A form sent with someone's details, said once each time they change.
  let toldCard = '';
  const sentCard = (form: Element | Document): void => {
    const card = contactSent(form);
    const said = JSON.stringify(card);
    if (!card || said === toldCard) return;
    toldCard = said;
    post({ kind: 'contact', card });
  };
  document.addEventListener(
    'submit',
    (event) => sentCard(event.target instanceof Element ? event.target : document),
    true,
  );
  document.addEventListener(
    'keydown',
    (event) => {
      if (event.key !== 'Enter') return;
      const fields = findSignIn();
      const focused = document.activeElement;
      if (fields && (focused === fields.password || focused === fields.user)) offer();
    },
    true,
  );
  // Plenty of sign-in buttons aren't in a form and never fire submit.
  document.addEventListener(
    'click',
    (event) => {
      const target = event.target as Element | null;
      if (!target || !target.closest) return;
      const button = target.closest('button, input[type="submit"], [role="button"]');
      if (!button) return;
      setTimeout(offer, 0);
      // Forms sent by a script from a button, not by submitting.
      const form = button.closest('form');
      if (form) setTimeout(() => sentCard(form), 0);
    },
    true,
  );

  let told = false;
  const tell = (): void => {
    if (told || !findSignIn()) return;
    told = true;
    post({ kind: 'form' });
  };
  if (document.readyState === 'complete') tell();
  else window.addEventListener('load', tell);
  for (const delay of LATE_FORM_CHECKS_MS) setTimeout(tell, delay);
  // The fields going away without a new page (a sign-in done in place) is the
  // other way a sign-in shows it took.
  let settling: ReturnType<typeof setTimeout> | undefined;
  new MutationObserver(() => {
    if (!told) {
      tell();
      return;
    }
    if (findSignIn()) return;
    told = false;
    clearTimeout(settling);
    settling = setTimeout(() => {
      if (!findSignIn()) post({ kind: 'settled' });
    }, SETTLE_MS);
  }).observe(document.documentElement, { childList: true, subtree: true });

  // The field moves when the page scrolls or the window changes size, and
  // whatever hangs from it has to move too. Once a frame at most, and only
  // while something hangs from it: a sign-in search every frame of a scroll
  // costs the page its frames.
  let moving = false;
  const moved = (): void => {
    if (moving || !hanging) return;
    moving = true;
    requestAnimationFrame(() => {
      moving = false;
      caret();
    });
  };
  window.addEventListener('scroll', moved, true);
  window.addEventListener('resize', moved);

  document.addEventListener('fullscreenchange', immersed, true);
  document.addEventListener('webkitfullscreenchange', immersed, true);

  document.addEventListener('focusin', caret, true);
  document.addEventListener('focusout', () => setTimeout(caret, 0), true);
  document.addEventListener('mouseup', () => setTimeout(caret, 0), true);
  caret();
}
