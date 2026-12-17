const {readFileSync} = require('node:fs');
const {test, expect} = require('@playwright/test');

test('Welcome 2027 downloads a start marker instead of ending before the DJ set', async ({page}) => {
  // Jekyll removes past event pages once they precede the previous month.
  test.skip(Date.now() >= Date.UTC(2027, 1, 1), 'The catalogue no longer renders this real event');

  const response = await page.goto('/events/31-12-2026-welcome-2027.html');
  expect(response.ok()).toBe(true);
  await expect(page.getByRole('heading', {name: 'Welcome 2027', exact: true})).toBeVisible();
  await expect(page.getByRole('link', {name: 'Google Calendar', exact: true})).toHaveCount(0);
  await expect(page.getByText('A hora de fim não está indicada.')).toBeVisible();

  const [download] = await Promise.all([
    page.waitForEvent('download'),
    page.getByRole('link', {name: 'Descarregar início (.ics)'}).click()
  ]);
  const ics = readFileSync(await download.path(), 'utf8');
  expect(ics).toMatch(/^DTSTART:20261231T231500\r?$/m);
  expect(ics).not.toMatch(/^DTEND[;:]/m);
  expect(ics).toMatch(/^LOCATION:Alameda Infante D\. Henrique\r?$/m);
});
