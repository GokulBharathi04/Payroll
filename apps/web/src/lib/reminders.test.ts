import { describe, expect, it } from 'vitest';
import { reminderPlace, keyBytes, tapPath } from './reminders';

const site = { native: false, androidPush: false, webPush: true, userAgent: 'Mozilla/5.0 (Linux; Android 14) Chrome/140', touch: true };

describe('where reminders work', () => {
  it('works in a browser with push', () => expect(reminderPlace(site)).toBe('web'));
  it('works in the Android app only when it was built for it', () => {
    expect(reminderPlace({ ...site, native: true, androidPush: true, webPush: false })).toBe('android');
    // asking Firebase without its settings closes the app
    expect(reminderPlace({ ...site, native: true, androidPush: false, webPush: true })).toBe('none');
  });
  it('asks iPhone users to add the site to the Home Screen first', () => {
    const iphone = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) Safari/604.1';
    expect(reminderPlace({ ...site, webPush: false, userAgent: iphone })).toBe('home_screen');
    expect(reminderPlace({ ...site, webPush: true, userAgent: iphone })).toBe('web');
    const mac = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Safari/605.1.15';
    expect(reminderPlace({ ...site, webPush: false, userAgent: mac })).toBe('home_screen');   // an iPad
    expect(reminderPlace({ ...site, webPush: false, userAgent: mac, touch: false })).toBe('none');
  });
  it('says so when the browser can’t', () => expect(reminderPlace({ ...site, webPush: false })).toBe('none'));
});

describe('tapping a reminder', () => {
  it('opens its page', () => {
    expect(tapPath({ path: '/attendance' })).toBe('/attendance');
    expect(tapPath({ path: '/' })).toBe('/');
  });
  it('opens the first page when there is none', () => {
    for (const d of [undefined, null, {}, { path: 5 }, { path: 'https://evil.example' }, { path: '//evil.example' }]) expect(tapPath(d)).toBe('/');
  });
});

it('reads the key the browser needs', () => {
  expect([...keyBytes('BAP_-w')]).toEqual([4, 3, 255, 251]);
});
