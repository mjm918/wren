import { expect, test } from 'vitest';
import { goodSecret, unlock } from './lock';

// The same sample is in app/test/features/guest_link_test.dart. If one side
// changes how it locks, that side's test fails.
const link = 'Zm9vYmFyLXdyZW4tbGluaw';
const secret = 'AAECAwQFBgcICQoLDA0ODw';
const locked = 'K-RnTsmEUg2UczSFJ6Dth59wHcjKvJGSdya01cItgB7s0UW1Sd5wMqYICPIPlAAFpm7ENUIhhWAXN2lwFx39wGvmraCghC1L94XHFgyvu_bcHu56-BE6ezBhAcpeF_1fhskBwNYBw_bo';

test('opens what the app locked', async () => {
  expect(await unlock(link, secret, locked)).toEqual({ key: '0123456789abcdefghijklmnopqrstuvwxyzABCDEFG=', title: 'Launch plan, süß' });
});

test('stays locked for another link, another secret, or when changed', async () => {
  await expect(unlock('another-link-aaaaaaaaa', secret, locked)).rejects.toThrow();
  await expect(unlock(link, 'BAECAwQFBgcICQoLDA0ODw', locked)).rejects.toThrow();
  await expect(unlock(link, secret, locked.slice(0, -3) + 'AAA')).rejects.toThrow();
});

test('knows a secret that was cut short', () => {
  expect(goodSecret(secret)).toBe(true);
  for (const bad of ['', secret.slice(1), secret + 'A', secret.replace('A', '/')]) expect(goodSecret(bad)).toBe(false);
});
