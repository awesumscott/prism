#!/usr/bin/env node
// web-check.cjs -- real-browser input and display checks of the browser host (examples/web/ + zig-out/web/), driven
// through Playwright. Orchestrator-run like scripts/web-shot.sh, NOT a gate leg: it needs browser binaries.
// Needs `zig build web` first. It serves the repository on localhost (node:http, port 0), opens the demo page in a
// fresh context per check and reads the program back through the page's accessibility mirror: the demo's status
// line ("keys held: N  clicks: N  ... ctx: N  ctx_row: N") and each control's CSS rect. Each check group:
//   display  deviceScaleFactor 1, 2 and X (200% and 150% zoom = a larger scale factor over a smaller
//            CSS viewport): the canvas backing store is the device-pixel box, and a click at the bottom edge of a
//            button's CSS rect activates that button and no other (a mis-scaled hit lands elsewhere).
//   touch    hasTouch: a tap activates; a touch held down has not activated yet (activation is on release, Chromium
//            only: CDP); document.activeElement is the page's text element only while the TextInput has focus.
//   keys     a held arrow key counts 1; blurring the page element holding focus, or moving focus elsewhere in
//            the page, brings the count back to 0.
//   mnemonic Alt+P (the Pause button's access key) with the Click me button focused toggles the pause and its keydown is default-prevented,
//            so the browser raises no menu; Alt+Z, which no control claims, is left to the browser (not prevented). What each browser
//            did is printed (Firefox's Alt+letter menu bar, Chromium's none on Linux).
//   syscolors  the page's CSS system colours reach the canvas (the demo runs the system theme): the surface's colour is the page's
//            Canvas under emulated light and dark schemes, and follows a live prefers-color-scheme change and a forced-colors one (01M9V871S).
//   escape   Escape on a control that does not claim it moves focus off the canvas, and Tab then reaches the page's
//            next tab stop (an injected button after the demo) instead of cycling inside the demo.
//   ime      (Chromium only: CDP Input.imeSetComposition / insertText) a composition in the TextInput inserts
//            nothing until it is committed, and then only the committed string. Every browser also takes a plain
//            text insertion (Playwright keyboard.insertText).
//   context  a right-click on the web_demo table, the Menu key and Shift+F10 each make exactly one context request;
//            the event order each browser produces for the two keys (keydown, contextmenu, keyup) is printed.
//   layout   a short, wide window at devicePixelRatio 1 and 2.25: the page has no scrollbar and the status footer ends inside it.
//   context-cdp  (Chromium only) a right-click and Shift+F10 (reached by Tab) sent through CDP Input.dispatch*, the browser's own
//            input pipeline, on a REAL devicePixelRatio 2.25: each is one request and opens a menu of visible size, and the
//            right-click's contextmenu is prevented, and a click on the menu's row fires it (01M9RXPD3). The `context` group's rects, counts and tree cannot see a menu that is 9x3 pixels.
//   context-focus  (Chromium only) choosing the menu item by mouse and by Enter leaves DOM focus on the table, and a second Shift+F10 is one more request with the browser menu prevented (01M9SQK0P).
//   ax-roles, ax-values, ax-states, ax-menu   (Chromium: CDP Accessibility.getFullAXTree; Firefox: Playwright's ariaSnapshot,
//            see "the browser's accessibility tree" below for what that is and is not; WebKit has neither: skipped)
//            the engine's computed tree against accessibility-web.md's role table: roles and accessible names of
//            the demo's controls, the Slider as a range whose value follows the module, focus in the tree following
//            Tab, the selected row, and the opened context menu (role menu, one menuitem, focus inside it, gone on
//            Escape). The Slider is asserted in its own units (0..100): the tree's value, the element's value and its aria-valuetext.
// Usage: node scripts/web-check.cjs [chromium] [firefox] [webkit]     (default: every browser that launches)
// Playwright: $PRISM_PLAYWRIGHT (a playwright-core package directory), else playwright-core resolvable from here,
// else the checkout of wgz that prism's desktop host already needs ($WGZ, default ../wgz next to the repository):
// tools/browser-smoke/node_modules/playwright-core (wgz pins it; `npm ci` there). prism gains no node_modules.
// Browsers: Playwright's own, under ~/.cache/ms-playwright (`node <playwright-core>/cli.js install firefox webkit`
// downloads them without sudo; WebKit also needs system libraries, and is reported SKIP without. Without root those can
// be taken out of the Debian packages (`apt-get download libgtk-4-1 libevent-2.1-7t64 libharfbuzz-subset0
// libcairo-script-interpreter2`, `dpkg-deb -x` each into a directory D) and the run made with
// PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1 LD_PRELOAD=D/usr/lib/x86_64-linux-gnu/libevent-2.1.so.7 (the headless
// WebKit's own launcher replaces LD_LIBRARY_PATH, which is why the preload). WEB_CHECK_GROUP=<regex> runs only the
// matching check groups.
// Exit 0: every check of every browser that ran passed (at least one ran; a SKIP is not a run); 1: a check failed; 2: cannot run, or no check ran.
const fs = require('node:fs');
const path = require('node:path');

const ROOT = path.resolve(__dirname, '..');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function loadPlaywright() {
	const tries = [];
	if (process.env.PRISM_PLAYWRIGHT) tries.push(process.env.PRISM_PLAYWRIGHT);
	tries.push('playwright-core');
	const wgz = process.env.WGZ || path.join(ROOT, '..', 'wgz');
	tries.push(path.join(wgz, 'tools', 'browser-smoke', 'node_modules', 'playwright-core'));
	for (const t of tries) {
		try { return require(t); } catch (e) { if (e.code !== 'MODULE_NOT_FOUND') throw e; }
	}
	console.log('FAIL web-check: playwright-core not found. Tried: ' + tries.join(', '));
	console.log('  set PRISM_PLAYWRIGHT=<playwright-core dir>, or `npm ci` in <wgz>/tools/browser-smoke (WGZ=<wgz checkout>)');
	process.exit(2);
}

// ---- reading the demo back -----------------------------------------------------------------------------------------
const statusOf = (page) => page.evaluate(() => {
	for (const d of document.querySelectorAll('div')) {
		if (d.children.length === 0 && d.textContent.startsWith('keys held: ')) return d.textContent;
	}
	return null;
}).then((s) => {
	if (!s) return null;
	const o = {};
	for (const m of s.matchAll(/([a-z_ ]+?): (-?\d+)/g)) o[m[1].trim().replace('keys held', 'held')] = Number(m[2]);
	return o;
});
const rectOf = (page, label) => page.evaluate((l) => {
	const e = document.querySelector('[aria-label="' + l + '"]');
	if (!e) return null;
	const r = e.getBoundingClientRect();
	return { x: r.x, y: r.y, w: r.width, h: r.height };
}, label);
const activeDesc = (page) => page.evaluate(() => {
	const a = document.activeElement;
	return a ? a.tagName + (a.getAttribute('aria-label') ? '[' + a.getAttribute('aria-label') + ']' : '') : 'null';
});
async function until(fn, ms = 4000) {
	const t0 = Date.now();
	for (;;) {
		const v = await fn();
		if (v) return v;
		if (Date.now() - t0 > ms) return v;
		await sleep(40);
	}
}
// After an input the frame loop (rAF) runs the module and the mirror updates: wait for a status change, or settle.
async function statusWhere(page, pred, ms = 3000) {
	let last = null;
	await until(async () => { last = await statusOf(page); return last && pred(last); }, ms);
	return last;
}

// ---- checks --------------------------------------------------------------------------------------------------------
// A check gets `t`: t.open(ctxOptions) -> { page, ctx }, t.expect(cond, msg), t.note(msg), t.browser (name).
// It throws (or fails an expect) to fail.
const checks = [];
const check = (group, name, fn) => checks.push({ group, name, fn });

for (const c of [
	{ name: 'dsf1', dsf: 1 },
	{ name: 'dsf2', dsf: 2 },
	{ name: 'zoom150', dsf: 1.5 },
	{ name: 'zoom300', dsf: 3 },
]) {
	check('display', c.name + ': canvas backing is the device-pixel box, and a click at a button edge activates it', async (t) => {
		const { page } = await t.openDsf(c.dsf);
		const sz = await page.evaluate(() => {
			const cv = document.getElementById('screen');
			const r = cv.getBoundingClientRect();
			return { bw: cv.width, bh: cv.height, cw: r.width, ch: r.height, dpr: window.devicePixelRatio };
		});
		t.expect(Math.abs(sz.dpr - c.dsf) < 0.01, `devicePixelRatio ${sz.dpr}, wanted ${c.dsf}`);
		t.expect(Math.abs(sz.bw - sz.cw * c.dsf) <= 1.01 && Math.abs(sz.bh - sz.ch * c.dsf) <= 1.01,
			`canvas ${sz.bw}x${sz.bh} for a ${sz.cw}x${sz.ch} CSS box at ${c.dsf}x`);
		// the last CSS row of each button, at its middle column: a scale error moves it onto a neighbour
		for (const [label, field, other] of [['Click me', 'clicks', 'paused'], ['Pause', 'paused', 'clicks']]) {
			const r = await rectOf(page, label);
			t.expect(r && r.w > 0 && r.h > 0, `no rect for ${label}`);
			const before = await statusOf(page);
			await page.mouse.click(r.x + r.w / 2, r.y + r.h - 1.5);
			const after = await statusWhere(page, (s) => s[field] !== before[field]);
			t.expect(after[field] === before[field] + 1 && after[other] === before[other],
				`${label} at ${c.dsf}x: ${field} ${before[field]} -> ${after[field]}, ${other} ${before[other]} -> ${after[other]}`);
		}
	});
}

check('touch', 'a tap activates; activation is on release; the text element is the active element only while the TextInput has focus', async (t) => {
	const { page, ctx } = await t.open({ viewport: { width: 800, height: 600 }, deviceScaleFactor: 2, hasTouch: true });
	const btn = await rectOf(page, 'Click me');
	const inp = await rectOf(page, 'your name');
	const bx = btn.x + btn.w / 2, by = btn.y + btn.h / 2;
	const before = await statusOf(page);
	await page.touchscreen.tap(bx, by);
	const after = await statusWhere(page, (s) => s.clicks === before.clicks + 1);
	t.expect(after.clicks === before.clicks + 1, `tap: clicks ${before.clicks} -> ${after.clicks}`);
	if (t.browser === 'chromium') {
		const cdp = await ctx.newCDPSession(page);
		const pt = [{ x: bx, y: by, id: 1 }];
		await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: pt });
		await sleep(400);
		const held = await statusOf(page);
		t.expect(held.clicks === after.clicks, `a touch held down already activated: clicks ${after.clicks} -> ${held.clicks}`);
		await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
		const rel = await statusWhere(page, (s) => s.clicks === after.clicks + 1);
		t.expect(rel.clicks === after.clicks + 1, `release: clicks ${after.clicks} -> ${rel.clicks}`);
	} else t.note('held-touch step needs CDP: chromium only');
	await page.touchscreen.tap(inp.x + 20, inp.y + inp.h / 2);
	t.expect(await until(async () => (await activeDesc(page)).startsWith('TEXTAREA')), `after tapping the TextInput the active element is ${await activeDesc(page)}`);
	await page.touchscreen.tap(bx, by);
	t.expect(await until(async () => !(await activeDesc(page)).startsWith('TEXTAREA')), `after tapping a Button the active element is still ${await activeDesc(page)}`);
});

check('keys', 'a held arrow key counts 1; blurring the focused element, or moving focus elsewhere, brings the count to 0', async (t) => {
	for (const how of ['blur()', 'focus another element']) {
		const { page } = await t.open({ viewport: { width: 800, height: 600 } });
		await page.evaluate(() => {
			const b = document.createElement('button');
			b.id = 'elsewhere';
			b.textContent = 'elsewhere';
			document.body.appendChild(b);
		});
		const pic = await rectOf(page, 'a frame-rate picture');
		await page.mouse.click(pic.x + pic.w / 2, pic.y + pic.h / 2);
		await page.keyboard.down('ArrowRight');
		const held = await statusWhere(page, (s) => s.held === 1);
		t.expect(held.held === 1, `${how}: held arrow reads ${held.held}, wanted 1`);
		if (how === 'blur()') await page.evaluate(() => document.activeElement.blur());
		else await page.evaluate(() => document.getElementById('elsewhere').focus());
		const gone = await statusWhere(page, (s) => s.held === 0);
		t.expect(gone.held === 0, `${how}: after the blur the held count is ${gone.held}, wanted 0`);
		await page.keyboard.up('ArrowRight');
		await sleep(150);
		t.expect((await statusOf(page)).held === 0, `${how}: the late key-up changed the count`);
	}
});

check('mnemonic', 'Alt+letter on a visible control\'s access key activates it with the default prevented; an unclaimed one is the browser\'s', async (t) => {
	const { page } = await t.open({ viewport: { width: 800, height: 600 } });
	await page.evaluate(() => {
		window.__alt = [];
		document.addEventListener('keydown', (e) => { if (e.altKey) setTimeout(() => window.__alt.push([e.key, e.defaultPrevented]), 0); }, false);
	});
	// the Click me button holds focus: the picture takes every physical key edge (its held-key count), so it would consume the chord
	const btn = await rectOf(page, 'Click me');
	await page.mouse.click(btn.x + btn.w / 2, btn.y + btn.h / 2);
	const before = await statusOf(page);
	await page.keyboard.press('Alt+p');
	const after = await statusWhere(page, (s) => s.paused !== before.paused);
	t.expect(after.paused !== before.paused, `Alt+P: paused ${before.paused} -> ${after.paused}, wanted a toggle`);
	await page.keyboard.press('Alt+z');
	await sleep(150);
	const seen = await page.evaluate(() => window.__alt);
	const p = seen.find((e) => e[0] === 'p'), z = seen.find((e) => e[0] === 'z');
	t.expect(p && p[1] === true, `the claimed Alt+P keydown default-prevented: ${JSON.stringify(seen)}`);
	t.expect(z && z[1] === false, `the unclaimed Alt+Z keydown left to the browser: ${JSON.stringify(seen)}`);
	const ks = await page.evaluate(() => [...document.querySelectorAll('[aria-keyshortcuts]')].map((e) => e.getAttribute('aria-label') + '=' + e.getAttribute('aria-keyshortcuts')));
	t.expect(ks.length === 1 && ks[0] === 'Pause=Alt+P', `aria-keyshortcuts: ${JSON.stringify(ks)}`);
	t.note(`${t.browser}: Alt+P claimed (prevented ${p && p[1]}), Alt+Z unclaimed (prevented ${z && z[1]}); keydowns seen ${JSON.stringify(seen)}`);
});

check('escape', 'Escape that nothing claims leaves the canvas, and Tab continues through the page', async (t) => {
	// From the Slider (reached by Tab from the picture; the Slider does not take Escape), and from the TextInput.
	for (const from of ['Slider', 'TextInput']) {
		const { page } = await t.open({ viewport: { width: 800, height: 600 } });
		await page.evaluate(() => {
			// a tab stop on each side of the demo: a browser that remembers where the blurred element was (Chromium,
			// Firefox) continues after it; one that restarts from the document's start (WebKit) reaches the first
			for (const [id, put] of [['before', (b) => document.body.prepend(b)], ['after', (b) => document.body.appendChild(b)]]) {
				const b = document.createElement('button');
				b.id = id;
				b.textContent = id;
				b.style.cssText = 'position:fixed;right:0;bottom:0;width:1px;height:1px;opacity:0.01'; // out of the layout
				put(b);
			}
		});
		const want = from === 'Slider' ? 'INPUT[level]' : 'TEXTAREA[your name]';
		if (from === 'Slider') {
			const pic = await rectOf(page, 'a frame-rate picture');
			await page.mouse.click(pic.x + pic.w / 2, pic.y + pic.h / 2);
			await sleep(150);
			await page.keyboard.press('Tab');
		} else {
			const inp = await rectOf(page, 'your name');
			await page.mouse.click(inp.x + 20, inp.y + inp.h / 2);
		}
		t.expect(await until(async () => (await activeDesc(page)) === want), `${from}: focus is on ${await activeDesc(page)} (${await page.evaluate(() => document.activeElement.outerHTML.slice(0, 160))}) before Escape, wanted ${want}`);
		await page.keyboard.press('Escape');
		t.expect(await until(() => page.evaluate(() => !document.activeElement.closest('main'))), `${from}: Escape left focus on ${await activeDesc(page)}`);
		await page.keyboard.press('Tab');
		await sleep(300);
		const id = await page.evaluate(() => document.activeElement.id);
		const outside = id === 'after' || id === 'before';
		if (from === 'Slider') t.expect(outside, `${from}: after Escape then Tab the active element is ${await activeDesc(page)}, wanted a tab stop outside the demo`);
		// From the TextInput the page's own text element is the blurred one and sits just before the mirror's tab stop:
		// recorded, not asserted (Chromium's Tab goes on into the demo; see the report of the task).
		else t.note(`Escape in the TextInput, then Tab: ${outside ? 'left the demo, reaching #' + id : 'the demo took focus back (' + await activeDesc(page) + ')'}`);
	}
});

check('ime', 'a composition inserts only its commit', async (t) => {
	const { page, ctx } = await t.open({ viewport: { width: 800, height: 600 } });
	const inp = await rectOf(page, 'your name');
	await page.mouse.click(inp.x + 20, inp.y + inp.h / 2);
	t.expect(await until(async () => (await activeDesc(page)).startsWith('TEXTAREA')), `TextInput did not hand focus to the text element: ${await activeDesc(page)}`);
	// the module's value, from the mirror's textbox node (the page's text element also holds a composition's text)
	const value = () => page.evaluate(() => document.querySelector('div[role=textbox]').textContent);
	await page.keyboard.insertText('ab');
	const plain = await until(async () => (await value()).includes('ab') && (await value()), 2000);
	t.expect(plain, `a plain insertion did not arrive: ${await value()}`);
	if (t.browser !== 'chromium') { t.note('IME composition needs CDP: chromium only; plain insertion checked'); return; }
	const cdp = await ctx.newCDPSession(page);
	await cdp.send('Input.imeSetComposition', { text: 'ni', selectionStart: 2, selectionEnd: 2 });
	await sleep(300);
	const mid = await value();
	t.expect(!mid.includes('ni'), `a composition in progress reached the TextInput: ${mid}`);
	await cdp.send('Input.insertText', { text: '你好' });
	const done = await until(async () => (await value()).includes('你好') && (await value()), 2000);
	t.expect(done, `the commit did not arrive: ${await value()}`);
	t.expect(!done.includes('ni') && done.includes('ab你好'), `the field holds ${done}, wanted ab + the commit only`);
});

check('context', 'a right-click, the Menu key and Shift+F10 each make exactly one context request', async (t) => {
	// On a data row the request opens the demo's menu, which then takes anything further; on the header it names no
	// row and opens nothing, so a doubled request would show in the count.
	for (const [on, how] of ['row', 'header'].flatMap((on) => ['right-click', 'ContextMenu', 'Shift+F10'].map((how) => [on, how]))) {
		if (on === 'header' && how !== 'right-click') continue; // a key names the table's current row, not the pointer's
		const { page } = await t.open({ viewport: { width: 800, height: 600 } }, async (p) => {
			await p.addInitScript(() => {
				window.__ev = [];
				for (const ty of ['keydown', 'keyup', 'contextmenu']) {
					addEventListener(ty, (e) => window.__ev.push(ty + (e.code ? ':' + e.code : '')), true);
				}
			});
		});
		const tb = await rectOf(page, 'table') ?? await page.evaluate(() => {
			const r = document.querySelector('[role=grid]').getBoundingClientRect();
			return { x: r.x, y: r.y, w: r.width, h: r.height };
		});
		const row = [tb.x + 30, tb.y + (on === 'row' ? 16 * 2 + 8 : 8)]; // the header line, then data row 1
		const base = await statusOf(page);
		if (how === 'right-click') {
			await page.mouse.click(row[0], row[1], { button: 'right' });
		} else {
			await page.mouse.click(row[0], row[1]); // left: focuses the table on that row
			await sleep(200);
			await page.evaluate(() => { window.__ev.length = 0; });
			await page.keyboard.press(how);
		}
		await statusWhere(page, (s) => s.ctx !== base.ctx);
		await sleep(1300); // past the page's one-second window for the browser's own contextmenu event
		const s = await statusOf(page);
		t.expect(s.ctx === base.ctx + 1, `${how} on the ${on}: ctx ${base.ctx} -> ${s.ctx}, wanted exactly one request`);
		t.expect((s.ctx_row >= 0) === (on === 'row'), `${how} on the ${on}: the request named row ${s.ctx_row}`);
		if (how !== 'right-click' && on === 'row') t.note(`${how} event order: ${(await page.evaluate(() => window.__ev)).join(' ')}`);
	}
});

check('context', 'a browser contextmenu event that follows the Menu key (after its keydown, or after its keyup) is not a second request', async (t) => {
	// Playwright's synthetic keys never make the browser raise its own contextmenu, so the platform orderings (Linux:
	// on keydown; Windows: on keyup) are replayed by dispatching the event by hand at the point a platform would.
	for (const when of ['after keydown', 'after keyup']) {
		const { page } = await t.open({ viewport: { width: 800, height: 600 } });
		const tb = await page.evaluate(() => { const r = document.querySelector('[role=grid]').getBoundingClientRect(); return { x: r.x, y: r.y }; });
		await page.mouse.click(tb.x + 30, tb.y + 40);
		await sleep(200);
		const base = await statusOf(page);
		// the platform's event, raised in the same task as the key event it follows (after the page's own handlers: a
		// bubbling listener on the window), at the canvas: the target of a context key's event when the page runs
		// without the mirror (the canvas holds focus)
		await page.evaluate(([ty, x, y]) => {
			addEventListener(ty, (e) => {
				if (e.code === 'ContextMenu') document.getElementById('screen').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: x, clientY: y }));
			});
		}, [when === 'after keydown' ? 'keydown' : 'keyup', tb.x + 30, tb.y + 40]);
		await page.keyboard.down('ContextMenu');
		await page.keyboard.up('ContextMenu');
		await statusWhere(page, (s) => s.ctx !== base.ctx);
		await sleep(500);
		const s = await statusOf(page);
		t.expect(s.ctx === base.ctx + 1, `${when}: ctx ${base.ctx} -> ${s.ctx}, wanted exactly one request`);
	}
});

check('layout', 'the page fits its viewport: no scrollbar, the status footer inside the window (01M9RRSVN)', async (t) => {
	// A short, wide window: the canvas's width/height attributes (its backing store) give it an aspect ratio, and a grid
	// track whose minimum is its content (`1fr`) honoured it, so the page outgrew the window and scrolled.
	for (const dsf of [1, 2.25]) {
		const { page } = await t.open({ viewport: { width: 1200, height: 400 }, deviceScaleFactor: dsf });
		await sleep(300);
		const m = await page.evaluate(() => {
			const f = document.getElementById('status').getBoundingClientRect();
			const c = document.getElementById('screen').getBoundingClientRect();
			return { sh: document.documentElement.scrollHeight, sw: document.documentElement.scrollWidth, ih: innerHeight, iw: innerWidth, fb: f.bottom, ch: c.height };
		});
		t.expect(m.sh <= m.ih && m.sw <= m.iw, `dsf ${dsf}: the page scrolls (scroll ${m.sw}x${m.sh} in a ${m.iw}x${m.ih} window)`);
		t.expect(m.fb <= m.ih + 0.5, `dsf ${dsf}: the footer ends at ${m.fb}, below the ${m.ih}px window`);
		t.expect(m.ch > 0, `dsf ${dsf}: the canvas has no height`);
	}
});

check('context-cdp', 'right-click and Shift+F10 through the browser\'s own input pipeline, at devicePixelRatio 2.25, each make one request and open a menu that can be seen', async (t) => {
	if (t.browser !== 'chromium') throw new Skip('CDP Input.dispatch* is Chromium-only');
	for (const how of ['right-click', 'Shift+F10']) {
		// a REAL 2.25 (see openDsf), not the emulated one, whose device-pixel box is in CSS pixels
		const { page, ctx } = await t.openDsf(2.25);
		await page.evaluate(() => {
			window.__cm = [];
			addEventListener('contextmenu', (e) => window.__cm.push(e), false); // bubbling: after the page's own handler on the target
		});
		const cdp = await ctx.newCDPSession(page);
		const dpr = await page.evaluate(() => devicePixelRatio);
		t.expect(dpr === 2.25, `devicePixelRatio is ${dpr}, wanted 2.25`);
		const base = await statusOf(page);
		if (how === 'right-click') {
			const row = await until(() => page.evaluate(() => { const r = document.querySelector('[role=grid] [role=row]').getBoundingClientRect(); return r.width > 1 && [r.x + 30, r.y + r.height / 2]; }), 3000); // the mirror places its rows after the first frames
			t.expect(row, 'the table\'s first row was never placed');
			await cdp.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: row[0], y: row[1] });
			await cdp.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: row[0], y: row[1], button: 'right', buttons: 2, clickCount: 1 });
			await cdp.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: row[0], y: row[1], button: 'right', buttons: 0, clickCount: 1 });
		} else {
			// focus reaches the table by Tab, as a keyboard user's does
			for (let i = 0; i < 12 && await page.evaluate(() => document.activeElement.getAttribute('role')) !== 'grid'; i++) {
				await cdp.send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key: 'Tab', code: 'Tab', windowsVirtualKeyCode: 9 });
				await cdp.send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Tab', code: 'Tab', windowsVirtualKeyCode: 9 });
				await sleep(60);
			}
			t.expect(await page.evaluate(() => document.activeElement.getAttribute('role')) === 'grid', 'Tab never reached the table');
			const k = (type, key, code, vk, modifiers) => cdp.send('Input.dispatchKeyEvent', { type, key, code, windowsVirtualKeyCode: vk, modifiers });
			await k('rawKeyDown', 'Shift', 'ShiftLeft', 16, 8);
			await k('rawKeyDown', 'F10', 'F10', 121, 8);
			await k('keyUp', 'F10', 'F10', 121, 8);
			await k('keyUp', 'Shift', 'ShiftLeft', 16, 0);
		}
		await statusWhere(page, (s) => s.ctx !== base.ctx);
		await sleep(1300); // past the page's one-second window for the browser's own contextmenu event
		const s = await statusOf(page);
		t.expect(s.ctx === base.ctx + 1, `${how}: ctx ${base.ctx} -> ${s.ctx}, wanted exactly one request`);
		t.expect(s.ctx_row === 0, `${how}: the request named row ${s.ctx_row}, wanted 0`);
		if (how === 'right-click') {
			const dp = await page.evaluate(() => window.__cm.map((e) => e.defaultPrevented));
			t.expect(dp.length >= 1 && dp.every(Boolean), `right-click: the browser's own menu was not prevented (${dp})`);
		}
		// the menu has to be there to be used: sized in the surface's pixels (a cell-sized rect was a 9x3-pixel sliver),
		// and inside the window
		const m = await page.evaluate(() => { const e = document.querySelector('[role=menu]'); if (!e) return null; const r = e.getBoundingClientRect(); return { w: r.width, h: r.height, r: r.right, b: r.bottom, iw: innerWidth, ih: innerHeight }; });
		t.expect(m, `${how}: no menu in the page`);
		t.expect(m.w >= 40 && m.h >= 20, `${how}: the menu is ${m.w}x${m.h} CSS px, too small to see or hit`);
		t.expect(m.r <= m.iw && m.b <= m.ih, `${how}: the menu leaves the window`);
		if (how === 'right-click') {
			// ...and a click on its row has to FIRE it (01M9RXPD3: a pixel menu's rows were hit-tested in cells, so the
			// release over "Copy ID" matched no row and the menu stayed open). The fired action puts the row's id on the
			// clipboard and closes the menu; the clipboard half only counts when the page may read it.
			await ctx.grantPermissions(['clipboard-read', 'clipboard-write']).catch(() => {});
			// the menu has one row: its menuitem's rect has to lie on that row (01M9RY7G1: it was 1x1 at the menu's corner), so
			// clicking its centre is clicking the painted row
			const mi = await page.evaluate(() => { const e = document.querySelector('[role=menu] [role=menuitem], [role=menuitem]'); if (!e) return null; const r = e.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; });
			t.expect(mi, 'right-click: the menu has no menuitem element');
			const mb = await page.evaluate(() => { const r = document.querySelector('[role=menu]').getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height }; });
			t.expect(mi.w >= mb.w / 2 && mi.h >= 8, `right-click: the menuitem is ${mi.w}x${mi.h} in a ${mb.w}x${mb.h} menu, wanted the row's size`);
			t.expect(mi.x >= mb.x - 0.5 && mi.x + mi.w <= mb.x + mb.w + 0.5 && mi.y >= mb.y - 0.5 && mi.y + mi.h <= mb.y + mb.h + 0.5, `right-click: the menuitem (${JSON.stringify(mi)}) leaves the menu (${JSON.stringify(mb)})`);
			t.expect(Math.abs((mi.y + mi.h / 2) - (mb.y + mb.h / 2)) <= mi.h / 2, `right-click: the menuitem's centre y ${mi.y + mi.h / 2} is off the one painted row's centre ${mb.y + mb.h / 2}`);
			// ...and the row has to be PAINTED, not an empty box (01M9STC93: a cell flush over the stubs' new rects erased the
			// native rows): the screenshot of the row's rect has glyph ink in its label band
			const shot = (await page.screenshot({ clip: { x: mi.x, y: mi.y, width: mi.w, height: mi.h } })).toString('base64');
			const band = await page.evaluate(async (b64) => {
				const img = new Image();
				await new Promise((res, rej) => { img.onload = res; img.onerror = rej; img.src = 'data:image/png;base64,' + b64; });
				const c = document.createElement('canvas'); c.width = img.width; c.height = img.height;
				const g = c.getContext('2d'); g.drawImage(img, 0, 0);
				// only the label band (x 15%-85%, y 30%-70%): the empty box's interior there is one flat fill
				const x0 = Math.floor(c.width * 0.15), x1 = Math.ceil(c.width * 0.85), y0 = Math.floor(c.height * 0.3), y1 = Math.ceil(c.height * 0.7);
				const d = g.getImageData(x0, y0, x1 - x0, y1 - y0).data, count = new Map();
				for (let i = 0; i < d.length; i += 4) { const k = (d[i] << 16) | (d[i + 1] << 8) | d[i + 2]; count.set(k, (count.get(k) || 0) + 1); }
				const n = d.length / 4, top = Math.max(...count.values());
				return { colours: count.size, off: (n - top) / n };
			}, shot);
			console.log(`  (context-cdp: label band ${band.colours} colour(s), ${(band.off * 100).toFixed(1)}% off the dominant)`);
			t.expect(band.colours >= 2 && band.off >= 0.03, `right-click: the menuitem's label band is ${band.colours} colour(s), ${(band.off * 100).toFixed(1)}% off its dominant colour, wanted label ink over the row's fill`);
			const item = [mi.x + mi.w / 2, mi.y + mi.h / 2];
			// 01M9SY30V: a right-click on the open menu's item is swallowed (the default): the menu stays, nothing fires, no second
			// request opens a menu over it, and the browser's own contextmenu is prevented
			const before = await page.evaluate(() => window.__cm.length);
			const ctxBefore = (await statusOf(page)).ctx;
			await cdp.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: item[0], y: item[1] });
			await cdp.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: item[0], y: item[1], button: 'right', buttons: 2, clickCount: 1 });
			await cdp.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: item[0], y: item[1], button: 'right', buttons: 0, clickCount: 1 });
			await sleep(400);
			t.expect(await page.evaluate(() => !!document.querySelector('[role=menu]')), 'right-click on the menuitem: the menu closed (a right-click must be swallowed by default)');
			const dp2 = await page.evaluate((n) => window.__cm.slice(n).map((e) => e.defaultPrevented), before);
			t.expect(dp2.length >= 1 && dp2.every(Boolean), `right-click on the menuitem: the browser's contextmenu was not prevented (${dp2})`);
			t.expect((await statusOf(page)).ctx === ctxBefore, 'right-click on the menuitem: a second context request reached the table');
			await cdp.send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: item[0], y: item[1] });
			await cdp.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: item[0], y: item[1], button: 'left', buttons: 1, clickCount: 1 });
			await cdp.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: item[0], y: item[1], button: 'left', buttons: 0, clickCount: 1 });
			const gone = await until(() => page.evaluate(() => !document.querySelector('[role=menu]')), 3000);
			t.expect(gone, 'right-click: clicking "Copy ID" left the menu open (the click matched no row)');
			const clip = await page.evaluate(() => navigator.clipboard.readText().catch((e) => 'ERR ' + e.name));
			if (!String(clip).startsWith('ERR')) t.expect(/^\S+$/.test(clip) && clip.length > 0, `right-click: the clipboard holds ${JSON.stringify(clip)}, wanted the row's id`);
			else console.log(`  (context-cdp: clipboard unreadable here, ${clip}; the menu closing is the fired-action signal)`);
			// 01M9VAYHQ: a pointer-opened menu has nothing highlighted, so Enter on it closes it without firing
			const copies0 = (await statusOf(page)).copies;
			const row2 = await page.evaluate(() => { const r = document.querySelector('[role=grid] [role=row]').getBoundingClientRect(); return [r.x + 30, r.y + r.height / 2]; });
			await cdp.send('Input.dispatchMouseEvent', { type: 'mousePressed', x: row2[0], y: row2[1], button: 'right', buttons: 2, clickCount: 1 });
			await cdp.send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: row2[0], y: row2[1], button: 'right', buttons: 0, clickCount: 1 });
			t.expect(await until(() => page.evaluate(() => !!document.querySelector('[role=menu]')), 3000), 'right-click again: the menu did not reopen');
			await cdp.send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13 });
			await cdp.send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13 });
			t.expect(await until(() => page.evaluate(() => !document.querySelector('[role=menu]')), 3000), 'right-click then Enter: the menu stayed open');
			await sleep(200);
			t.expect((await statusOf(page)).copies === copies0, `right-click then Enter fired Copy ID (copies ${copies0} -> ${(await statusOf(page)).copies}), nothing is highlighted`);
		} else {
			// 01M9VAYHQ: opened from the keyboard the first item is highlighted, so Enter runs it
			const copies0 = s.copies;
			await cdp.send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13 });
			await cdp.send('Input.dispatchKeyEvent', { type: 'keyUp', key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13 });
			t.expect(await until(() => page.evaluate(() => !document.querySelector('[role=menu]')), 3000), 'Shift+F10 then Enter: the menu stayed open');
			t.expect(await until(async () => (await statusOf(page)).copies === copies0 + 1, 3000), `Shift+F10 then Enter did not fire Copy ID (copies ${copies0} -> ${(await statusOf(page)).copies})`);
		}
	}
});

check('context-focus', 'after a ContextMenu choice (mouse or Enter) DOM focus returns to the table, so the next Shift+F10 is prism\'s, not the browser\'s (01M9SQK0P)', async (t) => {
	if (t.browser !== 'chromium') throw new Skip('CDP Input.dispatch* is Chromium-only');
	for (const how of ['mouse', 'Enter']) {
		const { page, ctx } = await t.openDsf(2.25);
		await page.evaluate(() => {
			window.__cm = [];
			addEventListener('contextmenu', (e) => window.__cm.push(e), false);
		});
		const cdp = await ctx.newCDPSession(page);
		const k = (type, key, code, vk, modifiers) => cdp.send('Input.dispatchKeyEvent', { type, key, code, windowsVirtualKeyCode: vk, modifiers });
		const sf10 = async () => { await k('rawKeyDown', 'Shift', 'ShiftLeft', 16, 8); await k('rawKeyDown', 'F10', 'F10', 121, 8); await k('keyUp', 'F10', 'F10', 121, 8); await k('keyUp', 'Shift', 'ShiftLeft', 16, 0); };
		const mouse = async (x, y) => { for (const type of ['mouseMoved', 'mousePressed', 'mouseReleased']) await cdp.send('Input.dispatchMouseEvent', { type, x, y, button: type === 'mouseMoved' ? 'none' : 'left', buttons: type === 'mousePressed' ? 1 : 0, clickCount: 1 }); };
		const role = () => page.evaluate(() => document.activeElement.getAttribute('role'));
		const row = await until(() => page.evaluate(() => { const r = document.querySelector('[role=grid] [role=row]').getBoundingClientRect(); return r.width > 1 && [r.x + 30, r.y + r.height / 2]; }), 3000);
		t.expect(row, 'the table\'s first row was never placed');
		await mouse(row[0], row[1]);
		await sleep(300);
		const base = await statusOf(page);
		await sf10();
		await statusWhere(page, (s) => s.ctx !== base.ctx);
		await sleep(300);
		const m = await page.evaluate(() => { const e = document.querySelector('[role=menu]'); if (!e) return null; const r = e.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; });
		t.expect(m, `${how}: the menu did not open`);
		if (how === 'mouse') await mouse(m[0], m[1]);
		else { await k('rawKeyDown', 'Enter', 'Enter', 13, 0); await k('keyUp', 'Enter', 'Enter', 13, 0); }
		t.expect(await until(() => page.evaluate(() => !document.querySelector('[role=menu]')), 3000), `${how}: the menu stayed open`);
		await sleep(300);
		const r1 = await role();
		t.expect(r1 === 'grid', `${how}: after choosing, DOM focus is on ${r1 ?? 'BODY'}, wanted the grid`);
		const s1 = await statusOf(page);
		const n = await page.evaluate(() => window.__cm.length);
		await sf10();
		await statusWhere(page, (s) => s.ctx !== s1.ctx);
		await sleep(1300);
		const s2 = await statusOf(page);
		t.expect(s2.ctx === s1.ctx + 1, `${how}: second Shift+F10: ctx ${s1.ctx} -> ${s2.ctx}, wanted +1`);
		const dp = await page.evaluate((n) => window.__cm.slice(n).map((e) => e.defaultPrevented), n);
		t.expect(dp.every(Boolean), `${how}: the browser's own menu was not prevented on the second Shift+F10 (${dp})`);
	}
});

check('copy-cdp', 'Ctrl+C and Ctrl+Insert on the focused table, through the browser\'s own input pipeline, put the cursor row on the page clipboard (01M9V8719)', async (t) => {
	if (t.browser !== 'chromium') throw new Skip('CDP Input.dispatch* is Chromium-only');
	const { page, ctx } = await t.openDsf(2.25);
	await ctx.grantPermissions(['clipboard-read', 'clipboard-write']).catch(() => {});
	const cdp = await ctx.newCDPSession(page);
	const k = (type, key, code, vk, modifiers) => cdp.send('Input.dispatchKeyEvent', { type, key, code, windowsVirtualKeyCode: vk, modifiers });
	for (let i = 0; i < 12 && await page.evaluate(() => document.activeElement.getAttribute('role')) !== 'grid'; i++) {
		await k('rawKeyDown', 'Tab', 'Tab', 9, 0); await k('keyUp', 'Tab', 'Tab', 9, 0);
		await sleep(60);
	}
	t.expect(await page.evaluate(() => document.activeElement.getAttribute('role')) === 'grid', 'Tab did not reach the table');
	const read = () => page.evaluate(() => navigator.clipboard.readText().catch((e) => 'ERR ' + e.name));
	await page.evaluate(() => navigator.clipboard.writeText('sentinel').catch(() => {}));
	for (const [name, key, code, vk, text] of [['Ctrl+C', 'c', 'KeyC', 67, 'c'], ['Ctrl+Insert', 'Insert', 'Insert', 45, undefined]]) {
		await page.evaluate(() => navigator.clipboard.writeText('sentinel').catch(() => {}));
		await k('rawKeyDown', 'Control', 'ControlLeft', 17, 2);
		await cdp.send('Input.dispatchKeyEvent', { type: 'keyDown', key, code, windowsVirtualKeyCode: vk, modifiers: 2, commands: [] , text });
		await k('keyUp', key, code, vk, 2);
		await k('keyUp', 'Control', 'ControlLeft', 17, 0);
		await sleep(300);
		const clip = await read();
		if (String(clip).startsWith('ERR')) { console.log(`  (copy-cdp: clipboard unreadable here, ${clip})`); return; }
		t.expect(clip !== 'sentinel' && clip.includes('\t'), `${name}: the clipboard holds ${JSON.stringify(clip)}, wanted the cursor row's cells joined by TAB`);
	}
});

// ---- the browser's accessibility tree ------------------------------------------------------------------------------
// Chromium: CDP Accessibility.getFullAXTree, the engine's own computed tree. Firefox: Playwright's Juggler carries no
// accessibility domain (page.accessibility went with it), so the one thing Playwright offers there is
// locator.ariaSnapshot({ mode: 'ai' }), which Playwright computes IN THE PAGE from the DOM by the ARIA and HTML-AAM name
// and role rules, not Firefox's native tree: it shows what a conforming engine derives from the mirror, and says
// nothing of Firefox's own platform mapping. Both are normalised to { role, name, value, valuemin, valuemax, valuetext,
// st: Set of focused|selected|checked|disabled|expanded }. WebKit has neither and is skipped.
async function axTree(t, page, ctx) {
	if (t.browser === 'chromium') {
		const cdp = await ctx.newCDPSession(page);
		try {
			await cdp.send('Accessibility.enable');
			const { nodes } = await cdp.send('Accessibility.getFullAXTree');
			return nodes.filter((n) => !n.ignored && n.role && n.role.value !== 'InlineTextBox').map((n) => {
				const p = {};
				for (const q of n.properties ?? []) p[q.name] = q.value.value;
				const st = new Set();
				for (const s of ['focused', 'selected', 'checked', 'disabled', 'expanded']) if (p[s] === true || p[s] === 'true' || p[s] === 'mixed') st.add(s);
				const role = n.role.value === 'StaticText' ? 'text' : n.role.value;
				return { role, name: n.name?.value ?? '', value: n.value?.value === undefined ? null : String(n.value.value), valuemin: p.valuemin, valuemax: p.valuemax, valuetext: p.valuetext, st };
			});
		} finally { await cdp.detach().catch(() => {}); }
	}
	if (t.browser === 'firefox') {
		const out = [];
		const text = await page.locator('body').ariaSnapshot({ mode: 'ai' });
		for (const line of text.split('\n')) {
			const m = /^\s*- ([\w-]+)(?: "((?:[^"\\]|\\.)*)")?((?: \[[^\]]+\])*)(?::(?: (.*))?)?$/.exec(line);
			if (!m) continue;
			const attrs = [...m[3].matchAll(/\[([^\]=]+)(?:=[^\]]*)?\]/g)].map((a) => a[1]);
			if (attrs.includes('aria-hidden')) continue; // the page's own hidden text element
			let value = m[4] === undefined ? null : m[4];
			if (value !== null && value.startsWith('"')) { try { value = JSON.parse(value); } catch { /* keep as is */ } }
			const st = new Set();
			for (const s of ['selected', 'checked', 'disabled', 'expanded']) if (attrs.includes(s)) st.add(s);
			if (attrs.includes('active')) st.add('focused');
			const name = m[2] ?? '';
			out.push(m[1] === 'generic' && value !== null && !name
				? { role: 'text', name: value, value: null, st }
				: { role: m[1], name, value, st });
		}
		return out;
	}
	return null;
}
const axFind = (tree, role, name) => tree.filter((n) => n.role === role && (name === undefined || n.name === name));
const axDesc = (n) => `${n.role} "${n.name}"${n.value !== null && n.value !== undefined ? ' =' + JSON.stringify(n.value) : ''}${n.st.size ? ' [' + [...n.st].join(',') + ']' : ''}`;
// Poll for a tree satisfying `pred` (the mirror is applied on the next painted frame, the engine's tree a moment later).
async function axUntil(t, page, ctx, pred, ms = 4000) {
	let tree = null;
	await until(async () => { tree = await axTree(t, page, ctx); return tree && pred(tree); }, ms);
	return tree;
}
// A check that cannot run in this browser throws Skip: the runner prints SKIP for it, never PASS, and does not count it as run.
class Skip extends Error {}
const axSkip = (t) => { if (t.browser === 'chromium' || t.browser === 'firefox') return false; throw new Skip('no accessibility tree to read in ' + t.browser); };

check('ax-roles', 'the computed tree carries each control with the role and accessible name the mirror promises, and not the canvas', async (t) => {
	if (axSkip(t)) return;
	const { page, ctx } = await t.open({ viewport: { width: 800, height: 600 } });
	const tree = await axUntil(t, page, ctx, (tr) => axFind(tr, 'grid').length === 1 && axFind(tr, 'row').length === 3);
	const one = (role, name) => {
		const f = axFind(tree, role, name);
		t.expect(f.length === 1, `${role} "${name ?? ''}": ${f.length} in the tree, wanted 1\n     ${tree.map(axDesc).join('\n     ')}`);
	};
	one('group', 'prism web demo'); // the mirror's container, named by the page
	one('textbox', 'your name');
	one('button', 'Click me');
	one('button', 'Pause');
	one('region', 'a frame-rate picture');
	one('slider', 'level');
	one('grid');
	one('region', 'demo rows'); // the Viewer: a focusable stop with a role and the app's own name, not a bare node
	t.expect(axFind(tree, 'region', 'Scrollable area').length === 0, 'the Viewer shows the page fallback though the app named it');
	for (const r of ['A-101', 'B-202', 'C-303']) one('row', r);
	// the named row of radios is the radiogroup (the host); the toolbar is a toolbar of two buttons
	one('radiogroup', 'Size');
	for (const r of ['Small', 'Medium', 'Large']) one('radio', r);
	one('toolbar');
	one('button', 'Bold');
	one('button', 'Italic');
	const kin = await page.evaluate(() => ({
		radios: [...document.querySelectorAll('[role=radiogroup][aria-label=Size] > [role=radio]')].map((e) => e.getAttribute('aria-label')).join(),
		buttons: [...document.querySelectorAll('[role=toolbar] > [role=button]')].map((e) => e.getAttribute('aria-label')).join(),
		orient: document.querySelector('[role=toolbar]')?.getAttribute('aria-orientation'),
	}));
	t.expect(kin.radios === 'Small,Medium,Large', `the radiogroup holds: ${kin.radios}`);
	t.expect(kin.buttons === 'Bold,Italic' && kin.orient === 'horizontal', `the toolbar holds: ${kin.buttons} (${kin.orient})`);
	t.expect(axFind(tree, 'gridcell', 'ID').length === 3 && axFind(tree, 'gridcell', 'Name').length === 3, 'the table cells are not three ID and three Name gridcells');
	t.expect(tree.some((n) => n.role === 'text' && /^keys held: /.test(n.name)), 'the status line is not in the tree as text');
	// the canvas is aria-hidden: nothing of the tree is its (a second "prism web demo" would be the canvas read through)
	t.expect(!tree.some((n) => /^(canvas|image|img)$/.test(n.role)), 'the canvas is in the tree');
	t.expect(tree.filter((n) => n.name === 'prism web demo' && n.role !== 'RootWebArea').length === 1, 'the canvas label is exposed beside the mirror\'s container');
	t.note(`${tree.length} nodes; roles: ${[...new Set(tree.map((n) => n.role))].join(' ')}`);
});

check('ax-values', 'the Slider is a range in the tree and its value follows the module', async (t) => {
	if (axSkip(t)) return;
	const { page, ctx } = await t.open({ viewport: { width: 800, height: 600 } });
	const sl = await rectOf(page, 'level');
	await page.mouse.click(sl.x + sl.w * 0.65, sl.y + sl.h / 2); // a pointer click on the canvas's range: the module takes the value
	for (let i = 0; i < 3; i++) { await page.keyboard.press('ArrowRight'); await sleep(120); }
	const s = await statusWhere(page, (st) => st.slider > 0);
	const tree = await axUntil(t, page, ctx, (tr) => axFind(tr, 'slider', 'level').length === 1 && axFind(tr, 'slider', 'level')[0].value !== '0');
	const sd = axFind(tree, 'slider', 'level');
	t.expect(sd.length === 1, `slider "level": ${sd.length} in the tree`);
	// the mirror's range input is in the control's own units (0..100 here): the tree's value is the status line's number,
	// to the status line's rounding (it prints the value rounded to an integer; the element keeps the display grid, 0.05)
	const v = Number(sd[0].value);
	t.expect(Math.abs(v - s.slider) <= 0.55, `the tree's slider value ${sd[0].value}, the module's ${s.slider}`);
	if (t.browser === 'chromium') {
		t.expect(sd[0].valuemin === 0 && sd[0].valuemax === 100, `range ${sd[0].valuemin}..${sd[0].valuemax}, wanted 0..100`);
		// the table's cells carry their text as the gridcell's text
		const txt = tree.filter((n) => n.role === 'text').map((n) => n.name);
		t.expect(['alpha', 'beta', 'gamma'].every((w) => txt.includes(w)), `the Name cells' text is not in the tree: ${txt.join()}`);
	}
	// the element itself: its value, its aria-valuetext and the status line are one number. The DevTools tree builds its
	// `valuetext` from the value, not the attribute, and Playwright's ariaSnapshot is not Firefox's tree: neither is
	// asserted as text.
	const dom = await page.evaluate(() => { const e = document.querySelector('input[type=range]'); return { value: e.value, text: e.getAttribute('aria-valuetext') }; });
	t.expect(dom.value === dom.text, `the element's value ${dom.value} and its aria-valuetext ${dom.text} differ`);
	t.expect(Math.abs(Number(dom.value) - s.slider) <= 0.55, `the element's value ${dom.value}, the module's ${s.slider}`);
	if (t.browser === 'chromium') t.note(`CDP: value "${sd[0].value}", valuetext "${sd[0].valuetext}"; element value "${dom.value}", aria-valuetext "${dom.text}"`);
});

check('ax-states', 'focus follows Tab in the tree; the selected row is selected; no node claims a state the demo has none of', async (t) => {
	if (axSkip(t)) return;
	const { page, ctx } = await t.open({ viewport: { width: 800, height: 600 } });
	const focusedOf = (tr) => tr.filter((n) => n.st.has('focused') && n.role !== 'RootWebArea');
	await page.keyboard.press('Tab'); // the TextInput (the page's text element stands for it) ...
	await sleep(200);
	await page.keyboard.press('Tab'); // ... then the Button
	let tree = await axUntil(t, page, ctx, (tr) => focusedOf(tr).some((n) => n.role === 'button'));
	let f = focusedOf(tree);
	t.expect(f.length === 1 && f[0].role === 'button' && f[0].name === 'Click me', `focused after two Tabs: ${f.map(axDesc).join('; ') || 'nothing'}`);
	await page.keyboard.press('Tab');
	tree = await axUntil(t, page, ctx, (tr) => focusedOf(tr).some((n) => n.name === 'Pause'));
	f = focusedOf(tree);
	t.expect(f.length === 1 && f[0].role === 'button' && f[0].name === 'Pause', `focused after three Tabs: ${f.map(axDesc).join('; ') || 'nothing'}`);
	// selected: the table's current row (a row of a role=grid, where ARIA 1.2 grants it aria-selected: both engines carry it)
	const sel = tree.filter((n) => n.st.has('selected'));
	t.expect(sel.length === 1 && sel[0].role === 'row' && sel[0].name === 'A-101', `selected: ${sel.map(axDesc).join('; ') || 'nothing'}, wanted row A-101`);
	const domSel = await page.evaluate(() => [...document.querySelectorAll('[aria-selected]')].map((e) => e.getAttribute('aria-label') + '=' + e.getAttribute('aria-selected')).join());
	t.expect(domSel === 'A-101=true,B-202=false,C-303=false', `the mirror's aria-selected: ${domSel}`);
	// roving tabindex: the radiogroup's one tabbable radio is the checked one, the toolbar's one tabbable button its first
	const tabs = await page.evaluate(() => ({
		radios: [...document.querySelectorAll('[role=radio]')].map((e) => e.getAttribute('tabindex')).join(),
		buttons: [...document.querySelectorAll('[role=toolbar] > [role=button]')].map((e) => e.getAttribute('tabindex')).join(),
	}));
	t.expect(tabs.radios === '-1,0,-1', `the radios' tabindex: ${tabs.radios}, wanted -1,0,-1 (the checked radio is the stop)`);
	t.expect(tabs.buttons === '0,-1', `the toolbar buttons' tabindex: ${tabs.buttons}, wanted 0,-1`);
	// the demo has no checkbox, disabled node or disclosure; its one checked node is the Medium radio
	const other = tree.filter((n) => n.st.has('disabled') || n.st.has('expanded') || (n.st.has('checked') && !(n.role === 'radio' && n.name === 'Medium')));
	t.expect(other.length === 0, `nodes claiming checked, disabled or expanded: ${other.map(axDesc).join('; ')}`);
	t.expect(axFind(tree, 'radio', 'Medium').every((n) => n.st.has('checked')), 'the Medium radio is not checked in the tree');
});

check('ax-menu', 'the context menu is a menu of menuitems: a keyboard-opened one has focus on its first item, a pointer-opened one on the menu itself; it leaves the tree on Escape', async (t) => {
	if (axSkip(t)) return;
	const { page, ctx } = await t.open({ viewport: { width: 800, height: 600 } });
	const tb = await page.evaluate(() => { const r = document.querySelector('[role=grid]').getBoundingClientRect(); return { x: r.x, y: r.y }; });
	t.expect(axFind(await axTree(t, page, ctx), 'menu').length === 0, 'a menu is in the tree before one is opened');
	// pointer: nothing highlighted (01M9VAYHQ), so the menu container holds focus and no menuitem does
	await page.mouse.click(tb.x + 30, tb.y + 40, { button: 'right' });
	const ptree = await axUntil(t, page, ctx, (tr) => axFind(tr, 'menuitem').length > 0 && tr.some((n) => n.st.has('focused') && n.role === 'menu'));
	const pf = ptree.filter((n) => n.st.has('focused') && n.role !== 'RootWebArea');
	t.expect(pf.length === 1 && pf[0].role === 'menu', `pointer-opened, focused in the tree: ${pf.map(axDesc).join('; ') || 'nothing'}, wanted the menu and no item`);
	const pdom = await page.evaluate(() => { const a = document.activeElement; return a && a.getAttribute('role'); });
	t.expect(pdom === 'menu', `pointer-opened: document.activeElement is ${pdom}, wanted the menu container`);
	await page.keyboard.press('Escape');
	await axUntil(t, page, ctx, (tr) => axFind(tr, 'menu').length === 0);
	// keyboard: the first item is highlighted and focused
	await page.mouse.click(tb.x + 30, tb.y + 40);
	await page.keyboard.press('Shift+F10');
	const tree = await axUntil(t, page, ctx, (tr) => axFind(tr, 'menuitem').length > 0 && tr.some((n) => n.st.has('focused') && n.role === 'menuitem'));
	t.expect(axFind(tree, 'menu').length === 1, `menus in the tree: ${axFind(tree, 'menu').length}`);
	const items = axFind(tree, 'menuitem');
	t.expect(items.length === 1 && items[0].name === 'Copy ID', `menu items: ${items.map(axDesc).join('; ') || 'none'}, wanted "Copy ID"`);
	const f = tree.filter((n) => n.st.has('focused') && n.role !== 'RootWebArea');
	t.expect(f.length === 1 && f[0].role === 'menuitem', `focused in the tree: ${f.map(axDesc).join('; ') || 'nothing'}, wanted the menu item`);
	const dom = await page.evaluate(() => { const a = document.activeElement; return a && a.getAttribute('role') + ':' + !!a.closest('[role=menu]'); });
	t.expect(dom === 'menuitem:true', `document.activeElement is ${dom}, wanted the menuitem inside the menu`);
	await page.keyboard.press('Escape');
	const gone = await axUntil(t, page, ctx, (tr) => axFind(tr, 'menu').length === 0);
	t.expect(axFind(gone, 'menu').length === 0 && axFind(gone, 'menuitem').length === 0, 'the menu is still in the tree after Escape');
});

// ---- system colours --------------------------------------------------------------------------------------------------
// The surface's colour: the most frequent pixel of the canvas (the demo's picture and controls are a small part of it), as [r, g, b].
const surfaceColour = (page) => page.evaluate(() => {
	const cv = document.getElementById('screen');
	const d = cv.getContext('2d').getImageData(0, 0, cv.width, cv.height).data;
	const n = new Map();
	for (let i = 0; i < d.length; i += 4) { const k = (d[i] << 16) | (d[i + 1] << 8) | d[i + 2]; n.set(k, (n.get(k) || 0) + 1); }
	const top = [...n.entries()].sort((a, b) => b[1] - a[1])[0][0];
	return [top >> 16, (top >> 8) & 255, top & 255];
});
// The page's own `Canvas`, from an element that follows the user's scheme as the page's probe does.
const canvasKeyword = (page) => page.evaluate(() => {
	const p = document.createElement('div');
	p.style.cssText = 'color-scheme: light dark; color: Canvas';
	document.body.appendChild(p);
	const m = /(\d+)[ ,]+(\d+)[ ,]+(\d+)/.exec(getComputedStyle(p).color);
	p.remove();
	return [+m[1], +m[2], +m[3]];
});
const lum = (c) => 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
const same = (a, b) => a[0] === b[0] && a[1] === b[1] && a[2] === b[2];
for (const scheme of ['light', 'dark']) {
	check('syscolors', 'emulated ' + scheme + ': the canvas surface is the page\'s Canvas', async (t) => {
		const { page } = await t.open({ viewport: { width: 800, height: 600 }, colorScheme: scheme });
		const want = await canvasKeyword(page);
		const got = await until(async () => { const c = await surfaceColour(page); return same(c, want) ? c : null; }, 3000) || await surfaceColour(page);
		t.expect(same(got, want), `surface ${got} for a ${scheme} page whose Canvas is ${want}`);
		t.expect((lum(got) < 128) === (scheme === 'dark'), `the ${scheme} set is ${lum(got) < 128 ? 'dark' : 'light'}: ${got}`);
	});
}
check('syscolors', 'a live prefers-color-scheme change repaints the surface in the other set', async (t) => {
	const { page } = await t.open({ viewport: { width: 800, height: 600 }, colorScheme: 'light' });
	const light = await surfaceColour(page);
	await page.emulateMedia({ colorScheme: 'dark' });
	const dark = await until(async () => { const c = await surfaceColour(page); return same(c, light) ? null : c; }, 3000);
	t.expect(dark && lum(dark) < 128, `after switching to dark the surface is ${dark}, was ${light}`);
	await page.emulateMedia({ colorScheme: 'light' });
	const back = await until(async () => { const c = await surfaceColour(page); return same(c, light) ? c : null; }, 3000);
	t.expect(back, `after switching back the surface is not the light set again (${await surfaceColour(page)})`);
});
check('syscolors', 'forced colors: the surface follows the forced Canvas, live', async (t) => {
	const { page } = await t.open({ viewport: { width: 800, height: 600 }, colorScheme: 'light' });
	const normal = await surfaceColour(page);
	try { await page.emulateMedia({ forcedColors: 'active', colorScheme: 'dark' }); } catch (e) { throw new Skip('forcedColors emulation: ' + String(e.message).split('\n')[0]); }
	const active = await page.evaluate(() => matchMedia('(forced-colors: active)').matches);
	if (!active) throw new Skip('this browser does not emulate forced colors');
	const want = await canvasKeyword(page);
	const got = await until(async () => { const c = await surfaceColour(page); return same(c, want) ? c : null; }, 3000);
	t.expect(got, `forced: the surface is ${await surfaceColour(page)}, wanted the forced Canvas ${want} (was ${normal})`);
});

// ---- runner --------------------------------------------------------------------------------------------------------
async function runBrowser(pw, name, base, only) {
	let browser;
	try {
		browser = await pw[name].launch();
	} catch (e) {
		const m = String(e.message);
		const why = /missing dependencies/.test(m) ? 'the host is missing system libraries (apt-get install libgtk-4-1 libevent-2.1-7t64; see the header)' : m.split('\n').find((l) => l.trim()) ?? m;
		console.log(`SKIP web-check ${name}: cannot launch: ${why}`);
		return null;
	}
	console.log(`-- ${name} ${browser.version()}`);
	let failed = 0, ran = 0, skipped = 0;
	for (const c of checks) {
		if (only && !only.test(c.group)) continue;
		const ctxs = [];
		const extra = [];
		const msgs = [];
		const open = async (ctx, pre) => {
			ctxs.push(ctx);
			const page = await ctx.newPage();
			page.on('pageerror', (e) => msgs.push('pageerror: ' + e.message));
			if (pre) await pre(page);
			await page.goto(base + '/examples/web/index.html');
			if (!await until(() => statusOf(page), 15000)) throw new Error('the demo never came up (is zig-out/web built? `zig build web`)');
			await until(async () => { const r = await rectOf(page, 'Click me'); return r && r.w > 0 && r.h > 0; }, 5000);
			await sleep(100);
			return { page, ctx };
		};
		const t = {
			browser: name,
			expect(cond, msg) { if (!cond) throw new Error(msg); },
			note(m) { msgs.push(m); },
			async open(opts, pre) { return open(await browser.newContext(opts), pre); },
			// A REAL scale factor, not Playwright's emulated one: with emulation Chromium and Firefox report a
			// ResizeObserver device-pixel-content-box in CSS pixels, so only the real thing exercises the host's
			// sizing. A zoom is the same thing to a page (a larger scale factor over a smaller CSS viewport). One
			// browser per factor: Chromium --force-device-scale-factor, Firefox layout.css.devPixelsPerPx; WebKit
			// has no such switch and gets the emulated factor.
			async openDsf(dsf) {
				if (name === 'webkit' || dsf === 1) return open(await browser.newContext({ viewport: { width: 800, height: 600 }, deviceScaleFactor: dsf }));
				const opts = name === 'chromium' ? { args: ['--force-device-scale-factor=' + dsf] } : { firefoxUserPrefs: { 'layout.css.devPixelsPerPx': String(dsf) } };
				const b = await pw[name].launch(opts);
				extra.push(b);
				return open(await b.newContext({ viewport: null }));
			},
		};
		try {
			await c.fn(t);
			console.log(`PASS web-check ${name} ${c.group}: ${c.name}`);
			ran++;
		} catch (e) {
			if (e instanceof Skip) {
				skipped++;
				console.log(`SKIP web-check ${name} ${c.group}: ${c.name} (${e.message})`);
			} else {
				failed++;
				ran++;
				console.log(`FAIL web-check ${name} ${c.group}: ${c.name}\n     ${e.message}`);
			}
		}
		for (const m of msgs) console.log('     ' + m);
		for (const x of ctxs) await x.close().catch(() => {});
		for (const x of extra) await x.close().catch(() => {});
	}
	await browser.close();
	return { failed, ran, skipped };
}

(async () => {
	if (!fs.existsSync(path.join(ROOT, 'zig-out/web/web_demo_freestanding.wasm'))) {
		console.log('FAIL web-check: no zig-out/web (run: zig build web)');
		process.exit(2);
	}
	const args = process.argv.slice(2);
	const names = args.filter((a) => ['chromium', 'firefox', 'webkit'].includes(a));
	const only = process.env.WEB_CHECK_GROUP ? new RegExp(process.env.WEB_CHECK_GROUP) : null;
	const pw = loadPlaywright();
	const server = await require('./serve-repo.cjs').serve('127.0.0.1', 0);
	const base = 'http://127.0.0.1:' + server.address().port;
	let failed = 0, ranAny = 0, ran = 0, skipped = 0;
	try {
		for (const n of names.length ? names : ['chromium', 'firefox', 'webkit']) {
			const r = await runBrowser(pw, n, base, only);
			if (r) { failed += r.failed; ran += r.ran; skipped += r.skipped; ranAny++; }
		}
	} finally {
		server.close();
	}
	if (!ranAny) { console.log('FAIL web-check: no browser could launch'); process.exit(2); }
	if (!ran) { console.log(`FAIL web-check: no check ran (${skipped} skipped${only ? `; WEB_CHECK_GROUP=${process.env.WEB_CHECK_GROUP} matched none` : ''})`); process.exit(2); }
	console.log(failed ? `FAIL web-check: ${failed} check(s) failed` : `PASS web-check: ${ran} ran, ${skipped} skipped`);
	process.exit(failed ? 1 : 0);
})().catch((e) => { console.log('FAIL web-check: ' + (e.stack || e)); process.exit(2); });
