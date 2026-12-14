const {globSync, readFileSync} = require('node:fs');
const {test, expect} = require('@playwright/test');

test('a poster expands to fit the screen and returns focus on close', async ({page}) => {
  // Event pages expire, so use a currently rendered event with a poster.
  const site = '../tmp/frontend-tests/site';
  const event = globSync('events/*.html', {cwd: site}).find(path =>
    readFileSync(`${site}/${path}`, 'utf8').includes('/assets/images/'));
  test.skip(!event, 'No posters in the current catalogue');

  const viewport = {width: 1600, height: 1200};
  await page.setViewportSize(viewport);
  await page.goto('/' + event);
  const poster = page.locator('#event-image-link');
  await poster.press('Enter');
  const dialog = page.getByRole('dialog');
  await expect(dialog.getByRole('button', {name: 'Fechar'})).toBeFocused();
  await dialog.getByRole('img').evaluate(image => image.decode());
  const box = await dialog.boundingBox();
  expect(Math.max(box.width / viewport.width, box.height / viewport.height)).toBeCloseTo(0.95, 2);
  await page.keyboard.press('Escape');
  await expect(dialog).toBeHidden();
  await expect(poster).toBeFocused();
});
