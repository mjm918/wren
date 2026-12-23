// The guests' half of the app's own test (app/integration_test/
// real_guest_test.dart says how to run both). Two people open the link that
// the real app made, in headless Chrome with a made-up camera.
//
//   node e2e/app.mjs <file the app writes the link to> [folder for pictures]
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
const link = readFileSync(file, 'utf8');
step('the app made a link');

const browser = await chromium.launch({ channel: 'chrome', args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', '--autoplay-policy=no-user-gesture-required'] });
const people = [];
const heading = (page, text) => page.getByRole('heading', { name: text }).waitFor();
const shot = (page, name) => pictures && page.screenshot({ path: `${pictures}/${name}.png` });

async function knock(name) {
  const context = await browser.newContext({ viewport: { width: 1180, height: 760 }, permissions: ['camera', 'microphone'] });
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
