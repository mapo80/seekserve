// Local design checks only. The Flutter app doesn't depend on Playwright or axe.
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium, webkit } = require('playwright');
const source = pathToFileURL(path.resolve(__dirname, 'index.html')).href;
const mobile = { width: 390, height: 844 };
const landscape = { width: 844, height: 390 };

async function brightFrame(page) {
  // Solid white behind the gradients, without drawing the foreground.
  await page.addStyleTag({content: '#player {background: white !important} #scene, .icon svg, .jump svg, .film, .toolbar button, .poster-title span {visibility:hidden!important}'});
  const rail = (await page.screenshot()).toString('base64');
  await page.addStyleTag({content: '.rail {visibility:hidden!important}'});
  const image = (await page.screenshot()).toString('base64');
  return page.evaluate(async ([background,drawn]) => {
    const read = async src => {
      const input = new Image(); input.src='data:image/png;base64,'+src;
      await input.decode();
      const ctx = document.createElement('canvas').getContext('2d');
      ctx.canvas.width=input.width; ctx.canvas.height=input.height; ctx.drawImage(input,0,0);
      return (x,y) => ctx.getImageData(x,y,1,1).data;
    };
    const pixel = await read(background), railPixel = await read(drawn);
    const luminance = rgb => rgb.slice(0,3).reduce((sum,v,i)=>{
      const x=v/255; return sum + [.2126,.7152,.0722][i]*(x<=.04045?x/12.92:((x+.055)/1.055)**2.4);
    },0);
    const values = {};
    for (const [selector,threshold,fg] of [
      ['.film',4.5,[255,250,241]],['#lock svg',3,[255,255,255]],['#backward svg',4.5,[255,255,255]],
      ['#remaining',4.5,[211,219,220]],['.poster-title span',4.5,[255,176,119]]]) {
      const r = document.querySelector(selector).getBoundingClientRect();
      if (r.width === 0) continue;
      const y = r.top + r.height/2 + ({'.film':7,'#lock svg':10,'#remaining':-7,'.poster-title span':-6}[selector] || 0);
      const bg = pixel(r.left+r.width/2,y);
      const contrast = (luminance(fg)+.05)/(luminance(bg)+.05);
      values[selector]=[contrast, threshold];
    }
    const r=document.querySelector('.rail').getBoundingClientRect();
    for (const [label,x] of [['played', r.left+12],['unplayed',r.right-12]]) {
      const y=r.top + r.height/2;
      values[label]=[(luminance(railPixel(x,y))+.05)/(luminance(pixel(x,y))+.05),3];
    }
    return values;
  }, [image,rail]);
}

async function suite(engine) {
  const browser = await engine.launch({ headless: true });
  const errors = [];
  let passed = 0;
  try {
    console.log(engine.name(), browser.version());
    const page = await browser.newPage({ viewport: mobile, hasTouch: true, reducedMotion: 'reduce', offline: true });
    const check = async (label, action) => {
      try { await action(); passed++; console.log('PASS', label); }
      catch (error) { console.error('FAIL', label); throw error; }
    };
    page.on('pageerror', e => errors.push(e.message));
    page.on('request', request => { if (/^https?:/.test(request.url())) errors.push('External request'); });
    page.setDefaultTimeout(4000);
    const open = async (state, size = mobile) => {
      await page.setViewportSize(size);
      await page.goto(source + '?preview=1&state=' + state);
      await page.waitForSelector('#player[data-ready]');
    };
    const click = selector => page.locator(selector).click();
    const shown = selector => page.locator(selector).isVisible();
    const attr = (selector, name) => page.locator(selector).getAttribute(name);
    const pos = async () => Number(await attr('#timeline', 'aria-valuenow'));
    const commits = async () => page.evaluate(() => window.seekCount);
    const start = 42*60 + 16;
    await check('Poster switches to uncropped playback', async () => {
      await open('cover');
      assert.equal(await attr('html','lang'), 'en');
      assert.equal(await page.locator('.film').textContent(), 'Beyond the Tide');
      assert.equal(await page.locator('#scene').evaluate(el => getComputedStyle(el).objectFit), 'cover');
      await click('#play');
      assert.equal(await page.locator('#scene').evaluate(el => getComputedStyle(el).objectFit), 'contain');
      assert.equal(await attr('#play', 'aria-label'), 'Pause');
      await click('#play');
      assert.equal(await page.locator('#scene').evaluate(el => getComputedStyle(el).objectFit), 'contain');
    });
    await check('Paused frame can be inspected with all controls hidden', async () => {
      await open('paused');
      await click('#surface');
      assert.equal(await shown('#play'), false);
      await click('#surface');
      assert.equal(await shown('#play'), true);
      assert.equal(await pos(), start);
    });
    await check('Repeated skips are additive, bounded and do not unpause', async () => {
      await open('paused');
      await click('#forward'); await click('#forward'); await click('#backward');
      assert.equal(await pos(), start + 10);
      await page.locator('#timeline').press('Home'); await click('#backward');
      assert.equal(await pos(), 0);
      await page.locator('#timeline').press('End'); await click('#forward');
      assert.equal(await pos(), Number(await attr('#timeline', 'aria-valuemax')));
      assert.equal(await attr('#play', 'aria-label'), 'Play');
    });
    await check('Only the final scrub causes a seek, including precision mode', async () => {
      await open('paused');
      const box = await page.locator('#timeline').boundingBox();
      const x = box.x + box.width/2, y = box.y + box.height/2;
      await page.mouse.move(x, y); await page.mouse.down();
      await page.mouse.move(x+18, y, {steps: 6});
      await page.mouse.move(x+18, y-60, {steps: 6});
      const before = await pos();
      await page.mouse.move(x+58, y-60, {steps: 8});
      assert.equal(await commits(), 0);
      assert.equal(await pos() - before, 5);
      await page.mouse.up();
      assert.equal(await commits(), 1);
    });
    await check('Abort restores the original position without a seek', async () => {
      await open('paused');
      const box = await page.locator('#timeline').boundingBox();
      await page.mouse.move(box.x+80, box.y+16); await page.mouse.down();
      await page.mouse.move(box.x+180, box.y+16, {steps: 4});
      await page.keyboard.press('Escape'); await page.mouse.up();
      assert.equal(await pos(), start); assert.equal(await commits(), 0);
    });
    await check('A tap and an exact time are alternatives to dragging', async () => {
      await open('paused');
      const bar = page.locator('#timeline');
      const box = await bar.boundingBox();
      await bar.tap({ position: {x: box.width/2, y: box.height/2} });
      assert.equal(await commits(), 1);
      await click('#elapsed');
      await page.fill('#hours', '0'); await page.fill('#minutes', '15'); await page.fill('#seconds', '03');
      await click('#go'); assert.equal(await pos(), 903);
      assert.equal(await commits(), 2);
    });
    await check('A simulated stall preserves user pause and a new target', async () => {
      await open('buffering', landscape);
      assert.equal(await shown('#waiting'), true);
      await click('#play'); await click('#forward');
      assert.equal(await pos(), start+10);
      assert.equal(await attr('#play', 'aria-label'), 'Play');
      await click('#recover');
      assert.equal(await shown('#waiting'), false);
      assert.equal(await pos(), start+10);
      assert.equal(await attr('#play', 'aria-label'), 'Play');
    });
    await check('Track choice changes captions and restores keyboard focus', async () => {
      await open('paused');
      await page.locator('#tracks').press('Enter');
      await click('[data-sub="en"]'); await click('#done');
      assert.equal(await shown('#caption'), true);
      assert.equal(await page.locator('#caption').textContent(), 'You can see the lighthouse from here.');
      assert.equal(await page.evaluate(() => document.activeElement.id), 'tracks');
      await click('#tracks'); await click('[data-sub="off"]'); await click('#done');
      assert.equal(await shown('#caption'), false);
    });
    await check('Lock prevents accidental seeks and requires confirmation', async () => {
      await open('paused');
      await click('#lock'); await page.keyboard.press('ArrowRight');
      await click('#surface'); await click('#unlock');
      assert.equal(await shown('#play'), false);
      await click('#unlock');
      assert.equal(await shown('#play'), true); assert.equal(await pos(), start);
    });
    await check('Touch targets, local artwork and clipping in 5 viewport sizes', async () => {
      const sizes = [mobile, landscape, {width:320,height:568}, {width:568,height:320}, {width:1024,height:768}];
      for (const size of sizes) {
        await open('paused', size);
        const result = await page.evaluate(() => {
          const broken = [...document.querySelectorAll('#player button,#timeline')].filter(el => {
            if (!el.checkVisibility({visibilityProperty:true})) return false;
            const r = el.getBoundingClientRect();
            return r.width < 47.99 || r.height < 47.99 || r.left < -0.5 || r.top < -0.5 ||
                   r.right > innerWidth + 0.5 || r.bottom > innerHeight + 0.5;
          }).map(el => el.id);
          return [broken, document.getElementById('scene').naturalWidth > 0, document.documentElement.scrollWidth <= innerWidth];
        });
        assert.deepEqual(result, [[],true,true], JSON.stringify(size) + JSON.stringify(result));
      }
    });
    await check('Precision anchors to the thumb without a jump on lift', async () => {
      await open('paused');
      const box = await page.locator('#timeline').boundingBox();
      const x = box.x + box.width*start/6480 + 5, y = box.y + box.height/2;
      await page.mouse.move(x, y); await page.mouse.down();
      await page.mouse.move(x, y-44, {steps: 6});
      assert.equal(await pos(), start);
      await page.mouse.move(x-40, y-44, {steps: 8});
      await page.mouse.up();
      assert.equal(await pos(), start-5); assert.equal(await commits(), 1);
    });
    await check('Crossing either way anchors the next scale, as in Flutter', async () => {
      await open('paused');
      const box = await page.locator('#timeline').boundingBox();
      const x = Math.round(box.x + box.width*start/6480 + 5), y = Math.round(box.y + box.height/2);
      await page.mouse.move(x, y); await page.mouse.down();
      await page.mouse.move(x+8, y-44);
      assert.equal(await pos(), start);
      await page.mouse.move(x-32, y-44, {steps: 8});
      assert.equal(await pos(), start-5);
      await page.mouse.move(x-24, y);
      assert.equal(await pos(), start-5);
      await page.mouse.move(x-16, y);
      const expected = Math.round((start-5 + 8*6480/box.width)*1000)/1000;
      assert.equal(await pos(), expected);
      await page.mouse.up();
      assert.equal(await pos(), expected); assert.equal(await commits(), 1);
    });
    await check('Returning to the original millisecond cancels, one pixel away commits', async () => {
      await open('paused');
      const box = await page.locator('#timeline').boundingBox();
      const x=Math.round(box.x + box.width*start/6480), y=Math.round(box.y+box.height/2);
      for (const end of [0,1]) {
        await page.mouse.move(x,y); await page.mouse.down();
        await page.mouse.move(x+80,y); await page.mouse.move(x+end,y);
        await page.mouse.up(); assert.equal(await commits(), end);
      }
    });
    await check('Reversing from the end of the rail has no dead travel', async () => {
      await open('paused');
      const box = await page.locator('#timeline').boundingBox();
      const x=Math.round(box.x+box.width), y=Math.round(box.y+box.height/2);
      await page.mouse.move(x-70,y); await page.mouse.down();
      await page.mouse.move(x+12,y); assert.equal(await pos(),6480);
      await page.mouse.move(x+11,y);
      assert.ok(await pos()<6480);
      await page.mouse.up(); assert.equal(await commits(),1);
    });
    await check('A ten-second clip keeps its finer natural scale', async () => {
      // Supply the same initial time and duration as the short Flutter fixture.
      await page.addInitScript(() => {
        if (location.hash !== '#short') return;
        document.addEventListener('readystatechange', () => {
          if (document.readyState !== 'interactive') return;
          const rail=document.getElementById('timeline');
          rail.setAttribute('aria-valuemax','10');
          rail.setAttribute('aria-valuenow','5');
        });
      });
      await page.goto(source + '?preview=1&state=paused&fixture=clip#short');
      assert.equal(await pos(), 5);
      const box = await page.locator('#timeline').boundingBox();
      const x=Math.round(box.x + box.width/2), y=Math.round(box.y+box.height/2);
      await page.mouse.move(x, y); await page.mouse.down();
      await page.mouse.move(x, y-60); await page.mouse.move(x+8,y-60);
      await page.mouse.up();
      assert.equal(await pos(), Math.round((5+80/box.width)*1000)/1000);
      assert.equal(await commits(), 1);
    });
    await check('Late initial size notification does not discard an active drag', async () => {
      // Reproduce a callback delivered after pointerdown, with unchanged size.
      await page.addInitScript(() => {
        if (location.hash !== '#late') return;
        const Original = window.ResizeObserver;
        window.ResizeObserver = class extends Original {
          constructor(callback) {
            super((...args) => { window.releaseResize = () => callback(...args); });
          }
        };
      });
      await page.goto(source + '?preview=1&state=paused&timing=late#late');
      await page.waitForFunction(() => !!window.releaseResize);
      const box = await page.locator('#timeline').boundingBox();
      await page.mouse.move(box.x + 70,box.y + 24); await page.mouse.down();
      await page.mouse.move(box.x + 150,box.y + 24);
      await page.evaluate(() => window.releaseResize());
      await page.mouse.move(box.x + 180,box.y + 24);
      await page.mouse.up();
      assert.equal(await commits(), 1);
    });
    await check('A cancelled pointer or a rotation cannot commit a seek', async () => {
      await open('paused');
      const box = await page.locator('#timeline').boundingBox();
      await page.mouse.move(box.x+80, box.y+16); await page.mouse.down();
      await page.mouse.move(box.x+180, box.y+16);
      await page.dispatchEvent('#timeline', 'pointercancel', {pointerId:0});
      await page.mouse.up(); assert.equal(await commits(), 0);
      await page.mouse.move(box.x+80, box.y+16); await page.mouse.down();
      await page.setViewportSize(landscape);
      await page.waitForSelector('#precision', {state:'hidden'});
      await page.mouse.up();
      assert.equal(await pos(), start); assert.equal(await commits(), 0);
    });
    await check('Touch double-tap works from a clean frame on either side', async () => {
      await open('paused', landscape);
      await page.touchscreen.tap(420, 100);
      assert.equal(await shown('#play'), false);
      for (const x of [690,690]) await page.touchscreen.tap(x, 100);
      assert.equal(await pos(), start+10); assert.equal(await shown('#play'), false);
      for (const x of [170,170]) await page.touchscreen.tap(x, 100);
      assert.equal(await pos(), start); assert.equal(await commits(), 2);
    });
    await check('Time dialog rejects overflow and invalid values, cancel is inert', async () => {
      await open('paused');
      await click('#elapsed'); await page.fill('#seconds', '61'); await click('#go');
      assert.equal(await shown('#seek-error'), true);
      await page.fill('#seconds','12'); await page.fill('#hours','02'); await click('#go');
      assert.equal(await shown('#seek-error'), true);
      await click('#close-seek');
      assert.equal(await pos(), start); assert.equal(await commits(), 0);
    });
    await check('No touching controls overlap or escape the smallest screens', async () => {
      for (const size of [{width:320,height:568}, {width:568,height:320}, landscape, mobile]) {
        for (const state of ['cover','buffering','precision','tracks']) {
          await open(state,size);
          const overlaps = await page.evaluate(() => {
            const scope = document.querySelector('dialog[open]') || document.querySelector('#player');
            const hits = [...scope.querySelectorAll('button:not(#surface), #timeline')]
              .filter(el => el.checkVisibility({visibilityProperty:true}));
            const failed = [];
            for (const [i,el] of hits.entries()) {
              const r=el.getBoundingClientRect();
              if (r.width < 47.99 || r.height < 47.99 || r.left < -0.5 || r.top < -0.5 ||
                  r.right > innerWidth + 0.5 || r.bottom > innerHeight + 0.5) failed.push([el.id || el.innerText, 'bounds']);
              for (const b of hits.slice(i+1)) {
                const s=b.getBoundingClientRect();
                if (Math.min(r.right,s.right)>Math.max(r.left,s.left)+.5 &&
                    Math.min(r.bottom,s.bottom)>Math.max(r.top,s.top)+.5) failed.push([el.id || el.innerText,b.id || b.innerText]);
              }
            }
            return failed;
          });
          assert.deepEqual(overlaps, [], state + ' ' + JSON.stringify(size) + JSON.stringify(overlaps));
        }
      }
    });
    await check('Time controls enlarge to 200% without leaving the viewport', async () => {
      for (const size of [{width:320,height:480}, {width:320,height:568}, {width:568,height:320}, mobile, landscape]) {
        await open('buffering',size);
        const metrics = await page.evaluate(() => {
          const time = document.getElementById('elapsed');
          const initial = parseFloat(getComputedStyle(time).fontSize);
          document.documentElement.style.fontSize = '32px';
          const controls = [...document.querySelectorAll('#timeline, #waiting, #play, .toolbar button')];
          const bounds = controls.map(el => el.getBoundingClientRect());
          const fits = bounds.every(r => r.left >= 0 && r.right <= innerWidth && r.top >= 0 && r.bottom <= innerHeight)
            && controls.filter(el => el.closest('.toolbar')).every(el => el.scrollWidth <= el.clientWidth + 1);
          const overlap = bounds.some((r,i) => bounds.slice(i+1).some(s =>
            Math.min(r.right,s.right)>Math.max(r.left,s.left)+.5 && Math.min(r.bottom,s.bottom)>Math.max(r.top,s.top)+.5));
          return [parseFloat(getComputedStyle(time).fontSize)/initial, fits, overlap];
        });
        assert.deepEqual(metrics, [2,true,false], JSON.stringify(size)+JSON.stringify(metrics));
      }
    });
    await check('White frame contrast at the title, lock, time, jump and timeline', async () => {
      for (const size of [{width:320,height:568}, mobile, {width:568,height:320}, landscape, {width:1280,height:720}]) {
        const portrait = size.height > size.width;
        await open(portrait ? 'cover' : 'paused',size);
        const ratios = await brightFrame(page);
        assert.equal(Object.keys(ratios).length,6);
        for (const [id,[ratio,minimum]] of Object.entries(ratios)) {
          assert.ok(ratio>=minimum,id+' '+JSON.stringify(size)+' '+ratio+' < '+minimum);
        }
        console.log('  Contrast',size.width,Object.entries(ratios).map(([id,[ratio]]) => id+' '+ratio.toFixed(2)).join(', '));
      }
    });
    await check('No serious or critical axe violations in 6 states', async () => {
      for (const state of ['cover','paused','tracks','precision','buffering','locked']) {
        await open(state);
        await page.addScriptTag({path: require.resolve('axe-core/axe.min.js')});
        const findings = await page.evaluate(async () => (await axe.run(document)).violations
          .filter(v => ['serious','critical'].includes(v.impact))
          .map(v => [v.id,v.nodes.map(n => n.target.join(' '))]));
        assert.deepEqual(findings, [], state + ' ' + JSON.stringify(findings));
      }
    });
    await check('The paused player has no periodic clock and playback advances once a second', async () => {
      await page.clock.install();
      await page.addInitScript(() => {
        if (location.hash !== '#clock') return;
        const timer = window.setInterval;
        window.wakeups = 0;
        window.setInterval = (fn, delay, ...args) =>
          timer(() => { window.wakeups++; fn(...args); }, delay);
      });
      await page.goto(source+'?preview=1&state=paused&timing=idle#clock');
      await page.clock.runFor(1500);
      assert.equal(await page.evaluate(() => window.wakeups), 0);
      await page.locator('#play').evaluate(el => el.click());
      await page.clock.runFor(2100);
      assert.equal(await pos(), start+2);
      await page.locator('#play').evaluate(el => el.click());
      await page.clock.runFor(2100);
      assert.equal(await pos(), start+2);
    });
    await check('No script errors or external requests', () => assert.deepEqual(errors, []));
    console.log(passed + ' checks passed');
  } finally { await browser.close(); }
}

(async () => { for (const engine of [chromium, webkit]) await suite(engine); })().catch(error => {
  console.error(error.message); process.exitCode = 1;
});
