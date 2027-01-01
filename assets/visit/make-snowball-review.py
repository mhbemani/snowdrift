#!/usr/bin/env python3
"""Build a self-contained, offline comparison from two --snowball-study exports."""
import argparse
import json
import re
from html import escape
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('before', type=Path)
parser.add_argument('after', type=Path)
parser.add_argument('output', type=Path)
parser.add_argument('--take', default='01')
parser.add_argument('--name', default='Fresh powder')
parser.add_argument('--description', default='A powdery impact. A little suspense. A slow, melting escape.')
parser.add_argument('--caption', default='Soft snow · flying crumbs · melting beads · a weighted sliding lip')
parser.add_argument('--before-name', default='Original')
parser.add_argument('--before-caption', default='Outlined splat · one stretching sprite · broad wet smear')
args = parser.parse_args()
root = Path(__file__).resolve().parents[2]
tokens = re.search(r'```css\n(.*?)\n```', (root / 'design.md').read_text(), re.S).group(1)
data = json.dumps([json.loads(args.before.read_text()), json.loads(args.after.read_text())], separators=(',', ':'))
template = '''<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Snowdrift · Snow on glass</title>
<style>
TOKENS
* { box-sizing: border-box; }
body { margin: var(--spacing-xl); background: var(--color-background); color: var(--color-foreground); font: var(--font-weight) var(--font-size-body)/var(--line-height) var(--font-family-body); }
main { margin: auto; }
.eyebrow, figcaption, .note, output, label { font-size: var(--font-size-small); color: var(--color-muted); }
.eyebrow { color: var(--color-primary); font-weight: var(--font-weight-bold); }
h1 { font-size: var(--font-size-h2); line-height: var(--line-height); font-weight: var(--font-weight-heading); margin: var(--spacing-xs) 0; }
p { margin: var(--spacing-xs) 0 var(--spacing-lg); }
.top, .controls, .chapters, .label { display: flex; flex-wrap: wrap; align-items: center; gap: var(--spacing-sm); }
.top { justify-content: space-between; margin-bottom: var(--spacing-lg); }
.compare { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, calc(var(--spacing-section) * 4)), 1fr)); gap: var(--spacing-lg); }
figure { margin: 0; overflow: hidden; border: var(--border-default) solid var(--color-border); border-radius: var(--radius-lg); }
.label { padding: var(--spacing-sm) var(--spacing-md); border-bottom: var(--border-default) solid var(--color-border); justify-content: space-between; }
.label strong { font-weight: var(--font-weight-heading); }
.label .note { margin: 0; }
canvas { display: block; width: 100%; height: auto; aspect-ratio: 8/5; }
figcaption { padding: var(--spacing-sm) var(--spacing-md); }
button, select { font: inherit; font-size: var(--font-size-small); color: var(--color-foreground); background: var(--color-background); border: var(--border-default) solid var(--color-border); border-radius: var(--radius-md); padding: var(--spacing-xs) var(--spacing-md); cursor: pointer; transition: background var(--duration-fast) var(--easing-standard); }
button:hover, select:hover { background: color-mix(in srgb, var(--color-foreground) calc(var(--opacity-hover) * 100%), var(--color-background)); }
button:active { background: color-mix(in srgb, var(--color-foreground) calc(var(--opacity-pressed) * 100%), var(--color-background)); }
button:focus-visible, select:focus-visible, input:focus-visible { outline: var(--border-strong) solid color-mix(in srgb, var(--color-primary) calc(var(--opacity-focus) * 100%), transparent); outline-offset: var(--spacing-xxs); }
button:disabled, select:disabled { opacity: var(--opacity-disabled); cursor: default; }
button.primary { background: var(--color-primary); color: var(--color-background); border-color: var(--color-primary); font-weight: var(--font-weight-bold); }
button.primary:hover { opacity: calc(1 - var(--opacity-hover)); }
button[aria-pressed=true] { border-color: var(--color-primary); color: var(--color-primary); }
.controls { margin-top: var(--spacing-lg); }
input[type=range] { flex: 1; min-width: var(--spacing-section); accent-color: var(--color-primary); cursor: pointer; }
output { font-variant-numeric: tabular-nums; }
.chapters { margin-top: var(--spacing-md); }
.note { margin-top: var(--spacing-lg); }
@media (prefers-reduced-motion: reduce) { button, select { transition: none; } }
</style>
<main>
  <div class="eyebrow">SNOWDRIFT / MOTION STUDY STUDY_TAKE</div>
  <div class="top"><div><h1>Snow on glass.</h1><p>STUDY_DESCRIPTION</p></div>
    <div class="controls"><button id="zoom" aria-pressed="false">Inspect splash</button>
    <button id="backdrop" aria-pressed="false">Try a light desktop</button></div></div>
  <div class="compare">
    <figure><div class="label"><strong>BEFORE_NAME</strong><span class="note">Before</span></div>
      <canvas id="before" width="960" height="600" aria-label="Original snowball animation"></canvas>
      <figcaption>BEFORE_CAPTION</figcaption></figure>
    <figure><div class="label"><strong>STUDY_NAME</strong><span class="note">Take STUDY_TAKE / Experiment</span></div>
      <canvas id="after" width="960" height="600" aria-label="Redesigned snowball animation"></canvas>
      <figcaption>STUDY_CAPTION</figcaption></figure>
  </div>
  <div class="controls">
    <button class="primary" id="play">Pause</button><button id="replay">Replay throw</button>
    <label for="speed">Speed</label><select id="speed"><option value="1">1×</option><option value="0.5">½×</option><option value="0.25">¼×</option></select>
    <input type="range" id="timeline" min="0" max="13" step="0.0166667" value="0" aria-label="Animation time">
    <output id="time" for="timeline">0.00 / 13 s</output>
  </div>
  <div class="chapters" aria-label="Jump to a moment">
    <button data-time="1.3">The throw</button><button data-time="2.12">Impact</button>
    <button data-time="3.9">Clinging & melting</button><button data-time="7.8">The slide</button>
    <button data-time="5.0">Start of slide</button>
    <button data-time="10.8">Clear glass</button>
  </div>
  <p class="note">Drag the timeline or pause on any frame. Both sides use sprites exported from Snowdrift’s native model. The background is a sample desktop. This review runs offline and changes no settings.</p>
</main>
<script id="captures" type="application/json">CAPTURES</script>
<script>
const captures = JSON.parse(document.getElementById('captures').textContent);
const canvases = [document.getElementById('before'), document.getElementById('after')];
const images = captures.map(c => { const img = new Image(); img.src = 'data:image/png;base64,' + c.atlas; return img; });
const timeline = document.getElementById('timeline'), play = document.getElementById('play');
const params = new URLSearchParams(location.search);
let t = Math.min(13, Math.max(0, Number(params.get('time')) || 0)), playing = !params.has('paused') && !matchMedia('(prefers-reduced-motion: reduce)').matches, last = null, light = false, zoom = false;
const token = name => getComputedStyle(document.documentElement).getPropertyValue(name).trim();
function rounded(ctx,x,y,w,h,r,fill) { ctx.fillStyle = fill; ctx.beginPath(); ctx.roundRect(x,y,w,h,r); ctx.fill(); }
function draw() {
  captures.forEach((capture, index) => {
    const ctx = canvases[index].getContext('2d'), white = '#ffffff', dark = '#272727';
    ctx.globalAlpha = 1; ctx.fillStyle = light ? white : dark; ctx.fillRect(0,0,960,600);
    ctx.save();
    if (zoom) { ctx.scale(960/420,960/420); ctx.translate(-300,-48); }
    // A quiet desktop makes opacity and the glass trail visible on both backgrounds.
    ctx.save(); ctx.globalAlpha = light ? 0.04 : 0.04;
    rounded(ctx,140,90,680,390,16,light ? dark : white); ctx.restore();
    ctx.save(); ctx.globalAlpha = light ? 0.08 : 0.08;
    rounded(ctx,164,114,56,8,4,light ? dark : white);
    for (let i=0;i<7;i++) rounded(ctx,180,164+i*34, i%3===0 ? 420 : 560,6,3,light ? dark : white);
    rounded(ctx,300,578,360,30,12,light ? dark : white); ctx.restore();
    const frame = capture.frames[Math.min(capture.frames.length-1,Math.round(t*capture.fps))];
    for (const [art,x,y,w,h,angle,alpha] of frame) {
      if (alpha<=0 || !images[index].complete || !images[index].naturalWidth) continue;
      const rect = capture.rects[art];
      ctx.save(); ctx.globalAlpha = alpha; ctx.translate(x,y); ctx.rotate(angle); ctx.scale(w<0 ? -1:1,1);
      ctx.drawImage(images[index],...rect,-Math.abs(w)/2,-h/2,Math.abs(w),h); ctx.restore();
    }
    ctx.restore();
  });
  timeline.value = t; document.getElementById('time').textContent = t.toFixed(2) + ' / 13 s';
  play.textContent = playing ? 'Pause' : 'Play';
}
function tick(now) {
  if (playing && last!==null) {
    t = (t + Math.min(0.1,(now-last)/1000) * Number(document.getElementById('speed').value)) % 13;
    draw();
  }
  last = now; requestAnimationFrame(tick);
}
play.onclick = () => { playing = !playing; draw(); };
document.getElementById('replay').onclick = () => { t=0; playing=true; };
timeline.oninput = () => { t=Number(timeline.value); playing=false; draw(); };
document.querySelectorAll('[data-time]').forEach(button => button.onclick = () => { t=Number(button.dataset.time); playing=false; draw(); });
document.getElementById('backdrop').onclick = event => { light=!light; event.currentTarget.setAttribute('aria-pressed', String(light)); event.currentTarget.textContent=light ? 'Try a dark desktop' : 'Try a light desktop'; draw(); };
document.getElementById('zoom').onclick = event => { zoom=!zoom; if(zoom && t<2){t=2.12;playing=false;} event.currentTarget.setAttribute('aria-pressed',String(zoom));event.currentTarget.textContent=zoom ? 'Show full desktop' : 'Inspect splash';draw(); };
document.addEventListener('visibilitychange', () => { last=null; });
Promise.all(images.map(img => img.decode())).then(() => { draw(); requestAnimationFrame(tick); }).catch(() => { document.getElementById('time').textContent='Could not load the embedded artwork.'; });
</script></html>
'''
args.output.parent.mkdir(parents=True, exist_ok=True)
args.output.write_text(template.replace('TOKENS', tokens).replace('CAPTURES', data)
    .replace('STUDY_TAKE', escape(args.take)).replace('STUDY_NAME', escape(args.name))
    .replace('STUDY_DESCRIPTION', escape(args.description)).replace('STUDY_CAPTION', escape(args.caption))
    .replace('BEFORE_NAME', escape(args.before_name)).replace('BEFORE_CAPTION', escape(args.before_caption)))
print(f'{args.output}: {args.output.stat().st_size:,} bytes; self-contained, no network requests')
