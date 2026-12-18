const {globSync, readFileSync} = require('node:fs');
const {test, expect} = require('@playwright/test');

test('both calendars reserve an hour when only the start is known', async ({page}) => {
  const site = '../tmp/frontend-tests/site';
  const event = globSync('events/*.html', {cwd: site}).find(path => {
    const html = readFileSync(`${site}/${path}`, 'utf8');
    return /"startDate":\s*"\d{4}-\d\d-\d\dT/.test(html) && !/"endDate":\s*"\d{4}-\d\d-\d\dT/.test(html);
  });
  test.skip(!event, 'No timed event without an end in the current catalogue');

  await page.setViewportSize({width: 390, height: 844});
  await page.goto('/' + event);
  const notice = 'A hora de fim não foi indicada. O calendário reserva 1 hora por defeito.';
  const info = page.getByRole('button', {name: 'Duração no calendário'});
  const note = page.getByText(notice);
  await expect(note).toBeHidden();
  await info.press('Enter');
  await expect(note).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(note).toBeHidden();
  await info.click();
  await expect(note).toBeVisible();
  const google = page.getByRole('link', {name: 'Google Calendar', exact: true});
  await info.evaluate(button => button.scrollIntoView({block: 'start', behavior: 'instant'}));
  await google.click({trial: true});
  const params = new URL(await google.getAttribute('href')).searchParams;
  expect(params.get('details')).toContain(notice);

  const [download] = await Promise.all([
    page.waitForEvent('download'),
    page.getByRole('link', {name: 'Apple Calendar', exact: true}).click()
  ]);
  const ics = readFileSync(await download.path(), 'utf8').replace(/\r?\n[ \t]/g, '');
  const [start, end] = params.get('dates').split('/');
  expect(ics).toContain('DTSTART:' + start);
  expect(ics).toContain('DTEND:' + end);
  expect(ics).toContain(notice);
});
