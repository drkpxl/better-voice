/** The page's motion: sections settle from the lighter "still listening" colour as they scroll in,
 *  the headline types itself, two bubbles play a made-up meeting the way Better Voice revises a
 *  live transcript, and a small screen shows where the transcript can sit. Everything is in the
 *  HTML first; this only animates it. Reduced motion shows final text. */

// A made-up product meeting, frame by frame: each frame is what the live transcript shows after a
// pause, so a word can change once the rest of the sentence arrives.
const HERO = [
	'Can we move the demo to',
	'Can we move the demo to Thursday? The new dash',
	"Can we move the demo to Thursday? The new dashboard isn't ready yet."
];
const S1 = [
	'The beta feedback on Trellis',
	'The beta feedback on Trellis has been mostly positive, but people say the ex port',
	"The beta feedback on Trellis has been mostly positive, but people say the export button is hard to find."
];
const S2 = [
	'Three customers asked for dark',
	'Three customers asked for dark mowed',
	'Three customers asked for dark mode and faster search.'
];
const S3 = [
	"Let's fix the price in page",
	"Let's fix the pricing page before launch on the 4th."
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
	screen: HTMLElement;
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
		heroB.showFinal([HERO[HERO.length - 1]]);
		mainB.showFinal(FINAL);
		return () => window.removeEventListener('scroll', reveal);
	}

	// The small screen cycles the live transcript through its positions, then flips light/dark.
	const looks: [string, string][] = [
		['bottom', 'light'],
		['middle', 'light'],
		['top', 'light'],
		['bottom', 'dark'],
		['middle', 'dark'],
		['top', 'dark']
	];
	let look = 0;
	const cycle = window.setInterval(() => {
		look = (look + 1) % looks.length;
		els.screen.dataset.pos = looks[look][0];
		els.screen.dataset.look = looks[look][1];
	}, 2600);

	(async () => {
		await sleep(900);
		while (alive) {
			const tok = ++heroB.token;
			heroB.clear();
			await heroB.play(HERO, tok, 150, 650);
			await sleep(5000);
		}
	})();

	// Plays the meeting, holds the finished text, then starts over.
	const playMain = () => {
		const tok = ++mainB.token;
		(async () => {
			while (mainB.token === tok) {
				mainB.clear();
				if (!(await mainB.play(S1, tok, 70, 700))) return;
				if (!(await mainB.play(S2, tok, 70, 700))) return;
				if (!(await mainB.play(S3, tok, 70, 700))) return;
				await sleep(4000);
			}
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

	return () => {
		alive = false;
		heroB.token++;
		mainB.token++;
		timers.forEach(clearTimeout);
		clearInterval(cycle);
		window.removeEventListener('scroll', reveal);
		window.removeEventListener('resize', reveal);
		window.removeEventListener('scroll', check);
	};
}
