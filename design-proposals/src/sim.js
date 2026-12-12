/* Splash prototype backend — a self-contained simulation of the pieces of Splash a UI talks to:
   the serve lifecycle (stopped → starting → ready → stopping | failed), model catalogue and downloads,
   launch settings that mirror `splash serve` flags, streamed chat (thinking, tool calls, markdown),
   a request scheduler with speculative-decoding metrics, logs, and optional agent traffic.
   All numbers are illustrative. Exposes window.Sim. No dependencies. */
(function () {
  'use strict';
  const LS = 'splash-proto-v3:' + (typeof location !== 'undefined' ? location.pathname : '');
  const rnd = (a, b) => a + Math.random() * (b - a);
  const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms / Sim.proto.speed));

  /* ───────────── static data ───────────── */
  const MACHINE = { chip: 'Apple M5 Pro', gpuCores: 20, memGB: 48, budgetGB: 36 };

  const MODELS = [
    { id: 'qwen3.8-27b', name: 'Qwen3.8-27B', family: 'Qwen', hub: 'unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M', params: '27B dense', quant: 'UD-Q4_K_M', sizeGB: 16.8, draftGB: 1.9, minMemGB: 19.5, kvGB100k: 1.9, tps: 74, prefill: 363, ctx: 262144, vision: true, thinking: true, installed: true, blurb: 'Dense, strongest reasoning per GB. Best for careful coding.' },
    { id: 'qwen3.6-35b-a3b', name: 'Qwen3.6-35B-A3B', family: 'Qwen', hub: 'unsloth/Qwen3.6-35B-A3B-GGUF:UD-Q4_K_M', params: '35B · 3B active', quant: 'UD-Q4_K_M', sizeGB: 21.4, draftGB: 1.6, minMemGB: 24, kvGB100k: 1.1, tps: 210, prefill: 2011, ctx: 262144, vision: true, thinking: true, installed: true, blurb: 'Mixture-of-experts. Fastest decode; ideal for agents.' },
    { id: 'flint', name: 'Flint', family: 'Flint', hub: 'unsloth/flint-GGUF:UD-Q4_K_XL', params: '30B', quant: 'UD-Q4_K_XL', sizeGB: 18.3, draftGB: 1.4, minMemGB: 21, kvGB100k: 1.4, tps: 120, prefill: 900, ctx: 131072, vision: false, thinking: false, installed: true, blurb: 'Decides for itself when to think. Text only.' },
    { id: 'qwen4-35b-a3b', name: 'Qwen4-35B-A3B', family: 'Qwen', hub: 'unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M', params: '35B · 3B active', quant: 'UD-Q4_K_M', sizeGB: 21.9, draftGB: 1.7, minMemGB: 24.5, kvGB100k: 0.9, tps: 205, prefill: 2100, ctx: 1048576, vision: true, thinking: true, installed: false, blurb: 'Up to 1,048,576 tokens of context when memory permits.' },
    { id: 'qwen3.8-flash-next', name: 'Qwen3.8-Flash-Next', family: 'Qwen', hub: 'ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF:Q2_0', params: 'Flash', quant: 'Q2_0', sizeGB: 11.2, draftGB: 1.2, minMemGB: 13.5, kvGB100k: 1.0, tps: 95, prefill: 1312, ctx: 262144, vision: true, thinking: true, installed: false, blurb: '2-bit weights: runs comfortably on 24 GB Macs.' },
    { id: 'inkling-2-mini', name: 'Inkling-2-Mini', family: 'Inkling', hub: 'unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M', params: 'Mini', quant: 'UD-Q4_K_M', sizeGB: 7.4, draftGB: 0.9, minMemGB: 9.5, kvGB100k: 0.8, tps: 160, prefill: 1400, ctx: 131072, vision: true, thinking: true, installed: false, blurb: 'Small and quick; may still reason briefly.' },
    { id: 'ornith-1.5-122b', name: 'Ornith-1.5-122B', family: 'Qwen', hub: 'unsloth/Ornith-1.5-122B-GGUF:UD-Q4_K_XL', params: '122B · 10B active', quant: 'UD-Q4_K_XL', sizeGB: 69.5, draftGB: 2.4, minMemGB: 33, kvGB100k: 2.1, tps: 38, prefill: 260, ctx: 262144, vision: false, thinking: true, installed: false, blurb: 'Largest. Streams experts from SSD; needs a big Mac.' },
  ];

  /* Mirrors `splash serve` options (server/serve_options.py). `def` is the default; `flag` how the CLI spells it. */
  const SETTING_DEFS = [
    { key: 'maxMemory', group: 'Memory & context', label: 'Max memory', flag: '--max-memory', type: 'select', options: ['Auto', '16G', '24G', '28G', '32G', '36G'], def: 'Auto', help: 'Cap Metal memory use. Auto sizes it to this Mac.' },
    { key: 'maxContext', group: 'Memory & context', label: 'Context limit', flag: '--max-context', type: 'select', options: ['Auto', '32K', '100K', '256K', '1M'], def: 'Auto', help: 'Splash sizes context from free memory. Set to override.' },
    { key: 'idleRelease', group: 'Memory & context', label: 'Release when idle', flag: '--idle-release', type: 'select', options: ['10m', '1m', '30m', 'Off'], def: '10m', help: 'Unload the model after this long without requests.' },
    { key: 'languageOnly', group: 'Memory & context', label: 'Text only (skip vision)', flag: '--language-only', type: 'toggle', def: false, help: 'Do not load the vision tower. Saves memory.' },
    { key: 'kvFormat', group: 'Precision', label: 'KV cache', flag: '--kv-format', type: 'select', options: ['INT8', 'BF16', 'NVFP4'], def: 'INT8', help: 'BF16 is exact but twice the size. NVFP4 is Qwen4 only.' },
    { key: 'stateFormat', group: 'Precision', label: 'Recurrent state', flag: '--state-format', type: 'select', options: ['FP32', 'BF16'], def: 'FP32', help: 'BF16 halves recurrent state size.' },
    { key: 'activations', group: 'Precision', label: 'Activations', flag: '--activations', type: 'select', options: ['Auto', 'BF16'], def: 'Auto', help: 'BF16 avoids 8-bit rounding in prefill.' },
    { key: 'disableAne', group: 'Precision', label: 'Disable Neural Engine', flag: '--disable-ane', type: 'toggle', def: false, help: 'Prefill on the GPU alone.' },
    { key: 'maxCacheDisk', group: 'Cache', label: 'SSD cache size', flag: '--max-cache-disk', type: 'select', options: ['Auto', '8G', '16G', '32G', 'Off'], def: 'Auto', help: 'Prefix and state cache on SSD (auto: up to 32 GiB).' },
    { key: 'persistentCache', group: 'Cache', label: 'Keep cache across restarts', flag: '--persistent-cache', type: 'toggle', def: false, help: 'Off by default.' },
    { key: 'lanes', group: 'Serving', label: 'Concurrent requests', flag: '--max-concurrent-requests', type: 'select', options: ['4', '2', '6', '8'], def: '4', help: 'Requests decoded at once. More lanes, more memory.' },
    { key: 'port', group: 'Serving', label: 'Port', flag: '--port', type: 'text', def: '8000', help: 'Where the HTTP API and chat page listen.' },
    { key: 'lan', group: 'Serving', label: 'Allow LAN access', flag: '--host 0.0.0.0', type: 'toggle', def: false, help: 'Listens on localhost without authentication by default.' },
    { key: 'apiKey', group: 'Serving', label: 'Require API key', flag: '--api-key', type: 'toggle', def: false, help: 'Clients must send Authorization: Bearer …' },
    { key: 'reasoning', group: 'Serving', label: 'Default reasoning', flag: '--default-reasoning-effort', type: 'select', options: ['Model default', 'None', 'Low', 'Medium', 'High'], def: 'Model default', help: 'Applied to requests that do not say.' },
  ];
  const AGENTS = [
    { id: 'opencode', name: 'opencode', cmd: 'splash opencode', installed: true },
    { id: 'claude', name: 'Claude Code', cmd: 'splash claude', installed: true },
    { id: 'codex', name: 'Codex', cmd: 'splash codex', installed: false },
    { id: 'hermes', name: 'Hermes', cmd: 'splash hermes', installed: false },
    { id: 'pi', name: 'pi', cmd: 'splash pi', installed: false },
  ];
  const ENDPOINTS = [
    { method: 'POST', path: '/v1/chat/completions', note: 'OpenAI Chat' },
    { method: 'POST', path: '/v1/responses', note: 'OpenAI Responses' },
    { method: 'POST', path: '/v1/messages', note: 'Anthropic Messages' },
    { method: 'POST', path: '/v1/completions', note: 'Text completion' },
    { method: 'GET', path: '/v1/models', note: 'Loaded model' },
    { method: 'GET', path: '/status', note: 'Engine status' },
    { method: 'GET', path: '/metrics', note: 'Prometheus metrics' },
  ];

  /* ───────────── event bus + persistence ───────────── */
  const bus = {};
  const on = (evt, fn) => { (bus[evt] = bus[evt] || new Set()).add(fn); return () => bus[evt].delete(fn); };
  const emit = (evt, data) => { (bus[evt] || []).forEach((fn) => { try { fn(data); } catch (e) { console.error(e); } }); };
  let saveTimer = 0;
  const save = () => {
    clearTimeout(saveTimer);
    saveTimer = setTimeout(() => {
      try {
        localStorage.setItem(LS, JSON.stringify({
          settings: Sim.settings, installed: MODELS.filter((m) => m.installed).map((m) => m.id),
          chats: Sim.chats.map((c) => ({ ...c, messages: c.messages.map((m) => (m.status === 'streaming' || m.status === 'prefill' ? { ...m, status: 'stopped' } : m)) })),
          lastModel: Sim.state.modelId || Sim.lastModel,
        }));
      } catch (e) { /* storage unavailable */ }
    }, 200);
  };

  /* ───────────── formatting helpers ───────────── */
  const fmt = {
    gb: (v, d = 1) => `${v.toFixed(d)} GB`,
    num: (v) => Math.round(v).toLocaleString('en-US'),
    tps: (v) => (v >= 100 ? Math.round(v) : v.toFixed(1)),
    ms: (v) => (v >= 1000 ? `${(v / 1000).toFixed(2)} s` : `${Math.round(v)} ms`),
    dur: (s) => { s = Math.max(0, Math.round(s)); const m = Math.floor(s / 60); return m ? `${m}m ${String(s % 60).padStart(2, '0')}s` : `${s}s`; },
    ago: (t) => { const s = (Date.now() - t) / 1000; if (s < 45) return 'just now'; if (s < 3600) return `${Math.round(s / 60)} min ago`; if (s < 86400) return `${Math.round(s / 3600)} h ago`; return `${Math.round(s / 86400)} d ago`; },
    time: (t) => new Date(t).toLocaleTimeString('en-GB', { hour12: false }),
    tokens: (t) => Math.max(1, Math.round(t.length / 3.8)),
    ctx: (n) => (n >= 1048576 ? `${n / 1048576}M` : n >= 1024 ? `${Math.round(n / 1024)}K` : String(n)),
  };

  /* ───────────── markdown (streaming-safe) ───────────── */
  const esc = (s) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
  function hl(code, lang) {
    if (/^(bash|sh|shell|text|json|)$/.test(lang || '')) return esc(code);
    const keep = [];
    const put = (cls, m) => { keep.push(`<span class="tok-${cls}">${m}</span>`); return `\u0000K${keep.length - 1}K\u0000`; };
    let h = esc(code);
    h = h.replace(/(#.*$|\/\/.*$)/gm, (m) => put('c', m));
    h = h.replace(/(&quot;.*?&quot;|'[^'\n]*')/g, (m) => put('s', m));
    h = h.replace(/\b(def|return|import|from|class|if|elif|else|for|while|in|not|and|or|with|as|try|except|raise|lambda|const|let|var|function|async|await|yield|None|True|False|self|print)\b/g, '<span class="tok-k">$1</span>');
    h = h.replace(/\b(\d+(?:\.\d+)?)\b/g, '<span class="tok-n">$1</span>');
    return h.replace(/\u0000K(\d+)K\u0000/g, (_, i) => keep[i]);
  }
  function inline(s) {
    return esc(s)
      .replace(/`([^`]+)`/g, '<code>$1</code>')
      .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
      .replace(/(^|[\s(])\*([^*\s][^*]*)\*/g, '$1<em>$2</em>')
      .replace(/\[([^\]]+)\]\((https?:[^)\s]+)\)/g, '<a href="$2" target="_blank" rel="noopener">$1</a>');
  }
  function md(text) {
    const out = [];
    const parts = text.split(/(```[\w-]*\n[\s\S]*?(?:```|$))/);
    for (const part of parts) {
      const f = /^```([\w-]*)\n([\s\S]*?)(```)?$/.exec(part);
      if (f) {
        const code = f[2].replace(/\n$/, '');
        out.push(`<div class="codeblock"><div class="codehead"><span class="codelang">${esc(f[1] || 'text')}</span><button type="button" class="codecopy" data-copy="${esc(code).replace(/\n/g, '&#10;')}">Copy</button></div><pre><code>${hl(code, f[1])}</code></pre></div>`);
        continue;
      }
      const blocks = part.split(/\n{2,}/);
      for (const b of blocks) {
        const t = b.trim();
        if (!t) continue;
        let m;
        if ((m = /^(#{1,3})\s+(.*)$/.exec(t))) out.push(`<h${m[1].length + 2}>${inline(m[2])}</h${m[1].length + 2}>`);
        else if (/^([-*]\s+.+(\n|$))+$/.test(t)) out.push(`<ul>${t.split('\n').map((l) => `<li>${inline(l.replace(/^[-*]\s+/, ''))}</li>`).join('')}</ul>`);
        else if (/^(\d+\.\s+.+(\n|$))+$/.test(t)) out.push(`<ol>${t.split('\n').map((l) => `<li>${inline(l.replace(/^\d+\.\s+/, ''))}</li>`).join('')}</ol>`);
        else out.push(`<p>${inline(t).replace(/\n/g, '<br>')}</p>`);
      }
    }
    return out.join('');
  }
  async function copy(text) {
    try { await navigator.clipboard.writeText(text); } catch (e) {
      const ta = document.createElement('textarea'); ta.value = text; document.body.appendChild(ta); ta.select();
      try { document.execCommand('copy'); } catch (_) { /* ignore */ } ta.remove();
    }
    emit('toast', { kind: 'ok', text: 'Copied to clipboard' });
  }
  /* Delegated handler for the Copy buttons md() renders. */
  function bindCopy(root) {
    root.addEventListener('click', (e) => {
      const b = e.target.closest('[data-copy]');
      if (!b) return;
      copy(b.getAttribute('data-copy'));
      const old = b.textContent; b.textContent = 'Copied'; setTimeout(() => { b.textContent = old; }, 1200);
    });
  }

  /* ───────────── core state ───────────── */
  const Sim = {
    machine: MACHINE, models: MODELS, settingDefs: SETTING_DEFS, agents: AGENTS, endpoints: ENDPOINTS, fmt, md, copy, bindCopy, on, emit,
    proto: { speed: 1, failNextStart: false, traffic: false },
    settings: Object.fromEntries(SETTING_DEFS.map((d) => [d.key, d.def])),
    state: { phase: 'stopped', modelId: null, label: '', stepIndex: -1, steps: [], progress: 0, warm: { done: 0, total: 12 }, error: null, remedy: null, since: 0, ctx: 0 },
    chats: [], requests: [], logs: [], downloads: {},
    metrics: { now: { tps: 0, prefill: 0, ttft: 0, accept: 0, perCycle: 0, active: 0, queued: 0, memGB: 0, weightsGB: 0, kvGB: 0, cacheHit: 0, uptime: 0 }, history: { tps: [], accept: [], mem: [], kv: [] }, totals: { requests: 0, tokens: 0 } },
    lastModel: 'qwen3.8-27b',
  };
  const model = (id) => MODELS.find((m) => m.id === id);
  Sim.model = model;
  Sim.activeModel = () => model(Sim.state.modelId);
  Sim.isReady = () => Sim.state.phase === 'ready';
  Sim.statusText = () => {
    const s = Sim.state, m = Sim.activeModel();
    switch (s.phase) {
      case 'ready': return `Ready · ${m.name}`;
      case 'starting': return s.label;
      case 'stopping': return 'Stopping…';
      case 'failed': return 'Start failed';
      default: return 'Stopped';
    }
  };

  function log(text, level = 'info') {
    const e = { t: Date.now(), text, level };
    Sim.logs.push(e); if (Sim.logs.length > 400) Sim.logs.shift();
    emit('log', e);
  }
  const setState = (patch) => { Object.assign(Sim.state, patch); emit('state', Sim.state); };

  /* ───────────── settings ───────────── */
  Sim.setSetting = (key, value) => { Sim.settings[key] = value; emit('settings', Sim.settings); save(); };
  Sim.resetSettings = () => { SETTING_DEFS.forEach((d) => { Sim.settings[d.key] = d.def; }); emit('settings', Sim.settings); save(); };
  Sim.nonDefault = () => SETTING_DEFS.filter((d) => Sim.settings[d.key] !== d.def);
  Sim.cli = (modelId) => {
    const m = model(modelId || Sim.state.modelId || Sim.lastModel);
    const args = [`splash serve --model ${m.hub}`];
    for (const d of Sim.nonDefault()) {
      const v = Sim.settings[d.key];
      if (d.type === 'toggle') { if (v) args.push(d.flag); } else args.push(`${d.flag} ${/\d/.test(v) ? v : String(v).toLowerCase()}`);
    }
    return args.join(' \\\n  ');
  };
  const parseGB = (s) => (s === 'Auto' ? null : parseFloat(s));
  const parseCtx = (s) => (s === 'Auto' ? null : s === '1M' ? 1000000 : parseInt(s, 10) * 1024);
  Sim.plan = (modelId) => {
    const m = model(modelId), cap = parseGB(Sim.settings.maxMemory), budget = cap || MACHINE.budgetGB;
    const want = parseCtx(Sim.settings.maxContext);
    const room = budget - m.minMemGB - m.draftGB * 0.2;
    const autoCtx = clamp(Math.floor((room / m.kvGB100k) * 100000 / 4096) * 4096, 0, m.ctx);
    const ctx = want || autoCtx;
    const needGB = m.minMemGB + m.draftGB * 0.2 + (m.kvGB100k * ctx) / 100000;
    return { budget, ctx: Math.min(ctx, m.ctx), needGB, fits: needGB <= budget + 0.01 && ctx >= 4096, autoCtx };
  };

  /* ───────────── models: download / remove ───────────── */
  Sim.download = async (id) => {
    const m = model(id);
    if (m.installed || Sim.downloads[id]) return;
    const total = (m.sizeGB + m.draftGB) * 1e9;
    Sim.downloads[id] = { done: 0, total, cancelled: false };
    log(`Downloading · ${m.hub}`);
    emit('models', MODELS);
    const d = Sim.downloads[id];
    while (d.done < total && !d.cancelled) {
      await sleep(120);
      d.done = Math.min(total, d.done + total / (30 + m.sizeGB));
      emit('download', { id, ...d });
    }
    delete Sim.downloads[id];
    if (!d.cancelled) { m.installed = true; log(`Prepared · ${m.name}`); emit('toast', { kind: 'ok', text: `${m.name} is ready to serve` }); }
    emit('models', MODELS); save();
  };
  Sim.cancelDownload = (id) => { if (Sim.downloads[id]) Sim.downloads[id].cancelled = true; };
  Sim.removeModel = (id) => {
    if (Sim.state.modelId === id && Sim.state.phase !== 'stopped') return false;
    model(id).installed = false; emit('models', MODELS); save(); return true;
  };

  /* ───────────── server lifecycle ───────────── */
  let runToken = 0;
  Sim.startServer = async (id) => {
    const m = model(id);
    if (!m || ['starting', 'stopping'].includes(Sim.state.phase)) return;
    if (Sim.state.phase === 'ready') await Sim.stopServer();
    const token = ++runToken;
    Sim.lastModel = id;
    const cancelled = () => token !== runToken;
    const needsDl = !m.installed;
    const steps = [...(needsDl ? ['Downloading'] : ['Verifying']), 'Loading weights', 'Warming up', 'Ready'];
    setState({ phase: 'starting', modelId: id, steps, stepIndex: 0, progress: 0, label: steps[0], error: null, remedy: null, warm: { done: 0, total: 12 }, since: Date.now() });
    log(`Loading · ${m.hub}`);
    if (needsDl) {
      const p = Sim.download(id);
      const t = setInterval(() => { const d = Sim.downloads[id]; if (d) setState({ progress: d.done / d.total, label: `Downloading · ${fmt.gb(d.done / 1e9)} of ${fmt.gb(d.total / 1e9)}` }); }, 150);
      await p; clearInterval(t);
      if (cancelled() || !m.installed) return setState({ phase: 'stopped', label: '', modelId: null });
    } else {
      for (let i = 1; i <= 10 && !cancelled(); i++) { setState({ progress: i / 10, label: `Verifying · ${m.name}` }); await sleep(60); }
    }
    if (cancelled()) return;
    const plan = Sim.plan(id);
    setState({ stepIndex: 1, progress: 0, label: 'Loading weights' });
    const loadMs = 900 + m.sizeGB * 70;
    for (let i = 1; i <= 20 && !cancelled(); i++) { setState({ progress: i / 20, label: `Loading weights · ${fmt.gb(m.sizeGB * i / 20)} of ${fmt.gb(m.sizeGB)}` }); await sleep(loadMs / 20); }
    if (cancelled()) return;
    if (Sim.proto.failNextStart || !plan.fits) {
      const forced = Sim.proto.failNextStart && plan.fits;
      Sim.proto.failNextStart = false;
      const need = plan.needGB.toFixed(1), have = plan.budget.toFixed(0);
      const remedy = parseGB(Sim.settings.maxMemory) ? { kind: 'memoryLimit', title: 'Start Without a Limit', value: 'Auto' }
        : { kind: 'autoContext', title: 'Start with Auto Context', value: 'Auto' };
      log(`Error · not enough memory: needs ${need} GB, budget is ${have} GB`, 'error');
      return setState({ phase: 'failed', error: { kind: 'memory', message: forced ? `Metal could not allocate ${m.name}'s weights (simulated failure). Free some memory or lower the context, then try again.` : `${m.name} needs about ${need} GB${plan.ctx >= 4096 ? ` with a ${fmt.ctx(plan.ctx)}-token context` : ' even with the smallest context'}, but this Mac can give Splash ${have} GB.`, needGB: +need, haveGB: +have }, remedy, label: 'Not enough memory' });
    }
    setState({ stepIndex: 2, progress: 0, label: 'Warming up · 0 of 12 steps', ctx: plan.ctx });
    for (let i = 1; i <= 12 && !cancelled(); i++) { await sleep(170); setState({ warm: { done: i, total: 12 }, progress: i / 12, label: `Warming up · ${i} of 12 steps` }); log(`Warming up · ${i} of 12 steps`); }
    if (cancelled()) return;
    setState({ phase: 'ready', stepIndex: 3, progress: 1, label: 'Ready', since: Date.now(), ctx: plan.ctx });
    log(`Ready · ${Sim.settings.lanes} lanes · ${fmt.ctx(plan.ctx)} context · http://127.0.0.1:${Sim.settings.port}`);
    save();
  };
  Sim.applyRemedy = () => {
    const r = Sim.state.remedy; if (!r) return;
    if (r.kind === 'memoryLimit') Sim.setSetting('maxMemory', 'Auto'); else Sim.setSetting('maxContext', 'Auto');
    Sim.proto.failNextStart = false;
    return Sim.startServer(Sim.state.modelId);
  };
  Sim.stopServer = async () => {
    if (['stopped', 'stopping'].includes(Sim.state.phase)) return;
    runToken++;
    setState({ phase: 'stopping', label: 'Stopping…' });
    Sim.requests.filter((r) => ['queued', 'prefill', 'decode'].includes(r.status)).forEach((r) => finish(r, 'error', 'Server stopped'));
    log('Stopping · flushing caches');
    await sleep(750);
    setState({ phase: 'stopped', modelId: null, label: '', progress: 0, error: null, remedy: null });
    Sim.metrics.now = { ...Sim.metrics.now, tps: 0, active: 0, queued: 0, memGB: 0, weightsGB: 0, kvGB: 0 };
    log('Stopped');
  };
  Sim.switchModel = (id) => Sim.startServer(id);

  /* ───────────── response scripts ───────────── */
  function compose(prompt, hasImage, m, reasoning) {
    const p = prompt.toLowerCase();
    const thinking = reasoning && m.thinking ? 'The user wants a clear answer. Let me work out the key points first, check them against what I know, then decide the order: the short version up front, detail after, and a concrete example if it helps. Keep it tight.' : '';
    let segs;
    if (hasImage && m.vision) segs = [{ k: 'text', t: 'I can see the image you attached. It shows a **clean, well-lit scene** with a clear subject in the centre and a soft background.\n\nA few things I notice:\n\n- The composition is balanced, with the subject slightly left of centre\n- Colours are muted, with one warm accent\n- There is no legible text, so I cannot read any labels\n\nTell me what you want from it — a description for alt text, a critique, or something to extract — and I will focus on that.' }];
    else if (hasImage) segs = [{ k: 'text', t: `${m.name} is text-only, so it cannot read images. Switch to a model with vision (for example **Qwen3.8-27B**) and send it again.` }];
    else if (/speculat|dflash|draft|decod/.test(p)) segs = [{ k: 'text', t: 'Speculative decoding lets a small **draft model** guess several tokens ahead, and the large target model **verifies all of them in one pass**.\n\n1. The draft proposes a short run of tokens\n2. The target scores every position at once, which costs about the same as producing one token\n3. Every guess that matches is kept; the first miss is replaced with the target\'s own token\n\nThe output is identical to running the target alone, but each pass yields several tokens instead of one.\n\n```python\ndef decode(target, draft, prompt, k=5):\n    out = list(prompt)\n    while not done(out):\n        guess = draft.propose(out, k)          # cheap\n        ok = target.verify(out, guess)         # one pass\n        out += guess[:ok] + [target.next(out, ok)]\n    return out\n```\n\nSplash pairs each model with a trained **DFlash2** draft, so acceptance stays high.' }];
    else if (/code|python|function|script|sort|write a|implement|代码/.test(p)) segs = [{ k: 'text', t: 'Here is a small, dependency-free version:\n\n```python\nfrom collections import Counter\n\ndef top_words(text: str, n: int = 5) -> list[tuple[str, int]]:\n    """Return the n most common words, case-insensitive."""\n    words = [w.strip(".,!?;:").lower() for w in text.split()]\n    return Counter(w for w in words if w).most_common(n)\n\nprint(top_words("the cat and the hat and the bat", 2))\n# [(\'the\', 3), (\'and\', 2)]\n```\n\nIt runs in **O(n)** time. If you need Unicode-aware splitting, swap `split()` for a regex like `\\w+`.' }];
    else if (/file|read|search|tool|weather|repo|open/.test(p)) segs = [
      { k: 'text', t: 'Let me look at the project first.' },
      { k: 'tool', name: 'read_file', args: { path: 'README.md', lines: '1-40' }, result: '# Splash\n\nA local inference engine for Apple silicon…\n\n## Quick start\n  brew install incoai/tap/splash', wait: 900 },
      { k: 'text', t: 'The README describes **Splash**, a local engine for Apple silicon with an OpenAI- and Anthropic-compatible API. The quick start is a Homebrew install followed by `splash serve`.' }];
    else segs = [{ k: 'text', t: `Happy to help with that. Here is a short answer to “${prompt.slice(0, 80)}${prompt.length > 80 ? '…' : ''}”:\n\nThe main idea is to **start from the simplest thing that works**, measure it, and only then add complexity.\n\n- Define what “good” looks like before you build\n- Change one thing at a time\n- Keep what the measurements support\n\nIf you share more detail I can be specific.` }];
    return { thinking, segs };
  }

  /* ───────────── requests + scheduler ───────────── */
  const ACTIVE = ['queued', 'prefill', 'decode'];
  let reqSeq = 1;
  function newRequest(o) {
    const m = Sim.activeModel();
    const r = { id: `req-${String(reqSeq++).padStart(4, '0')}`, source: 'chat', route: '/v1/chat/completions', model: m ? m.name : '', status: 'queued', promptTokens: 0, outTokens: 0, targetTokens: 200, ttft: 0, tps: 0, cached: 0, startedAt: Date.now(), endedAt: 0, error: '', acc: 0, queue: [], _t0: performance.now(), ...o };
    Sim.requests.unshift(r); if (Sim.requests.length > 80) Sim.requests.pop();
    Sim.metrics.totals.requests++;
    emit('requests', Sim.requests);
    return r;
  }
  function finish(r, status = 'done', error = '') {
    if (!ACTIVE.includes(r.status)) return;
    r.status = status; r.error = error; r.endedAt = Date.now();
    const secs = Math.max(0.05, ((r.endedAt - r.startedAt) * Sim.proto.speed - r.ttft) / 1000);
    r.tps = r.outTokens / secs;
    log(`${r.route.startsWith('/v1') ? 'POST' : 'GET'} ${r.route} ${status === 'done' ? '200' : status === 'stopped' ? '499' : '503'} · ${r.outTokens} tok · ${fmt.tps(r.tps)} tok/s · ${r.source}`, status === 'error' ? 'error' : 'info');
    if (r.msg) {
      const msg = r.msg; msg.status = status === 'done' ? 'done' : status;
      msg.parts.forEach((p) => { if (p.type === 'thinking') p.done = true; if (p.type === 'tool' && p.status === 'running') p.status = status === 'done' ? 'done' : 'cancelled'; });
      msg.stats = { tokens: r.outTokens, tps: r.tps, ttft: r.ttft, cached: r.cached, model: r.model, perCycle: Sim.metrics.now.perCycle || 3 };
      if (error) msg.error = error;
      emit('message', { chatId: r.chatId, msg }); save();
    }
    emit('requests', Sim.requests);
  }
  function admit(r) {
    const m = Sim.activeModel();
    const prefillMs = Math.max(40, (r.promptTokens - r.cached) / m.prefill * 1000 + 55);
    r.ttft = Math.round(prefillMs + (r.cached ? 30 : 0));
    r.status = 'prefill'; r._prefillUntil = performance.now() + prefillMs / Sim.proto.speed;
    emit('requests', Sim.requests);
  }
  function applyItem(r, it) {
    const msg = r.msg; if (!msg) return;
    if (it.open) { msg.parts.push(it.open); }
    else if (it.chunk !== undefined) { const p = msg.parts[it.part]; p.text += it.chunk; }
    emit('message', { chatId: r.chatId, msg });
  }
  let lastTick = performance.now(), winTokens = 0, winStart = performance.now(), lastTps = 0;
  function tick() {
    const now = performance.now(), dt = Math.min(0.2, (now - lastTick) / 1000) * Sim.proto.speed; lastTick = now;
    const m = Sim.activeModel();
    if (!Sim.isReady() || !m) return;
    // admission
    let lanes = parseInt(Sim.settings.lanes, 10);
    const running = Sim.requests.filter((r) => r.status === 'prefill' || r.status === 'decode').length;
    let free = lanes - running;
    for (const r of [...Sim.requests].reverse()) if (r.status === 'queued' && free-- > 0) admit(r);
    for (const r of Sim.requests) if (r.status === 'prefill' && now >= r._prefillUntil) { r.status = 'decode'; if (r.msg) { r.msg.status = 'streaming'; emit('message', { chatId: r.chatId, msg: r.msg }); } }
    const decoding = Sim.requests.filter((r) => r.status === 'decode');
    const n = decoding.length;
    if (n) {
      const agg = m.tps * (1 + 0.62 * (n - 1)) * Sim.speedFactor(); const per = agg / n;
      for (const r of decoding) {
        r.acc += per * dt * rnd(0.8, 1.2);
        let k = Math.floor(r.acc); r.acc -= k;
        if (r.msg) {
          const q = r.queue;
          while (k > 0 && q.length) {
            const it = q[0];
            if (it.wait !== undefined) { it.wait -= dt * 1000; if (it.wait <= 0) { it.done(); emit('message', { chatId: r.chatId, msg: r.msg }); q.shift(); continue; } break; }
            applyItem(r, it); if (it.chunk !== undefined) { r.outTokens++; winTokens++; k--; } q.shift();
          }
          if (!q.length) finish(r);
        } else {
          const take = Math.min(k, r.targetTokens - r.outTokens); r.outTokens += take; winTokens += take;
          if (r.outTokens >= r.targetTokens) finish(r);
        }
      }
    }
    // metrics window (every 500 ms)
    if (now - winStart >= 500) {
      const secs = (now - winStart) / 1000; const inst = winTokens / secs; winTokens = 0; winStart = now;
      lastTps = lastTps * 0.4 + inst * 0.6;
      const M = Sim.metrics, H = M.history, w = m.sizeGB + m.draftGB;
      const ctxTok = Sim.requests.filter((r) => ACTIVE.includes(r.status)).reduce((s, r) => s + r.promptTokens + r.outTokens, 0);
      const kv = (m.kvGB100k * (ctxTok + 6000)) / 100000;
      const spec = n ? clamp(M.now.accept * 0.7 + rnd(0.64, 0.8) * 0.3, 0.5, 0.9) : M.now.accept;
      Object.assign(M.now, { tps: lastTps < 0.5 ? 0 : lastTps, accept: spec || 0.72, perCycle: 1 + (spec || 0.72) * 4.6, active: Sim.requests.filter((r) => r.status === 'decode' || r.status === 'prefill').length, queued: Sim.requests.filter((r) => r.status === 'queued').length, weightsGB: w, kvGB: kv, memGB: w + kv + 1.3, prefill: Sim.requests.some((r) => r.status === 'prefill') ? m.prefill * rnd(0.9, 1.05) : 0, uptime: (Date.now() - Sim.state.since) / 1000, cacheHit: 0.62 });
      M.totals.tokens += 0;
      const push = (a, v) => { a.push(v); if (a.length > 120) a.shift(); };
      push(H.tps, M.now.tps); push(H.accept, M.now.accept); push(H.mem, M.now.memGB); push(H.kv, kv);
      emit('metrics', M);
    }
  }
  Sim.speedFactor = () => (Sim.settings.disableAne ? 1 : 1) * (Sim.settings.kvFormat === 'BF16' ? 0.96 : 1);
  setInterval(tick, 40);

  /* Idle sampling so charts keep moving when nothing runs */
  setInterval(() => {
    if (Sim.isReady() || performance.now() - winStart < 900) return;
    emit('metrics', Sim.metrics);
  }, 1000);

  /* ───────────── chats ───────────── */
  const uid = () => Math.random().toString(36).slice(2, 9);
  Sim.chat = (id) => Sim.chats.find((c) => c.id === id);
  Sim.newChat = () => {
    const c = { id: uid(), title: 'New chat', created: Date.now(), updated: Date.now(), messages: [] };
    Sim.chats.unshift(c); emit('chats', Sim.chats); save(); return c;
  };
  Sim.deleteChat = (id) => { Sim.stop(id); Sim.chats = Sim.chats.filter((c) => c.id !== id); emit('chats', Sim.chats); save(); };
  Sim.renameChat = (id, title) => { const c = Sim.chat(id); if (c && title.trim()) { c.title = title.trim(); emit('chats', Sim.chats); save(); } };
  Sim.clearChats = () => { Sim.chats.forEach((c) => Sim.stop(c.id)); Sim.chats = []; emit('chats', Sim.chats); save(); };
  Sim.ctxTokens = (chat) => chat.messages.reduce((s, m) => s + m.parts.reduce((t, p) => t + (p.text ? fmt.tokens(p.text) : 0), 0) + (m.images ? m.images.length * 256 : 0), 0);
  Sim.canChat = () => Sim.isReady();
  Sim.busy = (chatId) => { const c = Sim.chat(chatId); return !!c && c.messages.some((m) => m.status === 'streaming' || m.status === 'prefill'); };

  Sim.send = (chatId, { text = '', images = [], reasoning = true } = {}) => {
    const chat = Sim.chat(chatId); text = text.trim();
    if (!chat || (!text && !images.length)) return null;
    if (!Sim.isReady()) { emit('toast', { kind: 'warn', text: 'Start a model first' }); return null; }
    if (Sim.busy(chatId)) return null;
    const m = Sim.activeModel();
    const user = { id: uid(), role: 'user', parts: [{ type: 'text', text }], images, status: 'done', t: Date.now() };
    chat.messages.push(user);
    if (chat.title === 'New chat') chat.title = text.slice(0, 44) || 'Image';
    return runAssistant(chat, text, images.length > 0, reasoning, m);
  };
  function runAssistant(chat, text, hasImage, reasoning, m) {
    const cached = Math.min(Sim.ctxTokens(chat) - fmtTok(text), Math.floor(Sim.ctxTokens(chat) * 0.9));
    const msg = { id: uid(), role: 'assistant', parts: [], status: 'prefill', t: Date.now(), model: m.name, reasoning };
    chat.messages.push(msg); chat.updated = Date.now();
    const { thinking, segs } = compose(text, hasImage, m, reasoning);
    const r = newRequest({ chatId: chat.id, msg, promptTokens: Sim.ctxTokens(chat), cached: Math.max(0, cached), source: 'chat' });
    const chunks = (s) => s.match(/\s+|[^\s]{1,4}/g) || [];
    if (thinking) { const part = { type: 'thinking', text: '', done: false }; r.queue.push({ open: part }); const idx = 0; chunks(thinking).forEach((c) => r.queue.push({ part: idx, chunk: c })); r.queue.push({ wait: 1, done: () => { part.done = true; } }); }
    segs.forEach((s) => {
      if (s.k === 'text') { const part = { type: 'text', text: '' }; const idx = () => msg.parts.indexOf(part); r.queue.push({ open: part }); chunks(s.t).forEach((c) => r.queue.push({ get part() { return idx(); }, chunk: c })); }
      else { const part = { type: 'tool', name: s.name, args: s.args, result: null, status: 'running' }; r.queue.push({ open: part }); r.queue.push({ wait: s.wait, done: () => { part.status = 'done'; part.result = s.result; } }); }
    });
    r.targetTokens = r.queue.filter((q) => q.chunk !== undefined).length;
    emit('chats', Sim.chats); emit('message', { chatId: chat.id, msg }); save();
    return r;
  }
  const fmtTok = (t) => fmt.tokens(t || ' ');
  Sim.stop = (chatId) => {
    Sim.requests.filter((r) => r.chatId === chatId && ACTIVE.includes(r.status)).forEach((r) => finish(r, 'stopped'));
  };
  Sim.cancelRequest = (id) => { const r = Sim.requests.find((x) => x.id === id); if (r) finish(r, 'stopped'); };
  Sim.regenerate = (chatId) => {
    const chat = Sim.chat(chatId); if (!chat || Sim.busy(chatId) || !Sim.isReady()) return null;
    while (chat.messages.length && chat.messages[chat.messages.length - 1].role === 'assistant') chat.messages.pop();
    const last = chat.messages[chat.messages.length - 1]; if (!last) return null;
    emit('chats', Sim.chats);
    return runAssistant(chat, last.parts[0].text, !!(last.images && last.images.length), true, Sim.activeModel());
  };
  Sim.deleteMessage = (chatId, msgId) => { const c = Sim.chat(chatId); if (!c) return; c.messages = c.messages.filter((m) => m.id !== msgId); emit('chats', Sim.chats); save(); };

  /* ───────────── agent traffic (for monitor views) ───────────── */
  let trafficTimer = 0;
  Sim.setTraffic = (on) => {
    Sim.proto.traffic = on; clearInterval(trafficTimer);
    if (!on) return;
    const srcs = [['opencode', '/v1/chat/completions'], ['claude', '/v1/messages'], ['opencode', '/v1/responses'], ['curl', '/v1/chat/completions']];
    trafficTimer = setInterval(() => {
      if (!Sim.isReady()) return;
      if (Sim.requests.filter((r) => ACTIVE.includes(r.status)).length >= parseInt(Sim.settings.lanes, 10) + 2) return;
      const [source, route] = srcs[Math.floor(Math.random() * srcs.length)];
      const pt = Math.round(rnd(1200, 9000)); newRequest({ source, route, promptTokens: pt, cached: Math.round(pt * rnd(0.55, 0.97)), targetTokens: Math.round(rnd(60, 600)) });
    }, 1100);
  };
  Sim.setSpeed = (s) => { Sim.proto.speed = s; };

  /* ───────────── API playground helpers ───────────── */
  Sim.curl = (endpoint = '/v1/chat/completions') => {
    const m = Sim.activeModel() || model(Sim.lastModel);
    if (endpoint === '/v1/messages') return `curl http://127.0.0.1:${Sim.settings.port}/v1/messages \\\n  -H 'Content-Type: application/json' \\\n  -d '{\n    "model": "${m.hub}",\n    "max_tokens": 256,\n    "messages": [{"role": "user", "content": "Explain speculative decoding in one sentence."}]\n  }'`;
    return `curl http://127.0.0.1:${Sim.settings.port}${endpoint} \\\n  -H 'Content-Type: application/json' \\\n  -d '{\n    "model": "${m.hub}",\n    "messages": [{"role": "user", "content": "Explain speculative decoding in one sentence."}]\n  }'`;
  };
  Sim.callApi = async (endpoint) => {
    if (!Sim.isReady()) return { status: 503, body: { error: { message: 'Splash is not serving a model.' } }, ms: 4 };
    const m = Sim.activeModel();
    if (endpoint === '/v1/models') return { status: 200, ms: 6, body: { object: 'list', data: [{ id: m.hub, object: 'model', owned_by: 'splash' }] } };
    if (endpoint === '/status') return { status: 200, ms: 5, body: { ready: true, model: m.hub, lanes: +Sim.settings.lanes, max_context: Sim.state.ctx, memory_gb: +Sim.metrics.now.memGB.toFixed(1), uptime_s: Math.round(Sim.metrics.now.uptime) } };
    const r = newRequest({ source: 'playground', route: endpoint, promptTokens: 24, targetTokens: 28 });
    await new Promise((res) => { const off = on('requests', () => { if (!ACTIVE.includes(r.status)) { off(); res(); } }); });
    const content = 'Speculative decoding has a small draft model guess several tokens that the large model then verifies in a single pass.';
    return { status: 200, ms: Math.round(r.ttft + (r.endedAt - r.startedAt - r.ttft)), body: endpoint === '/v1/messages' ? { id: 'msg_01', type: 'message', role: 'assistant', model: m.hub, content: [{ type: 'text', text: content }], stop_reason: 'end_turn', usage: { input_tokens: 24, output_tokens: r.outTokens } } : { id: 'chatcmpl-01', object: 'chat.completion', model: m.hub, choices: [{ index: 0, message: { role: 'assistant', content }, finish_reason: 'stop' }], usage: { prompt_tokens: 24, completion_tokens: r.outTokens, total_tokens: 24 + r.outTokens } } };
  };

  /* ───────────── init: restore or seed ───────────── */
  function seed() {
    const mk = (role, text, extra = {}) => ({ id: uid(), role, parts: [{ type: 'text', text }], images: [], status: 'done', t: Date.now() - 3600e3, ...extra });
    const c1 = { id: uid(), title: 'Explain speculative decoding', created: Date.now() - 7200e3, updated: Date.now() - 7000e3, messages: [mk('user', 'Explain speculative decoding in two sentences.'), mk('assistant', 'A small **draft model** guesses several upcoming tokens, and the large model checks all of them in one pass, keeping every guess that matches. The output is identical to running the large model alone, but each pass yields several tokens instead of one.', { model: 'Qwen3.8-27B', stats: { tokens: 52, tps: 73.4, ttft: 210, cached: 0, model: 'Qwen3.8-27B', perCycle: 3.4 } })] };
    const c2 = { id: uid(), title: 'Python: top words', created: Date.now() - 86400e3, updated: Date.now() - 86000e3, messages: [mk('user', 'Write a python function for the most common words'), mk('assistant', 'Here is a compact version:\n\n```python\nfrom collections import Counter\n\ndef top_words(text, n=5):\n    return Counter(text.lower().split()).most_common(n)\n```', { model: 'Qwen3.6-35B-A3B', stats: { tokens: 61, tps: 205.1, ttft: 140, cached: 0, model: 'Qwen3.6-35B-A3B', perCycle: 3.7 } })] };
    return [c1, c2];
  }
  try {
    const s = JSON.parse(localStorage.getItem(LS) || 'null');
    if (s) {
      Object.assign(Sim.settings, s.settings || {});
      if (s.installed) MODELS.forEach((m) => { m.installed = s.installed.includes(m.id); });
      Sim.chats = s.chats && s.chats.length ? s.chats : seed();
      Sim.lastModel = s.lastModel || Sim.lastModel;
    } else Sim.chats = seed();
  } catch (e) { Sim.chats = seed(); }
  Sim.resetAll = () => { try { localStorage.removeItem(LS); } catch (e) { /* ignore */ } location.reload(); };
  log('Splash prototype · simulated engine, illustrative numbers');
  log(`${MACHINE.chip} · ${MACHINE.gpuCores}-core GPU · ${MACHINE.memGB} GB`);
  window.Sim = Sim;
})();
