// PL1 (Variante A, user decision 11.12.2026): the content grows with the screen
// up to 1760 px instead of 1360 px, prose runs to 92 characters instead of 78,
// and in the help the text block stands in the middle with its contents beside
// it. Nothing breaks on the way: at six widths no page scrolls sideways, no
// element reaches over its card, the cards use the width of the content, the
// topbar keeps its place, and no help table needs to scroll from 1366 px up.
// Runs in Chromium (e2e-portal) and in Firefox and WebKit (e2e-browser-matrix).

const { test, expect } = require('../lib/test');
const { ROLES } = require('../lib/auth');
const { seedMatrixFixtures, cleanupMatrixFixtures } = require('../lib/matrix-seed');

test.use({ storageState: ROLES.admin.storageState });

const MARK = 'e2epl1width';
// The two values the decision sets; everything else is derived from the page.
const CONTENT_LIMIT = 1760;
const MEASURE_CH = 92;
// The contents column of the help keeps its width (help.css, 18 rem).
const TOC_REM = 18;
// The help switches to text and contents side by side here (help.css).
const HELP_WIDE = 1100;

const SIZES = [
  { width: 375, height: 812 },
  { width: 768, height: 1024 },
  { width: 1280, height: 800 },
  { width: 1366, height: 768 },
  { width: 1920, height: 1080 },
  { width: 2560, height: 1440 },
];

// The pages of the brief; the ones that need a concrete object get it from the
// fixtures of the health matrix.
const PAGES = [
  ['dashboard', () => 'dashboard.php'],
  ['missions', () => 'missions.php?type=missions'],
  ['mission details', (ids) => `mission_details.php?id=${ids.missionId}`],
  ['VM list', (ids) => `vms.php?mission_id=${ids.missionId}`],
  ['VM editor', (ids) => `vm_edit.php?mission_id=${ids.missionId}&vm_id=${ids.vmId}`],
  ['deploy', () => 'deploy.php'],
  ['deploy with a mission', (ids) => `deploy.php?mission_id=${ids.missionId}&credential_esxi_id=${ids.esxiId}`],
  ['system status', () => 'system_status.php'],
  ['logs', () => 'logs.php'],
  ['package reports', () => 'package_reports.php'],
  ['packages', () => 'packages.php'],
  ['operating systems', () => 'os.php'],
  ['portgroups', () => 'vlans.php'],
  ['credentials', () => 'credentials.php'],
  ['users', () => 'users.php'],
  ['account', () => 'account.php'],
];

let seeded = null;

test.beforeAll(() => {
  cleanupMatrixFixtures(MARK);
  seeded = seedMatrixFixtures(MARK);
});

test.afterAll(() => {
  cleanupMatrixFixtures(MARK);
});

// Runs in the page: the facts every assertion below reads.
function layoutFacts(measureCh) {
  const root = document.documentElement;
  const visible = (element) => {
    if (!element || element.closest('[hidden]')) {
      return false;
    }
    const style = getComputedStyle(element);
    if (style.display === 'none' || style.visibility === 'hidden') {
      return false;
    }
    const rect = element.getBoundingClientRect();
    return rect.width > 0 && rect.height > 0;
  };
  const describe = (element) => element.tagName.toLowerCase()
    + (element.id ? '#' + element.id : '')
    + (typeof element.className === 'string' && element.className.trim() ? '.' + element.className.trim().split(/\s+/).join('.') : '');
  // The width of one "0" in the font of an element: what 1ch means there.
  const chOf = (element) => {
    const probe = document.createElement('span');
    probe.textContent = '0'.repeat(100);
    probe.style.cssText = 'position:absolute;visibility:hidden;white-space:nowrap;';
    element.appendChild(probe);
    const width = probe.getBoundingClientRect().width / 100;
    probe.remove();
    return width;
  };
  const content = document.querySelector('.content');
  const contentRect = content.getBoundingClientRect();
  const contentStyle = getComputedStyle(content);
  const panels = [...document.querySelectorAll('.panel')].filter(visible);

  // An element reaches over its card when its right edge passes the card's,
  // unless a box that clips or scrolls lies between them (a table wrapper).
  const overCard = [];
  panels.forEach((panel) => {
    const edge = panel.getBoundingClientRect().right + 0.5;
    panel.querySelectorAll('*').forEach((element) => {
      if (overCard.length >= 8 || element.closest('.panel') !== panel || !visible(element)) {
        return;
      }
      const right = element.getBoundingClientRect().right;
      if (right <= edge) {
        return;
      }
      for (let node = element.parentElement; node && node !== panel; node = node.parentElement) {
        if (getComputedStyle(node).overflowX !== 'visible') {
          return;
        }
      }
      overCard.push(`${describe(element)} +${Math.round(right - edge)}px`);
    });
  });

  // The reading measure: every paragraph and list item the rule of panels.css
  // selects carries 92ch as its limit and stays within it. A row that lifts the
  // limit on purpose (status rows, status.css R5/G31) says max-width: none.
  const prose = [...document.querySelectorAll('.panel p:is(:not([class]), .muted, .hint), .panel li')].filter(visible);
  const measureWrong = [];
  const tooLong = [];
  prose.forEach((element) => {
    const limit = getComputedStyle(element).maxWidth;
    if (limit === 'none') {
      return;
    }
    const ch = chOf(element);
    if (Math.abs(parseFloat(limit) - measureCh * ch) > 1) {
      measureWrong.push(`${describe(element)} max-width ${limit}, ${measureCh}ch = ${(measureCh * ch).toFixed(1)}px`);
    }
    if (element.getBoundingClientRect().width > measureCh * ch + 0.5) {
      tooLong.push(describe(element));
    }
  });

  // Cards stand in the content box, and the widest row of them reaches its
  // right edge: they use the width the content has.
  const innerRight = contentRect.right - parseFloat(contentStyle.paddingRight);
  const topLevel = panels.filter((panel) => !panel.parentElement.closest('.panel') && !panel.closest('.help-panel-layout'));
  const cardsRight = topLevel.length ? Math.max(...topLevel.map((panel) => panel.getBoundingClientRect().right)) : null;

  const topbar = document.querySelector('.topbar').getBoundingClientRect();
  return {
    clientWidth: root.clientWidth,
    pageOverflow: root.scrollWidth - root.clientWidth,
    contentLeft: contentRect.left,
    contentRight: contentRect.right,
    contentWidth: contentRect.width,
    innerRight,
    cardsRight,
    topbarLeft: topbar.left,
    topbarRight: topbar.right,
    overCard,
    proseCount: prose.length,
    measureWrong: measureWrong.slice(0, 5),
    tooLong: tooLong.slice(0, 5),
  };
}

function expectSound(facts, at) {
  expect(facts.pageOverflow, `${at}: the page scrolls sideways`).toBeLessThanOrEqual(0);
  expect(facts.overCard, `${at}: elements reach over their card`).toEqual([]);
  expect(facts.measureWrong, `${at}: prose without the ${MEASURE_CH}ch measure`).toEqual([]);
  expect(facts.tooLong, `${at}: prose longer than ${MEASURE_CH}ch`).toEqual([]);
  // The topbar runs from the content's left edge to the window's (unchanged).
  expect(Math.abs(facts.topbarRight - facts.clientWidth), `${at}: topbar to the right edge`).toBeLessThanOrEqual(1);
  expect(Math.abs(facts.topbarLeft - facts.contentLeft), `${at}: topbar from the content's left edge`).toBeLessThanOrEqual(1);
}

// The content fills the window beside the sidebar up to the limit; only beyond
// it a strip stays empty on the right.
function expectContentWidth(facts, at) {
  const room = facts.clientWidth - facts.contentLeft;
  expect(Math.abs(facts.contentWidth - Math.min(CONTENT_LIMIT, room)), `${at}: content width`).toBeLessThanOrEqual(1);
  const empty = facts.clientWidth - facts.contentRight;
  expect(Math.abs(empty - Math.max(0, room - CONTENT_LIMIT)), `${at}: empty strip right of the content`).toBeLessThanOrEqual(1);
}

async function settle(page) {
  await page.waitForLoadState('load');
  await page.evaluate(() => document.fonts.ready);
}

for (const [name, address] of PAGES) {
  test(`PL1: ${name} uses the width at six window sizes without breaking`, async ({ page }) => {
    const empties = {};
    for (const size of SIZES) {
      const at = `${name} ${size.width}x${size.height}`;
      await page.setViewportSize(size);
      await page.goto(address(seeded));
      await settle(page);
      const facts = await page.evaluate(layoutFacts, MEASURE_CH);
      expectSound(facts, at);
      expectContentWidth(facts, at);
      if (facts.cardsRight !== null) {
        expect(Math.abs(facts.cardsRight - facts.innerRight), `${at}: cards reach the right edge of the content`).toBeLessThanOrEqual(1);
      }
      empties[size.width] = facts.clientWidth - facts.contentRight;
    }
    // The decision in numbers: no empty strip at 1366 and 1920 px.
    expect(empties[1366], `${name}: empty strip at 1366 px`).toBeLessThanOrEqual(1);
    expect(empties[1920], `${name}: empty strip at 1920 px`).toBeLessThanOrEqual(1);
  });
}

async function tabTargets(page) {
  return page.locator('[data-tabs] [data-tab-target]').evaluateAll((tabs) => tabs.map((tab) => tab.getAttribute('data-tab-target')));
}

async function openTab(page, target) {
  const tab = page.locator(`[data-tabs] [data-tab-target="${target}"]`);
  await tab.click();
  await expect(tab).toHaveAttribute('aria-selected', 'true');
  await expect(page.locator('#' + target)).toBeVisible();
}

for (const size of SIZES) {
  const at = `${size.width}x${size.height}`;

  test(`PL1: every settings tab at ${at} uses the width without breaking`, async ({ page }) => {
    await page.setViewportSize(size);
    await page.goto('settings.php');
    await settle(page);
    const targets = await tabTargets(page);
    expect(targets.length, 'settings tabs').toBeGreaterThan(1);
    for (const target of targets) {
      await openTab(page, target);
      const facts = await page.evaluate(layoutFacts, MEASURE_CH);
      expectSound(facts, `settings ${target} ${at}`);
      expectContentWidth(facts, `settings ${target} ${at}`);
    }
  });

  test(`PL1: every help tab at ${at}, the text block in the middle and the tables without scrolling`, async ({ page }) => {
    test.slow();
    await page.setViewportSize(size);
    await page.goto('help.php');
    await settle(page);
    const targets = await tabTargets(page);
    expect(targets.length, 'help tabs').toBeGreaterThan(1);
    let tables = 0;
    for (const target of targets) {
      await openTab(page, target);
      const where = `help ${target} ${at}`;
      const facts = await page.evaluate(layoutFacts, MEASURE_CH);
      expectSound(facts, where);
      expectContentWidth(facts, where);
      const help = await page.locator('#' + target).evaluate((panel, measureCh) => {
        const layout = panel.querySelector('.help-panel-layout');
        const body = layout.querySelector('.help-panel-body');
        const toc = layout.querySelector('.help-toc');
        const layoutRect = layout.getBoundingClientRect();
        const bodyRect = body.getBoundingClientRect();
        const tocRect = toc.getBoundingClientRect();
        const gap = parseFloat(getComputedStyle(layout).columnGap);
        // The text inside each card of the text block, against the measure in
        // the font of the card's prose.
        const cards = [...body.children].filter((child) => child.classList.contains('panel') && child.getBoundingClientRect().height > 0);
        const textTooWide = [];
        cards.forEach((card) => {
          const style = getComputedStyle(card);
          const inner = card.getBoundingClientRect().width - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight) - parseFloat(style.borderLeftWidth) - parseFloat(style.borderRightWidth);
          const sample = card.querySelector('p:not([class])') || card;
          const probe = document.createElement('span');
          probe.textContent = '0'.repeat(100);
          probe.style.cssText = 'position:absolute;visibility:hidden;white-space:nowrap;';
          sample.appendChild(probe);
          const ch = probe.getBoundingClientRect().width / 100;
          probe.remove();
          if (inner > measureCh * ch + 1) {
            textTooWide.push(`${card.id || card.querySelector('h2')?.id || 'card'} ${Math.round(inner)}px > ${Math.round(measureCh * ch)}px`);
          }
        });
        const wraps = [...body.querySelectorAll('.table-wrap')].filter((wrap) => wrap.getBoundingClientRect().height > 0);
        return {
          side: tocRect.left >= bodyRect.right,
          rootFont: parseFloat(getComputedStyle(document.documentElement).fontSize),
          layoutWidth: layoutRect.width,
          bodyWidth: bodyRect.width,
          tocWidth: tocRect.width,
          gap,
          leftRoom: bodyRect.left - layoutRect.left,
          rightRoom: layoutRect.right - tocRect.right,
          textTooWide,
          tables: wraps.length,
          scrolling: wraps.filter((wrap) => wrap.scrollWidth > wrap.clientWidth + 1).map((wrap) => wrap.querySelector('table')?.closest('[id]')?.id || 'table'),
        };
      }, MEASURE_CH);
      tables += help.tables;
      expect(help.textTooWide, `${where}: help text wider than ${MEASURE_CH}ch`).toEqual([]);
      if (size.width >= HELP_WIDE) {
        expect(help.side, `${where}: contents beside the text`).toBe(true);
        expect(Math.abs(help.tocWidth - TOC_REM * help.rootFont), `${where}: contents keep ${TOC_REM} rem`).toBeLessThanOrEqual(0.5);
        // Text and contents stand in the middle: the room left over is split
        // evenly, and it is what the text and the contents do not take.
        const free = help.layoutWidth - help.bodyWidth - help.gap - help.tocWidth;
        expect(Math.abs(help.leftRoom - help.rightRoom), `${where}: as much room left of the text as right of the contents`).toBeLessThanOrEqual(1);
        expect(Math.abs(help.leftRoom - free / 2), `${where}: the room is what text and contents leave`).toBeLessThanOrEqual(1);
      }
      if (size.width >= 1366) {
        expect(help.scrolling, `${where}: help tables that scroll sideways`).toEqual([]);
      }
    }
    expect(tables, `help ${at}: tables found`).toBeGreaterThan(0);
  });
}

test('PL1: the sign-in page stays in the middle and never scrolls sideways', async ({ browser }) => {
  const context = await browser.newContext({ storageState: { cookies: [], origins: [] } });
  try {
    const page = await context.newPage();
    for (const size of SIZES) {
      await page.setViewportSize(size);
      await page.goto('login.php');
      await settle(page);
      const facts = await page.evaluate(() => {
        const card = document.querySelector('form').closest('.panel, .login-card, main').getBoundingClientRect();
        const root = document.documentElement;
        return { overflow: root.scrollWidth - root.clientWidth, left: card.left, right: root.clientWidth - card.right };
      });
      expect(facts.overflow, `sign-in ${size.width}: page scrolls sideways`).toBeLessThanOrEqual(0);
      expect(Math.abs(facts.left - facts.right), `sign-in ${size.width}: card in the middle`).toBeLessThanOrEqual(1);
    }
  } finally {
    await context.close();
  }
});

// N2 (PL1): below 861 px the sidebar stands above the content as a head bar in
// one column of the shell grid. The shell is at least as high as the window, so
// on a short page there is free height, and it belongs under the content: the
// head bar is as high as its own content at every window height, closed and
// open. Above 860 px the sidebar keeps the full window height.
const NARROW_WIDTHS = [860, 768];
const HEIGHTS = [1000, 1600];
const SHELL_PAGES = [
  ['account', 'account.php'],
  ['missions', 'missions.php?type=missions'],
];

function shellFacts() {
  const side = document.querySelector('.sidebar');
  const height = side.getBoundingClientRect().height;
  // What the content asks for: the same element, not stretched by the grid.
  const before = side.style.alignSelf;
  side.style.alignSelf = 'start';
  const own = side.getBoundingClientRect().height;
  side.style.alignSelf = before;
  const top = (el) => el.getBoundingClientRect().top + window.scrollY;
  const sideTop = top(side);
  return {
    height,
    own,
    sideBottom: sideTop + height,
    sideTop,
    mainTop: top(document.querySelector('.app-main')),
    topbarTop: top(document.querySelector('.topbar')),
    windowHeight: window.innerHeight,
    pageHeight: document.documentElement.scrollHeight,
  };
}

for (const [name, address] of SHELL_PAGES) {
  test(`PL1 N2: on ${name} below 861 px the head bar is as high as its content and the free height lies under the content`, async ({ page }) => {
    let freeSeen = false;
    for (const width of NARROW_WIDTHS) {
      for (const open of [false, true]) {
        const heights = [];
        for (const height of HEIGHTS) {
          const at = `${name} ${width}x${height}${open ? ' menu open' : ''}`;
          await page.setViewportSize({ width, height });
          await page.goto(address);
          await settle(page);
          if (open) {
            await page.locator('[data-nav-toggle]').click();
            await expect(page.locator('.sidebar')).toHaveClass(/nav-open/);
          }
          const facts = await page.evaluate(shellFacts);
          if (facts.pageHeight <= facts.windowHeight) {
            freeSeen = true;
          }
          expect(Math.abs(facts.height - facts.own), `${at}: head bar ${facts.height} px, its content ${facts.own} px`).toBeLessThanOrEqual(0.5);
          expect(Math.abs(facts.mainTop - facts.sideBottom), `${at}: content right under the head bar`).toBeLessThanOrEqual(0.5);
          expect(Math.abs(facts.topbarTop - facts.mainTop), `${at}: topbar at the top of the content`).toBeLessThanOrEqual(0.5);
          heights.push(facts.height);
        }
        expect(Math.abs(heights[0] - heights[1]), `${name} ${width}${open ? ' menu open' : ''}: head bar ${heights.join(' / ')} px at ${HEIGHTS.join(' / ')} px window height`).toBeLessThanOrEqual(0.5);
      }
    }
    if (name === 'account') {
      // The case only proves something if the window has height to spare.
      expect(freeSeen, `${name}: the page is shorter than a ${HEIGHTS[1]} px window`).toBe(true);
    }
  });
}

test('PL1 N2: above 860 px the sidebar keeps the full window height at every window height', async ({ page }) => {
  for (const height of HEIGHTS) {
    const at = `account 1280x${height}`;
    await page.setViewportSize({ width: 1280, height });
    await page.goto('account.php');
    await settle(page);
    const facts = await page.evaluate(shellFacts);
    expect(Math.abs(facts.height - facts.windowHeight), `${at}: sidebar ${facts.height} px`).toBeLessThanOrEqual(0.5);
    expect(Math.abs(facts.sideTop), `${at}: sidebar at the top`).toBeLessThanOrEqual(0.5);
    expect(Math.abs(facts.mainTop), `${at}: content at the top`).toBeLessThanOrEqual(0.5);
    expect(Math.abs(facts.topbarTop), `${at}: topbar at the top`).toBeLessThanOrEqual(0.5);
  }
});
