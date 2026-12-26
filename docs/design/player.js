'use strict';

// Design prototype. All transport events stay local to this page.
if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', startPlayer, { once: true });
} else {
  startPlayer();
}

function startPlayer() {
  const $ = id => document.getElementById(id);
  const player = $('player');
  const film = $('scene');
  const bar = $('timeline');
  const opts = new URLSearchParams(location.search);
  const preview = opts.get('preview') === '1';
  const initialPortrait = window.innerHeight > window.innerWidth;
  const duration = Number(bar.getAttribute('aria-valuemax'));
  const start = Number(bar.getAttribute('aria-valuenow'));
  const prompts = {
    cover: 'Press Play to see the whole frame.',
    paused: 'Tap the video to hide the controls, even while paused.',
    playing: 'Double-tap either side of the video to skip ten seconds.',
    precision: 'Drag along the timeline. Slide up to adjust by the second.',
    buffering: 'Pause or pick a new time. Tap Retry to simulate a restored connection.',
    tracks: 'Pick a track, then tap Done to return to the film.',
    locked: 'Tap Unlock, then confirm to bring back the controls.'
  };
  let position = start, playing = false, waiting = false, locked = false;
  let isPoster = false, drag = null, lastTap = null, hideTimer, unlockTimer, flashTimer;
  let showRemaining = false, confirmUnlock = false, activeSub = 'off', lastTick = 0;
  let keyboard = false, demoPrecision = false, wideZoom = false, clockTimer;
  const number = n => String(n).padStart(2, '0');
  const bounded = v => Math.max(0, Math.min(duration, v));
  const roundedTime = v => Math.round(1000*bounded(v))/1000;
  const seconds = v => [Math.floor(v / 3600), Math.floor(v / 60) % 60, Math.floor(v) % 60];
  const format = v => {
    const [h,m,s] = seconds(v);
    return (h ? h + ':' : '') + number(m) + ':' + number(s);
  };
  const spoken = v => {
    const [h,m,s] = seconds(v);
    return (h ? h + (h === 1 ? ' hour ' : ' hours ') : '') + m + ' min ' + s + ' s';
  };
  const percent = v => (100 * v / duration).toFixed(4) + '%';
  const announce = msg => { $('speech').textContent = msg; };
  const chooseIcon = (id, icon) => $(id).querySelector('use').setAttribute('href', '#i-' + icon);
  const halted = () => drag || demoPrecision || waiting || !playing || isPoster;
  const activeDialog = () => document.querySelector('dialog[open]');
  const primaryState = () => locked ? 'locked' : waiting ? 'buffering' : isPoster ? 'cover' : playing ? 'playing' : 'paused';
  const isClean = () => player.classList.contains('clean');
  window.seekCount = 0;

  document.body.classList.toggle('preview', preview);
  function layout(value) {
    document.body.dataset.layout = value;
    document.querySelectorAll('button[data-layout]').forEach(button => {
      button.setAttribute('aria-pressed', button.dataset.layout === value);
    });
    placeSheets();
  }
  function mark(state) {
    if ($('guide').textContent === prompts[state]) return;
    $('guide').textContent = prompts[state];
    document.querySelectorAll('button[data-state]').forEach(button => {
      button.setAttribute('aria-pressed', button.dataset.state === state);
    });
  }
  function setPoster(enabled) {
    isPoster = enabled;
    player.classList.toggle('cover', enabled);
    document.querySelector('.poster-title').hidden = !enabled;
    $('back').setAttribute('aria-label', enabled ? 'Back to the frame' : 'Back to cover');
  }
  function renderTime(v = position) {
    const rounded = roundedTime(v);
    const text = format(rounded);
    player.style.setProperty('--progress', percent(v));
    bar.setAttribute('aria-valuenow', rounded);
    bar.setAttribute('aria-valuetext', spoken(rounded) + ' of ' + spoken(duration));
    $('elapsed').textContent = text;
    $('elapsed').setAttribute('aria-label', text + '. Jump to time');
    $('remaining').textContent = showRemaining ? '−' + format(duration - rounded) : format(duration);
    $('remaining').setAttribute('aria-label', $('remaining').textContent +
      (showRemaining ? '. Show duration' : '. Show time remaining'));
  }
  function renderControls() {
    chooseIcon('play', playing ? 'pause' : 'play');
    $('play').setAttribute('aria-label', playing ? 'Pause' : 'Play');
    player.classList.toggle('wait', playing && waiting);
    player.classList.toggle('waiting-state', waiting);
    $('waiting').hidden = !waiting;
    $('waiting').querySelector('span').textContent = playing ? 'Buffering' : 'Paused';
    $('caption').hidden = activeSub === 'off' || isPoster;
    $('caption').textContent = activeSub === 'cc' ? '[Waves crashing] You can see the lighthouse from here.' : 'You can see the lighthouse from here.';
    $('tracks').classList.toggle('active', activeSub !== 'off');
    mark(primaryState());
    renderTime();
    planClock();
  }
  function scheduleHide() {
    clearTimeout(hideTimer);
    if (!playing || waiting || locked || keyboard || activeDialog() || drag || demoPrecision) return;
    hideTimer = setTimeout(() => setClean(true), 4000);
  }
  function setClean(value) {
    if (value && (drag || demoPrecision)) return;
    player.classList.toggle('clean', value);
    $('controls').inert = value;
    $('surface').setAttribute('aria-label', locked ? 'Show unlock button' :
      value ? 'Show controls' : 'Hide controls');
    if (value) clearTimeout(hideTimer);
    else { if (!drag && !demoPrecision) renderTime(); scheduleHide(); }
  }
  function interact() { if (!locked) setClean(false); }
  function togglePlay() {
    if (locked) return;
    setPoster(false);
    if (!playing && position >= duration) position = 0;
    playing = !playing;
    lastTick = performance.now();
    renderControls();
    interact();
  }
  function commit(value) {
    position = roundedTime(value);
    window.seekCount++;
    setPoster(false);
    lastTick = performance.now();
    renderControls();
    announce(spoken(position));
    scheduleHide();
  }
  function jump(delta, gesture = false) {
    if (locked || drag || demoPrecision) return;
    const before = position;
    commit(position + delta);
    if (gesture) {
      const actual = Math.round(position - before);
      $('flash').hidden = false;
      $('flash').textContent = (actual > 0 ? '+' : '') + actual + ' s';
      $('flash').style.left = delta > 0 ? '80%' : '20%';
      clearTimeout(flashTimer);
      flashTimer = setTimeout(() => { $('flash').hidden = true; }, 540);
    } else interact();
  }

  // At normal scale the whole film fits the rail. Moving 44 px up anchors
  // a local ruler at the current time. Crossing the threshold never jumps.
  function showPreview(v, fine, cancel = false) {
    const differenceMs = Math.round((roundedTime(v) - position)*1000);
    const diff = Math.round(Math.abs(differenceMs)/1000);
    player.classList.add('scrub');
    player.classList.toggle('demo-precision', demoPrecision);
    player.style.setProperty('--from', percent(position));
    player.style.setProperty('--tick', (-v * 8) % 40 + 'px');
    $('target').textContent = format(roundedTime(v));
    const short = Math.abs(differenceMs) > 0 && Math.abs(differenceMs) < 1000;
    $('delta').textContent = (differenceMs < 0 ? '−' : '+') +
      (short ? Math.abs(differenceMs) + ' ms' : diff >= 60 ? format(diff) : diff + ' s');
    $('precision').hidden = false;
    document.querySelector('.hint span').textContent = cancel ? 'Release to cancel' : fine ? 'Fine seeking' : 'Slide up to fine-tune';
    document.querySelector('.hint svg').toggleAttribute('hidden', fine || cancel);
    $('ruler').hidden = !fine;
    renderTime(v);
    mark('precision');
  }
  function stopPreview() {
    if (drag && bar.hasPointerCapture(drag.id)) bar.releasePointerCapture(drag.id);
    drag = null;
    demoPrecision = false;
    player.classList.remove('scrub','demo-precision');
    $('precision').hidden = true;
    lastTick = performance.now();
    mark(primaryState());
    renderTime();
    planClock();
    scheduleHide();
  }
  function beginDrag(e) {
    if (!e.isPrimary || e.button !== 0 || drag || locked) return;
    const rect = bar.getBoundingClientRect();
    const x = e.clientX - rect.left;
    const onPin = Math.abs(x - rect.width * position/duration) <= 12;
    const startPoint = demoPrecision ? Number(bar.getAttribute('aria-valuenow')) :
      onPin ? position : bounded(duration*x/rect.width);
    drag = { id: e.pointerId, rect, down: e.clientY + (demoPrecision ? 44 : 0),
      previousX: e.clientX, value: startPoint, fine: demoPrecision, moved: false, cancel: false };
    demoPrecision = false;
    bar.setPointerCapture(e.pointerId);
    clearTimeout(hideTimer);
    clearTimeout(clockTimer);
    showPreview(startPoint, drag.fine);
  }
  function moveDrag(e) {
    if (!drag || e.pointerId !== drag.id) return;
    // Keep the mapping in sync with _Scrub.move in ss_player_overlay.dart.
    // Use incremental motion so the first pixel back from either end counts.
    const perPixel = duration / drag.rect.width;
    const fine = perPixel > 1/8 && drag.down - e.clientY >= 44;
    if (fine === drag.fine) {
      drag.value = bounded(drag.value + (e.clientX-drag.previousX)*(fine ? 1/8 : perPixel));
    }
    drag.previousX = e.clientX;
    drag.fine = fine;
    if (roundedTime(drag.value) !== position) drag.moved = true;
    drag.cancel = drag.moved && roundedTime(drag.value) === position;
    showPreview(drag.value, fine, drag.cancel);
  }
  function endDrag(e) {
    if (!drag || e.pointerId !== drag.id) return;
    moveDrag(e);
    const {value, cancel} = drag;
    stopPreview();
    if (!cancel && roundedTime(value) !== position) commit(value);
    else announce('Seek canceled');
  }
  function abandon(e) { if (drag && (!e.pointerId || e.pointerId === drag.id)) stopPreview(); }
  bar.addEventListener('pointerdown', beginDrag);
  bar.addEventListener('pointermove', moveDrag);
  bar.addEventListener('pointerup', endDrag);
  bar.addEventListener('pointercancel', abandon);
  bar.addEventListener('lostpointercapture', abandon);
  window.addEventListener('blur', abandon);
  $('cancel').onclick = stopPreview;
  $('apply').onclick = () => {
    const value = Number(bar.getAttribute('aria-valuenow'));
    stopPreview();
    commit(value);
  };

  function showUnlock() {
    clearTimeout(unlockTimer);
    $('unlock').hidden = false;
    confirmUnlock = false;
    $('unlock').querySelector('span').textContent = 'Unlock';
    if (!keyboard) unlockTimer = setTimeout(() => { $('unlock').hidden = true; confirmUnlock = false; }, 4000);
  }
  function lock() {
    if (drag || demoPrecision) return;
    locked = true;
    setClean(true);
    mark('locked');
    showUnlock();
    announce('Controls locked');
    if (keyboard) $('unlock').focus();
  }
  function unlock() {
    if (!confirmUnlock) {
      clearTimeout(unlockTimer);
      $('unlock').querySelector('span').textContent = 'Confirm unlock';
      confirmUnlock = true;
      return;
    }
    $('unlock').hidden = true;
    confirmUnlock = locked = false;
    interact();
    mark(primaryState());
    announce('Controls unlocked');
    if (keyboard) $('lock').focus();
  }
  $('lock').onclick = lock;
  $('unlock').onclick = unlock;
  $('play').onclick = togglePlay;
  $('backward').onclick = () => jump(-10);
  $('forward').onclick = () => jump(10);
  $('remaining').onclick = () => { showRemaining = !showRemaining; renderTime(); interact(); };
  $('recover').onclick = () => {
    waiting = false;
    lastTick = performance.now();
    renderControls(); interact(); announce('Connection restored');
  };
  $('back').onclick = () => {
    stopPreview();
    playing = waiting = false;
    setPoster(!isPoster);
    renderControls(); interact();
  };
  $('surface').onclick = e => {
    if (locked) { showUnlock(); return; }
    if (drag || demoPrecision) return;
    const bounds = player.getBoundingClientRect();
    const ratio = (e.clientX - bounds.left) / bounds.width;
    const side = !e.detail ? 0 : ratio < .37 ? -1 : ratio > .63 ? 1 : 0;
    const now = performance.now();
    if (side && lastTap && lastTap.side === side && now - lastTap.time < 300) {
      setClean(lastTap.clean);
      jump(10*side, true);
      lastTap = {side, time: now, clean: isClean()};
      return;
    }
    lastTap = side ? {side, time: now, clean: isClean()} : null;
    setClean(!isClean());
  };

  function placeSheets() {
    const r = player.getBoundingClientRect();
    const w = Math.min(540, r.width);
    player.style.setProperty('--sheet-w', w + 'px');
    player.style.setProperty('--sheet-h', Math.min(r.height, window.innerHeight) + 'px');
    player.style.setProperty('--sheet-left', r.left + (r.width-w)/2 + 'px');
    player.style.setProperty('--sheet-top', Math.min(r.bottom, window.innerHeight) + 'px');
  }
  const resize = new ResizeObserver(() => {
    // The initial notification can arrive after the first pointerdown.
    // Cancel only if the coordinate system of that drag really changed.
    if (drag) {
      const now = bar.getBoundingClientRect();
      if (['left', 'top', 'width', 'height'].some(k => Math.abs(now[k]-drag.rect[k]) > .5)) stopPreview();
    }
    placeSheets();
  });
  resize.observe(player);
  window.addEventListener('resize', placeSheets);
  window.addEventListener('scroll', placeSheets, {passive:true});
  function present(id) {
    if (demoPrecision) stopPreview();
    placeSheets();
    clearTimeout(hideTimer);
    $(id).showModal();
  }
  document.querySelectorAll('dialog').forEach(dialog => {
    dialog.addEventListener('close', () => { if (!activeDialog()) { mark(primaryState()); scheduleHide(); } });
    dialog.addEventListener('click', e => {
      if (e.target !== dialog) return;
      const r = dialog.getBoundingClientRect();
      if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) dialog.close();
    });
  });
  $('tracks').onclick = () => { present('languages'); mark('tracks'); };
  document.querySelectorAll('fieldset button').forEach(item => {
    item.onclick = () => {
      item.closest('fieldset').querySelectorAll('button').forEach(button => button.setAttribute('aria-pressed', button === item));
      if (item.dataset.sub) { activeSub = item.dataset.sub; renderControls(); mark('tracks'); }
    };
  });
  $('elapsed').onclick = () => {
    const [h,m,s] = seconds(position);
    $('hours').value = number(h); $('minutes').value = number(m); $('seconds').value = number(s);
    $('seek-error').textContent = '';
    present('seek-dialog');
  };
  $('close-seek').onclick = () => $('seek-dialog').close();
  $('seek-form').onsubmit = e => {
    e.preventDefault();
    const [h,m,s] = ['hours','minutes','seconds'].map(id => Number($(id).value));
    const time = h*3600 + m*60 + s;
    if (time > duration || m > 59 || s > 59) {
      $('seek-error').textContent = m > 59 || s > 59 ? 'Enter minutes and seconds from 00 to 59.' : 'The film ends at ' + format(duration) + '.';
      return;
    }
    $('seek-dialog').close();
    commit(time);
  };

  function zoom(enabled) {
    wideZoom = enabled;
    document.body.classList.toggle('zoom', enabled);
    chooseIcon('fullscreen', enabled ? 'inset' : 'full');
    $('fullscreen').setAttribute('aria-label', enabled ? 'Exit full screen' : 'Full screen');
  }
  $('fullscreen').onclick = async () => {
    if (wideZoom) {
      if (document.fullscreenElement) await document.exitFullscreen();
      zoom(false);
    } else {
      zoom(true);
      try { await $('frame').requestFullscreen?.(); } catch { /* use the available viewport */ }
    }
    interact();
  };
  document.addEventListener('fullscreenchange', () => zoom(!!document.fullscreenElement));
  document.addEventListener('pointerdown', () => { keyboard = false; }, true);
  document.addEventListener('keydown', e => {
    keyboard = true;
    clearTimeout(hideTimer);
    if (activeDialog()) return;
    if (locked) { if (e.key === 'Tab') showUnlock(); return; }
    if (e.key === 'Escape') {
      if (drag || demoPrecision) stopPreview();
      else if (wideZoom) zoom(false);
      else setClean(true);
      return;
    }
    if (e.key === 'Tab') { interact(); return; }
    if (drag || demoPrecision || e.altKey || e.ctrlKey || e.metaKey) return;
    if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      e.preventDefault();
      jump((e.key === 'ArrowLeft' ? -1 : 1) * (e.target === bar ? 1 : 10));
    } else if (e.target === bar && (e.key === 'Home' || e.key === 'End')) {
      e.preventDefault();
      commit(e.key === 'Home' ? 0 : duration);
    } else if (e.key.toLowerCase() === 'k' || (e.key === ' ' && !e.target.closest('button'))) {
      e.preventDefault();
      togglePlay();
    }
  });

  function selectState(name) {
    activeDialog()?.close();
    clearTimeout(unlockTimer);
    clearTimeout(flashTimer);
    stopPreview();
    position = start;
    playing = name === 'playing' || name === 'buffering' || name === 'locked';
    waiting = name === 'buffering';
    locked = confirmUnlock = false;
    $('unlock').hidden = $('flash').hidden = true;
    lastTap = null;
    setPoster(name === 'cover');
    lastTick = performance.now();
    renderControls();
    setClean(false);
    if (name === 'locked') lock();
    if (name === 'precision') {
      demoPrecision = true;
      showPreview(position + 8, true);
    }
    if (name === 'tracks') $('tracks').click();
    mark(name);
  }
  document.querySelectorAll('button[data-layout]').forEach(button => {
    button.onclick = () => { layout(button.dataset.layout); interact(); };
  });
  document.querySelectorAll('button[data-state]').forEach(button => {
    button.onclick = () => selectState(button.dataset.state);
  });
  film.addEventListener('error', () => player.classList.add('missing'));
  if (film.complete && !film.naturalWidth) player.classList.add('missing');
  const requested = opts.get('state');
  layout(initialPortrait ? 'portrait' : 'wide');
  selectState(Object.hasOwn(prompts,requested) ? requested : initialPortrait ? 'cover' : 'paused');
  player.dataset.ready = 'true';

  // A fixed still only needs its next digit change. A pause, a stall or
  // a gesture cancels the clock. Do not write to the hidden controls.
  function planClock() {
    clearTimeout(clockTimer);
    if (halted()) return;
    const due = Math.ceil(1000 - (performance.now()-lastTick));
    clockTimer = setTimeout(() => {
      if (halted()) return;
      const step = Math.floor((performance.now()-lastTick)/1000);
      position = bounded(position + step);
      lastTick += step*1000;
      if (position === duration) { playing = false; renderControls(); interact(); return; }
      if (!isClean()) renderTime();
      planClock();
    }, Math.max(1, due));
  }
}
