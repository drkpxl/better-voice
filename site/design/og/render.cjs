// Renders card.html to the link preview (1200x630) and a square social image (1080x1080).
// node site/design/og/render.cjs  (from the repo root)
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');
const dir = process.env.HOME + '/Library/Caches/ms-playwright';
const exe = fs.readdirSync(dir).filter(d => d.startsWith('chromium-')).sort()
  .map(d => `${dir}/${d}/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing`).pop();
const card = 'file://' + path.resolve(__dirname, 'card.html');
(async () => {
  const b = await chromium.launch({ executablePath: exe });
  for (const [v, w, h, out] of [['og', 1200, 630, 'og.png'], ['sq', 1080, 1080, 'share-square.png']]) {
    const p = await b.newPage({ viewport: { width: w, height: h }, deviceScaleFactor: 1 });
    await p.goto(`${card}?v=${v}`, { waitUntil: 'networkidle' });
    await p.waitForTimeout(300);
    await p.screenshot({ path: path.resolve(__dirname, out) });
    const overflow = await p.evaluate(() => [document.body.scrollWidth, document.body.scrollHeight]);
    console.log(out, 'content', overflow.join('x'));
  }
  await b.close();
})();
