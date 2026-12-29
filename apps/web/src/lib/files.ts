import { useEffect, useState } from 'react';
import { sb } from './supabase';
import type { IdCardType } from './types';

// Employee photos and ID cards live in the private "employee-files" bucket at
// <organisation_id>/<employee_id>/<kind>-<time>.<ext>. Owner and payroll roles can read them; employees can read their own photo.
const BUCKET = 'employee-files';
export const MAX_FILE_MB = 5;
export const PHOTO_TYPES = 'image/jpeg,image/png,image/webp';
export const ID_CARD_TYPES = 'image/jpeg,image/png,image/webp,application/pdf';

export const ID_CARD_OPTIONS: { value: IdCardType; label: string }[] = [
  { value: 'aadhaar', label: 'Aadhaar' },
  { value: 'voter_id', label: 'Voter ID' },
  { value: 'driving_licence', label: 'Driving licence' },
  { value: 'passport', label: 'Passport' },
  { value: 'pan', label: 'PAN card' },
  { value: 'other', label: 'Other' },
];
export const idCardLabel = (t: IdCardType | null) => ID_CARD_OPTIONS.find(o => o.value === t)?.label ?? 'ID card';

// Returns an error sentence, or null when the file can be uploaded.
export function checkFile(file: File, accept: string): string | null {
  if (!accept.split(',').includes(file.type)) {
    return accept.includes('pdf') ? 'Choose a JPG, PNG, WebP or PDF file.' : 'Choose a JPG, PNG or WebP picture.';
  }
  if (file.size > MAX_FILE_MB * 1024 * 1024) return `The file is larger than ${MAX_FILE_MB} MB.`;
  return null;
}

// Uploads a file and removes the one it replaces. Returns the new path.
// Insurance policies are kept here too, with 'insurance' in place of the employee.
export async function uploadEmployeeFile(orgId: string, employeeId: string, kind: 'photo' | 'id-card' | 'policy', file: File, replaces?: string | null) {
  const ext = (file.name.split('.').pop() || 'bin').toLowerCase().replace(/[^a-z0-9]/g, '');
  const path = `${orgId}/${employeeId}/${kind}-${Date.now()}.${ext}`;
  const { error } = await sb.storage.from(BUCKET).upload(path, file, { contentType: file.type, upsert: false });
  if (error) throw error;
  if (replaces) await sb.storage.from(BUCKET).remove([replaces]);
  return path;
}

export async function removeEmployeeFile(path: string) {
  await sb.storage.from(BUCKET).remove([path]);
}

// A short-lived link to view a private file.
export function useFileUrl(path: string | null | undefined) {
  const [url, setUrl] = useState<string | null>(null);
  useEffect(() => {
    let live = true;
    setUrl(null);
    if (!path) return;
    sb.storage.from(BUCKET).createSignedUrl(path, 3600).then(({ data }) => { if (live) setUrl(data?.signedUrl ?? null); });
    return () => { live = false; };
  }, [path]);
  return url;
}
