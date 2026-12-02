// Local, periodic signal field for the desktop connection study.
(() => {
  "use strict";
  const period = 2.5;
  const tau = 2 * Math.PI;
  const backdrop = "#0b0023";
  const pitchInAtlas = 22;
  const spriteWidth = 22, spriteHeight = 96, hues = 25, lengths = 18;
  const tones = [
    [255, 226, 255], [239, 199, 255], [191, 151, 240], [148, 117, 210],
    [136, 102, 195], [127, 88, 181], [143, 81, 161], [179, 96, 151],
    [215, 124, 140], [249, 148, 115], [255, 177, 109]
  ];
  const sprites = document.createElement("canvas");
  sprites.width = spriteWidth * hues;
  sprites.height = spriteHeight * lengths;
  const textures = [];
  const brush = sprites.getContext("2d");
  const clamp = x => Math.min(1, Math.max(0, x));
  function ramp(x) {
    const t = clamp(x);
    return t * t * (3 - 2 * t);
  }
  function hash(i) {
    let n = Math.imul(i ^ 0x9e3779b9, 0x85ebca6b);
    n = Math.imul(n ^ (n >>> 13), 0xc2b2ae35);
    return ((n ^ (n >>> 16)) >>> 0) / 4294967296;
  }

  // A softly lit head and a dimmer wake. The atlas keeps both ends rounded as
  // strokes lengthen; scaling a single circle vertically would make needles.
  for (let k = 0; k < lengths; k++) {
    const tail = 3.05 * k / (lengths - 1);
    const diameter = .55 * pitchInAtlas;
    const strokeHeight = diameter + tail * pitchInAtlas;
    const top = k * spriteHeight;
    textures.push(Math.ceil(strokeHeight + 2));
    for (let h = 0; h < hues; h++) {
      const stop = h / (hues - 1) * (tones.length - 1);
      const i = Math.floor(stop), u = stop - i;
      const rgb = tones[i].map((value, c) => Math.round(value + u * (tones[Math.min(i+1, tones.length-1)][c] - value)));
      const ink = alpha => 'rgba(' + rgb.join(",") + ',' + alpha + ')';
      const gradient = brush.createLinearGradient(0, top + 1, 0, top + 1 + strokeHeight);
      const trailing = ramp(tail / 1.5);
      gradient.addColorStop(0, ink(.90 - .68 * trailing));
      gradient.addColorStop(.55, ink(.96 - .27 * trailing));
      gradient.addColorStop(.90, ink(1));
      gradient.addColorStop(1, ink(.98));
      brush.fillStyle = gradient;
      brush.beginPath();
      brush.roundRect(h*spriteWidth + (spriteWidth-diameter)/2, top+1, diameter, strokeHeight, diameter/2);
      brush.fill();
    }
  }

  // Periodic speed samples, from the reference's slow onset, late peak and
  // short recovery. Integrating the smooth curve avoids stepping between speeds.
  const speeds = [.29, .48, .65, .86, 1.20, 1.56, 1.82, 1.92, 1.26, .16, .29];
  const distances = [0];
  for (let i = 1; i < speeds.length; i++) {
    distances.push(distances[i-1] + (speeds[i-1] + speeds[i]) / 2);
  }
  function motionAt(phase) {
    const segments = speeds.length - 1;
    const t = phase * segments, i = Math.min(segments - 1, Math.floor(t));
    const u = t - i, delta = speeds[i+1] - speeds[i];
    return {
      speed: speeds[i] + delta * ramp(u),
      distance: (distances[i] + speeds[i]*u + delta*u**3*(1-u/2)) / distances[segments]
    };
  }

  let layout;
  function makeLayout(width, height) {
    const fieldWidth = .8 * width, fieldHeight = .8 * height;
    const pitch = Math.max(1, Math.min(fieldWidth, fieldHeight) / 44, Math.max(fieldWidth, fieldHeight) / 108);
    const columns = Math.max(1, Math.round(fieldWidth / pitch)), rows = Math.max(1, Math.round(fieldHeight / pitch));
    const lanes = [];
    const seed = n => [hash(n), hash(n + 52777), hash(n + 19397)];
    for (let col = 0; col < columns; col++) {
      const x = (col + .5) / columns;
      // At this pitch, 4–6 rows carry a dot roughly a tenth of the field per cycle.
      const steps = 4 + Math.floor(3 * hash(col + 293));
      const left = Math.exp(-.5 * ((x - .025) / .071) ** 2);
      const right = Math.exp(-.5 * ((x - .979) / .073) ** 2);
      const marks = [];
      // Start above the clip so new marks keep entering at its upper edge.
      for (let row = -steps - 5; row < rows + 4; row++) {
        const key = (col + 1) * 827 + row;
        marks.push({row, a: seed(key), b: seed(key + steps)});
      }
      lanes.push({x, steps, left, right, marks, edge: .034 * Math.cos(tau * (1.18*x + .13))});
    }
    return {width, height, pitch, lanes, fieldWidth, fieldHeight};
  }

  function haze(ctx, x, y, rx, ry, rgb, alpha) {
    ctx.save();
    ctx.translate(x, y);
    ctx.scale(rx, ry);
    const g = ctx.createRadialGradient(0, 0, 0, 0, 0, 1);
    g.addColorStop(0, "rgba(" + rgb + "," + alpha + ")");
    g.addColorStop(1, "rgba(" + rgb + ",0)");
    ctx.fillStyle = g;
    ctx.fillRect(-1, -1, 2, 2);
    ctx.restore();
  }

  function render(canvas, seconds) {
    const width = canvas.width, height = canvas.height;
    if (!width || !height) return;
    if (!layout || layout.width !== width || layout.height !== height) layout = makeLayout(width, height);
    const {pitch, lanes, fieldWidth, fieldHeight} = layout;
    const ctx = canvas.getContext("2d");
    const p = ((seconds % period + period) % period) / period;
    const angle = tau * p;
    const {distance: advect, speed} = motionAt(p);
    const body = (.5 + .5*Math.cos(angle - tau*.47)) ** .83;
    const firstSpark = (.5 + .5*Math.cos(angle - tau*.12)) ** 20;
    const afterglow = (.5 + .5*Math.cos(angle - tau*.84)) ** 3;
    const leftPulse = (.5 + .5*Math.cos(angle - tau*.20)) ** 1.19;
    const rightPulse = (.5 + .5*Math.cos(angle - tau*.37)) ** .86;
    const sink = -.047 * Math.sin(angle + .22);
    const drift = ramp((p - .71)/.25);
    const scale = pitch / pitchInAtlas;
    ctx.save();
    ctx.fillStyle = backdrop;
    ctx.fillRect(0, 0, width, height);
    ctx.translate((width - fieldWidth)/2, (height - fieldHeight)/2);
    ctx.beginPath(); ctx.rect(0, 0, fieldWidth, fieldHeight); ctx.clip();
    haze(ctx, fieldWidth*.42, fieldHeight*(.34+sink), fieldWidth*.9, fieldHeight*.7,
         "54,23,89", .09 + .23*body);
    haze(ctx, fieldWidth*.03, fieldHeight*(.30+sink), fieldWidth*.18, fieldHeight*.43,
         "103,61,132", .16*leftPulse);
    haze(ctx, fieldWidth*.99, fieldHeight*(.57+sink), fieldWidth*.17, fieldHeight*.47,
         "126,52,75", .20*rightPulse);

    for (const lane of lanes) {
      const x = lane.x * fieldWidth;
      const shift = lane.steps * advect;
      for (const mark of lane.marks) {
        // At the seam the outgoing mark has the exact grain and vertical offset
        // of the next mark in its column. No dot ever needs to reverse or jump.
        const a = mark.a, b = mark.b;
        const grain = a[0] + drift*(b[0]-a[0]);
        const scatter = a[1] + drift*(b[1]-a[1]);
        const tailSeed = a[2] + drift*(b[2]-a[2]);
        const head = (mark.row + .5 + shift + (scatter-.5)*.49) * pitch;
        const y = head / fieldHeight;
        if (y < -.02 || y > 1.05) continue;
        const v = y - sink;
        const cool = lane.left * ramp((v+.015)/.18) * (1-ramp((v-.435)/.21));
        const warm = lane.right * ramp((v-.14)/.36) * (1-ramp((v-.66)/.36));
        const sheet = (1-ramp((v - .49 - lane.edge)/.33))*(.91 + .09*ramp(v/.16));
        const light = .18*firstSpark*sheet + body*(.70*sheet + .06) + afterglow*(.12+.26*y)
          + 1.85*cool*leftPulse + .97*warm*rightPulse;
        const gate = ramp((light - .54*scatter + .035)/.44);
        const hot = cool*leftPulse;
        const alpha = clamp(.025 + .019*grain + gate*(.31 + .69*grain)*(1+.45*hot)*Math.min(1, light*1.52));
        if (alpha < .029) continue;
        const hue = Math.round((hues-1)*clamp(.36+.34*lane.x
          - .51*cool*(.25+.85*leftPulse) + .36*warm*(.44+.65*rightPulse)));
        const tail = Math.min(3.05, speed*(.14 + 1.54*tailSeed**2.65)*lane.steps/9);
        const k = Math.round(tail / 3.05 * (lengths-1));
        const factor = scale*(.92 + .12*grain + .025*speed + .075*hot);
        const spriteH = textures[k], w = spriteWidth*factor;
        ctx.globalAlpha = alpha;
        ctx.drawImage(sprites, hue*spriteWidth, k*spriteHeight, spriteWidth, spriteH,
          x-w/2, head - (spriteH-1-.55*pitchInAtlas/2)*factor, w, spriteH*factor);
      }
    }
    ctx.restore();
  }
  window.dotWaiting = Object.freeze({render, period, posterTime: .85});
})();
