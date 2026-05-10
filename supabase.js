import { createClient } from '@supabase/supabase-js'

const URL = import.meta.env.VITE_SUPABASE_URL  || window.__EC_SB_URL__ || ''
const KEY = import.meta.env.VITE_SUPABASE_ANON_KEY || window.__EC_SB_KEY__ || ''

export const supabase = createClient(URL, KEY, {
  auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
  realtime: { params: { eventsPerSecond: 10 } },
})

export const isConfigured = () => URL.length > 10 && KEY.length > 10

// ── Convert Egyptian phone 01xxxxxxxxx → +201xxxxxxxxx ──
export function toE164(phone) {
  const p = phone.replace(/\s|-/g, '')
  if (p.startsWith('+')) return p
  if (p.startsWith('00')) return '+' + p.slice(2)
  if (p.startsWith('0'))  return '+2' + p
  return '+2' + p
}
