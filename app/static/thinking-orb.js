/*!
 * Canvas2D adaptation of Thinking Orbs
 *
 * Adapted from `thinking-orbs` (https://libraries.dev/orbs) *
 * MIT License
 * Copyright (c) Jakub Antalik
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
(function () {
  'use strict';

  var TWO_PI = Math.PI * 2;

  /* 20px inline preset orbital configuration (state: 'working', theme: 'dark', speed: 1) */
  var PRESET_20_WORKING = {
    size: 24,
    radius: 7.6,
    baseDotRadius: 1.28,
    precessionY: 0.95,
    precessionX: 0.62,
    waveFreq: 3.4,
    rings: [
      { count: 14, tiltX: 0.36,  tiltZ: 0.18,  speed: 1.55,  phase: 0.00 },
      { count: 12, tiltX: -0.48, tiltZ: 0.86,  speed: -1.28, phase: 2.09 },
      { count: 10, tiltX: 1.08,  tiltZ: -0.54, speed: 1.12,  phase: 4.19 }
    ]
  };

  function createOrb(options) {
    var opts = options || {};
    var size = opts.size || PRESET_20_WORKING.size;
    var speed = typeof opts.speed === 'number' ? opts.speed : 1;
    var theme = opts.theme || 'dark';
    var showWell = opts.well !== false;

    var canvas = document.createElement('canvas');
    canvas.className = 'thinking-orb';
    canvas.setAttribute('aria-hidden', 'true');
    canvas.style.width = size + 'px';
    canvas.style.height = size + 'px';

    var ctx = canvas.getContext('2d');
    var dpr = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.round(size * dpr);
    canvas.height = Math.round(size * dpr);

    var reduceMotion = window.matchMedia &&
      window.matchMedia('(prefers-reduced-motion: reduce)').matches;

    /* Pre-allocate particle pool for the 20px preset (zero per-frame heap allocations) */
    var rings = PRESET_20_WORKING.rings;
    var particles = [];
    for (var r = 0; r < rings.length; r++) {
      var ring = rings[r];
      var cosX = Math.cos(ring.tiltX), sinX = Math.sin(ring.tiltX);
      var cosZ = Math.cos(ring.tiltZ), sinZ = Math.sin(ring.tiltZ);
      for (var i = 0; i < ring.count; i++) {
        particles.push({
          baseAngle: (i / ring.count) * TWO_PI,
          speed: ring.speed,
          phase: ring.phase + (i / ring.count) * Math.PI,
          cosX: cosX,
          sinX: sinX,
          cosZ: cosZ,
          sinZ: sinZ,
          x: 0,
          y: 0,
          z: 0,
          wave: 0
        });
      }
    }
    var numParticles = particles.length;

    function zSort(a, b) {
      return a.z - b.z;
    }

    function renderFrame(t) {
      var w = canvas.width, h = canvas.height;
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, size, size);

      var cx = size * 0.5;
      var cy = size * 0.5;
      var scale = size / 20;
      var R = PRESET_20_WORKING.radius * scale;

      /* Global 3D orbital precession for 'working' state */
      var rotY = t * PRESET_20_WORKING.precessionY;
      var rotX = Math.sin(t * PRESET_20_WORKING.precessionX) * 0.34;
      var cY = Math.cos(rotY), sY = Math.sin(rotY);
      var cX = Math.cos(rotX), sX = Math.sin(rotX);

      for (var i = 0; i < numParticles; i++) {
        var p = particles[i];
        var theta = p.baseAngle + t * p.speed;
        var wave = Math.sin(theta * 2 - t * PRESET_20_WORKING.waveFreq + p.phase);

        /* Point on unit circle in orbital plane */
        var ox = Math.cos(theta);
        var oy = 0;
        var oz = Math.sin(theta);

        /* Apply ring inclination (tiltX then tiltZ) */
        var y1 = oy * p.cosX - oz * p.sinX;
        var z1 = oy * p.sinX + oz * p.cosX;
        var x2 = ox * p.cosZ - y1 * p.sinZ;
        var y2 = ox * p.sinZ + y1 * p.cosZ;
        var z2 = z1;

        /* Apply global precession (rotY then rotX) */
        var x3 = x2 * cY + z2 * sY;
        var z3 = -x2 * sY + z2 * cY;
        var y3 = y2 * cX - z3 * sX;
        var z4 = y2 * sX + z3 * cX;

        p.x = x3;
        p.y = y3;
        p.z = z4;
        p.wave = wave;
      }

      /* Sort back-to-front by Z depth */
      particles.sort(zSort);

      for (var j = 0; j < numParticles; j++) {
        var pt = particles[j];
        var depth = (pt.z + 1) * 0.5; /* 0 = back hemisphere, 1 = front hemisphere */
        var radialPulse = R * (0.93 + 0.07 * pt.wave);
        var perspective = 0.88 + 0.16 * depth;

        var px = cx + pt.x * radialPulse * perspective;
        var py = cy + pt.y * radialPulse * perspective;

        var dotR = PRESET_20_WORKING.baseDotRadius * scale *
          (0.65 + 0.55 * depth) * (0.92 + 0.12 * pt.wave);

        var alpha = (0.42 + 0.58 * Math.pow(depth, 1.1)) * (0.88 + 0.12 * pt.wave);
        if (alpha > 1) alpha = 1;
        if (alpha < 0.38) alpha = 0.38;

        ctx.beginPath();
        ctx.arc(px, py, dotR, 0, TWO_PI);
        /* Deep ink (#0b0c12 = rgb(11, 12, 18)) particles on transparent canvas */
        ctx.fillStyle = 'rgba(11,12,18,' + alpha.toFixed(3) + ')';
        ctx.fill();
      }
    }

    var rafId = 0;
    var running = false;
    var time = 0;
    var lastTs = 0;

    function tick(ts) {
      rafId = 0;
      if (!running || document.hidden) return;
      if (!lastTs) lastTs = ts;
      var dt = Math.min(0.05, (ts - lastTs) / 1000);
      lastTs = ts;
      time += dt * speed;
      renderFrame(time);
      rafId = requestAnimationFrame(tick);
    }

    function onVisibilityChange() {
      if (!running) return;
      if (document.hidden) {
        if (rafId) {
          cancelAnimationFrame(rafId);
          rafId = 0;
        }
      } else {
        lastTs = 0;
        if (!reduceMotion && !rafId) {
          rafId = requestAnimationFrame(tick);
        }
      }
    }

    function start() {
      if (running) return;
      running = true;
      if (reduceMotion) {
        /* Static representative frame when prefers-reduced-motion is enabled */
        renderFrame(1.25);
        return;
      }
      lastTs = 0;
      renderFrame(time);
      document.addEventListener('visibilitychange', onVisibilityChange);
      rafId = requestAnimationFrame(tick);
    }

    function stop() {
      running = false;
      if (rafId) {
        cancelAnimationFrame(rafId);
        rafId = 0;
      }
      document.removeEventListener('visibilitychange', onVisibilityChange);
    }

    function destroy() {
      stop();
      if (canvas.parentNode) {
        canvas.parentNode.removeChild(canvas);
      }
    }

    return {
      canvas: canvas,
      start: start,
      stop: stop,
      destroy: destroy
    };
  }

  /* Bind Thinking Orb loading state to RepoSnitch scan form */
  function initScanFormOrb() {
    var form = document.querySelector('.scan-form');
    if (!form) return;
    var btn = form.querySelector('.btn-primary');
    if (!btn) return;

    var defaultLabel = btn.textContent.trim() || 'Run RepoSnitch';
    var activeOrb = null;

    function resetButton() {
      if (activeOrb) {
        activeOrb.destroy();
        activeOrb = null;
      }
      delete form.dataset.submitting;
      btn.disabled = false;
      btn.classList.remove('is-loading');
      btn.removeAttribute('aria-busy');
      btn.textContent = defaultLabel;
    }

    form.addEventListener('submit', function (e) {
      if (form.dataset.submitting === 'true') {
        e.preventDefault();
        return;
      }
      if (typeof form.checkValidity === 'function' && !form.checkValidity()) {
        return;
      }

      form.dataset.submitting = 'true';
      btn.classList.add('is-loading');
      btn.setAttribute('aria-busy', 'true');

      activeOrb = createOrb({
        state: 'working',
        size: 24,
        theme: 'dark',
        speed: 1
      });

      btn.textContent = '';
      btn.appendChild(activeOrb.canvas);
      var labelSpan = document.createElement('span');
      labelSpan.className = 'btn-loading-text';
      labelSpan.textContent = 'Scanning...';
      btn.appendChild(labelSpan);

      activeOrb.start();

      /* Disable button on next tick so native Flask form POST always dispatches cleanly */
      setTimeout(function () {
        btn.disabled = true;
      }, 0);
    });

    /* Clean up animation on page unload and restore button state on bfcache back-navigation */
    window.addEventListener('pagehide', function () {
      if (activeOrb) activeOrb.stop();
    });
    window.addEventListener('pageshow', function (e) {
      if (e.persisted || form.dataset.submitting === 'true') {
        resetButton();
      }
    });
  }

  window.ThinkingOrb = {
    create: createOrb
  };

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initScanFormOrb);
  } else {
    initScanFormOrb();
  }
})();
