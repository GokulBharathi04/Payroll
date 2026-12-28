import type { CapacitorConfig } from '@capacitor/cli';

const config: CapacitorConfig = {
  appId: 'com.pickurpixel.payroll',
  appName: 'Payroll',
  webDir: 'dist',
  // show a reminder also while the app is open
  plugins: { PushNotifications: { presentationOptions: ['alert', 'sound'] } },
};

export default config;
