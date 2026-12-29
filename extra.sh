#!/bin/bash
# شغّله بعد setup.sh من نفس المجلد
set -e
mkdir -p supabase

cat > .gitignore << 'EOF'
node_modules/
.next/
.env*
!.env.example
EOF

cat > .env.example << 'EOF'
NEXT_PUBLIC_SUPABASE_URL=
SUPABASE_SERVICE_ROLE_KEY=
# openssl rand -base64 32
SECRETS_MASTER_KEY=
APP_PASSWORD=
EOF

cat > middleware.ts << 'EOF'
import { NextRequest, NextResponse } from 'next/server';

export function middleware(req: NextRequest) {
  const pass = process.env.APP_PASSWORD;
  const auth = req.headers.get('authorization');
  if (pass && auth === `Basic ${btoa(`admin:${pass}`)}`) return NextResponse.next();
  return new NextResponse('Auth required', { status: 401, headers: { 'WWW-Authenticate': 'Basic realm="ai-hub"' } });
}
EOF

sed -i 's/"next": "14.1.0"/"next": "14.2.35"/' package.json

python3 - << 'EOF'
import re
p='lib/providers/anthropic.ts'
s=open(p,encoding='utf-8').read()
new='''async listModels(apiKey) {
      const res = await fetch(`${baseUrl}/models`, { headers: { 'x-api-key': apiKey, 'anthropic-version': '2023-06-01' } });
      if (!res.ok) throw new Error(`listModels failed ${res.status}: ${await res.text()}`);
      const data: any = await res.json();
      return (data.data ?? []).map((m: any) => ({ id: m.id, display_name: m.display_name ?? m.id }));
    },
  };
}
'''
s=re.sub(r'async listModels\(_apiKey\).*\Z', lambda m:new, s, flags=re.S)
open(p,'w',encoding='utf-8').write(s)
EOF

cat > supabase/schema.sql << 'EOF'
create table providers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  api_base_url text not null,
  auth_type text not null default 'bearer',
  adapter_type text not null default 'openai_compatible',
  capabilities jsonb not null default '{}',
  enabled boolean not null default true,
  created_at timestamptz not null default now()
);
create table provider_credentials (
  id uuid primary key default gen_random_uuid(),
  provider_id uuid not null references providers(id) on delete cascade,
  secret_encrypted text not null,
  status text not null default 'active',
  last_tested_at timestamptz,
  created_at timestamptz not null default now()
);
create table models (
  id uuid primary key default gen_random_uuid(),
  provider_id uuid not null references providers(id) on delete cascade,
  model_key text not null,
  display_name text,
  enabled boolean not null default true,
  unique (provider_id, model_key)
);
create table projects (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  description text,
  created_at timestamptz not null default now()
);
create table conversations (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references projects(id) on delete cascade,
  title text,
  created_at timestamptz not null default now()
);
create table messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references conversations(id) on delete cascade,
  role text not null,
  content text not null,
  created_at timestamptz not null default now()
);
create table runs (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references conversations(id) on delete cascade,
  mode text not null default 'parallel',
  selected_model_ids jsonb not null,
  status text not null,
  completed_at timestamptz,
  created_at timestamptz not null default now()
);
create table provider_responses (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null references runs(id) on delete cascade,
  model_id uuid not null references models(id),
  raw_response text,
  structured_response jsonb,
  tokens_in int,
  tokens_out int,
  latency_ms int,
  created_at timestamptz not null default now()
);
create table orchestrator_summaries (
  id uuid primary key default gen_random_uuid(),
  run_id uuid not null unique references runs(id) on delete cascade,
  agreements jsonb,
  disagreements jsonb,
  gaps jsonb,
  assumptions jsonb,
  risks jsonb,
  proposed_decision text,
  created_at timestamptz not null default now()
);
create table audit_logs (
  id uuid primary key default gen_random_uuid(),
  action text not null,
  target_type text,
  target_id uuid,
  metadata jsonb,
  created_at timestamptz not null default now()
);

alter table providers enable row level security;
alter table provider_credentials enable row level security;
alter table models enable row level security;
alter table projects enable row level security;
alter table conversations enable row level security;
alter table messages enable row level security;
alter table runs enable row level security;
alter table provider_responses enable row level security;
alter table orchestrator_summaries enable row level security;
alter table audit_logs enable row level security;
EOF
echo "تم"
