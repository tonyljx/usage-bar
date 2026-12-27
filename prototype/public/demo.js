// Shown only when /api/usage is unreachable (e.g. the page opened without server.mjs).
// Same shape as `codexbar usage --format json`; no account details, times relative to now.
const at = minutes => new Date(Date.now() + minutes * 60_000).toISOString();

export const DEMO = {
  fetchedAt: new Date().toISOString(),
  providers: [
    {
      provider: 'claude', source: 'oauth',
      pace: { primary: { expectedUsedPercent: 58, willLastToReset: false } },
      usage: {
        loginMethod: 'Max',
        primary: { usedPercent: 81, resetsAt: at(126), windowMinutes: 300 },
        secondary: { usedPercent: 34, resetsAt: at(60 * 24 * 4 + 300), windowMinutes: 10080 },
        tertiary: { usedPercent: 12, resetsAt: at(60 * 24 * 4 + 300), windowMinutes: 10080 },
      },
    },
    {
      provider: 'codex', source: 'oauth',
      credits: { remaining: 62500 },
      openaiDashboard: { accountPlan: 'Pro 5x' },
      usage: {
        secondary: { usedPercent: 22, resetsAt: at(60 * 24 * 5 + 83), windowMinutes: 10080 },
        codexResetCredits: { availableCount: 2, credits: [
          { status: 'available', expires_at: at(60 * 24 * 7) },
          { status: 'available', expires_at: at(60 * 24 * 21) },
        ] },
      },
    },
    {
      provider: 'grok', source: 'grok-cli-proxy',
      usage: { loginMethod: 'SuperGrok Plus', primary: { usedPercent: 7, resetsAt: at(60 * 24 * 3) } },
    },
    {
      provider: 'antigravity', source: 'cli',
      usage: { extraRateWindows: [
        { id: 'g5h', title: 'Gemini 5-hour', window: { usedPercent: 1, resetsAt: at(295), windowMinutes: 300 } },
        { id: 'gw', title: 'Gemini weekly', window: { usedPercent: 30.5, resetsAt: at(60 * 24 * 3), windowMinutes: 10080 } },
        { id: 'c5h', title: 'Claude/GPT 5-hour', window: { usedPercent: 0, resetsAt: '1970-01-01T00:00:00Z', windowMinutes: 300 } },
      ] },
    },
    { provider: 'cursor', source: 'auto', error: { message: 'Cursor usage probe timed out.' } },
  ],
};

// Token cost at API list prices (design draft for the cost card).
// Claude/Codex: CodexBar's local session logs. Antigravity: its own conversation databases
// (~/.gemini/antigravity*/conversations/*.db), one record per model call, priced per model.
// The figures are made up.
export const DEMO_COST = {
  services: [
    { id: 'claude', name: 'Claude', today: 42.6, month: 860.0 },
    { id: 'codex', name: 'Codex', today: 12.4, month: 245.0 },
    {
      id: 'antigravity', name: 'Antigravity', today: 18.3, month: 312.0,
      // Per model, 30 days: what the tooltip lists.
      models: [
        { name: 'Gemini 4 Neon', today: 5.2, month: 150.0 },
        { name: 'Gemini 4 Carbon', today: 12.6, month: 125.0 },
        { name: 'Gemini 4 Hydrogen', today: 0.5, month: 25.0 },
        { name: 'Claude Opus 5.5', today: 0, month: 12.0 },
      ],
      // Orchestrator / flash-worker / 3.8 Flash: Google publishes no price for these.
      unpricedTokens: 24_000_000,
    },
  ],
};

// Today's bill (design draft): one line per model, today only, from the same sources as the cost
// card. The figures are made up. Tokens include cache reads.
export const DEMO_BILL = {
  pricesCheckedAt: Date.now() - 2 * 60_000,
  services: [
    { id: 'claude', name: 'Claude', lines: [
      { model: 'claude-opus-5-5', tokens: 120_000_000, cost: 42.3 },
      { model: 'claude-sonnet-5-5', tokens: 140_000, cost: 0.3 },
    ] },
    { id: 'antigravity', name: 'Antigravity', lines: [
      { model: 'gemini-4-carbon', tokens: 19_000_000, cost: 12.6 },
      { model: 'gemini-4-neon', tokens: 12_500_000, cost: 5.2 },
      { model: 'gemini-4-hydrogen', tokens: 650_000, cost: 0.5 },
    ] },
    { id: 'codex', name: 'Codex', lines: [
      { model: 'gpt-6.2-astra', tokens: 5_200_000, cost: 7.1 },
      { model: 'gpt-6-astra', tokens: 2_600_000, cost: 4.3 },
      { model: 'gpt-6.2-sol', tokens: 2_600_000, cost: 1.0 },
    ] },
  ],
};

/**
 * Demo bills for the 29 days before today, by day key (yyyy-mm-dd): today's bill scaled by a
 * fixed factor per day, so a day always shows the same figures. 0 is a day without any use;
 * Codex is missing on some days, as in the real logs.
 */
const FACTORS = [.94, .71, .22, 0, .63, 1.1, .82, .57, .9, .18, .06, .74, 1.24, .66, .48, .81, 0, 0, .52, .97, .7, .33, .61, .12, .25, .88, .45, .79, .38];
export const demoHistory = keyOfDaysAgo => Object.fromEntries(FACTORS.map((factor, i) => {
  const services = !factor ? [] : DEMO_BILL.services
    .filter(s => s.id !== 'codex' || i % 5 !== 2)
    .map((s, j) => ({ ...s, lines: s.lines.map((l, k) => {
      const f = factor * (1 + ((i * 7 + j * 5 + k * 3) % 11 - 5) / 20);
      return { ...l, tokens: Math.round(l.tokens * f), cost: +(l.cost * f).toFixed(2) };
    }) }));
  if (factor && i % 6 === 4) services.find(s => s.id === 'codex')?.lines.push({ model: 'gpt-6.1-sol', tokens: 400_000, cost: 0.6 }, { model: 'gpt-5.6-sol', tokens: 100_000, cost: 0.1 });
  if (factor && i % 9 === 1) services.find(s => s.id === 'antigravity').lines.push({ model: 'orchestrator', tokens: 5_000_000, cost: null }, { model: 'gemini-4-argon', tokens: 50_000, cost: 0.04 });
  return [keyOfDaysAgo(i + 1), { pricesCheckedAt: DEMO_BILL.pricesCheckedAt, services }];
}));
