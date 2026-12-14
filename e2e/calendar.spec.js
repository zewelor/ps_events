const {test, expect} = require('@playwright/test');

test.use({viewport: {width: 320, height: 640}, isMobile: true, hasTouch: true});

test.beforeEach(async ({page}) => {
  await page.clock.setFixedTime(new Date('2099-04-15T12:00:00'));
  // Give the calendar a busy day independently of the changing event catalogue.
  await page.addInitScript(() => {
    document.addEventListener('DOMContentLoaded', () => {
      const categories = {Arte: '#7abdc5', Comida: '#c26e5e', Desporto: '#d0a670', Música: '#3f7182'};
      for (const [category, color] of Object.entries(categories)) {
        const card = document.createElement('div');
        card.className = 'event-card';
        card.dataset.date = '2099-04-15';
        card.dataset.category = category;
        card.dataset.categoryColor = color;
        card.textContent = category;
        document.getElementById('event-list').append(card);
      }
    });
  });
  await page.goto('/');
  await page.getByRole('button', {name: 'Fechar aviso de instalação'}).tap();
  await page.getByRole('button', {name: 'Mostrar calendário'}).tap();
});

test('calendar scripts and offline styles share the page’s asset version', async ({page}) => {
  // Returning visitors can still have a cache-first worker from the previous release.
  const stylesheet = await page.locator('link[rel="stylesheet"]').getAttribute('href');
  const version = new URL(stylesheet, page.url()).searchParams.get('v');
  expect(version).toBeTruthy();
  const worker = await page.request.get('/sw.js');
  expect(await worker.text()).toContain(stylesheet);
  const scripts = await page.locator('script[src]').evaluateAll(nodes => nodes.map(node => node.getAttribute('src')));
  for (const script of ['calendar', 'calendar-toggle', 'event-filter']) {
    expect(scripts).toContain(`/assets/js/${script}.js?v=${version}`);
  }
});

test('a busy day keeps all category dots within its own button', async ({page}) => {
  const day = page.locator('.cal-day[data-date="2099-04-15"]');
  const dots = day.locator('.calendar-event-dot');
  await expect(dots).toHaveCount(4);
  const colors = await dots.evaluateAll(nodes => nodes.map(dot => getComputedStyle(dot).backgroundColor));
  expect(new Set(colors).size).toBe(4);
  const bounds = await day.boundingBox();
  for (const dot of await dots.all()) {
    const box = await dot.boundingBox();
    expect(box.x).toBeGreaterThanOrEqual(bounds.x);
    expect(box.x + box.width).toBeLessThanOrEqual(bounds.x + bounds.width);
    expect(box.y).toBeGreaterThanOrEqual(bounds.y);
    expect(box.y + box.height).toBeLessThanOrEqual(bounds.y + bounds.height);
  }
  await expect(day).toHaveAccessibleName(/15 de abril de 2099/);
});

test('selecting an empty day explains the missing results until filters are cleared', async ({page}) => {
  await page.locator('.cal-day[data-date="2099-04-16"]').tap();
  await expect(page.locator('.event-card:visible')).toHaveCount(0);
  const status = page.getByRole('status').filter({hasText: 'Não há eventos'});
  await expect(status).toBeVisible();
  await page.getByRole('button', {name: 'Limpar filtros'}).tap();
  await expect(status).toBeHidden();
  await expect(page.locator('.event-card[data-date="2099-04-15"]:visible')).toHaveCount(4);
});
