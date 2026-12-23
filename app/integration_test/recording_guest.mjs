// The guest of real_recording_test.dart: joins from headless Chrome with a
// made-up camera and a made-up microphone (a beep every second), and stays
// until the meeting is over. Run it from a folder that has playwright-core:
//
//   cd server/guests/web && node ../../../app/integration_test/recording_guest.mjs <link file>
import { createRequire } from 'node:module';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

const { chromium } = createRequire(join(process.cwd(), 'here.js'))('playwright-core');
const [file] = process.argv.slice(2);
const began = Date.now();
while (!existsSync(file) || !readFileSync(file, 'utf8')) {
  if (Date.now() - began > 900_000) throw new Error('The app wrote no link.');
  await new Promise((r) => setTimeout(r, 300));
}
const browser = await chromium.launch({ channel: 'chrome', args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', '--autoplay-policy=no-user-gesture-required'] });
try {
  const context = await browser.newContext({ viewport: { width: 1180, height: 760 }, permissions: ['camera', 'microphone'] });
  const page = await context.newPage();
  page.setDefaultTimeout(60_000);
  await page.goto(readFileSync(file, 'utf8'));
  await page.getByLabel('Your name').fill('Sam Lee');
  await page.getByLabel('Turn camera on').click();
  await page.getByLabel('Turn camera off').waitFor();
  await page.getByRole('button', { name: 'Ask to join' }).click();
  console.log('Sam asked');
  await page.getByText('encrypted').first().waitFor();
  console.log('Sam is in');
  await page.getByRole('heading', { name: 'The meeting is over' }).waitFor({ timeout: 180_000 });
  console.log('over');
} finally {
  await browser.close();
}
