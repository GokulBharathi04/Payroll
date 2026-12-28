import { PushNotifications } from '@capacitor/push-notifications';
import { isNativeApp } from './platform';
import { navigate } from './router';
import { run, sb } from './supabase';

// Reminders on this phone or browser. The database decides who gets one and when; this only turns them on and off.

export type ReminderPlace = 'android' | 'web' | 'home_screen' | 'none';
export type ReminderState = 'on' | 'off' | 'blocked' | 'home_screen' | 'none';

// androidPush: the app was built with Firebase settings. Asking for a phone's address without them closes the app.
export function reminderPlace(p: { native: boolean; androidPush: boolean; webPush: boolean; userAgent: string }): ReminderPlace {
  if (p.native) return p.androidPush ? 'android' : 'none';
  if (p.webPush) return 'web';
  return /iPhone|iPad|iPod/.test(p.userAgent) ? 'home_screen' : 'none';
}

export function tapPath(data: unknown): string {
  const path = (data as { path?: unknown } | null | undefined)?.path;
  return typeof path === 'string' && /^\/(?!\/)/.test(path) ? path : '/';
}

export function keyBytes(key: string): Uint8Array<ArrayBuffer> {
  return Uint8Array.from(atob(key.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0));
}

const env = ((import.meta as unknown as { env?: Record<string, string | undefined> }).env ?? {});
const place = () => reminderPlace({
  native: isNativeApp(),
  androidPush: env.VITE_ANDROID_PUSH === 'true',
  webPush: 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window,
  userAgent: navigator.userAgent,
});

const has = (address: string) => run<boolean>(sb.rpc('has_reminder_target', { p_address: address }));
const REFUSED = 'Reminders weren’t allowed. You can allow notifications for this app in your phone or browser settings.';

// ---- Android: the phone's address is kept, because asking for it again also turns Firebase on
const ADDRESS_KEY = 'payroll.reminders';
const readAddress = () => { try { return localStorage.getItem(ADDRESS_KEY); } catch { return null; } };
const writeAddress = (a: string | null) => {
  try { if (a) localStorage.setItem(ADDRESS_KEY, a); else localStorage.removeItem(ADDRESS_KEY); } catch { /* private window */ }
};

async function phoneAddress(): Promise<string> {
  let done: (v: string) => void = () => {};
  let fail: (e: Error) => void = () => {};
  const answer = new Promise<string>((resolve, reject) => { done = resolve; fail = reject; });
  const timer = setTimeout(() => fail(new Error('This phone didn’t answer. Check your connection and try again.')), 20000);
  const listeners = await Promise.all([
    PushNotifications.addListener('registration', t => done(t.value)),
    PushNotifications.addListener('registrationError', () => fail(new Error('This phone can’t get reminders. Check your connection and that Google Play services is up to date.'))),
  ]);
  try {
    await PushNotifications.register();
    return await answer;
  } finally {
    clearTimeout(timer);
    for (const l of listeners) void l.remove();
  }
}

// ---- Browsers
const subscription = async () => (await (await navigator.serviceWorker.getRegistration('./'))?.pushManager.getSubscription()) ?? null;

export async function reminderState(): Promise<ReminderState> {
  const where = place();
  if (where === 'android') {
    if ((await PushNotifications.checkPermissions()).receive === 'denied') return 'blocked';
    const address = readAddress();
    return address && await has(address) ? 'on' : 'off';
  }
  if (where === 'web') {
    if (!await run<string | null>(sb.rpc('reminder_key'))) return 'none';
    if (Notification.permission === 'denied') return 'blocked';
    const sub = await subscription();
    return sub && Notification.permission === 'granted' && await has(sub.endpoint) ? 'on' : 'off';
  }
  return where;
}

export async function turnOnReminders(): Promise<void> {
  if (place() === 'android') {
    if ((await PushNotifications.requestPermissions()).receive !== 'granted') throw new Error(REFUSED);
    await PushNotifications.createChannel({ id: 'reminders', name: 'Reminders', importance: 4 });
    const address = await phoneAddress();
    await run(sb.rpc('save_reminder_target', { p_platform: 'android', p_address: address }));
    writeAddress(address);
    return;
  }
  // asked first: browsers want this right after the tap
  if (await Notification.requestPermission() !== 'granted') throw new Error(REFUSED);
  const key = keyBytes((await run<string | null>(sb.rpc('reminder_key')))!);
  await navigator.serviceWorker.register('./sw.js', { scope: './' });
  const { pushManager } = await navigator.serviceWorker.ready;
  const old = await pushManager.getSubscription();
  // one made with another key can't be used any more
  if (old && String(new Uint8Array(old.options.applicationServerKey ?? new ArrayBuffer(0))) !== String(key)) await old.unsubscribe();
  const sub = await pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key });
  await run(sb.rpc('save_reminder_target', { p_platform: 'web', p_address: sub.endpoint, p_web_keys: sub.toJSON().keys }));
}

export async function turnOffReminders(): Promise<void> {
  const address = place() === 'android' ? readAddress() : (await subscription())?.endpoint;
  if (address) await run(sb.rpc('remove_reminder_target', { p_address: address }));
  await forgetReminders();
}

// Drops this phone's or browser's address, also after signing out: whoever signs in next doesn't get this person's reminders.
export async function forgetReminders(): Promise<void> {
  const where = place();
  if (where === 'android' && readAddress()) {
    writeAddress(null);
    await PushNotifications.unregister();
  } else if (where === 'web') {
    await (await subscription())?.unsubscribe();
  }
}

// After signing in: Firebase can give the phone a new address.
export async function refreshReminders(): Promise<void> {
  const old = place() === 'android' ? readAddress() : null;
  if (!old || !await has(old)) return;
  const address = await phoneAddress();
  if (address === old) return;
  await run(sb.rpc('save_reminder_target', { p_platform: 'android', p_address: address }));
  await run(sb.rpc('remove_reminder_target', { p_address: old }));
  writeAddress(address);
}

// Opens the page a tapped reminder is about.
export function listenForTaps(): void {
  const where = place();
  if (where === 'android') void PushNotifications.addListener('pushNotificationActionPerformed', a => navigate(tapPath(a.notification.data)));
  if (where === 'web') navigator.serviceWorker.addEventListener('message', e => navigate(tapPath(e.data)));
}
