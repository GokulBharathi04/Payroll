import { PushNotifications } from '@capacitor/push-notifications';
import { BUILT_WITH_FIREBASE, isNativeApp } from './platform';
import { navigate } from './router';
import { run, sb } from './supabase';

// Reminders on this phone or browser. The database decides who gets one and when; this only turns them on and off.

export type ReminderPlace = 'android' | 'web' | 'home_screen' | 'none';
export type ReminderState = 'on' | 'off' | 'blocked' | 'home_screen' | 'none';

// androidPush: the app was built with Firebase settings. Asking for a phone's address without them closes the app.
export function reminderPlace(p: { native: boolean; androidPush: boolean; webPush: boolean; userAgent: string; touch: boolean }): ReminderPlace {
  if (p.native) return p.androidPush ? 'android' : 'none';
  if (p.webPush) return 'web';
  // newer iPads say they are a Mac, but no Mac has a touch screen
  return /iPhone|iPad|iPod/.test(p.userAgent) || (/Macintosh/.test(p.userAgent) && p.touch) ? 'home_screen' : 'none';
}

export function tapPath(data: unknown): string {
  const path = (data as { path?: unknown } | null | undefined)?.path;
  return typeof path === 'string' && /^\/(?!\/)/.test(path) ? path : '/';
}

export function keyBytes(key: string): Uint8Array<ArrayBuffer> {
  return Uint8Array.from(atob(key.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0));
}

const place = () => reminderPlace({
  native: isNativeApp(),
  androidPush: BUILT_WITH_FIREBASE,
  webPush: 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window,
  userAgent: navigator.userAgent,
  touch: navigator.maxTouchPoints > 1,
});

const has = (address: string) => run<boolean>(sb.rpc('has_reminder_target', { p_address: address }));
const REFUSED = 'Reminders weren’t allowed. You can allow notifications for this app in your phone or browser settings.';

// ---- Android: the phone's address is kept, because asking for it again also turns Firebase on
const ADDRESS_KEY = 'payroll.reminders';
const readAddress = () => { try { return localStorage.getItem(ADDRESS_KEY); } catch { return null; } };
const writeAddress = (a: string | null) => {
  try { if (a) localStorage.setItem(ADDRESS_KEY, a); else localStorage.removeItem(ADDRESS_KEY); } catch { /* private window */ }
};

// The phone tells its address after we ask, sometimes twice, and again when Firebase changes it. One listener for the
// whole time the app is open: Capacitor keeps what nobody heard and would hand an old address to a later listener.
let waiting: { done: (address: string) => void; fail: (e: Error) => void } | null = null;
function heardAddress(address: string) {
  if (waiting) { waiting.done(address); return; }
  const old = readAddress();
  if (old && old !== address) void saveAddress(address).catch(() => { /* tried again when the app is opened */ });
}

async function phoneAddress(): Promise<string> {
  const answer = new Promise<string>((done, fail) => { waiting = { done, fail }; });
  const timer = setTimeout(() => waiting?.fail(new Error('This phone didn’t answer. Check your connection and try again.')), 20000);
  try {
    await PushNotifications.register();
    return await answer;
  } finally {
    clearTimeout(timer);
    waiting = null;
  }
}

async function saveAddress(address: string): Promise<void> {
  const old = readAddress();
  await run(sb.rpc('save_reminder_target', { p_platform: 'android', p_address: address }));
  writeAddress(address);
  if (old && old !== address) await run(sb.rpc('remove_reminder_target', { p_address: old }));
}

// ---- Browsers
const subscription = async () => (await (await navigator.serviceWorker.getRegistration('./'))?.pushManager.getSubscription()) ?? null;

export async function reminderState(): Promise<ReminderState> {
  const where = place();
  if (where === 'android') {
    if ((await PushNotifications.checkPermissions()).receive === 'denied') return 'blocked';
    await refreshing;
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
    await saveAddress(await phoneAddress());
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

// Signs out and stops this person's reminders here first, while they may still do that. Offline it doesn't wait for long.
export async function signOut(): Promise<void> {
  await Promise.race([turnOffReminders().catch(() => {}), new Promise(r => setTimeout(r, 4000))]);
  await sb.auth.signOut();
}

// When the app is opened: Firebase can have changed the address, and the old one may already be gone from the server.
// Having an address here means this person turned reminders on.
let refreshing: Promise<void> = Promise.resolve();
export function refreshReminders(): Promise<void> {
  if (place() === 'android' && readAddress()) refreshing = phoneAddress().then(saveAddress).catch(() => { /* next time */ });
  return refreshing;
}

// Opens the page a tapped reminder is about, and hears the phone's address. Once, when the app starts.
export function listenForReminders(): void {
  const where = place();
  if (where === 'android') {
    void PushNotifications.addListener('registration', t => heardAddress(t.value));
    void PushNotifications.addListener('registrationError', () => waiting?.fail(new Error('This phone can’t get reminders. Check your connection and that Google Play services is up to date.')));
    void PushNotifications.addListener('pushNotificationActionPerformed', a => navigate(tapPath(a.notification.data)));
  }
  if (where === 'web') navigator.serviceWorker.addEventListener('message', e => navigate(tapPath(e.data)));
}
