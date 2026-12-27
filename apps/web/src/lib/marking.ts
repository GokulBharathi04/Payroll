import { useEffect, useState } from 'react';
import { sb } from './supabase';
import { todayInIndia } from './format';

// Attendance photos are in the private "attendance-photos" bucket at <organisation_id>/<employee_id>/<yyyy-mm>/<id>.jpg.
const BUCKET = 'attendance-photos';
const PHOTO_SIZE = 640;

export type Position = { latitude: number; longitude: number; accuracy: number };

// Where the phone is now, or null when it can't or won't say. The mark is still taken, and waits for a review.
export function currentPosition(): Promise<Position | null> {
  if (!navigator.geolocation) return Promise.resolve(null);
  return new Promise(resolve => {
    navigator.geolocation.getCurrentPosition(
      p => resolve({ latitude: p.coords.latitude, longitude: p.coords.longitude, accuracy: p.coords.accuracy }),
      () => resolve(null),
      { enableHighAccuracy: true, timeout: 15000, maximumAge: 0 });
  });
}

export async function openCamera(): Promise<MediaStream> {
  try {
    return await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'user', width: { ideal: 1280 } }, audio: false });
  } catch {
    throw new Error('The camera didn’t open. Allow the camera for this site in your phone’s settings and try again.');
  }
}

// The current picture of the camera, made small enough to send on a slow connection.
export function takePicture(video: HTMLVideoElement): Promise<Blob> {
  const scale = Math.min(1, PHOTO_SIZE / Math.max(video.videoWidth, video.videoHeight));
  const canvas = document.createElement('canvas');
  canvas.width = Math.round(video.videoWidth * scale);
  canvas.height = Math.round(video.videoHeight * scale);
  canvas.getContext('2d')?.drawImage(video, 0, 0, canvas.width, canvas.height);
  return new Promise((resolve, reject) =>
    canvas.toBlob(b => (b && canvas.width ? resolve(b) : reject(new Error('The photo didn’t work. Try again.'))), 'image/jpeg', 0.75));
}

export async function uploadAttendancePhoto(orgId: string, employeeId: string, photo: Blob): Promise<string> {
  const path = `${orgId}/${employeeId}/${todayInIndia().slice(0, 7)}/${crypto.randomUUID()}.jpg`;
  const { error } = await sb.storage.from(BUCKET).upload(path, photo, { contentType: 'image/jpeg', upsert: false });
  if (error) throw error;
  return path;
}

// A short-lived link to a photo; null while it loads or when it is gone.
export function useAttendancePhoto(path: string | null) {
  const [url, setUrl] = useState<string | null>(null);
  useEffect(() => {
    let live = true;
    setUrl(null);
    if (path) void sb.storage.from(BUCKET).createSignedUrl(path, 600).then(({ data }) => { if (live) setUrl(data?.signedUrl ?? null); });
    return () => { live = false; };
  }, [path]);
  return url;
}
