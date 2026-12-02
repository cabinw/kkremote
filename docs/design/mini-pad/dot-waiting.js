// Local, periodic signal field for the desktop connection study.
(() => {
  "use strict";
  const period = 4.2;
  const inkStart = .50, inkEnd = 1.60;
  const flowStart = 1.85, flowEnd = 4.05;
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

  // Paint is attached to a particular dot. Its deposit time and color are sampled
  // once at the resting position, so the pigment travels with the dot after release.
  function makeDrop(col, row, x, y) {
    const key = (col + 1) * 827 + row;
    const grain = hash(key);
    const dx = x - .07, dy = (y - .31) * .58;
    const angle = Math.atan2(dy, dx);
    const fingers = 1 + .15*Math.sin(4*angle+.6) + .10*Math.cos(7*angle-.8);
    const reach = Math.hypot(dx, dy) / fingers + .034*Math.sin(13*x+9*y) + .027*grain;
    const entry = clamp(reach / 1.18) * .83;
    const coolX = (x - .045 - .012*Math.sin(17*y)) / .053;
    const warmX = (x - .986 + .009*Math.cos(20*y)) / .038;
    const cool = ramp((y-.025)/.11) * Math.exp(-.5 * (coolX**2 + ((y-.30)/.17)**2));
    const warm = Math.exp(-.5 * (warmX**2 + ((y-.59)/.105)**2));

    // The splash stains a few individual beads. Gaps inside each cluster
    // keep the darker lattice visible even where the ink is most intense.
    const coverage = .77*cool + .19*warm;
    const pickup = ramp((coverage - hash(key + 24709)) / .15 + .35) * ramp(coverage / .14);
    const hue = Math.round((hues-1)*clamp(.35 + .32*x - .65*Math.sqrt(cool) + .62*Math.sqrt(warm)));
    const tone = hue / (hues-1) * (tones.length-1);
    const i = Math.floor(tone), f = tone-i;
    const pigment = tones[i].map((v,c) => v+f*(tones[Math.min(i+1,tones.length-1)][c]-v));
    const strength = .02 + .055*grain + .08*cool + .08*warm + pickup*(.58+.27*grain);
    // Fainter deposits catch the light in passing as the ink moves downstream.
    const upperField = 1 - ramp((y - .43 - .10*x) / .30);
    const glint = upperField * (.18+.64*grain) * ramp((hash(key+37013)-.16)/.68);
    return {row, entry, hue, pigment, strength, glint, tailSeed: hash(key+19397)};
  }

  let layout;
  function makeLayout(width, height) {
    const fieldWidth = .8 * width, fieldHeight = .8 * height;
    const pitch = Math.max(1, Math.min(fieldWidth, fieldHeight) / 44, Math.max(fieldWidth, fieldHeight) / 108);
    const columns = Math.max(1, Math.round(fieldWidth / pitch)), rows = Math.max(1, Math.round(fieldHeight / pitch));
    const lanes = [];
    for (let col=0; col<columns; col++) {
      const x = (col+.5)/columns;
      const steps = 4+Math.floor(3*hash(col+293));
      const drops = [];
      // The extra rows enter from the top and leave at the bottom during flow.
      for (let row=-steps-1; row<rows+4; row++) {
        drops.push(makeDrop(col, row, x, (row+.5)/rows));
      }
      // A little variation across columns keeps the unlit field quiet. Sampling
      // it by column also keeps the opening and closing frames identical.
      const relief = .20 + .68*hash(col+509) + .12*(1+Math.cos(tau*3*x));
      const dry = [11+13*relief, 12*relief, 35+13*relief].map(Math.round);
      lanes.push({x: x*fieldWidth, steps, drops, dry});
    }
    return {width, height, fieldWidth, fieldHeight, pitch, rowPitch: fieldHeight/rows, lanes};
  }

  function render(canvas, seconds) {
    const width = canvas.width, height = canvas.height;
    if (!width || !height) return;
    if (!layout || layout.width !== width || layout.height !== height) layout = makeLayout(width, height);
    const {fieldWidth, fieldHeight, pitch, rowPitch, lanes} = layout;
    const time = ((seconds % period) + period) % period;
    const wash = clamp((time-inkStart)/(inkEnd-inkStart));
    const flow = clamp((time-flowStart)/(flowEnd-flowStart));
    // Distance and velocity both start at zero. Integer row travel brings the
    // fully dry lattice back to exactly its opening positions at the loop seam.
    const distance = flow - Math.sin(tau*flow)/tau;
    const speed = 1 - Math.cos(tau*flow);
    const wake = Math.max(0, speed-.45);
    const retainedInk = 1-ramp((flow-.66)/.34);
    const radius = .275*pitch, scale = pitch/pitchInAtlas;
    const ctx = canvas.getContext("2d");
    ctx.save();
    ctx.fillStyle = backdrop;
    ctx.fillRect(0, 0, width, height);
    ctx.translate((width-fieldWidth)/2, (height-fieldHeight)/2);
    ctx.beginPath(); ctx.rect(0, 0, fieldWidth, fieldHeight); ctx.clip();

    for (const {x, steps, drops, dry} of lanes) {
      const wave = 1 - ramp(Math.abs(x/fieldWidth - distance) / .56);
      const reflection = wave * speed * .5;
      for (const drop of drops) {
        const head = (drop.row + .5 + steps*distance)*rowPitch;
        if (head < -radius || head > fieldHeight+4*pitch) continue;
        const ink = ramp((wash-drop.entry)/.17)*retainedInk;
        const light = clamp(drop.strength + drop.glint*reflection);
        const opacity = ink * light;
        const tail = wake * ink * (.04 + 1.65*drop.tailSeed**2) * steps/6;
        const k = Math.min(lengths-1, Math.round(tail*(lengths-1)/3.05));
        const trailOpacity = .76 * opacity * ramp((opacity-.06)/.15);
        if (k > 0 && trailOpacity > 0) {
          const h = textures[k];
          ctx.globalAlpha = trailOpacity;
          ctx.drawImage(sprites, drop.hue*spriteWidth, k*spriteHeight, spriteWidth, h,
            x-spriteWidth*scale/2, head-(h-1)*scale+radius, spriteWidth*scale, h*scale);
          ctx.globalAlpha = 1;
        }
        // All three stages use this same circle. Until gravity starts, the paint
        // front can only change its RGB; it cannot change its size or position.
        const p = drop.pigment;
        const r = Math.round(dry[0] + (p[0]-dry[0])*opacity);
        const g = Math.round(dry[1] + (p[1]-dry[1])*opacity);
        const b = Math.round(dry[2] + (p[2]-dry[2])*opacity);
        ctx.fillStyle = "rgb("+r+","+g+","+b+")";
        ctx.beginPath(); ctx.arc(x, head, radius, 0, tau); ctx.fill();
      }
    }
    ctx.restore();
  }
  window.dotWaiting = Object.freeze({render, period, posterTime: inkEnd});
})();
