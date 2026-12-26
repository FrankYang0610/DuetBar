'use strict';

// This is a silent model. It never requests media or device permissions.
const byId = id => document.getElementById(id);
const mute = byId('mute-mac');
const playback = byId('playback');
const mixer = byId('mixer');
const standby = byId('standby');
const toast = byId('toast');
let toastTimer;
let playing = false;
let track = 1;

function announce(text) {
  clearTimeout(toastTimer);
  toast.textContent = text;
  toast.classList.add('shown');
  toastTimer = setTimeout(() => toast.classList.remove('shown'), 1700);
}

function muteMac(muted) {
  mute.setAttribute('aria-pressed', String(muted));
  mute.title = muted ? 'Unmute Mac speakers' : 'Mute Mac speakers';
  mute.closest('.device').classList.toggle('muted', muted);
  mute.querySelector('use').setAttribute('href', muted ? '#mute' : '#speakers');
  byId('mac-detail').textContent = muted ? 'Muted' : 'System output';
}

mute.addEventListener('click', () => muteMac(mute.getAttribute('aria-pressed') !== 'true'));

for (const slider of document.querySelectorAll('input[type="range"]')) {
  const output = slider.closest('.device-main').querySelector('output');
  function update() {
    const percent = slider.value + '%';
    output.value = percent;
    slider.style.setProperty('--volume', percent);
    slider.setAttribute('aria-valuetext', percent);
    if (slider.id === 'mac' && slider.valueAsNumber > 0) muteMac(false);
  }
  slider.addEventListener('input', update);
  update();
}

function renderPlayback() {
  playback.querySelector('use').setAttribute('href', playing ? '#pause' : '#play');
  playback.setAttribute('aria-label', playing ? 'Pause' : 'Play');
  announce((playing ? 'Playing' : 'Paused') + ' · Track ' + track + ' of 3');
}
playback.addEventListener('click', () => {
  playing = !playing;
  renderPlayback();
});
byId('previous').addEventListener('click', () => {
  track = track === 1 ? 3 : track - 1;
  renderPlayback();
});
byId('next').addEventListener('click', () => {
  track = track === 3 ? 1 : track + 1;
  renderPlayback();
});

function setAirPods(connected) {
  byId('use-pods').setAttribute('aria-pressed', String(connected));
  byId('use-speakers').setAttribute('aria-pressed', String(!connected));
  mixer.hidden = connected;
  standby.hidden = !connected;
  toast.classList.remove('shown');
  toast.textContent = connected ? 'AirPods connected. Controls paused.' : 'Speaker controls restored.';
}

byId('use-pods').addEventListener('click', () => setAirPods(true));
byId('use-speakers').addEventListener('click', () => setAirPods(false));
for (const link of document.querySelectorAll('a[href="#demo"]')) {
  link.addEventListener('click', () => {
    setAirPods(false);
    byId('mac').focus({preventScroll: true});
    announce('Drag a slider to try it');
  });
}

const share = byId('share');
let shareTimer;
share.addEventListener('click', async () => {
  const url = new URL('./', location.href).href;
  try {
    await navigator.clipboard.writeText(url);
    share.textContent = 'Link copied';
    clearTimeout(shareTimer);
    shareTimer = setTimeout(() => { share.textContent = 'Copy page link'; }, 2200);
  } catch {
    window.prompt('Copy the page link', url);
  }
});
