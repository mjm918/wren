// Chat, several shared screens (same size, enlarge, back), captions, notices and the leave question, with
// two made-up teammates (mate.js) and two guests in real browsers, against the
// real call server. It serves the built page with the live rules for what a
// page may load.
//
//   ../../local-up.sh, npm run build, then: node e2e/together.mjs [folder for pictures]
import assert from 'node:assert/strict';
import { chromium } from 'playwright-core';
import { build, preview } from 'vite';
import { Host, callSecret, makePass, newKey } from './host.mjs';

const service = process.env.WREN_GUESTS ?? 'http://localhost:8020';
const calls = callSecret(new URL('../../../.local/livekit.yaml', import.meta.url));
const pictures = process.argv[2];
const began = Date.now();
const step = (what) => console.log(`${((Date.now() - began) / 1000).toFixed(1)}s  ${what}`);

const rules = (await fetch(`${service}/meet/`)).headers.get('content-security-policy');
assert.ok(rules, 'the guest service says what the page may load');
const server = await preview({ logLevel: 'error', preview: { port: 0, host: 'localhost', proxy: { '/meet/api': service }, headers: { 'Content-Security-Policy': rules } } });
const base = server.resolvedUrls.local[0].replace(/\/meet\/$/, '');

// The app marks its notes as encrypted; this web kit does not. Here it does.
const marked = { name: 'marked', transform: (code, id) => (/livekit-client/.test(id) && code.includes('keyIndex: encryptedData.keyIndex') ? { code: code.replaceAll('keyIndex: encryptedData.keyIndex', 'encryptionType: 1, keyIndex: encryptedData.keyIndex'), map: null } : null) };
const made = await build({ configFile: false, logLevel: 'error', plugins: [marked], build: { write: false, minify: false, lib: { entry: 'e2e/mate.js', formats: ['iife'], name: 'made' } } });
const mateCode = [made].flat()[0].output[0].code;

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
const heading = (page, text) => page.getByRole('heading', { name: text }).waitFor();
const shot = (page, name) => pictures && page.waitForTimeout(600).then(() => page.screenshot({ path: `${pictures}/${name}.png` }));
const big = (page) => page.locator('.shared > .tile figcaption').innerText();
/** The names of the screens in the large place, and of the small ones beside it. */
const large = (page) => page.locator('.shared > .tile figcaption').allInnerTexts();
const small = (page) => page.locator('.strip .tile:has(.pick) figcaption').allInnerTexts();
/** Where they are laid out. A tile that just came in is still growing; that does not count. */
const boxes = (page) => page.locator('.shared > .tile').evaluateAll((tiles) => tiles.map((t) => ({ x: t.offsetLeft, y: t.offsetTop, w: t.offsetWidth, h: t.offsetHeight })));
/** Two clicks close together count as one double-click, so the page drops the second. */
const settle = (page) => page.waitForTimeout(400);
const shows = (page, names) => page.waitForFunction((want) => JSON.stringify([...document.querySelectorAll('.shared > .tile figcaption')].map((f) => f.textContent)) === JSON.stringify(want), names);
const lines = (page) => page.locator('.said').allInnerTexts();

let key = newKey();
const host = new Host(base, calls);

async function teammate(id, name, tellOn, first) {
  const page = await person({ bypassCSP: true });
  await page.goto(`${base}/meet/`);
  await page.addScriptTag({ content: mateCode });
  await page.evaluate((how) => window.mate.join(how), { url: 'ws://localhost:7880', token: makePass(calls, id, host.room), key, name, tellOn, first });
  page.say = (topic, data) => page.evaluate(([t, d]) => window.mate.say(t, d), [topic, data]);
  page.before = (all) => page.evaluate((b) => void (window.mate.before = b), all);
  page.heard = (topic) => page.evaluate((t) => window.mate.heard.filter((m) => m.topic === t), topic);
  page.show = (...how) => page.evaluate((h) => window.mate.show(...h).then(() => {}), how);
  return page;
}
async function guest(name, options) {
  const page = await person(options);
  await page.goto(host.url);
  await heading(page, 'Join the meeting');
  await page.getByLabel('Your name').fill(name);
  await page.getByRole('button', { name: 'Ask to join' }).click();
  const view = await host.until((v) => v.waiting.length === 1, `${name}'s knock`);
  await host.ask('POST', `/let-in/${view.waiting[0].id}`);
  await heading(page, 'Launch plan');
  return page;
}

try {
  await host.open();
  await host.setKey(key);
  const at = Date.now();
  const mei = await teammate('@mei:wren.test:MAC', 'Mei Tan', 'participantConnected');
  const tom = await teammate('@tom:wren.test:PC', 'Tom Berg', 'participantActive');
  await mei.before([['chat', { id: 'm0', text: 'Hi all, the plan is at https://wren.test/plan?v=2.', at: at - 240_000 }], ['rec', { on: true }]]);
  await tom.before([['chat', { id: 't0', text: 'Thanks! I show the numbers in a minute.', at: at - 200_000 }], ['captions', { can: true, want: true }]]);

  step('Sam comes in and is told what was before');
  const sam = await guest('Sam Lee');
  await sam.getByText('This meeting is being recorded.').waitFor();
  await sam.getByText('Speech goes to ElevenLabs').waitFor();
  await sam.getByLabel('Open the chat, 2 new').waitFor();
  await sam.getByText('Mei Tan').first().waitFor();
  await shot(sam, 'notices-light');

  step('the chat: names, links, plain text, Enter');
  await sam.getByLabel('Open the chat, 2 new').click();
  assert.deepEqual(await lines(sam), ['Hi all, the plan is at https://wren.test/plan?v=2.', 'Thanks! I show the numbers in a minute.']);
  const link = sam.locator('.said a');
  assert.equal(await link.getAttribute('href'), 'https://wren.test/plan?v=2');
  assert.match(await link.getAttribute('rel'), /noopener noreferrer/);
  const nasty = '<img src=x onerror="document.title=1"> <b>bold</b> javascript:alert(1)';
  await mei.say('chat', { id: 'm1', text: nasty, at: Date.now() });
  await sam.getByText(nasty).waitFor();
  assert.equal(await sam.locator('.said img, .said b').count(), 0);
  await sam.keyboard.type('Two lines:');
  await sam.keyboard.press('Shift+Enter');
  await sam.keyboard.type('this is the second');
  await sam.keyboard.press('Enter');
  await sam.waitForFunction(() => document.querySelector('textarea').value === '');
  assert.equal((await lines(sam)).at(-1), 'Two lines:\nthis is the second');
  for (const mate of [mei, tom]) {
    await mate.waitForFunction(() => window.mate.heard.some((m) => m.from.startsWith('guest:')));
    const m = (await mate.heard('chat')).find((m) => m.from.startsWith('guest:'));
    assert.equal(m.data.text, 'Two lines:\nthis is the second');
    assert.ok(typeof m.data.id === 'string' && Math.abs(m.data.at - Date.now()) < 5000);
  }

  step('an unlocked message on the same topic is dropped');
  await mei.evaluate(() => window.mate.unlocked('chat', { id: 'bad', text: 'not locked', at: 1 }));
  await mei.say('chat', { id: 'm2', text: 'Does everyone see the numbers?', at: Date.now() });
  await sam.getByText('Does everyone see the numbers?').waitFor();
  assert.ok(!(await lines(sam)).includes('not locked'));

  step('one screen is large and has no button');
  await mei.show('Launch plan', '#2f5fd0', 'screen');
  await shows(sam, ["Mei's screen"]);
  assert.equal(await sam.locator('.resize').count(), 0);

  step('three screens share the place at the same size');
  await mei.show('Budget 2027', '#1f8a5b', 'window');
  await shows(sam, ["Mei's screen 1", "Mei's window 2"]);
  await tom.show('Error log', '#a4493d', 'window');
  const all = ["Mei's screen 1", "Mei's window 2", "Tom's window"];
  await shows(sam, all);
  await sam.waitForFunction(() => [...document.querySelectorAll('.shared video')].filter((v) => v.videoWidth > 0).length === 3);
  const same = await boxes(sam);
  assert.ok(same.every((b) => Math.abs(b.w - same[0].w) <= 1 && Math.abs(b.h - same[0].h) <= 1), `the same size: ${JSON.stringify(same)}`);
  assert.equal(await sam.locator('.resize').count(), 3);
  assert.deepEqual(await small(sam), []);
  await shot(sam, 'screens-same');

  step('the button makes one large; the others are small tiles');
  await sam.getByLabel("Enlarge Mei's window 2").click();
  await shows(sam, ["Mei's window 2"]);
  assert.deepEqual(await small(sam), ["Mei's screen 1", "Tom's window"]);
  assert.equal(await sam.getByTitle('Back to normal size').count(), 1);
  assert.ok((await boxes(sam))[0].w > same[0].w, 'it is larger than before');
  await shot(sam, 'screens-enlarged');

  step('a new screen does not push the large one away');
  await tom.show('Notes', '#7a4fd0', 'screen');
  await sam.getByLabel("Enlarge Tom's screen 2").waitFor();
  assert.deepEqual(await large(sam), ["Mei's window 2"]);
  assert.deepEqual(await small(sam), ["Mei's screen 1", "Tom's window 1", "Tom's screen 2"]);

  step('a click on a small one makes that one large');
  await settle(sam);
  await sam.getByLabel("Enlarge Tom's screen 2").click();
  await shows(sam, ["Tom's screen 2"]);

  step('when the large one ends, all are back at their normal size');
  await tom.evaluate(() => window.mate.stopShowing('screen'));
  await shows(sam, all);
  assert.deepEqual(await boxes(sam), same);
  assert.equal(await sam.locator('.shared > .tile.moved').count(), 3, 'they are there at once, they do not come in again');

  step('a double-click makes one large, Escape puts it back');
  await settle(sam);
  await sam.locator('.shared > .tile', { hasText: "Tom's window" }).dblclick();
  await shows(sam, ["Tom's window"]);
  await sam.keyboard.press('Escape');
  await shows(sam, all);
  assert.equal(await sam.locator('.chat').count(), 1, 'Escape put the screen back, the chat stays');

  step('the button and a double-click put it back too');
  await settle(sam);
  await sam.getByLabel("Enlarge Mei's screen 1").click();
  await shows(sam, ["Mei's screen 1"]);
  await settle(sam);
  await sam.getByLabel('Back to normal size').click();
  await shows(sam, all);
  await settle(sam);
  await sam.locator('.shared > .tile', { hasText: "Mei's window 2" }).dblclick();
  await shows(sam, ["Mei's window 2"]);
  await settle(sam);
  await sam.locator('.shared > .tile').dblclick();
  await shows(sam, all);
  await sam.waitForFunction(() => [...document.querySelectorAll('.with-screen video')].filter((v) => v.videoWidth > 0).length === 3);

  step('captions belong to who speaks');
  const samId = (await mei.heard('chat')).find((m) => m.from.startsWith('guest:')).from;
  const talk = async (id, who, text) => tom.say('caption', { id, text, done: true, at: Date.now(), ...(who && { who }) });
  await talk('c1', null, 'The first column is this year.');
  await talk('c2', samId, 'And the second one?');
  await tom.say('caption', { id: 'c3', who: '@mei:wren.test:MAC', text: 'That is what we', done: false, at: Date.now() });
  await talk('c3', '@mei:wren.test:MAC', 'That is what we plan for next year.');
  await sam.locator('.captions').getByText('That is what we plan for next year.').waitFor();
  assert.deepEqual(await sam.locator('.captions p').allInnerTexts(), ['Tom Berg The first column is this year.', 'You And the second one?', 'Mei Tan That is what we plan for next year.']);
  await mei.say('together', { kind: 'doc', id: 'd1', title: 'Secret plan', open: true });
  await sam.getByText("The team has a doc open. Guests can't open it.").waitFor();
  assert.equal(await sam.getByText('Secret plan').count(), 0);
  await sam.waitForFunction(() => ((el) => el.scrollHeight - el.scrollTop - el.clientHeight < 2)(document.querySelector('.lines')));
  await shot(sam, 'all-light');
  await sam.emulateMedia({ colorScheme: 'dark' });
  await shot(sam, 'all-dark');

  step('Ann comes in on a small dark screen and gets the lines of everyone still there');
  const ann = await guest('Ann Berg', { viewport: { width: 390, height: 844 }, colorScheme: 'dark', hasTouch: true, isMobile: true, deviceScaleFactor: 2 });
  await ann.getByLabel('Open the chat, 3 new').waitFor();
  const now = await lines(sam);
  assert.equal(new Set(now).size, now.length, 'nobody has a line twice');
  await talk('c4', null, 'Welcome, Ann. We look at the numbers for next year.');
  await mei.say('together', { kind: 'board', id: 'b1', title: 'Map', open: true });
  await ann.getByText('The team has a mind map open.').waitFor();
  await ann.locator('.strip').getByText('Tom Berg').waitFor();
  await shows(ann, all);
  await shot(ann, 'phone-call-dark');
  await ann.getByLabel("Enlarge Tom's window").tap();
  await shows(ann, ["Tom's window"]);
  await shot(ann, 'phone-enlarged-dark');
  await settle(ann);
  await ann.getByLabel('Back to normal size').tap();
  await shows(ann, all);
  await ann.getByLabel('Open the chat, 3 new').tap();
  await ann.getByLabel('Write to everyone').fill('Hello from my phone');
  await ann.getByRole('button', { name: 'Send' }).tap();
  await sam.getByText('Hello from my phone').waitFor();
  await shot(ann, 'phone-chat-dark');
  await ann.emulateMedia({ colorScheme: 'light' });
  await shot(ann, 'phone-chat-light');
  await ann.getByLabel('Close the chat').first().tap();
  await shot(ann, 'phone-call-light');
  for (const page of [sam, ann]) assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), 'nothing sticks out at the side');

  step('captions can be hidden here; the notice stays');
  await sam.getByRole('button', { name: 'Hide captions' }).click();
  await sam.getByText('Speech still goes to ElevenLabs.').waitFor();
  assert.equal(await sam.locator('.captions').count(), 0);
  await sam.getByRole('button', { name: 'Show captions' }).click();

  step('the call gets a new key; the chat goes on');
  key = newKey();
  await host.setKey(key);
  for (const mate of [mei, tom]) await mate.evaluate((k) => window.mate.setKey(k), key);
  await sam.waitForTimeout(1500);
  await mei.say('chat', { id: 'm3', text: 'With the new key', at: Date.now() });
  await sam.getByText('With the new key').waitFor();
  await sam.getByLabel('Write to everyone').fill('I read you');
  await sam.keyboard.press('Enter');
  await mei.waitForFunction(() => window.mate.heard.some((m) => m.data.text === 'I read you'));

  step('things end when their owner stops or goes');
  await mei.evaluate(() => window.mate.stopShowing('screen'));
  await sam.waitForFunction(() => document.querySelectorAll('.with-screen video').length === 2);
  await mei.evaluate(() => window.mate.leave());
  await sam.getByText('This meeting is being recorded.').waitFor({ state: 'detached' });
  await sam.getByText('The team has a').waitFor({ state: 'detached' });
  await sam.locator('.who', { hasText: 'Mei Tan' }).first().waitFor();
  assert.equal(await big(sam), "Tom's window");

  step('somebody who speaks right after coming in is heard');
  const ida = await teammate('@ida:wren.test:MAC', 'Ida Holm', 'participantActive', ['rec', { on: true }]);
  await sam.getByText('This meeting is being recorded.').waitFor();
  await ida.evaluate(() => window.mate.leave());
  await sam.getByText('This meeting is being recorded.').waitFor({ state: 'detached' });

  step('leaving asks first');
  await sam.keyboard.press('Escape');
  assert.equal(await sam.locator('.chat').count(), 0, 'Escape closes the chat');
  await sam.getByLabel('Leave the meeting').click();
  await heading(sam, 'Leave the meeting?');
  await shot(sam, 'leave-dark');
  await sam.keyboard.press('Escape');
  await sam.locator('dialog').waitFor({ state: 'detached' });
  await sam.getByText('3 people, encrypted').waitFor();
  await ann.getByLabel('Leave the meeting').tap();
  await shot(ann, 'phone-leave-light');
  await ann.getByRole('button', { name: 'Stay' }).tap();
  await sam.getByLabel('Leave the meeting').click();
  await sam.getByRole('button', { name: 'Leave', exact: true }).click();
  await heading(sam, 'You left the meeting');
  await ann.getByText('2 people, encrypted').waitFor();

  const problems = [...new Set(people.flatMap((p) => p.problems))];
  if (problems.length) console.log('browser messages:', problems.slice(0, 6));
  step('all good');
} catch (e) {
  console.log(`FAILED: ${String(e.stack ?? e).split('\n').slice(0, 12).join('\n')}`);
  for (const p of people) console.log('  page:', (await p.locator('body').innerText().catch(() => '?')).replaceAll('\n', ' / ').slice(0, 300), p.problems.slice(0, 5));
  if (pictures) for (const [i, p] of people.entries()) await p.screenshot({ path: `${pictures}/failed-${i}.png` }).catch(() => {});
  process.exitCode = 1;
} finally {
  await browser.close();
  await server.close();
}
