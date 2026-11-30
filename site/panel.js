// The Window panel (layout A), drawn with plain DOM. Numbers come from the app's own
// example evening (PanelFixtures): leave 17:10 to 17:40, arrive by 18:15,
// 10 minutes to wrap up, now 16:58. The ruler matches RulerModel: 6 points per
// minute, cursor at x = 180, ticks every minute, labelled every 15. The copy follows
// PanelSnapshot.reading(previewIndex:), the suggested, not reminding case.
(function () {
  var E = 1030, NOW = 1018, HB = 1095, PACK = 10, BUF = 10, SUG = 4, CHECKED = 1018;
  var S = [[1030, 41], [1035, 40], [1040, 37], [1045, 33], [1050, 31], [1055, 30], [1060, 30]];
  var L = S[S.length - 1][0], PX = 6, LO = 41, HI = 30, BASE = 71;

  function fmt(m) { m = ((m % 1440) + 1440) % 1440; return pad(Math.floor(m / 60)) + ':' + pad(m % 60); }
  function pad(n) { return (n < 10 ? '0' : '') + n; }
  // The app writes minus as U+2212 and zero as ±0M (RulerModel.signedMinutes).
  function sgn(n) { return n > 0 ? '+' + n + 'M' : n < 0 ? '−' + (-n) + 'M' : '±0M'; }
  function el(tag, cls, html) { var e = document.createElement(tag); if (cls) e.className = cls; if (html != null) e.innerHTML = html; return e; }
  function fits(s) { return s[0] + s[1] + BUF <= HB; }
  function barHeight(s) { return 20 + 30 * (s[1] - HI) / (LO - HI); }

  var ICON = {
    gear: '<svg width="18" height="18" viewBox="0 0 18 18" fill="none" stroke="currentColor"><circle cx="9" cy="9" r="2.4" stroke-width="1.4"/><circle cx="9" cy="9" r="5.6" stroke-width="1.4"/>' +
      [0, 45, 90, 135, 180, 225, 270, 315].map(function (a) { return '<path d="M9 1.6v2" stroke-width="2.4" transform="rotate(' + a + ' 9 9)"/>'; }).join('') + '</svg>',
    pencil: '<svg width="17" height="17" viewBox="0 0 17 17" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"><path d="M11.6 2.4l3 3L6 14H3v-3z"/><path d="M10 4l3 3"/></svg>',
    scope: '<svg width="18" height="18" viewBox="0 0 18 18" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"><circle cx="9" cy="9" r="5.6"/><circle cx="9" cy="9" r="1.2" fill="currentColor" stroke="none"/><path d="M9 .9v3M9 14.1v3M.9 9h3M14.1 9h3"/></svg>'
  };

  // Baseline for "saves": the earliest departure that fits.
  var BASELINE = S.filter(fits)[0];

  // Two departures side by side, as PanelSnapshot.compareRows: the chosen one lit,
  // weighed against the earliest that fits, or, at that earliest, the shortest other.
  function rowsFor(i) {
    var c = S[i];
    if (!fits(c)) return [];
    var o = c === BASELINE || Math.abs(BASELINE[0] - c[0]) < 5 ? S.filter(function (s) { return Math.abs(s[0] - c[0]) >= 5 && fits(s); })
      .reduce(function (a, s) { return !a || s[1] < a[1] ? s : a; }, null) : BASELINE;
    if (!o) return [];
    var diff = c[1] - o[1];
    function row(s, lit) { return { t: fmt(s[0]), d: s[1] + ' min drive', a: 'arrive ' + fmt(s[0] + s[1]), chip: '', green: false, lit: lit }; }
    var me = row(c, true), them = row(o, false);
    me.chip = diff < 0 ? '\u2212' + (-diff) + ' MIN' : diff > 0 ? '+' + diff + ' MIN' : 'SAME'; me.green = diff < 0;
    return o[0] < c[0] ? [them, me] : [me, them];
  }

  function readingFor(i) {
    var d = S[i][0], drive = S[i][1], arrive = d + drive, spare = HB - arrive;
    var saved = BASELINE[1] - drive;
    var tail = saved >= 8 ? '. ' + saved + ' min less in the car.' : saved <= -8 ? '. ' + (-saved) + ' min more in the car.' : '.';
    return {
      status: 'IN ' + (d - NOW) + ' MIN', hero: fmt(d), value: fmt(arrive), tail: tail,
      dim: i !== SUG && !fits(S[i]), rows: rowsFor(i),
      subLeft: 'WRAP UP ' + fmt(d - PACK),
      subRight: (spare >= 0 ? spare + ' MIN SPARE' : (-spare) + ' MIN LATE') + ' \u00B7 BY ' + fmt(HB)
    };
  }

  function summary(i) {
    var d = S[i][0], drive = S[i][1];
    var saved = BASELINE[1] - drive;
    return 'Leave at ' + fmt(d) + ', ' + drive + ' minute drive, arrive ' + fmt(d + drive) +
      (d !== BASELINE[0] && saved > 0 ? ', ' + saved + ' minutes less in the car than at ' + fmt(BASELINE[0]) : '') +
      (i === SUG ? '. This is the suggested time.' : '.');
  }

  window.mountWindowPanel = function (root, opts) {
    opts = opts || {};
    var index = typeof opts.index === 'number' ? opts.index : SUG;
    var interactive = opts.interactive !== false;
    root.classList.add('wp');
    root.setAttribute('role', 'group');
    root.setAttribute('aria-label', 'Window panel, example evening');

    var top = el('div', 'wp-top');
    var ruler = el('div', 'wp-ruler');
    ruler.setAttribute('aria-hidden', 'true');
    var track = el('div', 'wp-track');
    var band = el('div', 'wp-band');
    track.appendChild(band);
    var nowX = (NOW - E) * PX, tickEls = [];
    for (var t = E - 40; t <= L + 40; t++) {
      var major = t % 15 === 0, out = t < E || t > L;
      var tick = el('div', 'wp-tick' + (major ? ' wp-major' : '') + (out ? ' wp-out' : ''));
      tick.style.left = ((t - E) * PX) + 'px';
      tick.dataset.t = t;
      track.appendChild(tick); tickEls.push(tick);
      if (major && Math.abs((t - E) * PX - nowX) >= 30) {
        var label = el('div', 'wp-time' + (out ? ' wp-out' : ''), fmt(t));
        label.style.left = ((t - E) * PX) + 'px';
        track.appendChild(label);
      }
    }
    var nowTick = el('div', 'wp-now'); nowTick.style.left = nowX + 'px'; track.appendChild(nowTick);
    var nowLabel = el('div', 'wp-nowlabel', 'NOW'); nowLabel.style.left = nowX + 'px'; track.appendChild(nowLabel);
    S.forEach(function (s) {
      var b = el('span', 'wp-bar' + (fits(s) ? '' : ' wp-dim'));
      b.style.left = ((s[0] - E) * PX) + 'px';
      b.style.height = barHeight(s) + 'px';
      track.appendChild(b);
    });
    var driveLabel = el('div', 'wp-drive');
    track.appendChild(driveLabel);
    ruler.appendChild(track);
    top.appendChild(ruler);

    // Hit targets sit outside the moving track so focus order stays stable.
    var hits = el('div', 'wp-hits');
    var hitEls = S.map(function (s, k) {
      var h = el(interactive ? 'button' : 'span', 'wp-hit');
      if (interactive) {
        h.type = 'button';
        h.setAttribute('aria-label', 'Leave at ' + fmt(s[0]) + ', ' + s[1] + ' minute drive');
        h.addEventListener('click', function () { set(k); });
      }
      hits.appendChild(h);
      return h;
    });
    top.appendChild(hits);
    top.appendChild(el('div', 'wp-cursor'));
    top.appendChild(el('div', 'wp-cap wp-left', 'OFFICE → HOME'));
    var state = el('div', 'wp-cap wp-right');
    top.appendChild(state);
    root.appendChild(top);

    var read = el('div', 'wp-read');
    read.innerHTML = '<div class="wp-line wp-l1"><span>LEAVE</span><span class="wp-status"></span></div>' +
      '<div class="wp-hero"></div><div class="wp-sentence">Arrive <b></b><span class="wp-tail"></span></div><div class="wp-rows"></div>' +
      '<div class="wp-line wp-l2"><span class="wp-subl"></span><span class="wp-subr"></span></div>';
    root.appendChild(read);
    var q = function (s) { return read.querySelector(s); };
    var rowsEl = q('.wp-rows'), sentEl = q('.wp-sentence');
    var o = { status: q('.wp-status'), hero: q('.wp-hero'), value: q('.wp-sentence b'), tail: q('.wp-tail'), subl: q('.wp-subl'), subr: q('.wp-subr') };

    var foot = el('div', 'wp-foot');
    // Footer as the app shows it: settings and edit circles, then either "EARLIER 17:10"
    // (on the suggestion) or the back-to-suggestion circle (parked on another time),
    // then REMIND ME. Only EARLIER does anything here; the rest are drawings.
    foot.innerHTML = '<span class="wp-footl"><span class="wp-circle" aria-hidden="true">' + ICON.gear + '</span>' +
      '<span class="wp-circle" aria-hidden="true">' + ICON.pencil + '</span></span>' +
      '<span class="wp-footr"><span class="wp-circle" aria-hidden="true">' + ICON.scope + '</span>' +
      '<span class="wp-capsule wp-remind" aria-hidden="true"><span class="wp-dot"></span>REMIND ME</span></span>';
    root.appendChild(foot);
    var remind = foot.querySelector('.wp-remind');
    var scope = foot.querySelector('.wp-footr > .wp-circle');
    var earlierBtn = el(interactive ? 'button' : 'span', 'wp-capsule wp-earlier', 'EARLIER ' + fmt(S[0][0]));
    if (interactive) {
      earlierBtn.type = 'button';
      earlierBtn.setAttribute('aria-label', 'Compare leaving earlier, at ' + fmt(S[0][0]));
      // The button hides once the ruler is parked on 17:10, so hand focus to that bar.
      earlierBtn.addEventListener('click', function () { set(0); hitEls[0].focus({ preventScroll: true }); });
    } else earlierBtn.setAttribute('aria-hidden', 'true');
    foot.querySelector('.wp-footr').insertBefore(earlierBtn, scope);

    var live = el('p', 'wp-sr');
    live.setAttribute('aria-live', 'polite');
    root.appendChild(live);

    function set(i, quiet) {
      index = Math.max(0, Math.min(S.length - 1, i));
      var d = S[index][0], sd = S[SUG][0], lo = Math.min(d, sd), hi = Math.max(d, sd);
      track.style.transform = 'translateX(' + (180 - (d - E) * PX) + 'px)';
      band.style.left = ((lo - E) * PX) + 'px';
      band.style.width = ((hi - lo) * PX) + 'px';
      band.style.opacity = index === SUG ? '0' : '1';
      tickEls.forEach(function (tk) { var t = +tk.dataset.t; tk.classList.toggle('wp-in-band', index !== SUG && t >= lo && t <= hi); });
      hitEls.forEach(function (h, k) {
        h.style.left = (180 + (S[k][0] - d) * PX - 7) + 'px';
        if (interactive) h.setAttribute('aria-pressed', k === index ? 'true' : 'false');
      });
      // "N MIN" over the chosen bar; it moves right of the cursor when the bar is tall.
      var h = barHeight(S[index]), y = BASE - h - 8, high = y < 34;
      driveLabel.textContent = S[index][1] + ' MIN';
      driveLabel.style.left = ((d - E) * PX + (high ? 26 : 0)) + 'px';
      driveLabel.style.top = Math.max(y, BASE - h + 6 - (high ? 0 : 14)) + 'px';
      driveLabel.classList.toggle('wp-dimtext', !fits(S[index]));
      state.textContent = index === SUG ? 'CHECKED ' + fmt(CHECKED) : sgn(d - sd);
      var r = readingFor(index);
      o.status.textContent = r.status; o.hero.textContent = r.hero; o.value.textContent = r.value; o.tail.textContent = r.tail;
      o.subl.textContent = r.subLeft; o.subr.textContent = r.subRight;
      sentEl.hidden = r.rows.length > 0;
      rowsEl.innerHTML = r.rows.map(function (w) {
        return '<div class="wp-crow' + (w.lit ? ' wp-lit' : '') + '"><span class="wp-ct">' + w.t + '</span><span class="wp-cd">' + w.d +
          (w.chip ? '<span class="wp-chip' + (w.green ? ' wp-green' : '') + '">' + w.chip + '</span>' : '') + '</span><span>' + w.a + '</span></div>';
      }).join('');
      o.hero.classList.toggle('wp-heroDim', r.dim); read.classList.toggle('wp-heroDimRow', r.dim);
      remind.classList.toggle('wp-off', !fits(S[index]));
      earlierBtn.hidden = index !== SUG; scope.hidden = index === SUG;
      if (!quiet) live.textContent = summary(index);
      if (!quiet && opts.onChange) opts.onChange(index);
    }

    if (interactive) {
      root.addEventListener('keydown', function (e) {
        if (e.key === 'ArrowLeft') { set(index - 1); e.preventDefault(); }
        else if (e.key === 'ArrowRight') { set(index + 1); e.preventDefault(); }
      });
    }

    root.classList.add('wp-still');
    set(index, true);
    requestAnimationFrame(function () { requestAnimationFrame(function () { root.classList.remove('wp-still'); }); });
    return {
      earlier: function () { set(index - 1); }, later: function () { set(index + 1); },
      get index() { return index; }, count: S.length
    };
  };
})();
