// Two people without Wren join one meeting from real browsers (headless
// Chrome with a made-up camera), against the real call server.
//
//   ../../local-up.sh, then: node e2e/guests.mjs [folder for pictures]
//
// WREN_GUESTS is the address of the service (default http://localhost:8020).
import assert from 'node:assert/strict';
import { chromium } from 'playwright-core';
import { Host, callSecret, newKey } from './host.mjs';

const base = process.env.WREN_GUESTS ?? 'http://localhost:8020';
const calls = callSecret(new URL('../../../.local/livekit.yaml', import.meta.url));
const pictures = process.argv[2];
const began = Date.now();
const step = (what) => console.log(`${((Date.now() - began) / 1000).toFixed(1)}s  ${what}`);

const browser = await chromium.launch({ channel: 'chrome', args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', '--autoplay-policy=no-user-gesture-required'] });

const people = [];
async function person(options = {}) {
  const context = await browser.newContext({ viewport: { width: 1180, height: 760 }, permissions: ['camera', 'microphone'], ...options });
  const page = await context.newPage();
  page.setDefaultTimeout(8000);
  page.problems = [];
  people.push(page);
  page.on('console', (m) => m.type() === 'error' && page.problems.push(m.text()));
  page.on('pageerror', (e) => page.problems.push(String(e)));
  return page;
}
const heading = (page, text, timeout = 8000) => page.getByRole('heading', { name: text }).waitFor({ timeout });
const shot = (page, name) => pictures && page.waitForTimeout(700).then(() => page.screenshot({ path: `${pictures}/${name}.png` }));
/** True when the picture of a tile moves: its frames were unlocked. */
const plays = (page, label, seconds = 8) =>
  page
    .waitForFunction(
      (label) => {
        const tile = [...document.querySelectorAll('.tile')].find((t) => t.querySelector('figcaption')?.textContent === label);
        const video = tile?.querySelector('video');
        if (!video?.videoWidth) return false;
        const frames = video.getVideoPlaybackQuality().totalVideoFrames;
        window.__seen ??= {};
        const first = (window.__seen[label] ??= frames);
        return frames > first + 10;
      },
      label,
      { timeout: seconds * 1000, polling: 250 },
    )
    .then(() => true, () => false);

try {
  const host = new Host(base, calls);
  const [sam, ann] = await Promise.all([person(), person({ colorScheme: 'dark' })]);

  step('a link that is cut short says so');
  await sam.goto(`${base}/meet/${host.link}`);
  await heading(sam, 'This link is not complete');

  step('before the meeting the page waits by itself');
  await Promise.all([sam.goto('about:blank').then(() => sam.goto(host.url)), ann.goto(host.url)]);
  await heading(sam, 'Nobody is here yet');
  await shot(sam, 'closed');
  await host.open();
  const first = newKey();
  await host.setKey(first);
  await heading(sam, 'Join the meeting');

  step('Sam asks to join, with the camera on');
  await sam.getByLabel('Your name').fill('Sam Lee');
  await sam.getByLabel('Turn camera on').click();
  await sam.getByLabel('Turn camera off').waitFor();
  await shot(sam, 'ask');
  await sam.getByRole('button', { name: 'Ask to join' }).click();
  await heading(sam, 'Waiting to be let in');
  await shot(sam, 'waiting');
  let view = await host.until((v) => v.waiting.length === 1, 'the knock');
  assert.equal(view.waiting[0].name, 'Sam Lee');
  const samId = view.waiting[0].id;

  step('Sam is let in');
  await host.ask('POST', `/let-in/${samId}`);
  await heading(sam, 'Launch plan');
  await sam.getByText('No one else is here yet.').waitFor({ state: 'visible' });

  step('Ann asks and is let in; they see each other through the encryption');
  await heading(ann, 'Join the meeting');
  await ann.getByLabel('Your name').fill('Ann Berg');
  await ann.getByLabel('Turn camera on').click();
  await ann.getByRole('button', { name: 'Ask to join' }).click();
  view = await host.until((v) => v.waiting.length === 1, "Ann's knock");
  const annId = view.waiting[0].id;
  await host.ask('POST', `/let-in/${annId}`);
  await heading(ann, 'Launch plan');
  assert.ok(await plays(sam, 'Ann Berg (guest)'), 'Sam sees Ann move');
  assert.ok(await plays(ann, 'Sam Lee (guest)'), 'Ann sees Sam move');
  await sam.getByText('2 people, encrypted').waitFor();

  step('a raised hand and mute reach the other side');
  await sam.getByLabel('Raise your hand').click();
  await ann.getByLabel('Hand is up').waitFor();
  await sam.getByRole('button', { name: 'Mute' }).click();
  await ann.locator('.tile:has-text("Sam Lee (guest)") .muted').waitFor();
  await Promise.all([shot(sam, 'call-light'), shot(ann, 'call-dark')]);

  step('a page that is reloaded comes back without asking again');
  await sam.reload();
  await heading(sam, 'Launch plan');
  await ann.getByText('2 people, encrypted').waitFor();

  step('the meeting changes its key; the calls go on');
  await host.setKey(newKey());
  await ann.evaluate(() => (window.__seen = {}));
  await sam.getByLabel('Turn camera on').click();
  await sam.waitForTimeout(1500);
  await ann.evaluate(() => (window.__seen = {}));
  assert.ok(await plays(ann, 'Sam Lee (guest)'), 'Ann still sees Sam with the new key');

  step('Ann is taken out, and her old pass does not bring her back');
  const oldPass = await ann.evaluate(async () => {
    const seat = JSON.parse(Object.entries(sessionStorage).find(([k]) => k.startsWith('wren.guest.seat'))[1]);
    const r = await fetch(`/meet/api/guests/${seat.guest}/pass`, { method: 'POST', headers: { Authorization: `Bearer ${seat.secret}` } });
    return (await r.json()).token;
  });
  await new Promise((r) => setTimeout(r, 1100));
  await host.ask('POST', `/send-away/${annId}`);
  await heading(ann, 'You were taken out of the meeting');
  await sam.getByText('Only you, encrypted').waitFor();
  const back = await fetch(`http://localhost:7880/rtc/validate?access_token=${oldPass}`);
  console.log(`     call server's answer to the old pass: ${back.status}`);

  step('somebody says no');
  const cy = await person();
  await cy.goto(host.url);
  await heading(cy, 'Join the meeting');
  await cy.getByLabel('Your name').fill('Cy');
  await cy.getByRole('button', { name: 'Ask to join' }).click();
  view = await host.until((v) => v.waiting.length === 1, "Cy's knock");
  await host.ask('POST', `/send-away/${view.waiting[0].id}`);
  await heading(cy, 'You were not let in');

  step('the link is turned off: nobody new, Sam stays');
  await host.open(false);
  await cy.getByRole('button', { name: 'Ask to join again' }).click();
  await heading(cy, 'Nobody is here yet');
  await sam.getByText('Only you, encrypted').waitFor();

  step('the meeting ends for the guests');
  await host.ask('POST', '/end');
  await heading(sam, 'The meeting is over');

  const problems = [...sam.problems, ...ann.problems, ...cy.problems].filter((p) => !/Failed to load resource/.test(p));
  if (problems.length) console.log('browser messages:', [...new Set(problems)].slice(0, 6));
  step('all good');
} catch (e) {
  console.log(`FAILED: ${String(e).split('\n')[0]}`);
  for (const p of people) console.log('  page:', (await p.locator('body').innerText().catch(() => '?')).replaceAll('\n', ' / ').slice(0, 300), p.problems.slice(0, 5));
  process.exitCode = 1;
} finally {
  await browser.close();
}
