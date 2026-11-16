/* fluid ASCII background with optional media and configurable cursor response.
 * configure via data attributes on the script tag; no media renders a plain dark page.
 */
(function () {
  var script = document.currentScript;
  var opt = function (k, d) { var v = script && script.getAttribute('data-' + k); return v == null || v === '' ? d : v; };
  var MEDIA = opt('media', '');
  var FADE_START = parseFloat(opt('fade-start', 40)), FADE_END = parseFloat(opt('fade-end', 95)), TINT = parseFloat(opt('tint', 0.45));
  var WORD = String(opt('word', 'REPOSNITCH')).toUpperCase();
  var DENSITY = parseFloat(opt('density', 1)), REACT = parseFloat(opt('reactivity', 0.65)), SIZE = parseFloat(opt('size', 0.62));
  var FEATHER = parseFloat(opt('feather', 110)), EDGE = parseFloat(opt('edge-fade', 0.12));
  var AVOID_BOX = opt('avoid', '.scan-card,.table-card,.stat-card,.meta-tag,.back-link');
  var AVOID_TEXT = opt('avoid-text', '.hero h1,.hero p,.header-block h1,.header-meta,.brand,.scan-hint,.section-title,.footer-inner span');
  var SYM = '#%&*=/<>?$@', TIERS = ' \u00b7:+';
  var CELL_W = 7, CELL_H = 11, OPACITY = 0.92;

  /* page chrome + optional media layer (no fallback gradient) */
  var fade = 'linear-gradient(to bottom,#000 0%,#000 ' + FADE_START + '%,transparent ' + FADE_END + '%)';
  var css = document.createElement('style');
  css.textContent =
    '.bg-media,.bg-ascii{position:fixed;inset:0;width:100%;height:100%;pointer-events:none}' +
    '.bg-media{z-index:0;overflow:hidden;opacity:0;transition:opacity .8s ease;-webkit-mask-image:' + fade + ';mask-image:' + fade + '}' +
    '.bg-media.on{opacity:1}.bg-ascii{z-index:1}' +
    '.bg-media>.bg-fill{position:absolute;inset:0;width:100%;height:100%;object-fit:cover;background:center/cover no-repeat}' +
    '.bg-media::after{content:"";position:absolute;inset:0;background:radial-gradient(ellipse 60% 55% at 50% 38%,rgba(17,18,21,' + TINT + '),transparent 75%)}' +
    '.topbar,.shell,.footer{position:relative;z-index:2}' +
    '.has-bg-media .topbar{background-color:transparent;border-bottom-color:rgba(255,255,255,.12)}' +
    '.has-bg-media .scan-card,.has-bg-media .table-card,.has-bg-media .stat-card{background:rgba(24,25,29,.68);-webkit-backdrop-filter:blur(12px);backdrop-filter:blur(12px)}' +
    '.has-bg-media .footer{background:transparent}';
  document.head.appendChild(css);

  if (MEDIA) {
    var media = document.createElement('div');
    media.className = 'bg-media'; media.setAttribute('aria-hidden', 'true');
    var show = function () { media.classList.add('on'); document.body.classList.add('has-bg-media'); };
    var drop = function () { if (media.parentNode) media.parentNode.removeChild(media); };
    document.body.insertBefore(media, document.body.firstChild);
    if (/\.(mp4|webm)(\?|$)/i.test(MEDIA)) {
      var v = document.createElement('video');
      v.className = 'bg-fill'; v.muted = true; v.loop = true; v.autoplay = true; v.playsInline = true;
      v.setAttribute('muted', ''); v.setAttribute('playsinline', '');
      v.addEventListener('loadeddata', show); v.addEventListener('error', drop);
      v.src = MEDIA; media.appendChild(v);
      var pp = v.play && v.play(); if (pp && pp.catch) pp.catch(function () {});
    } else {
      var probe = new Image();
      probe.onload = function () {
        var d = document.createElement('div');
        d.className = 'bg-fill'; d.style.backgroundImage = 'url("' + MEDIA + '")'; media.appendChild(d); show();
      };
      probe.onerror = drop; probe.src = MEDIA;
    }
  }

  /* canvas */
  var canvas = document.createElement('canvas');
  canvas.className = 'bg-ascii'; canvas.setAttribute('aria-hidden', 'true');
  document.body.insertBefore(canvas, document.body.firstChild);
  var ctx = canvas.getContext('2d');
  var reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  var BAYER = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5];
  function smooth(a, b, x) { var t = (x - a) / (b - a); t = t < 0 ? 0 : t > 1 ? 1 : t; return t * t * (3 - 2 * t); }
  function hs(x, y) { var n = Math.sin(x * 127.1 + y * 311.7) * 43758.5453123; return n - Math.floor(n); }
  function noise(x, y) {
    var ix = Math.floor(x), iy = Math.floor(y), fx = x - ix, fy = y - iy, u = fx * fx * (3 - 2 * fx), v = fy * fy * (3 - 2 * fy);
    var a = hs(ix, iy), b = hs(ix + 1, iy), c = hs(ix, iy + 1), d = hs(ix + 1, iy + 1);
    return (a + (b - a) * u) + ((c + (d - c) * u) - (a + (b - a) * u)) * v;
  }
  function fbm(x, y) { var s = 0, a = 0.5; for (var i = 0; i < 4; i++) { s += a * noise(x, y); x = x * 2.02 + 1.7; y = y * 2.02 + 9.2; a *= 0.5; } return s; }

  /* grid state */
  var Wd, Hd, dpr, cwD, chD, cols, rows, N;
  var tone0, keep, hsh, rowOff, colX0, colFx, coarse, CN, RN, S = 3;
  var atlas, slot = {}, wordSlots = [], symSlots = [];
  /* fluid state (grid ~128 wide, square cells) */
  var gw, gh, gn, vx, vy, ink, vx2, vy2, ink2, cur, pr, pr2, wake;
  var MAX_SEGS = 32, segBuf = new Float32Array(MAX_SEGS * 7), segHead = 0, segCount = 0;
  var ptrX = 0, ptrY = 0, ptrT = 0, hasPtr = false;
  var active = false, time = 0, clock = 0, reveal = reduce ? 1 : 0, last = 0, driftT = -1e9, rafId = 0;

  function buildAtlas() {
    var chars = TIERS + WORD + SYM, uniq = '';
    for (var i = 0; i < chars.length; i++) if (uniq.indexOf(chars[i]) < 0) uniq += chars[i];
    atlas = document.createElement('canvas'); atlas.width = cwD * uniq.length; atlas.height = chD;
    var a = atlas.getContext('2d');
    a.fillStyle = '#ededed'; a.textAlign = 'center'; a.textBaseline = 'middle';
    a.font = '500 ' + Math.max(1, 0.74 * chD) + 'px "IBM Plex Mono", ui-monospace, Menlo, Consolas, monospace';
    slot = {};
    for (var j = 0; j < uniq.length; j++) { slot[uniq[j]] = j; a.fillText(uniq[j], j * cwD + cwD / 2, chD / 2 + chD * 0.04); }
    wordSlots = []; for (var w = 0; w < WORD.length; w++) wordSlots.push(slot[WORD[w]]);
    symSlots = []; for (var s = 0; s < SYM.length; s++) symSlots.push(slot[SYM[s]]);
  }

  function build() {
    dpr = Math.min(window.devicePixelRatio || 1, 2);
    Wd = Math.round(window.innerWidth * dpr); Hd = Math.round(window.innerHeight * dpr);
    canvas.width = Wd; canvas.height = Hd;
    cwD = Math.max(2, Math.round(CELL_W * dpr)); chD = Math.max(2, Math.round(CELL_H * dpr));
    cols = Math.ceil(Wd / cwD); rows = Math.ceil(Hd / chD); N = cols * rows;
    buildAtlas();
    tone0 = new Float32Array(N); keep = new Float32Array(N); hsh = new Float32Array(N); rowOff = new Int32Array(rows);
    colX0 = new Int32Array(cols); colFx = new Float32Array(cols);
    gw = 128; gh = Math.max(8, Math.round(128 * Hd / Wd)); gn = gw * gh;
    vx = new Float32Array(gn); vy = new Float32Array(gn); ink = new Float32Array(gn);
    vx2 = new Float32Array(gn); vy2 = new Float32Array(gn); ink2 = new Float32Array(gn);
    cur = new Float32Array(gn); pr = new Float32Array(gn); pr2 = new Float32Array(gn); wake = new Float32Array(gn);
    for (var c = 0; c < cols; c++) {
      var gx = Math.min(gw - 1.001, (c + 0.5) * cwD / Wd * (gw - 1)); colX0[c] = gx | 0; colFx[c] = gx - (gx | 0);
    }
    for (var r = 0; r < rows; r++) {
      rowOff[r] = Math.floor(hs(r, 7.13) * WORD.length);
      for (c = 0; c < cols; c++) hsh[r * cols + c] = hs(c + 3.1, r + 8.7);
    }
    CN = Math.ceil(cols / S) + 2; RN = Math.ceil(rows / S) + 2; coarse = new Float32Array(CN * RN);
    segHead = 0; segCount = 0; hasPtr = false; active = false;
    updateDrift(); buildMask();
    if (reduce) draw();
  }

  /* idle: broad, slowly warped noise, sampled coarsely then interpolated per cell */
  function updateDrift() {
    var t = time * 0.05, aspect = Wd / Hd, scale = window.innerWidth < 760 ? 1.6 : 1, i, j;
    for (j = 0; j < RN; j++) {
      var py = ((j * S + 0.5) * chD / Hd - 0.5) * scale;
      for (i = 0; i < CN; i++) {
        var px = ((i * S + 0.5) * cwD / Wd - 0.5) * aspect * scale;
        var qx = fbm(px * 1.1, py * 1.1 + t), qy = fbm(px * 1.1 + 5.2, py * 1.1 + 1.3 - t);
        var n = fbm(px * 1.4 + qx * 1.5 + t * 0.7, py * 1.4 + qy * 1.5 - t * 0.4);
        coarse[j * CN + i] = smooth(0.52, 0.74, n * DENSITY);
      }
    }
    for (var r = 0; r < rows; r++) {
      var cy = r / S, j0 = cy | 0, fy = cy - j0;
      for (var c = 0; c < cols; c++) {
        var cx = c / S, i0 = cx | 0, fx = cx - i0, k = j0 * CN + i0;
        var a = coarse[k] + (coarse[k + 1] - coarse[k]) * fx, b = coarse[k + CN] + (coarse[k + CN + 1] - coarse[k + CN]) * fx;
        tone0[r * cols + c] = a + (b - a) * fy;
      }
    }
  }

  /* text / cards: ASCII fades through the glyph ramp near them and is gone beneath them */
  function collect() {
    var out = [], seen = {}, pad = 6;
    function add(l, t, r, b) {
      if (r - l < 1 || b - t < 1) return;
      var key = Math.round(l) + ',' + Math.round(t) + ',' + Math.round(r) + ',' + Math.round(b);
      if (seen[key]) return; seen[key] = 1; out.push([l - pad, t - pad, r + pad, b + pad]);
    }
    try {
      document.querySelectorAll(AVOID_BOX).forEach(function (el) { var b = el.getBoundingClientRect(); add(b.left, b.top, b.right, b.bottom); });
      document.querySelectorAll(AVOID_TEXT).forEach(function (el) {
        var rg = document.createRange(); rg.selectNodeContents(el); var rs = rg.getClientRects();
        for (var i = 0; i < rs.length; i++) add(rs[i].left, rs[i].top, rs[i].right, rs[i].bottom);
      });
    } catch (e) {}
    return out;
  }
  function buildMask() {
    var rects = collect(), nr = rects.length, cw = cwD / dpr, ch = chD / dpr;
    for (var r = 0; r < rows; r++) {
      var cy = r * ch + ch / 2, uvy = (r + 0.5) / rows, ef = smooth(0, EDGE, uvy) * smooth(0, EDGE, 1 - uvy);
      for (var c = 0; c < cols; c++) {
        var cx = c * cw + cw / 2, dmin = FEATHER;
        for (var j = 0; j < nr; j++) {
          var q = rects[j], dx = Math.max(q[0] - cx, 0, cx - q[2]), dy = Math.max(q[1] - cy, 0, cy - q[3]);
          if (dx >= dmin || dy >= dmin) continue;
          var d = Math.sqrt(dx * dx + dy * dy); if (d < dmin) dmin = d;
        }
        var t = dmin / FEATHER;
        keep[r * cols + c] = t * t * (3 - 2 * t) * ef;
      }
    }
  }

 /* fluid (stable-fluids style: advect, swirl, project) */
  function splat(ax, ay, dx, dy, m, f, d) {
    var ext = Math.ceil(2.5 * f) + 1, ex = ax + dx, ey = ay + dy;
    var x0 = Math.max(1, Math.floor(Math.min(ax, ex) - ext)), x1 = Math.min(gw - 2, Math.ceil(Math.max(ax, ex) + ext));
    var y0 = Math.max(1, Math.floor(Math.min(ay, ey) - ext)), y1 = Math.min(gh - 2, Math.ceil(Math.max(ay, ey) + ext));
    var len2 = dx * dx + dy * dy, gxn = dx / m, gyn = dy / m, invFf = -2.1 / (f * f);
    var reach = Math.min(1, m / (0.4 * f));
    var vt = Math.min(48, f * 1.65 * (1.8 + 12 * d) * REACT) * reach;
    var amt = (0.22 + 0.15 * d) * 1.45 * reach * REACT;
    for (var y = y0; y <= y1; y++) {
      for (var x = x0; x <= x1; x++) {
        var t = ((x - ax) * dx + (y - ay) * dy) / len2; t = t < 0 ? 0 : t > 1 ? 1 : t;
        var qx = x - (ax + dx * t), qy = y - (ay + dy * t);
        var w = Math.exp(invFf * (qx * qx + qy * qy));
        if (w < 0.015) continue;
        var i = y * gw + x, k = Math.min(1, w * 0.65);
        vx[i] += (gxn * vt - vx[i]) * k; vy[i] += (gyn * vt - vy[i]) * k;
        ink[i] = 1 - (1 - ink[i]) * Math.exp(-amt * w);
      }
    }
  }

  function step(dt) {
    var x, y, i, tmp;
    while (segCount > 0) {
      var b = segHead * 7;
      splat(segBuf[b], segBuf[b + 1], segBuf[b + 2], segBuf[b + 3], segBuf[b + 4], segBuf[b + 5], segBuf[b + 6]);
      segHead = (segHead + 1) & (MAX_SEGS - 1);
      segCount--;
    }
    var dv = Math.exp(-2.8 * dt), di = Math.exp(-4.2 * dt), mx = gw - 1.5, my = gh - 1.5;
    for (y = 1; y < gh - 1; y++) for (x = 1; x < gw - 1; x++) {
      i = y * gw + x;
      var px = x - vx[i] * dt, py = y - vy[i] * dt;
      px = px < 0.5 ? 0.5 : px > mx ? mx : px; py = py < 0.5 ? 0.5 : py > my ? my : py;
      var ix = px | 0, iy = py | 0, fx = px - ix, fy = py - iy, j = iy * gw + ix;
      var w00 = (1 - fx) * (1 - fy), w10 = fx * (1 - fy), w01 = (1 - fx) * fy, w11 = fx * fy;
      vx2[i] = (vx[j] * w00 + vx[j + 1] * w10 + vx[j + gw] * w01 + vx[j + gw + 1] * w11) * dv;
      vy2[i] = (vy[j] * w00 + vy[j + 1] * w10 + vy[j + gw] * w01 + vy[j + gw + 1] * w11) * dv;
      ink2[i] = (ink[j] * w00 + ink[j + 1] * w10 + ink[j + gw] * w01 + ink[j + gw + 1] * w11) * di;
    }
    tmp = vx; vx = vx2; vx2 = tmp; tmp = vy; vy = vy2; vy2 = tmp; tmp = ink; ink = ink2; ink2 = tmp;
    for (y = 1; y < gh - 1; y++) for (x = 1; x < gw - 1; x++) { i = y * gw + x; cur[i] = 0.5 * (vy[i + 1] - vy[i - 1] - vx[i + gw] + vx[i - gw]); }
    for (y = 1; y < gh - 1; y++) for (x = 1; x < gw - 1; x++) {
      i = y * gw + x;
      var c0 = cur[i], vxi = vx[i], vyi = vy[i];
      if (vxi === 0 && vyi === 0 && c0 === 0) { vx2[i] = 0; vy2[i] = 0; continue; }
      var ox = Math.abs(cur[i + 1]) - Math.abs(cur[i - 1]), oy = Math.abs(cur[i + gw]) - Math.abs(cur[i - gw]);
      var l = Math.sqrt(ox * ox + oy * oy) + 1e-4, kk = c0 * dt * 8.5;
      var nx = vxi + oy / l * kk, ny = vyi - ox / l * kk;
      var sp = Math.sqrt(vxi * vxi + vyi * vyi), ln = Math.sqrt(nx * nx + ny * ny) + 1e-6, sc = sp / ln < 1 ? sp / ln : 1;
      vx2[i] = nx * sc; vy2[i] = ny * sc;
    }
    tmp = vx; vx = vx2; vx2 = tmp; tmp = vy; vy = vy2; vy2 = tmp;
    for (y = 1; y < gh - 1; y++) for (x = 1; x < gw - 1; x++) { i = y * gw + x; cur[i] = -0.5 * (vx[i + 1] - vx[i - 1] + vy[i + gw] - vy[i - gw]); }
    pr.fill(0);
    for (var it = 0; it < 4; it++) {
      for (y = 1; y < gh - 1; y++) for (x = 1; x < gw - 1; x++) { i = y * gw + x; pr2[i] = 0.25 * (cur[i] + pr[i - 1] + pr[i + 1] + pr[i - gw] + pr[i + gw]); }
      tmp = pr; pr = pr2; pr2 = tmp;
    }
    var maxA = 0;
    for (y = 1; y < gh - 1; y++) for (x = 1; x < gw - 1; x++) {
      i = y * gw + x;
      var ux = vx[i] - 0.5 * (pr[i + 1] - pr[i - 1]), uy = vy[i] - 0.5 * (pr[i + gw] - pr[i - gw]);
      ux = ux < -48 ? -48 : ux > 48 ? 48 : ux; uy = uy < -48 ? -48 : uy > 48 ? 48 : uy;
      vx[i] = ux; vy[i] = uy;
      var u2 = ux * ux + uy * uy, ik = ink[i];
      if (u2 < 1e-4 && ik < 1e-3) { wake[i] = 0; continue; }
      var a = 1 - Math.exp(-0.05 * Math.sqrt(u2) - 0.13 * ik);
      wake[i] = a; if (a > maxA) maxA = a;
    }
    if (maxA < 0.025 && segCount === 0) {
      vx.fill(0); vy.fill(0); ink.fill(0); wake.fill(0); active = false;
    }
  }

  /* drawing: dithered tone -> dots / : / + / letters */
  function draw() {
    ctx.clearRect(0, 0, Wd, Hd);
    var wl = WORD.length, sl = symSlots.length, rv = 1 - Math.pow(1 - reveal, 3), intro = Math.pow(1 - reveal, 2);
    var bucket = clock * 10 | 0, lastA = -1;
    for (var r = 0; r < rows; r++) {
      var py = r * chD, off = rowOff[r], gy = Math.min(gh - 1.001, (r + 0.5) * chD / Hd * (gh - 1)), gy0 = gy | 0, fy = gy - gy0, gb = gy0 * gw;
      for (var c = 0; c < cols; c++) {
        var i = r * cols + c, kp = keep[i];
        if (kp < 0.01) continue;
        var tone = tone0[i] * rv, k = 0;
        if (active) {
          var g = gb + colX0[c], w0 = wake[g], w1 = wake[g + 1], w2 = wake[g + gw], w3 = wake[g + gw + 1];
          if (w0 + w1 + w2 + w3 > 0.004) {
            var fx = colFx[c];
            var wk = (w0 * (1 - fx) + w1 * fx) * (1 - fy) + (w2 * (1 - fx) + w3 * fx) * fy;
            k = wk * 1.35; k = k > 1 ? 1 : k; k = k * k * (3 - 2 * k);
            tone += (1 - tone) * k * 0.68;
          }
        }
        tone *= kp; k *= kp;
        var level = tone * 7, tier;
        if (level >= 3.5) tier = 4;
        else { tier = Math.floor(level + (BAYER[(c & 3) + (r & 3) * 4] + 0.5) / 16); tier = tier < 0 ? 0 : tier > 3 ? 3 : tier; }
        if (tier === 0) continue;
        var sIdx, strength;
        if (tier < 4) { sIdx = slot[TIERS[tier]]; strength = 0.32 + tier * 0.07; }
        else {
          sIdx = wordSlots[(c + off) % wl]; strength = 0.58 + 0.28 * tone;
          var sc = k * 0.75 - 0.22; if (intro > sc) sc = intro;
          if (hsh[i] < sc) sIdx = symSlots[Math.floor(hs(c + bucket * 0.71, r + bucket * 0.37) * sl)];
        }
        var al = Math.round((strength + (1 - strength) * k * 0.45) * OPACITY * 12) / 12;
        if (al !== lastA) { ctx.globalAlpha = al; lastA = al; }
        ctx.drawImage(atlas, sIdx * cwD, 0, cwD, chD, c * cwD, py, cwD, chD);
      }
    }
    ctx.globalAlpha = 1;
  }

  function scheduleFrame() {
    if (!rafId && !document.hidden) rafId = requestAnimationFrame(frame);
  }

  function frame(ts) {
    rafId = 0;
    if (document.hidden) return;
    scheduleFrame();
    var busy = active || reveal < 1;
    if (ts - last < (busy ? 1000 / 36 : 1000 / 8)) return;
    var dt = Math.min(0.05, (ts - last) / 1000); last = ts;
    time += dt;
    if (ts - driftT > 120) { updateDrift(); driftT = ts; }
    if (reveal < 1) reveal = Math.min(1, reveal + dt / 1.4);
    if (busy) clock += dt;
    if (active) step(dt);
    draw();
  }

  var rebuildTimer = null;
  function scheduleMask() {
    if (rebuildTimer) return;
    rebuildTimer = setTimeout(function () { rebuildTimer = null; buildMask(); if (reduce) draw(); }, 80);
  }

  window.addEventListener('resize', build);
  window.addEventListener('scroll', scheduleMask, { passive: true });
  window.addEventListener('load', scheduleMask);
  if (document.fonts && document.fonts.ready) document.fonts.ready.then(function () { buildAtlas(); scheduleMask(); });
  if (window.ResizeObserver) new ResizeObserver(scheduleMask).observe(document.body);
  build();
  if (reduce) return;

  window.addEventListener('pointermove', function (e) {
    var x = e.clientX / window.innerWidth * (gw - 1), y = e.clientY / window.innerHeight * (gh - 1);
    var now = e.timeStamp;
    if (!hasPtr) { ptrX = x; ptrY = y; ptrT = now; hasPtr = true; return; }
    var dx = x - ptrX, dy = y - ptrY, m = Math.sqrt(dx * dx + dy * dy);
    if (m < 0.14) return;
    var fmin = Math.min(gw, gh), dtE = Math.max(1 / 240, (now - ptrT) / 1000);
    ptrX = x; ptrY = y; ptrT = now;
    var d = 1 - Math.exp(-Math.min(10, m / fmin / dtE) / 2.6);
    var f = 0.032 * fmin * (0.55 + 0.65 * d) * SIZE;
    var idx = ((segHead + segCount) & (MAX_SEGS - 1)) * 7;
    if (segCount === MAX_SEGS) segHead = (segHead + 1) & (MAX_SEGS - 1);
    else segCount++;
    segBuf[idx] = x - dx; segBuf[idx + 1] = y - dy; segBuf[idx + 2] = dx; segBuf[idx + 3] = dy;
    segBuf[idx + 4] = m; segBuf[idx + 5] = f; segBuf[idx + 6] = d;
    active = true;
  }, { passive: true });
  document.addEventListener('pointerleave', function () { hasPtr = false; });
  document.addEventListener('visibilitychange', function () {
    if (!document.hidden) { last = 0; scheduleFrame(); }
  });
  scheduleFrame();
})();