/** The page's motion: sections settle from the lighter "still listening" colour as they scroll in,
 *  the headline types itself, and two bubbles replay real Better Voice output with its revisions.
 *  Everything is in the HTML first; this only animates it. Reduced motion shows final text. */

// Real output from Better Voice replaying a test recording, frame by frame as it revised.
const S1 = [
	'In other words, the total amount',
	'In other words, the total amount of all the currency in the country is only a comparatively small proportion of the total deposit',
	'In other words, the total amount of all the currency in the country is only a comparatively small proportion of the total deposits in all the banks of the country.'
];
const S2 = [
	'Because of undermining',
	'Because of undermined conflict?',
	'Because of undermined confidence on the part of the public,'
];
const S3 = [
	'…turn bank deposits into currency or goods.',
	'…turn bank deposits into currency or gold.'
];

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

class Bubble {
	inner: HTMLElement;
	token = 0;
	constructor(el: HTMLElement) {
		this.inner = el.querySelector('.inner') as HTMLElement;
	}
	clear() {
		this.inner.replaceChildren();
	}
	addLine() {
		const p = document.createElement('p');
		const lock = document.createElement('span');
		lock.className = 'lock';
		const prog = document.createElement('span');
		prog.className = 'prog';
		const caret = document.createElement('span');
		caret.className = 'caret';
		p.append(lock, prog, caret);
		this.inner.append(p);
		return { lock, prog, caret };
	}
	showFinal(lines: string[]) {
		this.clear();
		for (const text of lines) {
			const l = this.addLine();
			l.lock.textContent = text;
			l.caret.remove();
		}
	}
	/** Type one sentence through its revisions, then lock it. */
	async play(frames: string[], tok: number, word: number, pause: number) {
		const line = this.addLine();
		let cur: string[] = [];
		for (const frame of frames) {
			const next = frame.split(' ');
			let k = 0;
			while (k < cur.length && k < next.length && cur[k] === next[k]) k++;
			if (k < cur.length) {
				// A revision: swap the changed tail in place.
				await sleep(450);
				if (this.token !== tok) return false;
				cur = next.slice(0, Math.min(next.length, k + 1));
				line.prog.textContent = cur.join(' ');
			}
			for (let j = cur.length; j < next.length; j++) {
				cur = next.slice(0, j + 1);
				line.prog.textContent = cur.join(' ');
				await sleep(word);
				if (this.token !== tok) return false;
			}
			await sleep(pause);
			if (this.token !== tok) return false;
		}
		line.lock.textContent = cur.join(' ');
		line.prog.textContent = '';
		line.caret.remove();
		return true;
	}
}

export function startPage(els: {
	hero: HTMLElement;
	heroBubble: HTMLElement;
	mainBubble: HTMLElement;
	replay: HTMLButtonElement;
}) {
	const reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
	const root = document.documentElement;
	root.classList.add('js');
	const timers: number[] = [];
	let alive = true;

	// Sections settle as they scroll in.
	const turns = Array.from(document.querySelectorAll<HTMLElement>('.turn'));
	const reveal = () => {
		const vh = window.innerHeight;
		for (const t of turns) if (t.getBoundingClientRect().top < vh * 0.82) t.classList.add('in');
	};
	if (reduce) turns.forEach((t) => t.classList.add('in'));
	window.addEventListener('scroll', reveal, { passive: true });
	window.addEventListener('resize', reveal);
	reveal();

	// Headline types itself; the newest words are lighter until the next ones arrive.
	const words = (els.hero.textContent ?? '').trim().split(' ');
	els.hero.replaceChildren(
		...words.flatMap((w, i) => {
			const s = document.createElement('span');
			s.className = reduce ? 'w' : 'w pending';
			s.textContent = w;
			return i < words.length - 1 ? [s, document.createTextNode(' ')] : [s];
		})
	);
	if (!reduce) {
		const spans = Array.from(els.hero.querySelectorAll('.w'));
		let i = 0;
		const step = () => {
			if (!alive) return;
			if (i >= spans.length) {
				timers.push(window.setTimeout(() => spans.forEach((s) => (s.className = 'w')), 700));
				return;
			}
			spans[i].className = 'w live';
			if (i > 1) spans[i - 2].className = 'w';
			i++;
			timers.push(window.setTimeout(step, 340));
		};
		timers.push(window.setTimeout(step, 350));
	}

	const heroB = new Bubble(els.heroBubble);
	const mainB = new Bubble(els.mainBubble);
	const FINAL = [S1[2], S2[2], S3[1]];

	if (reduce) {
		heroB.showFinal([S2[2]]);
		mainB.showFinal(FINAL);
		els.replay.hidden = true;
		return () => window.removeEventListener('scroll', reveal);
	}

	(async () => {
		await sleep(900);
		while (alive) {
			const tok = ++heroB.token;
			heroB.clear();
			await heroB.play(S2, tok, 150, 650);
			await sleep(5000);
		}
	})();

	const playMain = () => {
		const tok = ++mainB.token;
		mainB.clear();
		(async () => {
			if (!(await mainB.play(S1, tok, 70, 700))) return;
			if (!(await mainB.play(S2, tok, 70, 700))) return;
			await mainB.play(S3, tok, 70, 700);
		})();
	};
	let started = false;
	mainB.showFinal(FINAL); // never an empty box before it starts
	const check = () => {
		if (started) return;
		const r = els.mainBubble.getBoundingClientRect();
		if (r.top < window.innerHeight * 0.8 && r.bottom > 0) {
			started = true;
			playMain();
		}
	};
	window.addEventListener('scroll', check, { passive: true });
	check();
	els.replay.addEventListener('click', () => {
		started = true;
		playMain();
	});

	return () => {
		alive = false;
		heroB.token++;
		mainB.token++;
		timers.forEach(clearTimeout);
		window.removeEventListener('scroll', reveal);
		window.removeEventListener('resize', reveal);
		window.removeEventListener('scroll', check);
	};
}
