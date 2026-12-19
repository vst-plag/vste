// Supabase Edge Function. Configure TURN_USERNAME and TURN_PASSWORD as secrets.
import { createClient } from 'npm:@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Cache-Control': 'no-store',
};
const respond = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { ...cors, 'Content-Type': 'application/json' },
});

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors });
  if (req.method !== 'POST') return respond({ error: 'Method not allowed' }, 405);

  const authorization = req.headers.get('Authorization');
  if (!authorization?.startsWith('Bearer ')) return respond({ error: 'Unauthorized' }, 401);
  const url = Deno.env.get('SUPABASE_URL');
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
  if (!url || !anonKey) return respond({ error: 'Supabase environment is not configured' }, 500);
  const supabase = createClient(url, anonKey, { global: { headers: { Authorization: authorization } } });
  const { data, error } = await supabase.auth.getUser();
  if (error || !data.user) return respond({ error: 'Unauthorized' }, 401);

  const username = Deno.env.get('TURN_USERNAME');
  const credential = Deno.env.get('TURN_PASSWORD');
  if (!username || !credential) return respond({ error: 'TURN secrets are not configured' }, 503);
  return respond({ iceServers: [
    { urls: 'stun:stun.relay.metered.ca:80' },
    { urls: ['turn:global.relay.metered.ca:80', 'turn:global.relay.metered.ca:80?transport=tcp', 'turn:global.relay.metered.ca:443', 'turns:global.relay.metered.ca:443?transport=tcp'], username, credential },
  ] });
});
