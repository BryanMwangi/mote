import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  fillAround,
  fillNewPassword,
  fillSignIn,
  isNameField,
  nameStep,
  signInFields,
  submittedCredentials,
} from '../src/forms/sign-in';
import { contactPart, contactSent, fillContact } from '../src/forms/contact';
import {
  acceptsTyping,
  fieldFrame,
  holdsUnsentText,
  MAX_TYPED_FIELDS,
  TypedFields,
} from '../src/forms/typing';

// happy-dom lays nothing out: every element measures 0×0. Elements marked
// `data-hidden` stay that way; the rest get a size.
beforeEach(() => {
  vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (this: Element) {
    const hidden = this.hasAttribute('data-hidden');
    return new DOMRect(10, 20, hidden ? 0 : 200, hidden ? 0 : 30);
  });
});

afterEach(() => {
  vi.restoreAllMocks();
  document.body.innerHTML = '';
});

function byId<T extends HTMLElement = HTMLInputElement>(id: string): T {
  return document.getElementById(id) as T;
}

describe('signInFields', () => {
  it('finds the password and the name field before it', () => {
    document.body.innerHTML = `
      <form><input id="name" type="email"><input id="password" type="password"></form>`;
    const fields = signInFields(document);
    expect(fields?.password).toBe(byId('password'));
    expect(fields?.user).toBe(byId('name'));
  });

  it('takes the last text, email or tel field before the password', () => {
    document.body.innerHTML = `
      <form><input id="search" type="search"><input id="first" type="text">
      <input type="checkbox"><input id="phone" type="tel"><input type="hidden" value="x">
      <input id="password" type="password"><input id="after" type="text"></form>`;
    expect(signInFields(document)?.user).toBe(byId('phone'));
  });

  it('counts a field without a type as text', () => {
    document.body.innerHTML = '<form><input id="name"><input id="password" type="password"></form>';
    expect(signInFields(document)?.user).toBe(byId('name'));
  });

  it('skips password fields that take no room', () => {
    document.body.innerHTML = `
      <form><input id="decoy" type="password" data-hidden></form>
      <form><input id="name" type="text"><input id="password" type="password"></form>`;
    expect(signInFields(document)?.password).toBe(byId('password'));
  });

  it('keeps to the password field’s own form', () => {
    document.body.innerHTML = `
      <form><input id="search" type="text"></form>
      <form><input id="password" type="password"></form>`;
    const fields = signInFields(document);
    expect(fields?.password).toBe(byId('password'));
    expect(fields?.user).toBeNull();
  });

  it('searches the whole document for a password outside any form', () => {
    document.body.innerHTML = '<input id="name" type="text"><div><input id="password" type="password"></div>';
    expect(signInFields(document)?.user).toBe(byId('name'));
  });

  it('still counts a password field the site turned into text to show it', () => {
    document.body.innerHTML = '<form><input type="text" id="u"><input type="password" id="p"></form>';
    expect(signInFields(document)?.password).toBe(byId('p'));
    byId('p').type = 'text';
    const fields = signInFields(document);
    expect(fields?.password).toBe(byId('p'));
    expect(fields?.user).toBe(byId('u'));
    expect(fillNewPassword(byId('p'), 'abc')).toBe('abc');
  });

  it('is null without a shown password field', () => {
    document.body.innerHTML = '<form><input type="text"><input type="password" data-hidden></form>';
    expect(signInFields(document)).toBeNull();
  });
});

describe('fillSignIn', () => {
  it('fills both fields as typing would, with input and change events', () => {
    document.body.innerHTML =
      '<form><input id="name" type="text"><input id="password" type="password"></form>';
    const events: string[] = [];
    for (const type of ['input', 'change'])
      document.addEventListener(type, (e) => events.push(`${type}:${(e.target as HTMLElement).id}`));

    expect(fillSignIn(signInFields(document), 'ada', 'secret')).toBe(true);
    expect(byId('name').value).toBe('ada');
    expect(byId('password').value).toBe('secret');
    expect(events).toEqual(['input:name', 'change:name', 'input:password', 'change:password']);
  });

  it('leaves a name the user already typed', () => {
    document.body.innerHTML =
      '<form><input id="name" type="text" value="grace"><input id="password" type="password"></form>';
    fillSignIn(signInFields(document), 'ada', 'secret');
    expect(byId('name').value).toBe('grace');
    expect(byId('password').value).toBe('secret');
  });

  it('fills nothing, and says so, when the sign-in is gone', () => {
    document.body.innerHTML = '<input id="name" type="text">';
    expect(fillSignIn(signInFields(document), 'ada', 'secret')).toBe(false);
    expect(byId('name').value).toBe('');
  });
});

describe('fillAround', () => {
  it('fills from a password field: the password, and the empty name before it', () => {
    document.body.innerHTML = `<form><input id="other" type="password"></form>
      <form><input id="u"><input id="p" type="password"></form>`;
    expect(fillAround(byId('p'), 'me', 'pw')).toBe('all');
    expect([byId('u').value, byId('p').value, byId('other').value]).toEqual(['me', 'pw', '']);
  });

  it('fills from a name field: the name over what is there, and the password after it', () => {
    document.body.innerHTML = '<form><input id="u" value="old"><input id="p" type="password"></form>';
    expect(fillAround(byId('u'), 'me', 'pw')).toBe('all');
    expect([byId('u').value, byId('p').value]).toEqual(['me', 'pw']);
  });

  it('fills only the name where there is no password field yet', () => {
    document.body.innerHTML = '<form><input id="u" type="email"></form>';
    expect(fillAround(byId('u'), 'me@example.com', 'pw')).toBe('name');
    expect(byId('u').value).toBe('me@example.com');
  });

  it('gives up on a field that is gone', () => {
    expect(fillAround(document.createElement('input'), 'me', 'pw')).toBeNull();
  });
});

describe('nameStep', () => {
  it("is a sign-in's first step: a username field, or a lone account-name field", () => {
    document.body.innerHTML = `
      <form><input id="u" type="email" autocomplete="username"><input id="other"></form>
      <form><input id="lone" type="email" name="email"></form>
      <form><input id="mail" type="email"><input id="name" name="name"></form>
      <input id="search" type="search" autocomplete="username">`;
    expect(nameStep(byId('u'))).toBe(byId('u'));
    expect(nameStep(byId('lone'))).toBe(byId('lone'));
    expect(nameStep(byId('mail'))).toBeNull();
    expect(nameStep(byId('search'))).toBeNull();
    expect(nameStep(null)).toBeNull();
  });
});

describe('isNameField', () => {
  it('goes by the type, and what the field is called', () => {
    document.body.innerHTML = `<input id="a" type="email"><input id="b" autocomplete="username">
      <input id="c" name="login"><input id="search" name="q"><input id="d" type="password" name="user">`;
    expect(['a', 'b', 'c', 'search', 'd'].map((id) => isNameField(byId(id)))).toEqual([
      true,
      true,
      true,
      false,
      false,
    ]);
  });
});

describe('submittedCredentials', () => {
  it('is what the fields hold once a password is typed', () => {
    document.body.innerHTML =
      '<form><input id="name" type="text"><input id="password" type="password"></form>';
    byId('name').value = 'ada';
    expect(submittedCredentials(signInFields(document))).toBeNull();
    byId('password').value = 'secret';
    expect(submittedCredentials(signInFields(document))).toEqual({ user: 'ada', password: 'secret' });
  });

  it('has an empty name when the form has no name field', () => {
    document.body.innerHTML = '<form><input id="password" type="password" value="secret"></form>';
    expect(submittedCredentials(signInFields(document))).toEqual({ user: '', password: 'secret' });
  });

  it('is null without a sign-in', () => {
    expect(submittedCredentials(null)).toBeNull();
  });
});

/** Fields the user typed into, as trusted input events would record them. */
function typedInto(...elements: Element[]): TypedFields {
  const typed = new TypedFields();
  for (const element of elements) {
    const event = new Event('input');
    Object.defineProperty(event, 'isTrusted', { value: true });
    Object.defineProperty(event, 'target', { value: element });
    typed.record(event);
  }
  return typed;
}

describe('unsent text', () => {
  it('counts text typed into text fields and text areas', () => {
    document.body.innerHTML = '<input id="a" type="email"><textarea id="b"></textarea>';
    byId('a').value = 'someone@example.com';
    expect(typedInto(byId('a')).unsaved()).toBe(true);
    byId<HTMLTextAreaElement>('b').value = 'A long reply';
    expect(typedInto(byId('b')).unsaved()).toBe(true);
  });

  it('ignores search, password and emptied fields, and fields back to their default', () => {
    document.body.innerHTML = `<input id="search" type="search" value="query"><input id="pw" type="password">
      <input id="sent" type="text"><input id="same" type="text" value="default">`;
    byId('pw').value = 'secret';
    byId('sent').value = '   ';
    expect(typedInto(byId('search'), byId('pw'), byId('sent'), byId('same')).unsaved()).toBe(false);
  });

  it('forgets fields removed from the page', () => {
    document.body.innerHTML = '<textarea id="b"></textarea>';
    const area = byId<HTMLTextAreaElement>('b');
    area.value = 'Draft';
    const typed = typedInto(area);
    area.remove();
    expect(typed.unsaved()).toBe(false);
  });

  it('only records input the user made', () => {
    document.body.innerHTML = '<input id="a" type="text" value="">';
    byId('a').value = 'filled by a script';
    const typed = new TypedFields();
    byId('a').dispatchEvent(new Event('input', { bubbles: true }));
    document.addEventListener('input', (event) => typed.record(event));
    byId('a').dispatchEvent(new Event('input', { bubbles: true }));
    expect(typed.unsaved()).toBe(false);
  });

  it('remembers at most the latest fields', () => {
    document.body.innerHTML = '<textarea id="first"></textarea>';
    byId<HTMLTextAreaElement>('first').value = 'Draft';
    const others = Array.from({ length: MAX_TYPED_FIELDS }, () => document.createElement('input'));
    expect(typedInto(byId('first'), ...others).unsaved()).toBe(false);
  });

  it('reads a content-editable element by its text', () => {
    const element = { isConnected: true, tagName: 'DIV', isContentEditable: true, textContent: ' Note ' };
    expect(holdsUnsentText(element as unknown as Element)).toBe(true);
  });
});

describe('acceptsTyping', () => {
  it('is true for fields that take text at the caret', () => {
    document.body.innerHTML = `<input id="t"><input id="p" type="password"><input id="d" type="date">
      <textarea id="a"></textarea><div id="r" role="textbox"></div>`;
    for (const id of ['t', 'p', 'd', 'a', 'r']) expect(acceptsTyping(byId(id))).toBe(true);
  });

  it('is false elsewhere', () => {
    document.body.innerHTML = '<input id="c" type="checkbox"><button id="b">Go</button><p id="p">Text</p>';
    for (const id of ['c', 'b', 'p']) expect(acceptsTyping(byId(id))).toBe(false);
    expect(acceptsTyping(null)).toBe(false);
  });

  it('never looks into a frame of another origin', () => {
    document.body.innerHTML =
      '<iframe id="data" src="data:text/html,x"></iframe><iframe id="boxed" sandbox></iframe>';
    for (const id of ['data', 'boxed']) {
      const frame = byId(id);
      let read = false;
      Object.defineProperty(frame, 'contentDocument', { get: () => ((read = true), null) });
      expect(acceptsTyping(frame)).toBe(false);
      expect(read).toBe(false);
    }
  });
});

describe('fieldFrame', () => {
  it('is the field’s frame, or null while it takes no room', () => {
    document.body.innerHTML = '<input id="shown"><input id="hidden" data-hidden>';
    expect(fieldFrame(byId('shown'))).toEqual({ x: 10, y: 20, w: 200, h: 30 });
    expect(fieldFrame(byId('hidden'))).toBeNull();
  });
});

describe('fillNewPassword', () => {
  it('fills the field and the empty ones after it, not the current password before it', () => {
    document.body.innerHTML = `<form>
      <input type="password" id="now">
      <input type="password" id="new">
      <input type="password" id="again">
    </form>`;
    expect(fillNewPassword(byId('new'), 'abcdef-ghijkm-npqrsT')).toBe('abcdef-ghijkm-npqrsT');
    expect(byId('now').value).toBe('');
    expect(byId('new').value).toBe('abcdef-ghijkm-npqrsT');
    expect(byId('again').value).toBe('abcdef-ghijkm-npqrsT');
  });

  it('fits a field that takes fewer characters', () => {
    document.body.innerHTML = '<input type="password" id="short" maxlength="12">';
    expect(fillNewPassword(byId('short'), 'abcdef-ghijkm-npqrsT')).toBe('abcdefghijkm');
    expect(byId('short').value).toBe('abcdefghijkm');
  });

  it('gives up on a field that is gone', () => {
    const field = document.createElement('input');
    expect(fillNewPassword(field, 'x')).toBeNull();
    expect(fillNewPassword(null, 'x')).toBeNull();
  });
});

const part = (id: string) => contactPart(document.getElementById(id));

describe('contact details', () => {
  it('knows what a field asks for, by autocomplete, type or name, and never a password', () => {
    document.body.innerHTML = `
      <input id="a" autocomplete="given-name"><input id="b" type="email"><input id="c" name="phone_number">
      <input id="d" placeholder="Postcode"><input id="e" type="password" autocomplete="email"><input id="f" name="q">`;
    expect([part('a'), part('b'), part('c'), part('d'), part('e'), part('f')]).toEqual([
      'given',
      'email',
      'tel',
      'postal',
      null,
      null,
    ]);
  });

  it('reads names in whole words, and long labels and boxes to write in as questions', () => {
    document.body.innerHTML = `
      <label for="a">Capacity</label><input id="a">
      <label for="b">Statement</label><input id="b">
      <input id="c" name="billingCity"><input id="d" name="billing_zip">
      <label for="e">Tell us about your company and what it does</label><input id="e">
      <label for="f">Company</label><textarea id="f"></textarea>
      <textarea id="g" autocomplete="street-address"></textarea>`;
    expect([part('a'), part('b'), part('c'), part('d'), part('e'), part('f'), part('g')]).toEqual([
      null,
      null,
      'city',
      'postal',
      null,
      null,
      'street',
    ]);
  });

  it("fills the form's empty contact fields from the card, as typing would, and leaves filled ones", () => {
    document.body.innerHTML = `
      <form><input id="n" autocomplete="name"><input id="m" type="email" value="kept@x.io"><input id="t" type="tel">
      <select id="c" autocomplete="country"><option value="">Pick</option><option value="KE">Kenya</option></select></form>
      <input id="outside" type="email">`;
    const heard: string[] = [];
    document.getElementById('n')!.addEventListener('input', () => heard.push('input'));
    const filled = fillContact(document.getElementById('n'), {
      given: 'Ana',
      family: 'Wanjiru',
      email: 'ana@x.io',
      tel: '+254700000000',
      country: 'Kenya',
    });
    expect(filled).toBe(3);
    expect((document.getElementById('n') as HTMLInputElement).value).toBe('Ana Wanjiru');
    expect((document.getElementById('m') as HTMLInputElement).value).toBe('kept@x.io');
    expect((document.getElementById('t') as HTMLInputElement).value).toBe('+254700000000');
    expect((document.getElementById('c') as HTMLSelectElement).value).toBe('KE');
    expect((document.getElementById('outside') as HTMLInputElement).value).toBe('');
    expect(heard).toEqual(['input']);
  });
});

describe('contact details sent', () => {
  it("reads a form's details as sent, and needs a name and a way to reach them", () => {
    document.body.innerHTML = `
      <form id="f"><input name="full_name" value="Ana Wanjiru"><input type="email" value="ana@x.io">
      <select autocomplete="country"><option>Kenya</option></select></form>`;
    expect(contactSent(document.getElementById('f')!)).toEqual({
      name: 'Ana Wanjiru',
      email: 'ana@x.io',
      country: 'Kenya',
    });
    document.body.innerHTML = '<form id="f"><input name="full_name" value="Ana"></form>';
    expect(contactSent(document.getElementById('f')!)).toBeNull();
  });

  it('never reads a sign-in', () => {
    document.body.innerHTML = `<form id="f"><input name="full_name" value="Ana"><input type="email" value="a@x.io"><input type="password" value="p"></form>`;
    expect(contactSent(document.getElementById('f')!)).toBeNull();
  });
});
