// 今日账单: printing, tearing and pull-to-reprint, with a synthesized thermal-printer sound.
// The app (BillView.swift) follows the same timings; keep the two in step.

const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)');
export const motionOff = () => reduceMotion.matches;

// ---------------------------------------------------------------- sound

/**
 * Every sound is made here from noise and oscillators, so it lines up with the motion exactly and
 * needs no recorded sample (no licence to track):
 * - motor: a low buzz while the paper moves;
 * - tick: one step of the paper feed, a short burst of filtered noise;
 * - tear: the paper torn off the cutter, a rising noise sweep that ends in a click;
 * - detent: a faint click when a pull passes the reprint point.
 */
export const Sound = (() => {
  let ctx, noise, master;
  let enabled = true;
  const VOLUME = 0.5;

  function audio() {
    if (!enabled) return null;
    if (!ctx) {
      ctx = new AudioContext();
      master = ctx.createGain();
      master.gain.value = VOLUME;
      master.connect(ctx.destination);
      noise = ctx.createBuffer(1, ctx.sampleRate, ctx.sampleRate);
      const data = noise.getChannelData(0);
      for (let i = 0; i < data.length; i++) data[i] = Math.random() * 2 - 1;
    }
    if (ctx.state === 'suspended') ctx.resume();
    return ctx;
  }

  /** Filtered noise with a fast attack and an exponential tail. */
  function burst({ at = 0, dur = 0.02, freq = 2800, to = freq, q = 1.2, gain = 0.05 }) {
    const c = audio();
    if (!c) return;
    const t = c.currentTime + at;
    const src = c.createBufferSource();
    src.buffer = noise;
    src.playbackRate.value = 0.9 + Math.random() * 0.2;
    const band = c.createBiquadFilter();
    band.type = 'bandpass';
    band.Q.value = q;
    band.frequency.setValueAtTime(freq, t);
    band.frequency.exponentialRampToValueAtTime(to, t + dur);
    const amp = c.createGain();
    amp.gain.setValueAtTime(0.0001, t);
    amp.gain.exponentialRampToValueAtTime(gain, t + 0.002);
    amp.gain.exponentialRampToValueAtTime(0.0001, t + dur);
    src.connect(band).connect(amp).connect(master);
    src.start(t, Math.random() * 0.5, dur + 0.02);
  }

  let motor = null;
  return {
    get enabled() { return enabled; },
    set enabled(on) { enabled = on; if (!on) this.motorStop(); },
    /** Browsers start audio only after a click; call this from one. */
    unlock() { audio(); },
    motorStart() {
      const c = audio();
      if (!c || motor) return;
      const osc = c.createOscillator();
      osc.type = 'square';
      osc.frequency.value = 118;
      const low = c.createBiquadFilter();
      low.type = 'lowpass';
      low.frequency.value = 520;
      const amp = c.createGain();
      amp.gain.setValueAtTime(0.0001, c.currentTime);
      amp.gain.exponentialRampToValueAtTime(0.018, c.currentTime + 0.06);
      osc.connect(low).connect(amp).connect(master);
      osc.start();
      motor = { osc, amp };
    },
    motorStop() {
      if (!motor || !ctx) return;
      const { osc, amp } = motor;
      motor = null;
      amp.gain.cancelScheduledValues(ctx.currentTime);
      amp.gain.setValueAtTime(amp.gain.value, ctx.currentTime);
      amp.gain.exponentialRampToValueAtTime(0.0001, ctx.currentTime + 0.08);
      osc.stop(ctx.currentTime + 0.1);
    },
    tick() { burst({ dur: 0.016, freq: 2300 + Math.random() * 900, q: 1.6, gain: 0.07 }); },
    tear() {
      burst({ dur: 0.15, freq: 1400, to: 5600, q: 0.9, gain: 0.11 });
      burst({ at: 0.14, dur: 0.012, freq: 4200, q: 3, gain: 0.09 });
    },
    detent() { burst({ dur: 0.01, freq: 5200, q: 4, gain: 0.05 }); },
  };
})();

// ---------------------------------------------------------------- printing

/** Paper advance per step, and the gaps between steps (ms): a slow start, then a steady feed. */
const STEP = 14;
const stepGap = (k, last) => (k < 5 ? 46 - k * 5 : last - k < 4 ? 26 + (4 - (last - k)) * 6 : 24);

const INK_TARGETS = '.r-head > *, hr, .r-days, .r-cols, .r-service, .r-line, .r-total, .r-sub, .r-mix, .r-foot > *';

/**
 * Prints the receipt: the paper comes out of the slot one step at a time, each line darkening as
 * it passes; the share bars fill as their line prints, the total counts up, and at the end the
 * paper is torn off. Returns a function that stops it and shows the finished receipt.
 */
export function printReceipt(receipt, { paper, slot, onLine, onDone, instant = false } = {}) {
  const targets = [...receipt.querySelectorAll(INK_TARGETS)].map(el => ({ el, top: offsetIn(el, receipt) }));
  const finish = () => {
    for (const t of targets) if (!t.done) { t.done = true; onLine?.(t.el, false); }
    receipt.classList.remove('printing');
    receipt.style.removeProperty('--h');
    if (slot) slot.style.transform = '';
  };
  if (instant || motionOff()) { finish(); onDone?.(); return () => {}; }

  const height = receipt.offsetHeight;
  const last = Math.ceil(height / STEP);
  receipt.classList.add('printing');
  receipt.style.setProperty('--h', '0px');
  let k = 0, timer = 0, stopped = false;
  Sound.motorStart();

  const step = () => {
    if (stopped) return;
    k += 1;
    const h = Math.min(height, k * STEP);
    receipt.style.setProperty('--h', `${h}px`);
    if (slot) slot.style.transform = `translateY(${k % 2 ? 0.6 : 0}px)`;
    Sound.tick();
    for (const t of targets) {
      // `fresh`: the line darkens like thermal paper just past the print head.
      if (!t.done && t.top < h - 4) { t.done = true; t.el.classList.add('fresh'); onLine?.(t.el, true); }
    }
    if (k < last) { timer = setTimeout(step, stepGap(k, last)); return; }
    Sound.motorStop();
    finish();
    tearOff(paper ?? receipt);
    onDone?.();
  };
  timer = setTimeout(step, 60);
  return () => { stopped = true; clearTimeout(timer); Sound.motorStop(); finish(); };
}

/** The little jolt of the paper being torn against the cutter. */
function tearOff(paper) {
  paper.classList.remove('torn');
  void paper.offsetWidth;
  paper.classList.add('torn');
  Sound.tear();
}

function offsetIn(el, ancestor) {
  let top = 0;
  for (let node = el; node && node !== ancestor; node = node.offsetParent) top += node.offsetTop;
  return top;
}

// ---------------------------------------------------------------- numbers

const easeOut = t => 1 - Math.pow(1 - t, 3);

/** Counts an amount from `from` to `to`; returns a function that cancels it. */
export function countUp(el, from, to, ms, format) {
  if (motionOff() || from === to) { el.textContent = format(to); return () => {}; }
  const start = performance.now();
  let frame = requestAnimationFrame(function tick(now) {
    const t = Math.min(1, (now - start) / ms);
    el.textContent = format(from + (to - from) * easeOut(t));
    if (t < 1) frame = requestAnimationFrame(tick);
  });
  return () => cancelAnimationFrame(frame);
}

/** A changed amount rolls to its new value and its ink flashes once. */
export function flash(el) {
  el.classList.remove('flash');
  void el.offsetWidth;
  el.classList.add('flash');
}

// ---------------------------------------------------------------- pull to reprint

/** How far the paper follows a pull: it gives at first and stiffens, up to ~110 px. */
const rubber = d => 110 * (1 - Math.exp(-d / 150));
export const PULL_THRESHOLD = 58;

/**
 * Pulling the paper down (drag, or a two-finger swipe down) past the threshold and letting go
 * tears this receipt off and prints a new one; short of it, the paper springs back.
 */
export function attachPull(target, paper, { busy, onPull, onRelease }) {
  let mode = null, startY = 0, distance = 0, armed = false, wheelTimer = 0;

  const begin = how => {
    mode = how; distance = 0; armed = false;
    paper.classList.remove('spring', 'torn');
    target.classList.add('pulling');
  };
  const move = d => {
    distance = Math.max(0, d);
    const offset = rubber(distance);
    paper.style.transform = `translateY(${offset}px)`;
    const nowArmed = offset >= PULL_THRESHOLD;
    if (nowArmed !== armed) { armed = nowArmed; if (armed) Sound.detent(); }
    onPull?.(offset, armed);
  };
  const release = () => {
    const wasArmed = armed, offset = rubber(distance);
    mode = null; distance = 0; armed = false;
    target.classList.remove('pulling');
    if (wasArmed) {
      paper.style.setProperty('--from', `${offset}px`);
      paper.style.transform = '';
      paper.classList.add('tearing');
      Sound.tear();
      paper.addEventListener('animationend', () => onRelease?.(true), { once: true });
    } else {
      paper.classList.add('spring');
      paper.style.transform = '';
      onRelease?.(false);
    }
  };

  target.addEventListener('pointerdown', e => {
    if (e.button !== 0 || mode || busy?.() || e.target.closest('button')) return;
    Sound.unlock();
    begin('pointer');
    startY = e.clientY;
    target.setPointerCapture(e.pointerId);
  });
  target.addEventListener('pointermove', e => { if (mode === 'pointer') move(e.clientY - startY); });
  target.addEventListener('pointerup', () => { if (mode === 'pointer') release(); });
  target.addEventListener('pointercancel', () => { if (mode === 'pointer') release(); });

  // A two-finger swipe down (deltaY < 0 with natural scrolling) pulls the same way; the pull
  // ends when the wheel events stop.
  target.addEventListener('wheel', e => {
    if (mode === 'pointer' || busy?.()) return;
    if (!mode) { if (e.deltaY >= 0) return; begin('wheel'); }
    e.preventDefault();
    move(distance - e.deltaY);
    clearTimeout(wheelTimer);
    wheelTimer = setTimeout(release, 140);
  }, { passive: false });
}
