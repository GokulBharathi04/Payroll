import { Capacitor } from '@capacitor/core';

// True inside the Android app, false on the website.
export const isNativeApp = (): boolean => Capacitor.isNativePlatform();
