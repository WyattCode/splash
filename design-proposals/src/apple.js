/* Shared Apple-platform helpers for prototypes D / E / F.
   - Apple.icon(name, size): SF-Symbols-style stroke icons (original drawings, 24px grid)
   - Apple.state / Apple.set / Apple.onChange: appearance + accessibility simulation
   - Apple.mountPanel(): the "Prototype" review panel (NOT part of the app UI)
   Appearance follows the system by default (HIG: no app-specific appearance switch);
   the panel only lets a reviewer preview the other states. */
(function () {
  const ICONS = {
    sidebar: '<rect x="3" y="4.5" width="18" height="15" rx="3.2"/><path d="M9.5 4.5v15"/>',
    'sidebar-right': '<rect x="3" y="4.5" width="18" height="15" rx="3.2"/><path d="M14.5 4.5v15"/>',
    plus: '<path d="M12 5v14M5 12h14"/>',
    search: '<circle cx="10.8" cy="10.8" r="6.3"/><path d="M15.6 15.6l4.6 4.6"/>',
    sliders: '<path d="M4 7h8.5M17.5 7H20M4 17h2.5M11.5 17H20"/><circle cx="15" cy="7" r="2.5"/><circle cx="9" cy="17" r="2.5"/>',
    bolt: '<path d="M13 3L5.5 13.5H11L10 21l8-10.5h-5.5z"/>',
    drop: '<path d="M12 3.2c3.4 4.3 6 7.1 6 10.5a6 6 0 0 1-12 0c0-3.4 2.6-6.2 6-10.5z"/>',
    cpu: '<rect x="6.5" y="6.5" width="11" height="11" rx="2.2"/><path d="M10 3.5v3M14 3.5v3M10 17.5v3M14 17.5v3M3.5 10h3M3.5 14h3M17.5 10h3M17.5 14h3"/>',
    memory: '<rect x="3" y="7" width="18" height="9" rx="1.8"/><path d="M7 16v3M11 16v3M15 16v3M7 10.5h.01M12 10.5h.01M17 10.5h.01"/>',
    'chev-right': '<path d="M9.5 6l6 6-6 6"/>', 'chev-left': '<path d="M14.5 6l-6 6 6 6"/>',
    'chev-down': '<path d="M6 9.5l6 6 6-6"/>', 'chev-up': '<path d="M6 14.5l6-6 6 6"/>',
    'chev-updown': '<path d="M8 9.5l4-4.2 4 4.2M8 14.5l4 4.2 4-4.2"/>',
    check: '<path d="M5 12.8l4.6 4.6L19 7.6"/>', xmark: '<path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/>',
    stop: '<rect x="6.5" y="6.5" width="11" height="11" rx="2.6" class="f"/>',
    'arrow-up': '<path d="M12 19V5.5M5.8 11.5L12 5.3l6.2 6.2"/>', 'arrow-down': '<path d="M12 5v13.5M5.8 12.5l6.2 6.2 6.2-6.2"/>',
    paperclip: '<path d="M20 11.4l-7.7 7.7a4.6 4.6 0 0 1-6.5-6.5l8.1-8.1a3 3 0 0 1 4.3 4.3l-8.1 8.1a1.5 1.5 0 0 1-2.1-2.1l7.4-7.4"/>',
    photo: '<rect x="3.5" y="5" width="17" height="14" rx="2.6"/><circle cx="9" cy="10" r="1.5"/><path d="M4 17l5-4.5 4 3.4 3-2.4 4.5 3.6"/>',
    ellipsis: '<circle cx="5.5" cy="12" r="1.3" class="f"/><circle cx="12" cy="12" r="1.3" class="f"/><circle cx="18.5" cy="12" r="1.3" class="f"/>',
    trash: '<path d="M4.5 7h15M9.5 7V5h5v2M6.8 7l.9 12h8.6l.9-12M10.2 10.5v5.5M13.8 10.5v5.5"/>',
    pencil: '<path d="M5 19l1-4L16.6 4.4a2 2 0 0 1 2.9 2.9L8.9 17.9z"/><path d="M14.5 6.5l3 3"/>',
    compose: '<path d="M12 4.5H6.5a2 2 0 0 0-2 2v11a2 2 0 0 0 2 2h11a2 2 0 0 0 2-2V12"/><path d="M17.8 3.9a1.8 1.8 0 0 1 2.5 2.5L12 14.7l-3.7.9.9-3.7z"/>',
    copy: '<rect x="8.5" y="8.5" width="11" height="11" rx="2.2"/><path d="M5.5 15.5V6.7a2.2 2.2 0 0 1 2.2-2.2h8.8"/>',
    refresh: '<path d="M19.5 10.5a7.5 7.5 0 0 0-13.6-3M5.5 4v4h4M4.5 13.5a7.5 7.5 0 0 0 13.6 3M18.5 20v-4h-4"/>',
    thumbup: '<path d="M7.5 10.5v9.5h-3.5v-9.5zM7.5 10.5l3.6-6.2a1.9 1.9 0 0 1 3.4 1.6l-.7 3.6h5a2 2 0 0 1 2 2.4l-1.2 5.6a2 2 0 0 1-2 1.6H7.5"/>',
    thumbdown: '<path d="M7.5 13.5V4h-3.5v9.5zM7.5 13.5l3.6 6.2a1.9 1.9 0 0 0 3.4-1.6l-.7-3.6h5a2 2 0 0 0 2-2.4l-1.2-5.6a2 2 0 0 0-2-1.6H7.5"/>',
    share: '<path d="M12 14.5V4M8.2 7.8L12 4l3.8 3.8M7 11H5.5v8.5h13V11H17"/>',
    info: '<circle cx="12" cy="12" r="8.5"/><path d="M12 11v5.2M12 7.9v.1"/>',
    play: '<path d="M8 5.5v13l10.5-6.5z" class="f"/>', pause: '<rect x="7" y="5.5" width="3.6" height="13" rx="1" class="f"/><rect x="13.4" y="5.5" width="3.6" height="13" rx="1" class="f"/>',
    download: '<path d="M12 4v11M7.6 11.2L12 15.6l4.4-4.4M5 19.5h14"/>',
    wifi: '<path d="M3.2 9.2a13.5 13.5 0 0 1 17.6 0M6.4 12.6a9 9 0 0 1 11.2 0M9.6 16a4.4 4.4 0 0 1 4.8 0"/><circle cx="12" cy="19" r=".9" class="f"/>',
    lock: '<rect x="5" y="10.8" width="14" height="9.2" rx="2.3"/><path d="M8 10.8V8a4 4 0 0 1 8 0v2.8"/>',
    key: '<circle cx="8" cy="15" r="3.6"/><path d="M10.6 12.4L19.5 3.5M15.5 7.5l2.5 2.5"/>',
    sparkles: '<path d="M11 4.5l1.7 5L17.7 11l-5 1.7L11 17.7 9.3 12.7 4.3 11l5-1.5z"/><path d="M18.5 3.5v3.5M16.7 5.2h3.6M18 15.5v3.5M16.2 17.2h3.6"/>',
    bulb: '<path d="M9.5 18h5M10.3 21h3.4M12 3a6 6 0 0 0-3.5 10.9c.6.5 1 1.2 1 2.1h5c0-.9.4-1.6 1-2.1A6 6 0 0 0 12 3z"/>',
    terminal: '<rect x="3" y="4.5" width="18" height="15" rx="2.8"/><path d="M7.2 9.6l3 2.4-3 2.4M13 14.8h4"/>',
    chart: '<path d="M4 4.5V20h16.5"/><path d="M8 15.5l3.5-4.7 3 2.5 5-6.3"/>',
    list: '<path d="M8.5 7h11M8.5 12h11M8.5 17h11"/><circle cx="4.7" cy="7" r=".6" class="f"/><circle cx="4.7" cy="12" r=".6" class="f"/><circle cx="4.7" cy="17" r=".6" class="f"/>',
    doc: '<path d="M6.5 3.5h7.3l4.7 4.7V20.5h-12z"/><path d="M13.5 3.5v5h5"/>',
    folder: '<path d="M3.5 7.5a2 2 0 0 1 2-2h4l2 2.2h7a2 2 0 0 1 2 2V17.5a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2z"/>',
    bell: '<path d="M6 17v-6a6 6 0 0 1 12 0v6l1.6 1.6H4.4zM10 21h4"/>',
    display: '<rect x="3" y="4.5" width="18" height="12" rx="2.2"/><path d="M9 20h6M12 16.5V20"/>',
    iphone: '<rect x="7" y="2.8" width="10" height="18.4" rx="2.6"/><path d="M10.6 18.4h2.8"/>',
    wrench: '<path d="M14.8 6.4a4 4 0 0 1 5 5l-2-.3-1.6 1.6-2.9-2.9 1.6-1.6zM13.4 11.6L5.2 19.8l1.9 1.9 8.2-8.2"/>',
    gauge: '<path d="M4.2 16.5a8 8 0 1 1 15.6 0"/><path d="M12 16l3.6-4.4"/><circle cx="12" cy="16" r="1" class="f"/>',
    bubble: '<path d="M5.5 5h13a2.2 2.2 0 0 1 2.2 2.2v7.6a2.2 2.2 0 0 1-2.2 2.2h-6l-4.2 3.4V17h-2.8a2.2 2.2 0 0 1-2.2-2.2V7.2A2.2 2.2 0 0 1 5.5 5z"/>',
    cube: '<path d="M12 3l8 4.5v9L12 21l-8-4.5v-9zM12 12l8-4.5M12 12L4 7.5M12 12v9"/>',
    power: '<path d="M12 3.5v8M7.2 6.6a7.5 7.5 0 1 0 9.6 0"/>',
    layers: '<path d="M12 4l9 5-9 5-9-5z"/><path d="M3 13.5l9 5 9-5"/>',
    link: '<path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1"/>',
    alert: '<path d="M12 4l9 15.5H3z"/><path d="M12 10v4.5M12 17.4v.1"/>',
    star: '<path d="M12 4l2.4 5 5.4.7-4 3.7 1.1 5.4L12 16.1 7.1 18.8l1.1-5.4-4-3.7 5.4-.7z"/>',
    image: '<rect x="3.5" y="5" width="17" height="14" rx="2.6"/><circle cx="9" cy="10" r="1.5"/><path d="M4 17l5-4.5 4 3.4 3-2.4 4.5 3.6"/>',
    mic: '<rect x="9" y="3.5" width="6" height="11" rx="3"/><path d="M5.5 11.5a6.5 6.5 0 0 0 13 0M12 18v3"/>',
    clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
  };
  function icon(name, size, cls) {
    const body = ICONS[name]; if (!body) return '';
    const s = size ? ` style="width:${size}px;height:${size}px"` : '';
    return `<svg class="icon${cls ? ' ' + cls : ''}" viewBox="0 0 24 24" aria-hidden="true"${s}>${body.replace(/class="f"/g, 'fill="currentColor" stroke="none"')}</svg>`;
  }

  /* ----- colour helpers (contrast is computed, not guessed) ----- */
  const hex2rgb = (h) => { h = h.replace('#', ''); return [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16)); };
  const lum = ([r, g, b]) => { const f = (v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }; return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b); };
  const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
  const mix = (a, b, t) => a.map((v, i) => Math.round(v + (b[i] - v) * t));
  const rgb2hex = (c) => '#' + c.map((v) => v.toString(16).padStart(2, '0')).join('');

  const ACCENTS = { Blue: '#007AFF', Purple: '#A550A7', Pink: '#F74F9E', Red: '#FF5257', Orange: '#F7821B', Yellow: '#FFC600', Green: '#62BA46', Graphite: '#8C8C8C' };
  const DEFAULTS = { appearance: 'system', transparency: 'off', motion: 'off', contrast: 'off', text: 1, accent: 'Blue' };
  const state = Object.assign({}, DEFAULTS);
  const listeners = [];
  const root = document.documentElement;
  const mq = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null;

  function apply() {
    const dark = state.appearance === 'dark' || (state.appearance === 'system' && mq && mq.matches);
    root.dataset.scheme = dark ? 'dark' : 'light';
    root.dataset.reduceTransparency = state.transparency;
    root.dataset.reduceMotion = state.motion;
    root.dataset.contrast = state.contrast === 'on' ? 'more' : 'normal';
    root.style.setProperty('--scale', state.text);
    const bg = hex2rgb(dark ? '#2C2C2E' : '#F5F5F7'); /* worst-case surface: grouped / elevated */
    const fill = hex2rgb(ACCENTS[state.accent]);
    let text = fill, n = 0;
    while (ratio(text, bg) < 4.6 && n++ < 30) text = mix(text, dark ? [255, 255, 255] : [0, 0, 0], 0.06);
    /* text on an accent fill must reach 4.5:1: pick white or near-black, then nudge the fill until it does */
    const WHITE = [255, 255, 255], INK = [29, 29, 31];
    const onFill = ratio(fill, WHITE) >= ratio(fill, INK) ? WHITE : INK;
    let solid = fill; n = 0;
    while (ratio(solid, onFill) < 4.55 && n++ < 40) solid = mix(solid, onFill === WHITE ? [0, 0, 0] : [255, 255, 255], 0.05);
    root.style.setProperty('--accent', rgb2hex(solid));
    root.style.setProperty('--accent-text', rgb2hex(text));
    root.style.setProperty('--on-accent', onFill === WHITE ? '#FFFFFF' : '#1D1D1F');
    listeners.forEach((fn) => { try { fn(state); } catch (e) { /* ignore */ } });
  }
  function set(k, v) { state[k] = v; apply(); }
  if (mq && mq.addEventListener) mq.addEventListener('change', () => { if (state.appearance === 'system') apply(); });
  if (window.matchMedia) {
    if (matchMedia('(prefers-reduced-motion: reduce)').matches) state.motion = 'on';
    if (matchMedia('(prefers-contrast: more)').matches) state.contrast = 'on';
  }
  apply();

  /* ----- prototype panel ----- */
  function mountPanel(opts) {
    opts = opts || {};
    const fab = document.createElement('button');
    fab.className = 'proto-fab'; fab.type = 'button'; fab.setAttribute('aria-haspopup', 'dialog'); fab.setAttribute('aria-expanded', 'false');
    fab.innerHTML = icon('sliders', 13) + 'Prototype';
    const panel = document.createElement('div');
    panel.className = 'proto-panel glass glass-strong'; panel.hidden = true; panel.setAttribute('role', 'dialog'); panel.setAttribute('aria-label', 'Prototype controls');
    document.body.append(fab, panel);
    const S = window.Sim;
    const tog = (id, label, sub, on) => `<div class="row"><span>${label}${sub ? `<small>${sub}</small>` : ''}</span><button class="switch" role="switch" id="${id}" aria-checked="${on}" aria-label="${label}"></button></div>`;
    function render() {
      panel.innerHTML = `
        <section><h4>Simulate this Mac${opts.phone ? ' / iPhone' : ''}</h4>
          <div class="row"><span>Appearance</span><div class="segmented" role="radiogroup" aria-label="Appearance">${['system', 'light', 'dark'].map((a) => `<button role="radio" aria-checked="${state.appearance === a}" data-ap="${a}">${a === 'system' ? 'Auto' : a[0].toUpperCase() + a.slice(1)}</button>`).join('')}</div></div>
          ${tog('p-rt', 'Reduce Transparency', 'Glass becomes opaque', state.transparency === 'on')}
          ${tog('p-rm', 'Reduce Motion', 'Drops animation', state.motion === 'on')}
          ${tog('p-ic', 'Increase Contrast', 'Stronger borders and labels', state.contrast === 'on')}
          ${opts.noAccent ? '' : `<div style="padding-top:6px">Accent colour <small style="color:var(--label-2)">(system setting)</small></div><div class="swatches" role="radiogroup" aria-label="Accent colour">${Object.keys(ACCENTS).map((k) => `<button class="sw" role="radio" aria-checked="${state.accent === k}" aria-label="${k}" title="${k}" data-ac="${k}" style="background:${ACCENTS[k]}"></button>`).join('')}</div>`}
          ${opts.textSize ? `<div style="padding-top:6px"><label for="p-ts">Text size <span class="num" style="color:var(--label-2)">${Math.round(state.text * 100)}%</span></label><input id="p-ts" type="range" min="0.85" max="1.5" step="0.05" value="${state.text}"></div>` : ''}
        </section>
        ${S ? `<section><h4>Simulated engine</h4>
          <div class="row"><span>Speed</span><div class="segmented" role="radiogroup" aria-label="Simulation speed">${[['0.5', 'Slow'], ['1', 'Normal'], ['3', 'Fast']].map(([v, l]) => `<button role="radio" aria-checked="${String(S.proto.speed) === v}" data-sp="${v}">${l}</button>`).join('')}</div></div>
          ${tog('p-fail', 'Fail next start', 'Shows the recovery flow', !!S.proto.failNextStart)}
          ${tog('p-traf', 'API traffic', 'Other apps call this server', !!S.proto.traffic)}
          <div class="row" style="padding-top:6px"><button class="btn" id="p-reset" style="width:100%">Reset demo data</button></div></section>` : ''}
        ${opts.extra ? `<section>${opts.extra}</section>` : ''}`;
    }
    function open(v) { panel.hidden = !v; fab.setAttribute('aria-expanded', String(v)); if (v) render(); }
    fab.addEventListener('click', () => open(panel.hidden));
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !panel.hidden) { open(false); fab.focus(); } });
    panel.addEventListener('click', (e) => {
      const t = e.target.closest('button'); if (!t) return;
      if (t.dataset.ap) set('appearance', t.dataset.ap);
      else if (t.dataset.ac) set('accent', t.dataset.ac);
      else if (t.dataset.sp) S.setSpeed(+t.dataset.sp);
      else if (t.id === 'p-rt') set('transparency', state.transparency === 'on' ? 'off' : 'on');
      else if (t.id === 'p-rm') set('motion', state.motion === 'on' ? 'off' : 'on');
      else if (t.id === 'p-ic') set('contrast', state.contrast === 'on' ? 'off' : 'on');
      else if (t.id === 'p-fail') S.proto.failNextStart = !S.proto.failNextStart;
      else if (t.id === 'p-traf') { S.proto.traffic = !S.proto.traffic; S.setTraffic(S.proto.traffic); }
      else if (t.id === 'p-reset') return S.resetAll();
      if (opts.onClick) opts.onClick(t, { set, open });
      render();
    });
    panel.addEventListener('input', (e) => { if (e.target.id === 'p-ts') { set('text', +e.target.value); const sp = panel.querySelector('label[for=p-ts] span'); if (sp) sp.textContent = Math.round(state.text * 100) + '%'; } });
    return { open, render, fab, panel };
  }

  window.Apple = { icon, state, set, onChange: (fn) => listeners.push(fn), mountPanel, ratio, hex2rgb, ACCENTS };
})();
