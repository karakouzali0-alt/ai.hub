#!/bin/bash
set -e

echo "🔧 إنشاء هيكل المشروع..."

# ============ إنشاء المجلدات ============
mkdir -p lib/providers lib/orchestrator
mkdir -p app/providers app/chat
mkdir -p "app/api/providers/[id]/test"
mkdir -p "app/api/providers/[id]/models"
mkdir -p app/api/models app/api/projects app/api/conversations
mkdir -p "app/api/conversations/[id]/messages"
mkdir -p app/api/runs "app/api/runs/[id]"

# ============ .gitignore ============
cat > .gitignore << 'EOF'
node_modules/
.next/
.env.local
.env
*.log
.DS_Store
EOF

# ============ package.json ============
cat > package.json << 'EOF'
{
  "name": "ai-hub",
  "version": "0.1.0",
  "private": true,
  "scripts": {
    "dev": "next dev",
    "build": "next build",
    "start": "next start"
  },
  "dependencies": {
    "@supabase/supabase-js": "^2.39.0",
    "next": "14.1.0",
    "react": "18.2.0",
    "react-dom": "18.2.0"
  },
  "devDependencies": {
    "@types/node": "20.10.0",
    "@types/react": "18.2.0",
    "@types/react-dom": "18.2.0",
    "typescript": "5.3.0"
  }
}
EOF

# ============ tsconfig.json ============
cat > tsconfig.json << 'EOF'
{
  "compilerOptions": {
    "target": "es2020",
    "lib": ["dom", "dom.iterable", "esnext"],
    "allowJs": true,
    "skipLibCheck": true,
    "strict": true,
    "noEmit": true,
    "esModuleInterop": true,
    "module": "esnext",
    "moduleResolution": "bundler",
    "resolveJsonModule": true,
    "isolatedModules": true,
    "jsx": "preserve",
    "incremental": true,
    "plugins": [{ "name": "next" }],
    "paths": { "@/*": ["./*"] }
  },
  "include": ["next-env.d.ts", "**/*.ts", "**/*.tsx", ".next/types/**/*.ts"],
  "exclude": ["node_modules"]
}
EOF

# ============ next.config.js ============
cat > next.config.js << 'EOF'
/** @type {import('next').NextConfig} */
module.exports = { reactStrictMode: true };
EOF

# ============ .env.local.example ============
cat > .env.local.example << 'EOF'
NEXT_PUBLIC_SUPABASE_URL=https://YOUR-PROJECT.supabase.co
NEXT_PUBLIC_SUPABASE_ANON_KEY=eyJ...
SUPABASE_SERVICE_ROLE_KEY=eyJ...
SECRETS_MASTER_KEY=REPLACE_WITH_OPENSSL_RAND_BASE64_32
EOF

# ============ lib/supabase.ts ============
cat > lib/supabase.ts << 'EOF'
import { createClient } from '@supabase/supabase-js';

export const supabaseAdmin = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!,
  { auth: { persistSession: false } }
);
EOF

# ============ lib/crypto.ts ============
cat > lib/crypto.ts << 'EOF'
import crypto from 'crypto';

function getKey(): Buffer {
  const raw = process.env.SECRETS_MASTER_KEY;
  if (!raw) throw new Error('SECRETS_MASTER_KEY not set in env');
  const k = Buffer.from(raw, 'base64');
  if (k.length !== 32) throw new Error('SECRETS_MASTER_KEY must be 32 bytes (base64)');
  return k;
}

export function encrypt(plain: string): string {
  const key = getKey();
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', key, iv);
  const ct = Buffer.concat([cipher.update(plain, 'utf8'), cipher.final()]);
  const tag = cipher.getAuthTag();
  return `v1:${iv.toString('base64')}:${tag.toString('base64')}:${ct.toString('base64')}`;
}

export function decrypt(enc: string): string {
  const key = getKey();
  const [v, ivB64, tagB64, ctB64] = enc.split(':');
  if (v !== 'v1') throw new Error('Unsupported secret version');
  const decipher = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(ivB64, 'base64'));
  decipher.setAuthTag(Buffer.from(tagB64, 'base64'));
  return Buffer.concat([decipher.update(Buffer.from(ctB64, 'base64')), decipher.final()]).toString('utf8');
}
EOF

# ============ lib/providers/types.ts ============
cat > lib/providers/types.ts << 'EOF'
export interface ChatMessage { role: 'user' | 'assistant' | 'system'; content: string; }
export interface ChatRequest { model: string; messages: ChatMessage[]; temperature?: number; }
export interface ChatResponse { text: string; tokensIn?: number; tokensOut?: number; }
export interface ProviderAdapter {
  chat(apiKey: string, req: ChatRequest): Promise<ChatResponse>;
  listModels(apiKey: string): Promise<{ id: string; display_name?: string }[]>;
}
EOF

# ============ lib/providers/openai-compatible.ts ============
cat > lib/providers/openai-compatible.ts << 'EOF'
import { ProviderAdapter } from './types';

export function createOpenAICompatible(baseUrl: string): ProviderAdapter {
  return {
    async chat(apiKey, req) {
      const res = await fetch(`${baseUrl}/chat/completions`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${apiKey}` },
        body: JSON.stringify({ model: req.model, messages: req.messages, temperature: req.temperature ?? 0.2 }),
      });
      if (!res.ok) throw new Error(`OpenAI-compatible error ${res.status}: ${await res.text()}`);
      const data: any = await res.json();
      return {
        text: data.choices?.[0]?.message?.content ?? '',
        tokensIn: data.usage?.prompt_tokens,
        tokensOut: data.usage?.completion_tokens,
      };
    },
    async listModels(apiKey) {
      const res = await fetch(`${baseUrl}/models`, { headers: { Authorization: `Bearer ${apiKey}` } });
      if (!res.ok) throw new Error(`listModels failed ${res.status}: ${await res.text()}`);
      const data: any = await res.json();
      return (data.data ?? []).map((m: any) => ({ id: m.id, display_name: m.id }));
    },
  };
}
EOF

# ============ lib/providers/anthropic.ts ============
cat > lib/providers/anthropic.ts << 'EOF'
import { ProviderAdapter } from './types';

export function createAnthropic(baseUrl: string): ProviderAdapter {
  return {
    async chat(apiKey, req) {
      const messages = req.messages
        .filter(m => m.role !== 'system')
        .map(m => ({ role: m.role === 'user' ? 'user' : 'assistant', content: m.content }));
      const system = req.messages.find(m => m.role === 'system')?.content;
      const res = await fetch(`${baseUrl}/messages`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'x-api-key': apiKey, 'anthropic-version': '2023-06-01' },
        body: JSON.stringify({ model: req.model, max_tokens: 2048, system, messages }),
      });
      if (!res.ok) throw new Error(`Anthropic error ${res.status}: ${await res.text()}`);
      const data: any = await res.json();
      const text = (data.content ?? []).filter((b: any) => b.type === 'text').map((b: any) => b.text).join('');
      return { text, tokensIn: data.usage?.input_tokens, tokensOut: data.usage?.output_tokens };
    },
    async listModels(_apiKey) {
      return [
        { id: 'claude-3-5-sonnet-latest', display_name: 'Claude 3.5 Sonnet' },
        { id: 'claude-3-5-haiku-latest', display_name: 'Claude 3.5 Haiku' },
      ];
    },
  };
}
EOF

# ============ lib/providers/registry.ts ============
cat > lib/providers/registry.ts << 'EOF'
import { createOpenAICompatible } from './openai-compatible';
import { createAnthropic } from './anthropic';

export function buildAdapter(adapterType: string, baseUrl: string) {
  if (adapterType === 'anthropic') return createAnthropic(baseUrl);
  return createOpenAICompatible(baseUrl);
}
EOF

# ============ lib/orchestrator/index.ts ============
cat > lib/orchestrator/index.ts << 'EOF'
const STRUCTURED_PROMPT = `You are one of several AI models in a team.
Return ONLY valid JSON matching this schema, nothing else:
{
  "analysis": "string",
  "proposal": "string",
  "risks": ["..."],
  "assumptions": ["..."],
  "confidence": 0.0,
  "open_questions": ["..."]
}

User message:
`;

export async function callModelForStructured(adapter: any, apiKey: string, model: string, userMessage: string) {
  const res = await adapter.chat(apiKey, {
    model,
    messages: [{ role: 'user', content: STRUCTURED_PROMPT + userMessage }],
  });
  let parsed: any = null;
  try {
    const m = res.text.match(/\{[\s\S]*\}/);
    parsed = m ? JSON.parse(m[0]) : null;
  } catch {}
  return { raw: res.text as string, structured: parsed, tokensIn: res.tokensIn, tokensOut: res.tokensOut };
}

export function buildSummary(items: { modelKey: string; structured: any }[]) {
  const agreements: string[] = [];
  const disagreements: string[] = [];
  const gaps: string[] = [];
  const assumptions = new Set<string>();
  const risks = new Set<string>();
  const openQuestions = new Set<string>();
  for (const item of items) {
    const s = item.structured;
    if (!s) { gaps.push(`${item.modelKey}: no structured output`); continue; }
    (s.assumptions ?? []).forEach((a: string) => assumptions.add(a));
    (s.risks ?? []).forEach((r: string) => risks.add(r));
    (s.open_questions ?? []).forEach((q: string) => openQuestions.add(q));
  }
  const proposals = items.map(i => ({ k: i.modelKey, p: i.structured?.proposal })).filter(x => typeof x.p === 'string');
  if (proposals.length >= 2) {
    const unique = new Set(proposals.map(p => p.p));
    if (unique.size === 1) agreements.push(`All models agree on proposal: ${proposals[0].p}`);
    else disagreements.push(`Proposals differ across ${unique.size} variants`);
  }
  return {
    agreements, disagreements, gaps,
    assumptions: Array.from(assumptions),
    risks: Array.from(risks),
    open_questions: Array.from(openQuestions),
    proposed_decision: proposals[0]?.p ?? null,
  };
}
EOF

# ============ app/layout.tsx ============
cat > app/layout.tsx << 'EOF'
export const metadata = { title: 'AI Hub v0.1' };
export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="ar" dir="rtl">
      <body style={{ fontFamily: 'system-ui, sans-serif', maxWidth: 900, margin: '0 auto', padding: 16 }}>
        <nav style={{ marginBottom: 24 }}>
          <a href="/" style={{ marginLeft: 16 }}>الرئيسية</a>
          <a href="/providers" style={{ marginLeft: 16 }}>المزودون</a>
          <a href="/chat">المحادثة</a>
        </nav>
        {children}
      </body>
    </html>
  );
}
EOF

# ============ app/page.tsx ============
cat > app/page.tsx << 'EOF'
export default function Home() {
  return (
    <main>
      <h1>AI Hub v0.1</h1>
      <p>منصة موحدة لعدة مزودي ذكاء اصطناعي — نموذج أولي.</p>
      <ul>
        <li><a href="/providers">إدارة المزودين</a></li>
        <li><a href="/chat">المحادثة مع عدة نماذج</a></li>
      </ul>
    </main>
  );
}
EOF

# ============ app/providers/page.tsx ============
cat > app/providers/page.tsx << 'EOF'
'use client';
import { useEffect, useState } from 'react';

export default function ProvidersPage() {
  const [providers, setProviders] = useState<any[]>([]);
  const [form, setForm] = useState({ name: '', api_base_url: '', auth_type: 'bearer', adapter_type: 'openai_compatible', api_key: '' });
  const load = () => fetch('/api/providers').then(r => r.json()).then(setProviders);
  useEffect(() => { load(); }, []);

  const add = async () => {
    const r = await fetch('/api/providers', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(form) });
    const d = await r.json();
    if (!r.ok) alert(d.error);
    else { setForm({ ...form, name: '', api_base_url: '', api_key: '' }); load(); }
  };
  const test = async (id: string) => {
    const r = await fetch(`/api/providers/${id}/test`, { method: 'POST' });
    const d = await r.json();
    alert(d.ok ? `اتصال ناجح — ${d.models?.length} نموذج متاح` : `فشل: ${d.error}`);
  };
  const discover = async (id: string) => {
    const r = await fetch(`/api/providers/${id}/models`, { method: 'POST' });
    const d = await r.json();
    if (!r.ok) alert(d.error);
    else alert(`تم حفظ ${d.inserted ?? 0} نموذج`);
  };

  return (
    <main>
      <h1>المزودون</h1>
      <section style={{ marginBottom: 32, padding: 16, border: '1px solid #ccc' }}>
        <h2>إضافة مزود</h2>
        <input placeholder="الاسم" value={form.name} onChange={e => setForm({ ...form, name: e.target.value })} /><br/>
        <input placeholder="Base URL" value={form.api_base_url} onChange={e => setForm({ ...form, api_base_url: e.target.value })} style={{ width: 400 }} /><br/>
        <select value={form.adapter_type} onChange={e => setForm({ ...form, adapter_type: e.target.value })}>
          <option value="openai_compatible">OpenAI-compatible</option>
          <option value="anthropic">Anthropic (Claude)</option>
        </select><br/>
        <input type="password" placeholder="API Key" value={form.api_key} onChange={e => setForm({ ...form, api_key: e.target.value })} style={{ width: 400 }} /><br/>
        <button onClick={add}>إضافة</button>
      </section>
      <section>
        <h2>القائمة</h2>
        {providers.map(p => (
          <div key={p.id} style={{ padding: 8, borderBottom: '1px solid #eee' }}>
            <strong>{p.name}</strong> — {p.api_base_url} ({p.adapter_type})
            <button onClick={() => test(p.id)} style={{ marginRight: 8 }}>اختبار</button>
            <button onClick={() => discover(p.id)}>اكتشاف النماذج</button>
          </div>
        ))}
      </section>
    </main>
  );
}
EOF

# ============ app/chat/page.tsx ============
cat > app/chat/page.tsx << 'EOF'
'use client';
import { useEffect, useState } from 'react';

export default function ChatPage() {
  const [convId, setConvId] = useState('');
  const [models, setModels] = useState<any[]>([]);
  const [selected, setSelected] = useState<string[]>([]);
  const [messages, setMessages] = useState<any[]>([]);
  const [input, setInput] = useState('');
  const [busy, setBusy] = useState(false);
  const [summary, setSummary] = useState<any>(null);

  useEffect(() => {
    (async () => {
      const pRes = await fetch('/api/projects', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ name: 'Default' }) }).then(r => r.json());
      const cRes = await fetch('/api/conversations', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ project_id: pRes.id, title: 'Chat' }) }).then(r => r.json());
      setConvId(cRes.id);
      const mRes = await fetch('/api/models').then(r => r.json());
      setModels(Array.isArray(mRes) ? mRes : []);
    })();
  }, []);

  const loadMessages = async (cid: string) => {
    const r = await fetch(`/api/conversations/${cid}/messages`).then(r => r.json());
    setMessages(Array.isArray(r) ? r : []);
  };
  const toggleModel = (id: string) => setSelected(prev => prev.includes(id) ? prev.filter(x => x !== id) : [...prev, id]);

  const send = async () => {
    if (!input.trim() || !convId || selected.length === 0) { alert('اكتب رسالة واختر نموذجاً'); return; }
    setBusy(true); setSummary(null);
    try {
      const r = await fetch('/api/runs', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ conversation_id: convId, mode: 'parallel', selected_model_ids: selected, user_message: input }) });
      const d = await r.json();
      if (!r.ok) alert(d.error);
      else { setSummary(d.summary); setInput(''); loadMessages(convId); }
    } finally { setBusy(false); }
  };

  return (
    <main>
      <h1>المحادثة</h1>
      <section style={{ marginBottom: 16 }}>
        <h3>اختر النماذج ({selected.length} مختار)</h3>
        {models.length === 0 && <p>لا توجد نماذج. أضف مزوداً أولاً.</p>}
        {models.map(m => (
          <label key={m.id} style={{ display: 'inline-block', marginLeft: 12 }}>
            <input type="checkbox" checked={selected.includes(m.id)} onChange={() => toggleModel(m.id)} />
            {m.providers?.name} / {m.display_name}
          </label>
        ))}
      </section>
      <section style={{ marginBottom: 16 }}>
        <h3>الرسائل</h3>
        {messages.map(m => (<div key={m.id} style={{ padding: 8, borderBottom: '1px solid #eee' }}><strong>{m.role}:</strong> {m.content}</div>))}
      </section>
      <textarea rows={4} style={{ width: '100%' }} value={input} onChange={e => setInput(e.target.value)} placeholder="اكتب رسالتك" />
      <button onClick={send} disabled={busy}>{busy ? 'جاري الإرسال...' : 'إرسال'}</button>
      {summary && (<section style={{ marginTop: 16, padding: 16, border: '1px solid #ccc' }}><h3>ملخص العقل المركزي</h3><pre>{JSON.stringify(summary, null, 2)}</pre></section>)}
    </main>
  );
}
EOF

# ============ app/api/providers/route.ts ============
cat > app/api/providers/route.ts << 'EOF'
import { NextRequest, NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';
import { encrypt } from '@/lib/crypto';

export async function GET() {
  const { data, error } = await supabaseAdmin.from('providers').select('id,name,api_base_url,auth_type,adapter_type,capabilities,enabled,created_at').order('created_at', { ascending: false });
  if (error) return NextResponse.json({ error: error.message }, { status: 500 });
  return NextResponse.json(data);
}

export async function POST(req: NextRequest) {
  const body = await req.json();
  const { name, api_base_url, auth_type, adapter_type, capabilities, api_key } = body;
  if (!name || !api_base_url || !api_key) return NextResponse.json({ error: 'name, api_base_url, api_key required' }, { status: 400 });
  const { data: provider, error } = await supabaseAdmin.from('providers').insert({ name, api_base_url, auth_type: auth_type ?? 'bearer', adapter_type: adapter_type ?? 'openai_compatible', capabilities: capabilities ?? {} }).select().single();
  if (error) return NextResponse.json({ error: error.message }, { status: 400 });
  const { error: credErr } = await supabaseAdmin.from('provider_credentials').insert({ provider_id: provider.id, secret_encrypted: encrypt(api_key) });
  if (credErr) return NextResponse.json({ error: credErr.message }, { status: 500 });
  await supabaseAdmin.from('audit_logs').insert({ action: 'add_provider', target_type: 'provider', target_id: provider.id, metadata: { name } });
  return NextResponse.json(provider);
}
EOF

# ============ app/api/providers/[id]/route.ts ============
cat > "app/api/providers/[id]/route.ts" << 'EOF'
import { NextRequest, NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';

export async function PATCH(req: NextRequest, { params }: { params: { id: string } }) {
  const body = await req.json();
  const { data, error } = await supabaseAdmin.from('providers').update(body).eq('id', params.id).select().single();
  if (error) return NextResponse.json({ error: error.message }, { status: 400 });
  return NextResponse.json(data);
}
export async function DELETE(_req: NextRequest, { params }: { params: { id: string } }) {
  const { error } = await supabaseAdmin.from('providers').update({ enabled: false }).eq('id', params.id);
  if (error) return NextResponse.json({ error: error.message }, { status: 400 });
  return NextResponse.json({ ok: true });
}
EOF

# ============ app/api/providers/[id]/test/route.ts ============
cat > "app/api/providers/[id]/test/route.ts" << 'EOF'
import { NextRequest, NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';
import { decrypt } from '@/lib/crypto';
import { buildAdapter } from '@/lib/providers/registry';

export async function POST(_req: NextRequest, { params }: { params: { id: string } }) {
  const { data: provider } = await supabaseAdmin.from('providers').select('*').eq('id', params.id).single();
  if (!provider) return NextResponse.json({ error: 'Provider not found' }, { status: 404 });
  const { data: cred } = await supabaseAdmin.from('provider_credentials').select('*').eq('provider_id', params.id).eq('status', 'active').single();
  if (!cred) return NextResponse.json({ error: 'No active credential' }, { status: 400 });
  try {
    const apiKey = decrypt(cred.secret_encrypted);
    const adapter = buildAdapter(provider.adapter_type, provider.api_base_url);
    const models = await adapter.listModels(apiKey);
    await supabaseAdmin.from('provider_credentials').update({ last_tested_at: new Date().toISOString() }).eq('id', cred.id);
    return NextResponse.json({ ok: true, models });
  } catch (e: any) {
    return NextResponse.json({ ok: false, error: e.message }, { status: 400 });
  }
}
EOF

# ============ app/api/providers/[id]/models/route.ts ============
cat > "app/api/providers/[id]/models/route.ts" << 'EOF'
import { NextRequest, NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';
import { decrypt } from '@/lib/crypto';
import { buildAdapter } from '@/lib/providers/registry';

export async function POST(_req: NextRequest, { params }: { params: { id: string } }) {
  const { data: provider } = await supabaseAdmin.from('providers').select('*').eq('id', params.id).single();
  if (!provider) return NextResponse.json({ error: 'Provider not found' }, { status: 404 });
  const { data: cred } = await supabaseAdmin.from('provider_credentials').select('*').eq('provider_id', params.id).eq('status', 'active').single();
  if (!cred) return NextResponse.json({ error: 'No active credential' }, { status: 400 });
  try {
    const apiKey = decrypt(cred.secret_encrypted);
    const adapter = buildAdapter(provider.adapter_type, provider.api_base_url);
    const discovered = await adapter.listModels(apiKey);
    const rows = discovered.map(m => ({ provider_id: provider.id, model_key: m.id, display_name: m.display_name ?? m.id }));
    if (rows.length === 0) return NextResponse.json({ inserted: 0, models: [] });
    const { data, error } = await supabaseAdmin.from('models').upsert(rows, { onConflict: 'provider_id,model_key' }).select();
    if (error) return NextResponse.json({ error: error.message }, { status: 400 });
    return NextResponse.json({ inserted: data?.length ?? 0, models: data });
  } catch (e: any) {
    return NextResponse.json({ error: e.message }, { status: 400 });
  }
}

export async function GET(_req: NextRequest, { params }: { params: { id: string } }) {
  const { data, error } = await supabaseAdmin.from('models').select('*').eq('provider_id', params.id).order('display_name');
  if (error) return NextResponse.json({ error: error.message }, { status: 500 });
  return NextResponse.json(data);
}
EOF

# ============ app/api/models/route.ts ============
cat > app/api/models/route.ts << 'EOF'
import { NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';

export async function GET() {
  const { data, error } = await supabaseAdmin.from('models').select('id, model_key, display_name, provider_id, providers(name, enabled)').eq('enabled', true).order('display_name');
  if (error) return NextResponse.json({ error: error.message }, { status: 500 });
  return NextResponse.json(data);
}
EOF

# ============ app/api/projects/route.ts ============
cat > app/api/projects/route.ts << 'EOF'
import { NextRequest, NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';

export async function GET() {
  const { data, error } = await supabaseAdmin.from('projects').select('*').order('created_at', { ascending: false });
  if (error) return NextResponse.json({ error: error.message }, { status: 500 });
  return NextResponse.json(data);
}
export async function POST(req: NextRequest) {
  const { name, description } = await req.json();
  if (!name) return NextResponse.json({ error: 'name required' }, { status: 400 });
  const { data, error } = await supabaseAdmin.from('projects').insert({ name, description }).select().single();
  if (error) return NextResponse.json({ error: error.message }, { status: 400 });
  return NextResponse.json(data);
}
EOF

# ============ app/api/conversations/route.ts ============
cat > app/api/conversations/route.ts << 'EOF'
import { NextRequest, NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';

export async function POST(req: NextRequest) {
  const { project_id, title } = await req.json();
  if (!project_id) return NextResponse.json({ error: 'project_id required' }, { status: 400 });
  const { data, error } = await supabaseAdmin.from('conversations').insert({ project_id, title }).select().single();
  if (error) return NextResponse.json({ error: error.message }, { status: 400 });
  return NextResponse.json(data);
}
EOF

# ============ app/api/conversations/[id]/messages/route.ts ============
cat > "app/api/conversations/[id]/messages/route.ts" << 'EOF'
import { NextRequest, NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';

export async function GET(_req: NextRequest, { params }: { params: { id: string } }) {
  const { data, error } = await supabaseAdmin.from('messages').select('*').eq('conversation_id', params.id).order('created_at');
  if (error) return NextResponse.json({ error: error.message }, { status: 500 });
  return NextResponse.json(data);
}
EOF

# ============ app/api/runs/route.ts ============
cat > app/api/runs/route.ts << 'EOF'
import { NextRequest, NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';
import { decrypt } from '@/lib/crypto';
import { buildAdapter } from '@/lib/providers/registry';
import { callModelForStructured, buildSummary } from '@/lib/orchestrator';

export async function POST(req: NextRequest) {
  const { conversation_id, mode, selected_model_ids, user_message } = await req.json();
  if (!conversation_id || !selected_model_ids?.length || !user_message) return NextResponse.json({ error: 'missing fields' }, { status: 400 });
  await supabaseAdmin.from('messages').insert({ conversation_id, role: 'user', content: user_message });
  const { data: run } = await supabaseAdmin.from('runs').insert({ conversation_id, mode: mode ?? 'parallel', selected_model_ids, status: 'running' }).select().single();
  try {
    const { data: models } = await supabaseAdmin.from('models').select('id, model_key, provider_id, providers(*)').in('id', selected_model_ids);
    const results: any[] = [];
    const processOne = async (model: any) => {
      const provider = model.providers;
      const { data: cred } = await supabaseAdmin.from('provider_credentials').select('*').eq('provider_id', provider.id).eq('status', 'active').single();
      if (!cred) throw new Error(`No active credential for ${provider.name}`);
      const apiKey = decrypt(cred.secret_encrypted);
      const adapter = buildAdapter(provider.adapter_type, provider.api_base_url);
      const start = Date.now();
      const r = await callModelForStructured(adapter, apiKey, model.model_key, user_message);
      const latency = Date.now() - start;
      await supabaseAdmin.from('provider_responses').insert({ run_id: run!.id, model_id: model.id, raw_response: r.raw, structured_response: r.structured, tokens_in: r.tokensIn, tokens_out: r.tokensOut, latency_ms: latency });
      await supabaseAdmin.from('messages').insert({ conversation_id, role: 'provider', content: `[${model.model_key}] ${(r.raw ?? '').slice(0, 2000)}` });
      results.push({ modelKey: model.model_key, structured: r.structured, raw: r.raw });
    };
    if (mode === 'sequential') { for (const m of models ?? []) await processOne(m); }
    else { await Promise.all((models ?? []).map(processOne)); }
    const summary = buildSummary(results);
    await supabaseAdmin.from('orchestrator_summaries').insert({ run_id: run!.id, agreements: summary.agreements, disagreements: summary.disagreements, gaps: summary.gaps, assumptions: summary.assumptions, risks: summary.risks, proposed_decision: summary.proposed_decision });
    await supabaseAdmin.from('runs').update({ status: 'completed', completed_at: new Date().toISOString() }).eq('id', run!.id);
    return NextResponse.json({ run_id: run!.id, summary, results });
  } catch (e: any) {
    await supabaseAdmin.from('runs').update({ status: 'failed' }).eq('id', run!.id);
    return NextResponse.json({ error: e.message }, { status: 500 });
  }
}
EOF

# ============ app/api/runs/[id]/route.ts ============
cat > "app/api/runs/[id]/route.ts" << 'EOF'
import { NextRequest, NextResponse } from 'next/server';
import { supabaseAdmin } from '@/lib/supabase';

export async function GET(_req: NextRequest, { params }: { params: { id: string } }) {
  const [{ data: run }, { data: responses }, { data: summary }] = await Promise.all([
    supabaseAdmin.from('runs').select('*').eq('id', params.id).single(),
    supabaseAdmin.from('provider_responses').select('*').eq('run_id', params.id),
    supabaseAdmin.from('orchestrator_summaries').select('*').eq('run_id', params.id).maybeSingle(),
  ]);
  return NextResponse.json({ run, responses, summary });
}
EOF

echo "✅ تم إنشاء كل الملفات بنجاح"
echo ""
echo "📁 الملفات:"
find . -type f -not -path './.git/*' -not -path './node_modules/*' | sort
echo ""
echo "الخطوة التالية:"
echo "  1. npm install"
echo "  2. cp .env.local.example .env.local && nano .env.local"
echo "  3. npm run dev"
