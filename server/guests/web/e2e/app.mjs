// The guests' half of the app's own test (app/integration_test/
// real_guest_test.dart says how to run both). Two people open the link that
// the real app made, in headless Chrome with a made-up camera.
//
//   node e2e/app.mjs <file the app writes the link to> [folder for pictures]
//
// WREN_SHOW_SCREEN: the app shows a screen too, and it has to play here. Ann
// then shows hers, for the app to check.
// WREN_PAGE: where the page comes from in place of the link's own server, for
// a page that is not in the local server yet (`npx vite preview --port 5199`,
// then WREN_PAGE=http://localhost:5199).
// WREN_WINDOW=x,y: real Chrome windows at that place, to try a screen that
// redraws 120 times a second. Ann then says what arrives and how smooth it
// is, for WREN_WATCH seconds (6 when not given).
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { chromium } from 'playwright-core';

const [file, pictures] = process.argv.slice(2);
const began = Date.now();
const step = (what) => console.log(`${((Date.now() - began) / 1000).toFixed(1)}s  ${what}`);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const patience = Number(process.env.WREN_WAIT ?? 600) * 1000;
while (!existsSync(file) || !readFileSync(file, 'utf8')) {
  if (Date.now() - began > patience) throw new Error('The app wrote no link.');
  await sleep(300);
}
const made = readFileSync(file, 'utf8');
const link = process.env.WREN_PAGE ? made.replace(new URL(made).origin, process.env.WREN_PAGE) : made;
step('the app made a link');

const at = process.env.WREN_WINDOW;
// Two windows lie on each other there: both have to go on drawing.
const real = at ? [`--window-position=${at}`, '--window-size=1220,860', '--disable-backgrounding-occluded-windows'] : [];
const browser = await chromium.launch({ channel: 'chrome', headless: !at, args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', '--autoplay-policy=no-user-gesture-required', ...real] });
const people = [];
const heading = (page, text) => page.getByRole('heading', { name: text }).waitFor();
const shot = (page, name) => pictures && page.screenshot({ path: `${pictures}/${name}.png` });

async function knock(name) {
  const context = await browser.newContext({ viewport: at ? null : { width: 1180, height: 760 }, permissions: ['camera', 'microphone'] });
  // To read what really arrives (see arrives()).
  await context.addInitScript(() => {
    const Real = window.RTCPeerConnection;
    window.__calls = [];
    window.RTCPeerConnection = class extends Real {
      constructor(...all) {
        super(...all);
        window.__calls.push(this);
      }
    };
  });
  const page = await context.newPage();
  page.setDefaultTimeout(+(process.env.WREN_PAGE_WAIT ?? 40_000));
  page.problems = [];
  page.on('console', (m) => m.type() === 'error' && page.problems.push(m.text()));
  page.on('pageerror', (e) => page.problems.push(String(e)));
  people.push(page);
  await page.goto(link);
  await heading(page, 'Join the meeting');
  await page.getByLabel('Your name').fill(name);
  await page.getByLabel('Turn camera on').click();
  await page.getByLabel('Turn camera off').waitFor();
  await page.getByRole('button', { name: 'Ask to join' }).click();
  await heading(page, 'Waiting to be let in');
  step(`${name} asked`);
  await page.getByText('encrypted').first().waitFor({ timeout: 15_000 }).catch(async (e) => {
    console.log('  now:', (await page.locator('body').innerText()).replaceAll('\n', ' / ').slice(0, 400), page.problems.slice(0, 5));
    if (pictures) await page.screenshot({ path: `${pictures}/stuck.png` });
    throw e;
  });
  step(`${name} was let in`);
  return page;
}

/** The picture of a tile moves: its frames were unlocked. */
const plays = (page, label) =>
  page.waitForFunction(
    ({ label, from }) => {
      const tile = [...document.querySelectorAll('.tile')].find((t) => t.querySelector('figcaption')?.textContent === label);
      const video = tile?.querySelector('video');
      if (!video?.videoWidth) return false;
      const frames = video.getVideoPlaybackQuality().totalVideoFrames;
      const seen = (window.__seen ??= {});
      seen[from] ??= frames;
      return frames > seen[from] + 10;
    },
    { label, from: `${label} ${Math.random()}` },
    { polling: 250 },
  );

/** How smooth a tile's picture is: its width and the pictures drawn in a second. */
const smooth = (page, label, seconds = 5) =>
  page.evaluate(
    async ({ label, seconds }) => {
      const video = [...document.querySelectorAll('.tile')].find((t) => t.querySelector('figcaption')?.textContent === label)?.querySelector('video');
      const drawn = () => video.getVideoPlaybackQuality().totalVideoFrames;
      const [from, began] = [drawn(), performance.now()];
      await new Promise((r) => setTimeout(r, seconds * 1000));
      return `${video.videoWidth} wide, ${((drawn() - from) / ((performance.now() - began) / 1000)).toFixed(1)} a second`;
    },
    { label, seconds },
  );

/** The pictures that arrive in a page, each as "wide x high, so many a second". */
const arrives = (page) =>
  page.evaluate(async () => {
    const all = [];
    for (const call of window.__calls) (await call.getStats()).forEach((s) => s.type === 'inbound-rtp' && s.kind === 'video' && s.frameWidth && all.push(`${s.frameWidth}x${s.frameHeight} ${s.framesPerSecond ?? 0}/s`));
    return all.join(', ');
  });

try {
  const sam = await knock('Sam Lee');
  const ann = await knock('Ann Berg');
  await Promise.all([sam, ann].map((p) => p.getByText('Aina Rahman').first().waitFor()));
  step("both see Aina's name, which came encrypted from the app");
  await Promise.all([plays(sam, 'Ann Berg (guest)'), plays(ann, 'Sam Lee (guest)')]);
  await ann.locator('.tile:has-text("Aina Rahman") .hand').waitFor();
  step("Aina's raised hand arrived");
  await plays(ann, 'Aina Rahman');
  step("the app's encrypted picture plays in the browser");
  await shot(ann, 'app-call');
  if (process.env.WREN_SHOW_SCREEN) {
    await Promise.all([plays(sam, "Aina's screen"), plays(ann, "Aina's screen")]);
    step('the screen the app shows plays in both browsers');
    await shot(ann, 'app-screen');
    if (at) {
      // The app needs a moment to hear how fast this screen is and to speed up.
      for (let i = 0; i < +(process.env.WREN_WATCH ?? 6) / 3; i++) {
        await sleep(3000);
        step(`  arrives at Ann's: ${await arrives(ann)}`);
      }
      step(`Ann's screen redraws ${await ann.evaluate(() => new Promise((done) => { const t = []; const tick = (now) => (t.push(now), now - t[0] < 1000 ? requestAnimationFrame(tick) : done(t.length - 1)); requestAnimationFrame(tick); }))} times a second, and she gets the app's screen ${await smooth(ann, "Aina's screen")}`);
    }
    await ann.getByLabel('Share your screen').click();
    await ann.getByLabel('Stop sharing your screen').waitFor();
    step('Ann shows her screen too');
    for (let i = 0; at && i < 4; i++) {
      await sleep(3000);
      step(`  arrives at Ann's: ${await arrives(ann)}`);
    }
  }
  await ann.getByLabel('Raise your hand').click();

  await heading(sam, 'You were taken out of the meeting');
  step('Sam was taken out');
  await sleep(4000);
  assert.equal(await sam.getByRole('heading', { name: 'You were taken out of the meeting' }).count(), 1);
  await ann.getByText('2 people, encrypted').waitFor();
  await ann.locator('.tile:has-text("Aina Rahman") .hand').waitFor({ state: 'detached' });
  step("Ann is still in and hears from the app with the new key: Aina's hand went down");
  await ann.getByLabel('Lower your hand').click();

  await heading(ann, 'The meeting is over');
  step('it is over for Ann');
  const again = await knock('Sam Lee');
  await plays(again, 'You');
  await heading(again, 'The meeting is over');
  step('Sam was in the second call too. All good');
  const problems = [...new Set(people.flatMap((p) => p.problems))].filter((p) => !/Failed to load resource/.test(p));
  if (problems.length) console.log('browser messages:', problems.slice(0, 6));
} catch (e) {
  console.log(`FAILED: ${String(e).split('\n')[0]}`);
  for (const p of people) console.log('  page:', (await p.locator('body').innerText().catch(() => '?')).replaceAll('\n', ' / ').slice(0, 300), p.problems.slice(0, 5));
  process.exitCode = 1;
} finally {
  await browser.close();
}
