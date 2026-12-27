// Usage Bar panel. Reads /api/usage (server.mjs → `codexbar usage --format json`) and draws it
// the way Cindy's quota tray does: one liquid tube per service, the level is what is LEFT.
import { DEMO, DEMO_COST, DEMO_BILL, demoHistory } from './demo.js';
import { Sound, printReceipt, countUp as countAmount, flash, attachPull } from './bill.js';

const NAMES = {
  claude: 'Claude', codex: 'Codex', grok: 'Grok', antigravity: 'Antigravity', cursor: 'Cursor',
  gemini: 'Gemini', copilot: 'Copilot', openrouter: 'OpenRouter',
};
const ICONS = new Set(['claude', 'codex', 'grok', 'antigravity', 'cursor', 'gemini', 'copilot', 'openrouter']);
const CACHE_KEY = 'usage-bar:last';
const AUTO_REFRESH_MS = 2 * 60_000;
const $ = id => document.getElementById(id);
const clamp = (v, lo = 0, hi = 100) => Math.max(lo, Math.min(hi, v));
const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

// ---------------------------------------------------------------- data

function windowLabel(provider, key, minutes, title) {
  if (title) return title.replace(/\s*5-hour/i, ' 5 小时').replace(/\s*weekly/i, ' 7 天').replace(/\//g, ' / ');
  const byMinutes = { 300: '5 小时', 1440: '24 小时', 10080: '7 天', 43200: '30 天', 44640: '30 天' }[minutes];
  if (provider === 'claude' && key === 'tertiary') return '7 天 · Opus/Sonnet';
  return byMinutes ?? (key === 'primary' ? '额度' : key === 'secondary' ? '周期额度' : '其他额度');
}

function makeWindow(provider, key, raw, pace, title) {
  const now = Date.now();
  const reset = raw.resetsAt ? Date.parse(raw.resetsAt) : NaN;
  const resetsAt = reset > Date.UTC(2001, 0) ? reset : null;
  const used = clamp(Number(raw.usedPercent) || 0);
  const minutes = raw.windowMinutes ?? null;
  const idle = !resetsAt && used === 0;
  let expected = pace?.expectedUsedPercent ?? null;
  if (expected == null && minutes && resetsAt) {
    const span = minutes * 60_000;
    expected = clamp((span - (resetsAt - now)) / span * 100);
  }
  // At the current rate, when does it run dry? Only worth saying if that is before the reset.
  let runsOutAt = null;
  if (minutes && resetsAt && expected > 0.5 && used >= 3) {
    const elapsed = expected / 100 * minutes * 60_000;
    const msToFull = (100 - used) / (used / elapsed);
    if (now + msToFull < resetsAt) runsOutAt = now + msToFull;
  }
  return {
    key, label: windowLabel(provider, key, minutes, title), used, remaining: 100 - used,
    resetsAt, minutes, expected, idle, runsOutAt, willLast: pace?.willLastToReset,
  };
}

function normalize(entry) {
  const id = entry.provider;
  const u = entry.usage ?? {};
  const pace = entry.pace ?? {};
  const base = { id, name: NAMES[id] ?? id[0].toUpperCase() + id.slice(1), source: entry.source };
  if (entry.error || !entry.usage) return { ...base, error: entry.error?.message ?? '没有拿到数据' };

  let windows = [];
  if (u.extraRateWindows?.length) {
    windows = u.extraRateWindows.map((x, i) => makeWindow(id, x.id ?? `extra${i}`, x.window ?? {}, null, x.title));
  } else {
    for (const key of ['primary', 'secondary', 'tertiary']) if (u[key]) windows.push(makeWindow(id, key, u[key], pace[key]));
  }
  const live = windows.filter(w => !w.idle);
  // Antigravity always shows Gemini's weekly limit; the others show their tightest live window.
  const geminiWeek = id === 'antigravity' && windows.find(w => w.minutes === 10080 && w.label.startsWith('Gemini'));
  const binding = geminiWeek || (live.length ? live : windows).reduce((a, b) => (b.remaining < a.remaining ? b : a), windows[0]);

  const facts = [];
  const credits = entry.credits?.remaining ?? (u.providerCost?.currencyCode === 'Credits' ? u.providerCost.balance : null);
  if (credits != null) facts.push({ label: '额外积分', value: credits.toLocaleString('zh-CN') });
  else if (u.providerCost?.limit) {
    const c = u.providerCost;
    facts.push({ label: c.period || '额外用量', value: `${fmtMoney(c.used, c.currencyCode)}`, unit: ` / ${fmtMoney(c.limit, c.currencyCode)}` });
  }
  const resets = u.codexResetCredits;
  if (resets?.availableCount) {
    const soonest = Math.min(...resets.credits.filter(c => c.status === 'available').map(c => Date.parse(c.expires_at)));
    facts.push({ label: `免费重置 · ${fmtDate(soonest)} 到期`, value: resets.availableCount, unit: ' 次' });
  }

  const plan = entry.openaiDashboard?.accountPlan ?? u.identity?.loginMethod ?? u.loginMethod ?? null;
  return { ...base, plan: prettyPlan(plan), windows, binding, facts, level: levelOf(binding) };
}

function prettyPlan(plan) {
  if (!plan) return null;
  return { prolite: 'Pro', pro: 'Pro', plus: 'Plus', max: 'Max', team: 'Team' }[plan.toLowerCase()] ?? plan;
}

function levelOf(w) {
  if (!w || w.idle) return 'ok';
  if (w.remaining <= 10) return 'error';
  if (w.remaining <= 25 || w.runsOutAt) return 'warn';
  return 'ok';
}

/** Spending vs. an even spread over the window: positive means faster than the clock. */
function paceOf(w) {
  if (w.idle || w.expected == null) return null;
  const delta = w.used - w.expected;
  if (w.runsOutAt) return { text: '会提前用完', level: levelOf(w) === 'error' ? 'error' : 'warn' };
  if (delta > 15) return { text: '过快', level: 'warn' };
  if (delta > 5) return { text: '偏快', level: 'warn' };
  if (delta < -15) return { text: '很充裕', level: 'good' };
  if (delta < -3) return { text: '稳', level: 'good' };
  return { text: '正好', level: 'ok' };
}

// ---------------------------------------------------------------- formatting

function fmtCountdown(ms, long = false) {
  if (ms == null) return '—';
  const m = Math.max(0, Math.round(ms / 60_000));
  const d = Math.floor(m / 1440), h = Math.floor((m % 1440) / 60), min = m % 60;
  if (long) return d ? `${d} 天 ${h} 小时` : h ? `${h} 小时 ${min} 分` : `${min} 分钟`;
  return d ? `${d}d` : h ? `${h}h` : `${min}m`;
}
function fmtTime(t) {
  const d = new Date(t), now = new Date();
  const hm = d.toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit', hour12: false });
  if (d.toDateString() === now.toDateString()) return hm;
  return `${d.getMonth() + 1}/${d.getDate()} ${hm}`;
}
function fmtDate(t) { const d = new Date(t); return `${d.getMonth() + 1}/${d.getDate()}`; }
function fmtMoney(v, code) { return code && code.length === 3 ? new Intl.NumberFormat('zh-CN', { style: 'currency', currency: code }).format(v) : String(v); }
function fmtAgo(t) {
  const s = Math.round((Date.now() - t) / 1000);
  return s < 45 ? '刚刚更新' : s < 3600 ? `${Math.round(s / 60)} 分钟前更新` : `${fmtTime(t)} 更新`;
}
const round = v => Math.round(v);

// ---------------------------------------------------------------- state

const state = { data: null, providers: [], selected: null, opened: performance.now(), loading: false, demo: false, cost: null, costPeriod: 'today', costMode: 'after', bill: null, billHistory: {}, billDay: null, billRange: null, calMonth: null, page: 'usage', billSession: 0, printing: false, sound: true };

function setData(payload, { demo = false } = {}) {
  state.data = payload;
  state.demo = demo;
  state.providers = payload.providers.map(normalize);
  const measured = state.providers.filter(p => !p.error);
  if (!measured.some(p => p.id === state.selected)) {
    const tightest = measured.reduce((a, b) => (!a || b.binding.remaining < a.binding.remaining ? b : a), null);
    state.selected = tightest?.id ?? null;
  }
  render();
}

async function load(force = false) {
  state.loading = true;
  $('refresh').dataset.busy = 'true';
  try {
    const res = await fetch(`/api/usage${force ? '?force' : ''}`);
    if (!res.ok) throw new Error((await res.json().catch(() => ({}))).error ?? res.statusText);
    const payload = await res.json();
    localStorage.setItem(CACHE_KEY, JSON.stringify(payload));
    setData(payload);
  } catch (error) {
    console.warn('usage fetch failed, showing', state.data ? 'last data' : 'demo data', error);
    if (!state.data) setData(DEMO, { demo: true });
  } finally {
    state.loading = false;
    $('refresh').dataset.busy = 'false';
  }
}

// ---------------------------------------------------------------- render

function logo(id) {
  return ICONS.has(id)
    ? `<i class="logo" style="--icon:url(icons/${id}.svg)" aria-hidden="true"></i>`
    : `<i class="logo" data-fallback aria-hidden="true">${esc(id[0].toUpperCase())}</i>`;
}

function headline() {
  const measured = state.providers.filter(p => !p.error);
  if (!measured.length) return { text: state.loading ? '正在从 CodexBar 读取…' : '还没有可显示的额度', level: 'ok' };
  const urgent = measured.flatMap(p => p.windows.map(w => ({ p, w, level: levelOf(w) })))
    .filter(x => x.level !== 'ok')
    .sort((a, b) => (a.w.runsOutAt ?? Infinity) - (b.w.runsOutAt ?? Infinity) || a.w.remaining - b.w.remaining)[0];
  if (urgent) {
    const { p, w } = urgent;
    const tail = w.runsOutAt ? `预计 ${fmtTime(w.runsOutAt)} 用完` : `${fmtCountdown(w.resetsAt - Date.now(), true)}后重置`;
    return { text: `${p.name} ${w.label}只剩 ${round(w.remaining)}% · ${tail}`, level: urgent.level };
  }
  const tight = measured.reduce((a, b) => (b.binding.remaining < a.binding.remaining ? b : a));
  return { text: `都够用 · 最紧的是 ${tight.name} ${tight.binding.label}，剩 ${round(tight.binding.remaining)}%`, level: 'ok' };
}

function render() {
  const measured = state.providers.filter(p => !p.error);
  const failed = state.providers.filter(p => p.error);
  const h = headline();
  $('headline').textContent = h.text;
  $('headline').dataset.level = h.level;

  // Tubes
  const sources = $('sources');
  sources.dataset.dense = String(measured.length > 5);
  sources.style.setProperty('--tube-height', measured.length > 5 ? '108px' : '128px');
  if (!measured.length) {
    sources.innerHTML = Array.from({ length: 4 }, () => `<div class="source"><b class="value" data-kind="label">&nbsp;</b><div class="tube" data-skeleton="true"></div><span class="name">&nbsp;</span></div>`).join('');
  } else {
    sources.innerHTML = measured.map((p, i) => {
      const w = p.binding;
      const resetIn = w.resetsAt ? fmtCountdown(w.resetsAt - Date.now()) : '—';
      const markAt = w.expected != null && !w.idle ? 100 - w.expected : null;
      return `<button class="source" role="tab" data-id="${esc(p.id)}" data-provider="${esc(p.id)}" data-level="${p.level}" aria-selected="${p.id === state.selected}" style="--delay:${i * 60}ms"
          title="${esc(`${p.name} · ${w.label} 剩 ${round(w.remaining)}%${w.resetsAt ? ` · ${fmtTime(w.resetsAt)} 重置` : ''}`)}">
        <b class="value"><span class="count" data-count="${round(w.remaining)}"><span>${round(w.remaining)}</span><span aria-hidden="true">${round(w.remaining)}</span></span><small>%</small></b>
        <div class="tube" data-level="${p.level}">
          <span class="well"><i class="liquid" data-fill="${w.remaining / 100}"><svg aria-hidden="true"><defs><linearGradient id="lg-${esc(p.id)}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" style="stop-color:var(--tube1)"/><stop offset="1" style="stop-color:var(--tube2)"/></linearGradient></defs><path fill="url(#lg-${esc(p.id)})"/></svg></i></span>
          ${markAt != null ? `<span class="mark" style="bottom:calc(3px + (100% - 6px) * ${markAt / 100})" title="按时间均匀使用，此刻应剩 ${round(markAt)}%"></span>` : ''}
        </div>
        ${logo(p.id)}
        <span class="name">${esc(p.name)}</span>
        <span class="reset" data-level="${p.level}">${resetIn}</span>
      </button>`;
    }).join('');
  }

  renderDetail();
  renderCost();
  renderBill();
  $('panel').dataset.page = state.page;

  // Failed providers
  $('unmeasured').innerHTML = failed.map(p => `<div class="unmeasured-row">${logo(p.id)}
      <span><strong>${esc(p.name)}</strong><small title="${esc(p.error)}">${esc(humanError(p.error))}</small></span>
      <button data-retry="${esc(p.id)}">重试</button></div>`).join('');

  // Footer + status item
  const t = state.data ? Date.parse(state.data.fetchedAt ?? Date.now()) : null;
  $('updated').textContent = state.demo ? '示例数据（没连上本地服务）' : t ? fmtAgo(t) : '—';
  renderStatusItem(measured);
  startLiquid();
  countUp();
}

function humanError(message) {
  if (/timed out|timeout/i.test(message)) return '探测超时，CodexBar 没在规定时间内拿到数据';
  if (/session found|log in|cookie|login|auth|unauthori|sign in/i.test(message)) return '没找到登录状态，去网页登录一次或在 CodexBar 里加账号';
  return message;
}

function renderDetail(swap = false) {
  const p = state.providers.find(x => x.id === state.selected);
  const box = $('detail');
  if (!p) { box.innerHTML = ''; return; }
  const now = Date.now();
  box.innerHTML = `<section class="detail" data-provider="${esc(p.id)}" ${swap ? 'data-swap="true"' : ''} aria-label="${esc(p.name)} 详情">
    <div class="detail-head">${logo(p.id)}<strong>${esc(p.name)}</strong>${p.plan ? `<span class="chip">${esc(p.plan)}</span>` : ''}
</div>
    ${p.windows.map(w => {
      const lv = levelOf(w), pace = paceOf(w);
      const reset = w.resetsAt ? `<b>${fmtTime(w.resetsAt)}</b> 重置 · ${fmtCountdown(w.resetsAt - now, true)}后` : w.idle ? '还没开始用' : '';
      const left = w.idle ? '未使用' : w.runsOutAt ? `照这速度 <b>${fmtTime(w.runsOutAt)}</b> 用完` : `已用 ${round(w.used)}%${w.expected != null ? ` · 时间已过 ${round(w.expected)}%` : ''}`;
      return `<div class="win" data-idle="${w.idle}">
        <div class="win-head"><span class="win-label">${esc(w.label)}</span>${pace ? `<span class="pace" data-level="${pace.level}">${pace.text}</span>` : ''}
          <span class="win-value" data-level="${lv}"><span class="pre">剩</span>${round(w.remaining)}<small>%</small></span></div>
        <div class="bar" data-level="${lv}"><i style="width:${w.remaining}%"></i>${w.expected != null && !w.idle ? `<em style="left:${100 - w.expected}%" title="按时间均匀使用，此刻应剩 ${round(100 - w.expected)}%"></em>` : ''}</div>
        <div class="win-meta"><span>${left}</span><span>${reset}</span></div>
      </div>`;
    }).join('')}
    ${p.facts.length ? `<div class="facts">${p.facts.map(f => `<div class="fact"><small>${esc(f.label)}</small><b>${esc(f.value)}${f.unit ? `<small>${esc(f.unit)}</small>` : ''}</b></div>`).join('')}</div>` : ''}
  </section>`;
}

/** The menu-bar item: a mini tube per service plus the tightest number. */
function renderStatusItem(measured) {
  const item = $('status-item');
  if (!measured.length) { item.innerHTML = '<span>—</span>'; return; }
  const shown = measured.slice(0, 4);
  const w = 5, gap = 2.5, hgt = 14;
  const bars = shown.map((p, i) => {
    const x = i * (w + gap), fill = Math.max(1.2, (hgt - 2) * p.binding.remaining / 100);
    const color = p.level === 'error' ? 'var(--error)' : p.level === 'warn' ? 'var(--warn)' : 'currentColor';
    return `<rect x="${x + .5}" y=".5" width="${w - 1}" height="${hgt - 1}" rx="2" fill="none" stroke="currentColor" stroke-opacity=".55"/>
      <rect x="${x + 1.5}" y="${hgt - 1 - fill}" width="${w - 3}" height="${fill}" rx="1" fill="${color}"/>`;
  }).join('');
  const tight = measured.reduce((a, b) => (b.binding.remaining < a.binding.remaining ? b : a));
  item.innerHTML = `<svg width="${shown.length * (w + gap) - gap}" height="${hgt}" viewBox="0 0 ${shown.length * (w + gap) - gap} ${hgt}">${bars}</svg><span>${round(tight.binding.remaining)}%</span>`;
}

// ---------------------------------------------------------------- cost card

/** $1,234 above a thousand, $567.80 below: the same rule as the app. */
function fmtUSD(v) {
  return new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', maximumFractionDigits: v >= 1000 ? 0 : 2, minimumFractionDigits: v >= 1000 ? 0 : 2 }).format(v);
}
function fmtTokens(n) {
  return n >= 1e8 ? `${(n / 1e8).toFixed(1)} 亿` : n >= 1e4 ? `${Math.round(n / 1e4)} 万` : String(n);
}

/** Today / 30 days at API list prices. The two amounts are tabs: the bar and legend follow the picked one. */
function renderCost() {
  const box = $('cost');
  const cost = state.cost;
  if (!cost) { box.innerHTML = ''; return; }
  const services = cost.services.filter(s => state.costMode !== 'before' || s.id !== 'antigravity');
  const total = period => services.reduce((sum, s) => sum + s[period], 0);
  const period = state.costPeriod;
  const shares = services.filter(s => s[period] > 0).sort((a, b) => b[period] - a[period]);
  const sum = total(period);
  const tip = s => s.models
    ? `${s.name} ${period === 'today' ? '今天' : '近 30 天'}：\n` + s.models.filter(m => m[period] > 0).map(m => `${m.name}  ${fmtUSD(m[period])}`).join('\n')
      + (s.unpricedTokens ? `\n另有 ${fmtTokens(s.unpricedTokens)} tokens（Orchestrator、Flash worker）没有公开价，未计入` : '')
    : `${s.name} ${fmtUSD(s[period])}`;
  const unpriced = services.find(s => s.unpricedTokens);
  box.innerHTML = `<section class="cost" aria-label="按 API 价估算的花费">
    <div class="cost-head" role="tablist">
      ${[['today', '今天'], ['month', '30 天']].map(([key, label]) => `<button class="cost-amount" role="tab" data-period="${key}" aria-selected="${key === period}">
        <small>${label}</small><b>${fmtUSD(total(key))}</b></button>`).join('')}
      <span class="cost-note" title="本地会话记录里的 token 数，按各模型的 API 公开价算出的估计值；订阅不是这样收费的，不是实际扣款。">按 API 价估算</span>
    </div>
    <div class="cost-bar">${shares.map(s => `<i data-provider="${esc(s.id)}" style="flex:${s[period] / sum}" title="${esc(tip(s))}"></i>`).join('')}</div>
    <div class="cost-legend">${shares.map(s => `<span data-provider="${esc(s.id)}" title="${esc(tip(s))}"><i></i>${esc(s.name)} <b>${fmtUSD(s[period])}</b></span>`).join('')}</div>
    ${unpriced ? `<p class="cost-foot" ${period === 'month' ? '' : 'data-hidden="true"'}>${esc(unpriced.name)} 另有 ${fmtTokens(unpriced.unpricedTokens)} tokens 没有公开价，未计入</p>` : ''}
  </section>`;
}

// ---------------------------------------------------------------- today's bill (receipt)

const WEEKDAYS = ['日', '一', '二', '三', '四', '五', '六'];
const pad = n => String(n).padStart(2, '0');
function fmtTok(n) {
  return n >= 1e8 ? `${(n / 1e8).toFixed(1)}亿` : n >= 1e4 ? `${(n / 1e4).toFixed(n >= 1e6 ? 0 : 1)}万` : String(n);
}
/** Model ids read better without the vendor prefix: claude-opus-5-5 → Opus 5.5. */
function prettyModel(id) {
  let m = id.replace(/^claude-/, '').replace(/^gemini-/, 'Gemini ').replace(/^gpt-/, 'GPT-');
  m = m.replace(/^(opus|sonnet|haiku|fable)-(\d+)-(\d+)$/, (_, n, a, b) => `${n[0].toUpperCase()}${n.slice(1)} ${a}.${b}`);
  m = m.replace(/^Gemini (\d)-(\w+)$/, (_, v, n) => `Gemini ${v} ${n[0].toUpperCase()}${n.slice(1)}`);
  m = m.replace(/^GPT-([\d.]+)-(\w+)$/, (_, v, n) => `GPT-${v} ${n[0].toUpperCase()}${n.slice(1)}`);
  return m;
}

const billTotals = bill => {
  const lines = bill.services.flatMap(s => s.lines);
  return {
    lines,
    total: lines.reduce((sum, l) => sum + (l.cost ?? 0), 0),
    tokens: lines.reduce((sum, l) => sum + l.tokens, 0),
    top: Math.max(...lines.map(l => l.cost ?? 0)),
  };
};
const subtotal = s => s.lines.reduce((sum, l) => sum + (l.cost ?? 0), 0);
const sharePct = (cost, total) => !total || !cost ? '—' : cost / total < .01 ? '<1%' : Math.round(cost / total * 100) + '%';
const stamp = now => `${now.getFullYear()}/${pad(now.getMonth() + 1)}/${pad(now.getDate())} 周${WEEKDAYS[now.getDay()]}　${pad(now.getHours())}:${pad(now.getMinutes())}`;
let stopPrint = () => {};

// The bill of another day: `state.billDay` is its key (yyyy-mm-dd), null for today. Past days are
// closed: they are not recounted every minute.
const BILL_DAYS = 30;
const dayKey = d => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
const daysAgo = n => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth(), d.getDate() - n); };
const dayDate = key => { const [y, m, d] = key.split('-').map(Number); return new Date(y, m - 1, d); };
const dayBill = key => key === dayKey(new Date()) ? state.bill : state.billHistory[key] ?? { ...state.bill, services: [] };
const shownBill = () => state.billRange && state.bill ? sumBills(state.billRange) : state.billDay ? dayBill(state.billDay) : state.bill;

/**
 * The last `count` days, today included, as one bill: `days` holds each day's total. A service
 * lists its three largest models and folds the rest into one line, so 30 days still fit the screen.
 */
const TOP_MODELS = 3;
function sumBills(count) {
  const keys = Array.from({ length: count }, (_, i) => dayKey(daysAgo(count - 1 - i)));
  const services = new Map(), models = new Set();
  for (const s of keys.flatMap(key => dayBill(key).services)) {
    if (!services.has(s.id)) services.set(s.id, { id: s.id, name: s.name, lines: new Map() });
    for (const l of s.lines) {
      models.add(l.model);
      const sum = services.get(s.id).lines.get(l.model) ?? { model: l.model, tokens: 0, cost: null };
      sum.tokens += l.tokens;
      if (l.cost != null) sum.cost = (sum.cost ?? 0) + l.cost;
      services.get(s.id).lines.set(l.model, sum);
    }
  }
  const fold = (id, lines) => {
    if (lines.length <= TOP_MODELS + 1) return lines;
    const rest = lines.slice(TOP_MODELS);
    return [...lines.slice(0, TOP_MODELS), { model: `*${id}`, count: rest.length, tokens: rest.reduce((n, l) => n + l.tokens, 0),
      cost: rest.some(l => l.cost != null) ? rest.reduce((n, l) => n + (l.cost ?? 0), 0) : null,
      detail: rest.map(l => `${prettyModel(l.model)} ${l.cost == null ? '未计价' : fmtUSD(l.cost)}`).join('\n') }];
  };
  return {
    pricesCheckedAt: state.bill.pricesCheckedAt, modelCount: models.size,
    days: keys.map(key => ({ key, used: dayBill(key).services.length > 0, total: billTotals(dayBill(key)).total })),
    services: [...services.values()]
      .map(s => ({ ...s, lines: fold(s.id, [...s.lines.values()].sort((a, b) => (b.cost ?? -1) - (a.cost ?? -1) || b.tokens - a.tokens)) }))
      .sort((a, b) => subtotal(b) - subtotal(a)),
  };
}
const monthDay = key => key.slice(5).replace('-', '/');
/** The line under the total: how many models and tokens, and for a range the average day. */
const countText = (bill, { lines, tokens }) => `${bill.modelCount ?? lines.length} 个模型 · ${fmtTok(tokens)} tokens`;
const averageDay = (bill, { total }) => total / Math.max(1, bill.days.filter(d => d.used).length);
const peakDay = bill => bill.days.reduce((a, b) => b.total > a.total ? b : a);

function billTitle(key, range) {
  if (range) return `近 ${range} 天账单`;
  if (!key) return '今日账单';
  if (key === dayKey(daysAgo(1))) return '昨日账单';
  const d = dayDate(key);
  return `${d.getMonth() + 1}月${d.getDate()}日账单`;
}

/** Shows a day's bill (null: today) and prints it. */
function showBillDay(key) {
  state.billDay = key && key !== dayKey(new Date()) ? key : null;
  state.billRange = null;
  showPage('bill');
}
/** Shows the last 7 or 30 days as one bill. */
function showBillRange(range) {
  state.billDay = null;
  state.billRange = range;
  showPage('bill');
}
/** 昨日 and ⌘Y: yesterday's bill, or back to today's when it is already shown. */
function toggleYesterday() {
  const key = dayKey(daysAgo(1));
  showBillDay(state.page === 'bill' && state.billDay === key ? null : key);
}

const CHEVRON = { left: 'M10 3 5 8l5 5', right: 'm6 3 5 5-5 5' };
const chevron = to => `<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="${CHEVRON[to]}"/></svg>`;

const CALENDAR_ICON = '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2.2" y="3.2" width="11.6" height="10.6" rx="2.4"/><path d="M2.4 6.6h11.2M5.3 1.8v2.4M10.7 1.8v2.4"/></svg>';

/** The month calendar under its button. `state.calMonth` is the month shown, null when closed. */
function renderCalendar() {
  const cal = $('bill-cal');
  if (!cal) return;
  const month = state.calMonth;
  cal.hidden = !month;
  $('bill-date').setAttribute('aria-expanded', String(!!month));
  if (!month) { cal.innerHTML = ''; return; }
  const first = daysAgo(BILL_DAYS - 1), today = daysAgo(0);
  const y = month.getFullYear(), m = month.getMonth();
  const lead = (new Date(y, m, 1).getDay() + 6) % 7; // weeks start on Monday
  const count = new Date(y, m + 1, 0).getDate();
  const selected = state.billRange ? null : state.billDay ?? dayKey(today);
  const cells = Array.from({ length: count }, (_, i) => {
    const date = new Date(y, m, i + 1), key = dayKey(date);
    const open = date >= first && date <= today;
    const isToday = key === dayKey(today);
    const bill = isToday ? state.bill : state.billHistory[key];
    const used = open && bill?.services.length > 0;
    const label = `${m + 1}月${i + 1}日 周${WEEKDAYS[date.getDay()]}${isToday ? '（今天）' : ''}` + (open ? ` · ${used ? fmtUSD(billTotals(bill).total) : '没有用量'}` : '');
    return `<button data-day="${key}" ${open ? '' : 'disabled'} ${used ? 'data-used' : ''} ${isToday ? 'data-today' : ''} aria-pressed="${key === selected}" title="${label}" aria-label="${label}" ${i ? '' : `style="grid-column:${lead + 1}"`}>${i + 1}</button>`;
  }).join('');
  cal.innerHTML = `<div class="cal-head">
      <strong>${y}年${m + 1}月</strong>
      <button class="icon-button" data-month="-1" title="上个月" aria-label="上个月" ${new Date(y, m, 1) > first ? '' : 'disabled'}>${chevron('left')}</button>
      <button class="icon-button" data-month="1" title="下个月" aria-label="下个月" ${new Date(y, m + 1, 1) <= today ? '' : 'disabled'}>${chevron('right')}</button>
    </div>
    <div class="cal-grid cal-week" aria-hidden="true">${['一', '二', '三', '四', '五', '六', '日'].map(d => `<span>${d}</span>`).join('')}</div>
    <div class="cal-grid">${cells}</div>
    <div class="cal-foot"><span><i></i>有用量 · 可看近 ${BILL_DAYS} 天</span></div>`;
}
function openCalendar(open) {
  const shown = state.billDay ? dayDate(state.billDay) : new Date();
  state.calMonth = open ? new Date(shown.getFullYear(), shown.getMonth(), 1) : null;
  renderCalendar();
}

/**
 * Builds the receipt once per visit (a new `billSession`) and prints it; later data changes go
 * through `updateBill` so the paper is not printed again.
 */
function renderBill({ print = true } = {}) {
  const box = $('bill');
  const bill = shownBill();
  if (state.page !== 'bill' || !bill) { stopPrint(); box.innerHTML = ''; delete box.dataset.session; return; }
  if (box.dataset.session === String(state.billSession)) return;
  box.dataset.session = String(state.billSession);
  stopPrint();
  const past = !!state.billDay, range = state.billRange, title = billTitle(state.billDay, range), idle = past ? '已结账' : '实时';
  const view = range ?? (!past ? 'today' : title === '昨日账单' ? 'yesterday' : 'day');
  const now = past ? dayDate(state.billDay) : new Date();
  const totals = billTotals(bill), { lines, total, top } = totals;
  const day = d => dayKey(d).replaceAll('-', '');
  const no = range ? `No.${day(daysAgo(range - 1))}-${day(now).slice(4)}` : `No.${day(now)}`;
  const when = range ? `${dayKey(daysAgo(range - 1)).replaceAll('-', '/')} – ${monthDay(dayKey(now))}`
    : past ? stamp(now).replace(/\d+:\d+$/, '全天') : stamp(now);
  const tab = (id, label, help) => `<button data-view="${id}" aria-pressed="${String(view) === String(id)}" title="${help}">${label}</button>`;
  box.innerHTML = `<div class="bill-page">
    <div class="bill-top">
      <button class="icon-button" id="bill-back" title="返回" aria-label="返回">${chevron('left')}</button>
      <div class="bill-tabs" role="group" aria-label="账单范围">${tab('today', '今日', '今天的账单')}${tab('yesterday', '昨日', '昨天的账单（⌘Y）')}${tab(7, '7 天', '最近 7 天，含今天')}${tab(30, '30 天', '最近 30 天，含今天')}</div>
      <button class="bill-date" id="bill-date" title="选日期" aria-label="选日期" aria-haspopup="dialog" aria-expanded="false" aria-pressed="${view === 'day'}">${CALENDAR_ICON}${view === 'day' ? `<span>${monthDay(state.billDay)}</span>` : ''}</button>
      <span class="bill-live" id="bill-status" ${past ? 'data-closed' : ''} title="${past ? '这天已经过完，不再每分钟重算' : '打开时每分钟重新统计'}；把小票往下拉可以重新打印"><i></i><span>${idle}</span></span>
    </div>
    <div class="cal" id="bill-cal" role="dialog" aria-label="选日期" hidden></div>
    <div class="printer" id="printer"><span class="slot"></span>
      <div class="feed"><div class="paper" id="paper">
      <article class="receipt" ${range ? `data-range="${range}"` : ''} aria-label="${title}">
        <header class="r-head">
          <b>AI 用量 · ${title}</b>
          <span id="r-stamp">${when}</span>
          <span class="r-no">${no}</span>
        </header>
        <hr class="r-dash">
        ${range && lines.length ? `<div class="r-days">
          <div class="r-days-head"><span>每天</span><span id="r-peak">${peakText(bill)}</span></div>
          <div class="r-bars">${bill.days.map((d, j) => `<button data-day="${d.key}" ${d.used ? '' : 'disabled'} title="${barTitle(d)}" aria-label="${barTitle(d)}"><i style="--v:${barHeight(bill, d)};--j:${j}"></i></button>`).join('')}</div>
          <div class="r-axis">${(range === 7 ? bill.days : [bill.days[0], bill.days.at(-1)]).map(d => `<span>${monthDay(d.key)}</span>`).join('')}</div>
        </div><hr class="r-dash">` : ''}
        ${!lines.length ? `<p class="r-empty">${range ? '这段时间没有用量' : past ? '这天没有用量' : '今天还没有用量'}</p>` : `<div class="r-cols"><span>模型</span><span>TOKENS</span><span>金额</span></div>
        ${bill.services.map(s => `<section class="r-group" data-provider="${esc(s.id)}">
            <div class="r-service">${logo(s.id)}<span>${esc(s.name)}</span><em data-sub="${esc(s.id)}">${fmtUSD(subtotal(s))}</em></div>
            ${s.lines.map(l => `<div class="r-line" data-model="${esc(l.model)}">
              <span class="r-model" title="${esc(l.detail ?? l.model)}">${l.count ? `其余 ${l.count} 个模型` : esc(prettyModel(l.model))}</span>
              <span class="r-tok">${fmtTok(l.tokens)}</span>
              <span class="r-amt">${l.cost == null ? '未计价' : fmtUSD(l.cost)}</span>
              ${range ? '' : `<span class="r-share"><i data-w="${top ? (l.cost ?? 0) / top * 100 : 0}"></i></span>
              <span class="r-pct">${sharePct(l.cost, total)}</span>`}
            </div>`).join('')}
          </section>`).join('<hr class="r-dot">')}
        <hr class="r-double">
        <div class="r-total"><span>合计</span><b id="r-total">${fmtUSD(total)}</b></div>
        <div class="r-sub"><span id="r-count">${countText(bill, totals)}</span>${range ? `<span id="r-average" title="按有用量的 ${bill.days.filter(d => d.used).length} 天算">日均 ${fmtUSD(averageDay(bill, totals))}</span>` : ''}</div>
        <div class="r-mix" aria-label="花费分布">${bill.services.map((s, j) => `<i data-provider="${esc(s.id)}" style="flex:${subtotal(s)};--j:${j}"></i>`).join('')}</div>`}
        <hr class="r-dash">
        <div class="r-foot">
          <span>按 API 公开价估算，不是实际扣款</span>
          <span>价格表 LiteLLM · ${fmtTime(bill.pricesCheckedAt)} 已核对</span>
          <span class="r-barcode" aria-hidden="true"></span>
          <span class="r-thanks">— 谢谢惠顾 —</span>
        </div>
      </article>
      </div></div>
    </div>
  </div>`;

  const receipt = box.querySelector('.receipt');
  const paper = $('paper');
  const setStatus = text => { $('bill-status').lastElementChild.textContent = text; };
  // Shown as each line prints (or all at once when there is no printing).
  const onLine = (el, animated) => {
    if (el.classList.contains('r-line')) { const bar = el.querySelector('.r-share i'); if (bar) bar.style.width = `${bar.dataset.w}%`; }
    else if (el.classList.contains('r-mix') || el.classList.contains('r-days')) el.classList.add('grow');
    else if (el.classList.contains('r-total') && animated) countAmount($('r-total'), 0, total, 700, fmtUSD);
  };
  Sound.enabled = state.sound;
  if (print) {
    state.printing = true;
    setStatus('打印中…');
    stopPrint = printReceipt(receipt, { paper, slot: box.querySelector('.slot'), onLine,
      onDone: () => { state.printing = false; setStatus(idle); } });
  } else {
    stopPrint = printReceipt(receipt, { paper, onLine, instant: true });
  }

  attachPull($('printer'), paper, {
    busy: () => state.printing,
    onPull: (offset, armed) => setStatus(armed ? '松手重打' : '下拉重打'),
    onRelease: torn => {
      if (!torn) { setStatus(idle); return; }
      // In the app this recounts first; the demo just prints the same bill again.
      state.billSession += 1;
      renderBill();
    },
  });
}

const barTitle = d => `${Number(d.key.slice(5, 7))}月${Number(d.key.slice(8))}日 · ${d.used ? fmtUSD(d.total) : '没有用量'}`;
const barHeight = (bill, d) => (d.total / (peakDay(bill).total || 1)).toFixed(4);
const peakText = bill => `最高 ${monthDay(peakDay(bill).key)} ${fmtUSD(peakDay(bill).total)}`;

/** A minute's recount: amounts roll to their new values and flash; nothing is printed again. */
function updateBill(today) {
  const prev = shownBill();
  state.bill = today;
  const next = shownBill();
  const box = $('bill');
  if (state.page !== 'bill' || state.billDay || !box.dataset.session) return;
  const models = b => b.services.map(s => s.id + ':' + s.lines.map(l => l.model).join(',')).join('|');
  if (models(prev) !== models(next)) { state.billSession += 1; renderBill({ print: false }); return; }
  const before = billTotals(prev), after = billTotals(next);
  const old = new Map(prev.services.flatMap(s => s.lines).map(l => [l.model, l]));
  for (const s of next.services) {
    const sub = box.querySelector(`[data-sub="${CSS.escape(s.id)}"]`);
    const was = subtotal(prev.services.find(p => p.id === s.id));
    if (subtotal(s) !== was) { countAmount(sub, was, subtotal(s), 600, fmtUSD); flash(sub); }
    for (const l of s.lines) {
      const row = box.querySelector(`.r-line[data-model="${CSS.escape(l.model)}"]`);
      const o = old.get(l.model);
      row.querySelector('.r-tok').textContent = fmtTok(l.tokens);
      const bar = row.querySelector('.r-share i');
      if (bar) {
        row.querySelector('.r-pct').textContent = sharePct(l.cost, after.total);
        bar.dataset.w = after.top ? (l.cost ?? 0) / after.top * 100 : 0;
        bar.style.width = `${bar.dataset.w}%`;
      }
      if (l.cost != null && l.cost !== o.cost) {
        const amt = row.querySelector('.r-amt');
        countAmount(amt, o.cost ?? 0, l.cost, 600, fmtUSD);
        flash(amt);
      }
    }
  }
  if (after.total !== before.total) { countAmount($('r-total'), before.total, after.total, 700, fmtUSD); flash($('r-total')); }
  $('r-count').textContent = countText(next, after);
  if (next.days) {
    $('r-average').textContent = `日均 ${fmtUSD(averageDay(next, after))}`;
    $('r-peak').textContent = peakText(next);
    for (const d of next.days) {
      const bar = box.querySelector(`.r-bars [data-day="${d.key}"]`);
      bar.title = barTitle(d);
      bar.firstElementChild.style.setProperty('--v', barHeight(next, d));
    }
  } else $('r-stamp').textContent = stamp(new Date());
  for (const seg of box.querySelectorAll('.r-mix i')) seg.style.flex = subtotal(next.services.find(s => s.id === seg.dataset.provider));
}

/** Demo only: what a minute of work adds — a little more on one or two priced models. */
function simulateMinute(bill) {
  const next = structuredClone(bill);
  const priced = next.services.flatMap(s => s.lines).filter(l => l.cost);
  for (const line of [priced[0], priced[Math.floor(Math.random() * priced.length)]]) {
    const added = +(0.2 + Math.random() * 1.4).toFixed(2);
    line.tokens += Math.round(added / line.cost * line.tokens);
    line.cost = +(line.cost + added).toFixed(2);
  }
  return next;
}

// ---------------------------------------------------------------- liquid motion (after Cindy's TubeView)

const TAU = Math.PI * 2;
let liquidFrame = 0;

function surfacePath(width, height, phase, amp, tilt, bow) {
  if (height <= 0) return '';
  amp = Math.min(amp, height / 4);
  const k = TAU / (width * 1.35);
  const y = x => {
    const u = x / width;
    const wave = .65 * Math.sin(k * x + phase) + .35 * Math.sin(1.7 * k * x - 1.3 * phase);
    return amp * (1 + wave) - (tilt * (1 - 2 * u) + bow * Math.cos(TAU * u));
  };
  const n = v => v.toFixed(2);
  const corner = Math.min(4, height / 2, width / 4);
  const bottom = n(height + 1);
  let d = `M0 ${bottom}L0 ${n(y(0) + corner)}Q0 ${n(y(0))} ${n(corner)} ${n(y(corner))}`;
  for (let s = 1; s < 16; s++) { const x = corner + (width - 2 * corner) * s / 16; d += `L${n(x)} ${n(y(x))}`; }
  const r = width - corner;
  return `${d}L${n(r)} ${n(y(r))}Q${n(width)} ${n(y(width))} ${n(width)} ${n(y(width) + corner)}L${n(width)} ${bottom}Z`;
}

function startLiquid() {
  cancelAnimationFrame(liquidFrame);
  const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const tubes = [...document.querySelectorAll('.source')].map((el, index) => {
    const liquid = el.querySelector('.liquid');
    const fill = Number(liquid.dataset.fill);
    const well = el.querySelector('.well');
    const height = fill > 0 ? Math.max(4, fill * well.clientHeight) : 0;
    liquid.style.height = `${height}px`;
    return {
      el, index, fill, height, width: well.clientWidth, path: liquid.querySelector('path'),
      dir: Math.random() < .5 ? 1 : -1, period: .85 + Math.random() * .3, decay: 1 + Math.random() * .5, nudged: -Infinity, nudgeDir: 1,
    };
  });
  const opened = state.opened / 1000;
  const SLOSH = 4.6, ARRIVAL = .55;
  for (const t of tubes) {
    t.path.setAttribute('d', surfacePath(t.width, t.height, 0, 0, 0, 0));
    t.el.addEventListener('pointerenter', () => {
      const now = performance.now() / 1000;
      if (now - t.nudged < 1.2) return; // sweeping across the row should not keep re-sloshing
      t.nudged = now; t.nudgeDir = Math.random() < .5 ? 1 : -1;
      if (!liquidFrame) liquidFrame = requestAnimationFrame(tick);
    });
  }
  if (reduced) return;
  let last = 0;
  function tick(ms) {
    const now = ms / 1000;
    let busy = false;
    if (ms - last >= 1000 / 40) {
      last = ms;
      for (const t of tubes) {
        if (!t.height) continue;
        const since = now - opened - t.index * .06;
        let amp = 0, tilt = 0, bow = 0;
        if (since < ARRIVAL) {
          amp = .35; tilt = 1.1 * (.5 + .5 * t.fill) * Math.sin(Math.PI * Math.max(0, since) / ARRIVAL) * Math.sin(TAU * Math.max(0, since) / .34) * t.dir;
          busy = true;
        } else if (since < ARRIVAL + SLOSH) {
          const s = since - ARRIVAL, m = Math.max(.05, t.fill ** 1.5);
          tilt = t.dir * 5 * m * Math.exp(-s / t.decay) * Math.sin(TAU * s / t.period);
          bow = -t.dir * 1.4 * m * Math.exp(-s / (t.decay * .7)) * Math.sin(TAU * s / (t.period * .48));
          amp = .35 * Math.exp(-s / .6) + .9 * (1 - Math.exp(-s / 1.5)) * Math.exp(-s / 3);
          busy = true;
        }
        const nudge = now - t.nudged;
        if (nudge < 1.4) {
          // A gentle answer to the pointer: half the tilt, settles in about a second, no extra ripple.
          const sway = t.nudgeDir * .8 * (.4 + .6 * t.fill);
          tilt += sway * Math.exp(-nudge / .32) * Math.sin(TAU * nudge / .8);
          busy = true;
        }
        t.path.setAttribute('d', surfacePath(t.width, t.height, now * TAU / 3.6 + t.index * 1.3, amp, tilt, bow));
      }
    } else busy = true;
    liquidFrame = busy ? requestAnimationFrame(tick) : 0;
  }
  liquidFrame = requestAnimationFrame(tick);
}

/** Numbers count up alongside the rising liquid, only right after the panel opens. */
function countUp() {
  const age = performance.now() - state.opened;
  if (age > 300 || matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  for (const [i, el] of [...document.querySelectorAll('.count[data-count]')].entries()) {
    const target = Number(el.dataset.count), live = el.lastElementChild;
    const start = performance.now() + i * 60;
    const step = ms => {
      const p = clamp((ms - start) / 900, 0, 1);
      live.textContent = String(Math.round(target * (1 - (1 - p) ** 3)));
      if (p < 1) requestAnimationFrame(step);
    };
    live.textContent = '0';
    requestAnimationFrame(step);
  }
}

// ---------------------------------------------------------------- wiring

$('sources').addEventListener('click', e => {
  const btn = e.target.closest('.source[data-id]');
  if (!btn || btn.dataset.id === state.selected) return;
  state.selected = btn.dataset.id;
  for (const el of document.querySelectorAll('.source')) el.setAttribute('aria-selected', String(el.dataset.id === state.selected));
  renderDetail(true);
});
$('cost').addEventListener('click', e => {
  const tab = e.target.closest('[data-period]');
  if (!tab || tab.dataset.period === state.costPeriod) return;
  state.costPeriod = tab.dataset.period;
  renderCost();
});
function showPage(page) {
  if (page === 'bill') { state.billSession += 1; Sound.unlock(); }
  state.calMonth = null;
  state.page = page;
  $('panel').dataset.page = page;
  renderBill();
  if (page === 'usage') { state.opened = performance.now(); render(); }
}
$('bill-button').addEventListener('click', () => showBillDay(null));
$('bill').addEventListener('click', e => {
  if (e.target.closest('#bill-back')) return showPage('usage');
  if (e.target.closest('#bill-date')) return openCalendar(!state.calMonth);
  const view = e.target.closest('[data-view]')?.dataset.view;
  if (view) {
    if (Number(view)) showBillRange(Number(view)); else showBillDay(view === 'yesterday' ? dayKey(daysAgo(1)) : null);
    $('bill').querySelector(`[data-view="${view}"]`).focus({ preventScroll: true });
    return;
  }
  const day = e.target.closest('[data-day]'), month = e.target.closest('[data-month]');
  if (day) { showBillDay(day.dataset.day); $('bill-date').focus({ preventScroll: true }); }
  if (month) { state.calMonth = new Date(state.calMonth.getFullYear(), state.calMonth.getMonth() + Number(month.dataset.month), 1); renderCalendar(); }
});
// Clicking anywhere else, or Esc, closes the calendar.
addEventListener('pointerdown', e => { if (state.calMonth && !e.target.closest('#bill-cal, #bill-date')) openCalendar(false); }, true);
addEventListener('keydown', e => {
  if (e.key === 'Escape' && state.calMonth) { openCalendar(false); $('bill-date').focus(); }
  if ((e.metaKey || e.ctrlKey) && e.key === 'y' && state.bill && !$('panel').hidden) { e.preventDefault(); toggleYesterday(); }
});
$('unmeasured').addEventListener('click', e => { if (e.target.closest('[data-retry]')) load(true); });
$('refresh').addEventListener('click', () => load(true));
addEventListener('keydown', e => { if ((e.metaKey || e.ctrlKey) && e.key === 'r') { e.preventDefault(); load(true); } });

// Clicking the menu-bar item closes and reopens the panel, replaying the opening motion.
$('status-item').addEventListener('click', () => {
  const panel = $('panel');
  const open = panel.hidden;
  panel.hidden = !open;
  $('status-item').setAttribute('aria-expanded', String(open));
  if (open) {
    panel.dataset.open = 'false';
    void panel.offsetWidth;
    panel.dataset.open = 'true';
    state.opened = performance.now();
    render();
  }
});

for (const btn of document.querySelectorAll('[data-theme-choice]')) {
  btn.addEventListener('click', () => {
    const choice = btn.dataset.themeChoice;
    if (choice === 'system') delete document.documentElement.dataset.theme;
    else document.documentElement.dataset.theme = choice;
    for (const b of document.querySelectorAll('[data-theme-choice]')) b.setAttribute('aria-pressed', String(b === btn));
  });
}
function applySystemTheme() {
  if (document.querySelector('[data-theme-choice=system][aria-pressed=true]')) {
    document.documentElement.dataset.theme = matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark';
  }
}
matchMedia('(prefers-color-scheme: light)').addEventListener('change', applySystemTheme);
document.querySelector('[data-theme-choice=system]').addEventListener('click', applySystemTheme);
applySystemTheme();

const tickClock = () => { $('clock').textContent = new Date().toLocaleString('zh-CN', { month: 'numeric', day: 'numeric', weekday: 'short', hour: '2-digit', minute: '2-digit', hour12: false }); };
tickClock(); setInterval(tickClock, 15_000);

// Design-draft mode: ?demo=warn|calm&theme=dark|light&select=codex — fixed data, no server.
const params = new URLSearchParams(location.search);
state.sound = params.get('sound') !== 'off';
if (params.has('demo')) {
  if (params.get('theme')) {
    document.documentElement.dataset.theme = params.get('theme');
    for (const b of document.querySelectorAll('[data-theme-choice]')) b.setAttribute('aria-pressed', String(b.dataset.themeChoice === params.get('theme')));
  }
  document.documentElement.dataset.scheme = params.get('scheme') ?? 'theme';
  document.documentElement.dataset.palette = params.get('palette') ?? 'mint';
  const demo = structuredClone(DEMO);
  if (params.get('demo') === 'calm') {
    const claude = demo.providers.find(p => p.provider === 'claude');
    claude.usage.primary.usedPercent = 12;
    claude.pace = { primary: { expectedUsedPercent: 58 } };
  }
  if (params.get('select')) state.selected = params.get('select');
  state.cost = DEMO_COST;
  state.bill = DEMO_BILL;
  state.billHistory = demoHistory(n => dayKey(daysAgo(n)));
  if (params.get('page') === 'bill') state.page = 'bill';
  // ?range=7 or 30 opens that summary; ?day=3 opens the bill of three days ago (1: yesterday); ?calendar=1 opens the calendar.
  if (Number(params.get('day')) > 0) state.billDay = dayKey(daysAgo(Number(params.get('day'))));
  if (['7', '30'].includes(params.get('range'))) state.billRange = Number(params.get('range'));
  // A recount a minute, as in the app; U shows one now.
  setInterval(() => updateBill(simulateMinute(state.bill)), 60_000);
  addEventListener('keydown', e => { if (e.key === 'u' && !e.metaKey) updateBill(simulateMinute(state.bill)); });
  state.costMode = params.get('cost') === 'before' ? 'before' : 'after';
  if (params.get('period') === 'month') state.costPeriod = 'month';
  setData(demo);
  if (params.has('calendar')) openCalendar(true);
} else {
  const cached = localStorage.getItem(CACHE_KEY);
  if (cached) { try { setData(JSON.parse(cached)); } catch { /* ignore a bad cache */ } }
  else render();
  load();
  setInterval(() => load(), AUTO_REFRESH_MS);
}
setInterval(() => { if (state.data) $('updated').textContent = state.demo ? '示例数据（没连上本地服务）' : fmtAgo(Date.parse(state.data.fetchedAt)); }, 30_000);
