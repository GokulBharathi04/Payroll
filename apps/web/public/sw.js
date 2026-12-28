// Shows reminders sent by the send-reminders function. It keeps no pages offline.
self.addEventListener('push', event => {
  const d = event.data ? event.data.json() : {};
  event.waitUntil(self.registration.showNotification(d.title || 'Payroll', { body: d.body || '', icon: 'icon-192.png', badge: 'badge-96.png', data: { path: d.path } }));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  const { path } = event.notification.data || {};
  event.waitUntil((async () => {
    const open = (await self.clients.matchAll({ type: 'window', includeUncontrolled: true }))
      .find(c => ['', 'index.html'].some(p => c.url.split(/[?#]/)[0] === self.registration.scope + p));   // not the privacy page
    if (open) {
      open.postMessage({ path });
      return open.focus();
    }
    return self.clients.openWindow(`./#${typeof path === 'string' && /^\/(?!\/)/.test(path) ? path : '/'}`);
  })());
});
