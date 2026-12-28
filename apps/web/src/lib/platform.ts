import { Capacitor } from '@capacitor/core';

// True inside the Android app, false on the website.
export const isNativeApp = (): boolean => Capacitor.isNativePlatform();

// The Android app has reminders only when android.yml had the Firebase settings.
export const BUILT_WITH_FIREBASE = ((import.meta as unknown as { env?: Record<string, string | undefined> }).env ?? {}).VITE_ANDROID_PUSH === 'true';
