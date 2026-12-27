// What the outlet phone knows after a number and PIN. `problem` is set when they aren't right.
export type PhonePerson = {
  problem: string | null; employee_id: string; full_name: string; next_kind: 'in' | 'out'; last_in_at: string | null; agreed: boolean; photo_required: boolean;
};

export const PIN_LENGTH = 4;

// One key of the keypad: a digit, or "back" for the last one.
export function pressKey(value: string, key: string, max: number): string {
  if (key === 'back') return value.slice(0, -1);
  return value.length < max ? value + key : value;
}

// Where someone goes after the right PIN.
export const stepAfterPin = (p: Pick<PhonePerson, 'agreed'>): 'agree' | 'mark' => (p.agreed ? 'mark' : 'agree');
